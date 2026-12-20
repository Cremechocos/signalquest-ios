import SwiftUI

@MainActor
final class CommentsViewModel: ObservableObject {
    @Published var comments: [SocialComment] = []
    @Published var isLoading = false
    @Published var isLoadingMore = false
    @Published var hasLoaded = false
    @Published var nextCursor: String?
    @Published var paginationErrorMessage: String?
    @Published var errorMessage: String?
    /// Échec d'une action (envoi, suppression, j'aime), distinct de
    /// `errorMessage` qui ne concerne que le chargement : un envoi raté ne doit
    /// ni effacer ni remplacer l'erreur de chargement.
    /// Échec d'un envoi, d'un j'aime ou d'une suppression. Le bandeau disparaît seul : VoiceOver
    /// l'annonce, sinon l'échec passait inaperçu (COM-09).
    @Published var actionErrorMessage: String? {
        didSet {
            if let actionErrorMessage, actionErrorMessage != oldValue {
                UIAccessibility.post(notification: .announcement, argument: actionErrorMessage)
            }
        }
    }
    /// Gestes en cours, par commentaire : un second toucher pendant la requête ne part pas
    /// (COM-03, COM-12).
    private var likesInFlight: Set<String> = []
    private var deletionsInFlight: Set<String> = []
    @Published var draft: String = ""
    @Published var isSending = false
    @Published var replyTo: SocialComment?
    @Published var expandedParentIDs: Set<String> = []
    @Published var repliesByParent: [String: ReplyPage] = [:]
    /// Commentaires publiés depuis l'ouverture : le titre de la feuille les compte.
    @Published var postedCount = 0
    /// Ne pas déplacer la lecture à la réception d'un envoi ancien si la saisie a changé.
    @Published private(set) var postedAnchor: String?
    private var replyCountDelta: [String: Int] = [:]

    func replyCount(for parent: SocialComment) -> Int {
        let page = repliesByParent[parent.id]
        let displayed = (page?.comments.count ?? 0) + (page?.sentComments.count ?? 0)
        return max(displayed, (parent.repliesCount ?? 0) + (replyCountDelta[parent.id] ?? 0))
    }
    /// Commentaires supprimés depuis l'ouverture : le titre les retire.
    @Published var deletedCount = 0
    /// Commentaire publié : nourrit le classement « Pour toi » après réussite,
    /// plus à la simple ouverture de la feuille (SOC-19).
    var onCommentPosted: (() -> Void)?
    /// Commentaire supprimé : le compteur de la carte d'origine suit.
    var onCommentDeleted: (() -> Void)?

    struct ReplyPage {
        var comments: [SocialComment] = []
        var sentComments: [SocialComment] = []
        var nextCursor: String?
        var isLoading = false
        var hasLoaded = false
        var errorMessage: String?
    }

    private let service: CommentsServicing
    private let postId: String
    private var listGeneration = UUID()
    private var replyGenerations: [String: UUID] = [:]

    init(service: CommentsServicing, postId: String) {
        self.service = service
        self.postId = postId
    }

    func load() async {
        let generation = UUID()
        listGeneration = generation
        isLoading = true
        isLoadingMore = false
        errorMessage = nil
        paginationErrorMessage = nil
        nextCursor = nil
        defer { if listGeneration == generation { isLoading = false } }
        do {
            let page = try await service.list(postId: postId, cursor: nil)
            guard listGeneration == generation else { return }
            comments = page.comments
            nextCursor = page.nextCursor
            hasLoaded = true
        } catch {
            guard listGeneration == generation, !error.isCancellation else { return }
            errorMessage = String(localized: "Impossible de charger les commentaires.")
        }
    }

    func loadMore() async {
        guard let cursor = nextCursor, !isLoading, !isLoadingMore else { return }
        let generation = listGeneration
        isLoadingMore = true
        paginationErrorMessage = nil
        defer { if listGeneration == generation { isLoadingMore = false } }
        do {
            let page = try await service.list(postId: postId, cursor: cursor)
            guard listGeneration == generation, nextCursor == cursor else { return }
            var seen = Set(comments.map(\.id))
            comments.append(contentsOf: page.comments.filter { seen.insert($0.id).inserted })
            nextCursor = page.nextCursor == cursor ? nil : page.nextCursor
        } catch {
            guard listGeneration == generation, !error.isCancellation else { return }
            paginationErrorMessage = String(localized: "Impossible de charger les commentaires.")
        }
    }

    func toggleReplies(for parent: SocialComment) async {
        if expandedParentIDs.contains(parent.id) {
            expandedParentIDs.remove(parent.id)
            return
        }
        expandedParentIDs.insert(parent.id)
        if repliesByParent[parent.id]?.hasLoaded != true {
            await loadReplies(for: parent.id, cursor: nil)
        }
    }

    func loadMoreReplies(for parentID: String) async {
        guard let page = repliesByParent[parentID], let cursor = page.nextCursor,
              !page.isLoading else { return }
        await loadReplies(for: parentID, cursor: cursor)
    }

    func retryReplies(for parentID: String) async {
        let page = repliesByParent[parentID]
        await loadReplies(for: parentID, cursor: page?.hasLoaded == true ? page?.nextCursor : nil)
    }

    private func loadReplies(for parentID: String, cursor: String?) async {
        var current = repliesByParent[parentID] ?? ReplyPage()
        guard !current.isLoading else { return }
        let generation = UUID()
        replyGenerations[parentID] = generation
        current.isLoading = true
        current.errorMessage = nil
        repliesByParent[parentID] = current
        defer {
            if replyGenerations[parentID] == generation {
                var settled = repliesByParent[parentID] ?? ReplyPage()
                settled.isLoading = false
                repliesByParent[parentID] = settled
            }
        }
        do {
            let response = try await service.replies(postId: postId, commentId: parentID, cursor: cursor)
            guard replyGenerations[parentID] == generation else { return }
            var updated = repliesByParent[parentID] ?? ReplyPage()
            if cursor == nil {
                updated.comments = response.comments
            } else {
                var seen = Set(updated.comments.map(\.id))
                updated.comments.append(contentsOf: response.comments.filter { seen.insert($0.id).inserted })
            }
            let fetchedIDs = Set(updated.comments.map(\.id))
            updated.sentComments.removeAll { fetchedIDs.contains($0.id) }
            updated.nextCursor = response.nextCursor == cursor ? nil : response.nextCursor
            updated.hasLoaded = true
            repliesByParent[parentID] = updated
        } catch {
            guard replyGenerations[parentID] == generation, !error.isCancellation else { return }
            var failed = repliesByParent[parentID] ?? ReplyPage()
            failed.errorMessage = String(localized: "Impossible de charger les commentaires.")
            repliesByParent[parentID] = failed
        }
    }

    func send() async {
        let submittedDraft = draft
        let text = submittedDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending else { return }
        let parentID = replyTo?.id
        isSending = true
        actionErrorMessage = nil
        defer { isSending = false }
        do {
            let comment = try await service.add(postId: postId, text: text, parentId: parentID)
            withAnimation(SQMotion.resolve(SQMotion.bouncy, UIAccessibility.isReduceMotionEnabled)) {
                if let parentID {
                    var page = repliesByParent[parentID] ?? ReplyPage()
                    if !page.comments.contains(where: { $0.id == comment.id }),
                       !page.sentComments.contains(where: { $0.id == comment.id }) {
                        page.sentComments.append(comment)
                    }
                    repliesByParent[parentID] = page
                    expandedParentIDs.insert(parentID)
                } else if !comments.contains(where: { $0.id == comment.id }) {
                    comments.insert(comment, at: 0)
                    hasLoaded = true
                }
            }
            if let parentID { replyCountDelta[parentID, default: 0] += 1 }
            if draft == submittedDraft && replyTo?.id == parentID {
                draft = ""
                replyTo = nil
                postedAnchor = comment.id
            }
            Haptics.success()
            postedCount += 1
            onCommentPosted?()
            if let parentID, repliesByParent[parentID]?.hasLoaded != true {
                Task { await loadReplies(for: parentID, cursor: nil) }
            }
        } catch {
            guard !error.isCancellation else { return }
            // Même si le brouillon a changé entre-temps : l'échec se dit toujours (COM-09).
            actionErrorMessage = String(localized: "Échec de l'envoi. Réessaie.")
            Haptics.error()
        }
    }

    func beginReply(to comment: SocialComment) { replyTo = comment }
    func cancelReply() { replyTo = nil }

    /// Like/unlike optimiste d'un commentaire : bascule immédiate de l'état local
    /// puis réconciliation avec la réponse serveur (rollback en cas d'échec).
    /// Même pattern que `FeedViewModel.react`.
    func toggleLike(_ comment: SocialComment) {
        guard !likesInFlight.contains(comment.id) else { return }
        let wasLiked = comment.likedByMe == true
        let previousCount = comment.likes ?? 0
        guard updateComment(comment.id, liked: !wasLiked,
            count: max(0, previousCount + (wasLiked ? -1 : 1))) else { return }
        likesInFlight.insert(comment.id)
        Haptics.light()
        Task {
            defer { likesInFlight.remove(comment.id) }
            do {
                let response = wasLiked
                    ? try await service.unlike(postId: postId, commentId: comment.id)
                    : try await service.like(postId: postId, commentId: comment.id)
                _ = updateComment(comment.id, liked: response.liked, count: response.count)
            } catch {
                guard !error.isCancellation else { return }
                _ = updateComment(comment.id, liked: wasLiked, count: previousCount)
                actionErrorMessage = String(localized: "Impossible d’enregistrer ton j’aime. Réessaie.")
                Haptics.error()
            }
        }
    }

    /// Supprime son propre commentaire (SOC-12). Retrait après accord du
    /// serveur : un commentaire qui disparaît puis revient serait pire qu'une
    /// seconde d'attente.
    func delete(_ comment: SocialComment) async {
        guard deletionsInFlight.insert(comment.id).inserted else { return }
        defer { deletionsInFlight.remove(comment.id) }
        do {
            try await service.delete(postId: postId, commentId: comment.id)
            actionErrorMessage = nil
            deletedCount += 1
            if let parentID = comment.parentId { replyCountDelta[parentID, default: 0] -= 1 }
            if replyTo?.id == comment.id { replyTo = nil }
            replyGenerations[comment.id] = nil
            repliesByParent[comment.id] = nil
            expandedParentIDs.remove(comment.id)
            onCommentDeleted?()
            withAnimation(SQMotion.resolve(SQMotion.standard, UIAccessibility.isReduceMotionEnabled)) {
                comments.removeAll { $0.id == comment.id }
                for parentID in Array(repliesByParent.keys) {
                    repliesByParent[parentID]?.comments.removeAll { $0.id == comment.id }
                    repliesByParent[parentID]?.sentComments.removeAll { $0.id == comment.id }
                }
            }
            Haptics.success()
        } catch {
            guard !error.isCancellation else { return }
            actionErrorMessage = error.userFacingMessage
            Haptics.error()
        }
    }

    @discardableResult
    private func updateComment(_ id: String, liked: Bool, count: Int) -> Bool {
        if let index = comments.firstIndex(where: { $0.id == id }) {
            comments[index].likedByMe = liked
            comments[index].likes = count
            return true
        }
        for parentID in Array(repliesByParent.keys) {
            guard var page = repliesByParent[parentID],
                  page.comments.contains(where: { $0.id == id })
                    || page.sentComments.contains(where: { $0.id == id }) else { continue }
            if let index = page.comments.firstIndex(where: { $0.id == id }) {
                page.comments[index].likedByMe = liked
                page.comments[index].likes = count
            }
            if let index = page.sentComments.firstIndex(where: { $0.id == id }) {
                page.sentComments[index].likedByMe = liked
                page.sentComments[index].likes = count
            }
            repliesByParent[parentID] = page
            return true
        }
        return false
    }
}

struct CommentsSheet: View {
    @StateObject private var model: CommentsViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var profileAuthor: SocialFeedAuthor?
    @State private var authorReturnAnchorID: String?

    @State private var reportedComment: SocialComment?
    @State private var pendingCommentDeletion: SocialComment?
    @FocusState private var inputFocused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var detent = PresentationDetent.large
    @Environment(\.signedInUser) private var currentUser
    /// Nombre connu à l'ouverture (celui de la publication), affiché dans le
    /// titre. Figé : le parent peut déjà compter les commentaires envoyés ici.
    @State private var commentsCount: Int?

    /// Repli pour les anciens appels sans service de profil injecté.
    private let onAuthorTap: ((SocialFeedAuthor) -> Void)?
    private let profileService: SocialFeedServicing?
    /// Signalement des commentaires des autres (règle 1.2, SOC-12).
    private let reports: ReportsServicing?

    init(service: CommentsServicing, postId: String,
         profileService: SocialFeedServicing? = nil,
         reports: ReportsServicing? = nil,
         onAuthorTap: ((SocialFeedAuthor) -> Void)? = nil,
         commentsCount: Int? = nil,
         onCommentPosted: (() -> Void)? = nil,
         onCommentDeleted: (() -> Void)? = nil) {
        let model = CommentsViewModel(service: service, postId: postId)
        model.onCommentPosted = onCommentPosted
        model.onCommentDeleted = onCommentDeleted
        _model = StateObject(wrappedValue: model)
        self.profileService = profileService
        self.reports = reports
        self.onAuthorTap = onAuthorTap
        _commentsCount = State(initialValue: commentsCount)
    }

    init(model: CommentsViewModel, profileService: SocialFeedServicing? = nil,
         reports: ReportsServicing? = nil,
         onAuthorTap: ((SocialFeedAuthor) -> Void)? = nil,
         commentsCount: Int? = nil) {
        _model = StateObject(wrappedValue: model)
        self.profileService = profileService
        self.reports = reports
        self.onAuthorTap = onAuthorTap
        _commentsCount = State(initialValue: commentsCount)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                content
                if let error = model.errorMessage, model.hasLoaded || !model.comments.isEmpty {
                    errorBanner(error)
                }
                if let error = model.actionErrorMessage {
                    errorBanner(error)
                        .accessibilityIdentifier("comments.actionError")
                }
                composer
            }
            .onChangeCompat(of: inputFocused) { _, focused in
                if focused { detent = .large }
            }
            .sqAnimation(SQMotion.standard, value: model.replyTo?.id)
            .sqAnimation(SQMotion.snappy, value: model.errorMessage)
            .sqAnimation(SQMotion.snappy, value: model.actionErrorMessage)
            // Le bandeau d'action s'efface seul : rien à fermer à la main.
            .task(id: model.actionErrorMessage) {
                guard model.actionErrorMessage != nil else { return }
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled else { return }
                model.actionErrorMessage = nil
            }
            .background { SQPageSurface().ignoresSafeArea() }
            .navigationTitle("Commentaires")
            .sqSheetBar(headerTitle, closeIdentifier: "comments.close")
            .navigationDestinationItemCompat($profileAuthor) { author in
                if let profileService {
                    UserProfileView(userId: author.id, prefill: author, service: profileService)
                }
            }
            .sqPresent(item: $reportedComment) { comment in
                if let reports {
                    ReportSheet(target: .comment(comment.id), service: reports)
                }
            }
            .sqConfirmation(
                "Supprimer ce commentaire ?",
                isPresented: Binding(
                    get: { pendingCommentDeletion != nil },
                    set: { if !$0 { pendingCommentDeletion = nil } }
                ),
                presenting: pendingCommentDeletion
            ) { comment in
                SQAction("Supprimer", role: .destructive) {
                    pendingCommentDeletion = nil
                    Task { await model.delete(comment) }
                }
            } message: { _ in
                Text("Il disparaîtra pour tout le monde.")
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .sqSheet(background: SQColor.bg)
        .task { if !model.hasLoaded { await model.load() } }
    }

    /// Titre de l'en-tête : « Commentaires » suivi du nombre, en gris.
    private var headerTitle: Text {
        let total = max(0, (commentsCount ?? 0) + model.postedCount - model.deletedCount)
        guard total > 0 else { return Text("Commentaires") }
        return Text("Commentaires") + Text(verbatim: " \(total)").monospacedDigit().foregroundColor(SQColor.labelSecondary)
    }

    @ViewBuilder
    private var content: some View {
        if model.isLoading && model.comments.isEmpty {
            SQSpinner().tint(SQColor.brandRed).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !model.hasLoaded, let error = model.errorMessage {
            VStack(spacing: SQSpace.md) {
                EmptyStateView(title: "Chargement impossible", message: error, systemImage: "wifi.exclamationmark")
                GradientButton("Réessayer", style: .secondary) { Task { await model.load() } }
                    .padding(.horizontal, SQSpace.lg)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.comments.isEmpty {
            EmptyStateView(
                title: "Aucun commentaire",
                message: "Lance la conversation.",
                systemImage: "bubble.left"
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: SQSpace.sm) {
                        ForEach(model.comments) { comment in
                            if comment.id != model.comments.first?.id {
                                Divider().overlay(SQColor.separator).padding(.leading, replyIndent)
                            }
                            commentThread(comment)
                                .id(comment.id)
                                .sqFadeUp()
                        }
                        if model.isLoadingMore {
                            SQSpinner().tint(SQColor.brandRed)
                                .frame(maxWidth: .infinity)
                        } else if model.nextCursor != nil {
                            GradientButton(model.paginationErrorMessage == nil ? "Charger la suite" : "Réessayer", style: .secondary) {
                                Task { await model.loadMore() }
                            }
                            .accessibilityIdentifier("comments.loadMore")
                        }
                        if let error = model.paginationErrorMessage {
                            errorBanner(error)
                        }
                    }
                    .padding(SQSpace.lg)
                    .sqReadableWidth(600)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChangeCompat(of: model.postedAnchor) { _, anchor in
                    guard let anchor else { return }
                    withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) {
                        proxy.scrollTo(anchor, anchor: .center)
                    }
                }
                .onChangeCompat(of: profileAuthor) { oldAuthor, newAuthor in
                    guard oldAuthor != nil, newAuthor == nil,
                          let anchor = authorReturnAnchorID else { return }
                    Task { @MainActor in
                        // Attend que la liste reprenne sa taille après le pop du profil.
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        guard profileAuthor == nil, authorReturnAnchorID == anchor else { return }
                        proxy.scrollTo(anchor, anchor: .center)
                        authorReturnAnchorID = nil
                    }
                }
            }
        }
    }

    private var replyIndent: CGFloat { typeSize.isAccessibilitySize ? SQSpace.md : 44 + SQSpace.sm }

    private func commentThread(_ comment: SocialComment) -> some View {
        let expanded = model.expandedParentIDs.contains(comment.id)
        let count = model.replyCount(for: comment)
        let buttons = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: SQSpace.md))
        return VStack(alignment: .leading, spacing: 0) {
            commentRow(comment)
            buttons {
                Button {
                    model.beginReply(to: comment)
                    inputFocused = true
                } label: {
                    Text("Répondre")
                        .foregroundStyle(SQColor.ink2)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(String(localized: "Répondre à \(comment.author.displayName)"))
                .accessibilityIdentifier("comments.reply.\(comment.id)")
                if count > 0 {
                    Button {
                        Task { await model.toggleReplies(for: comment) }
                    } label: {
                        HStack(spacing: SQSpace.xs) {
                            if expanded {
                                Text("Masquer les réponses")
                            } else if count == 1 {
                                Text("Voir la réponse")
                            } else {
                                Text("Voir \(count) réponses")
                            }
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .accessibilityHidden(true)
                        }
                        .monospacedDigit()
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(SQColor.accentInk)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("comments.replies.\(comment.id)")
                }
            }
            .font(SQType.caption(.bold))
            .buttonStyle(SQPressButtonStyle())
            .padding(.leading, typeSize.isAccessibilitySize ? 0 : replyIndent)
            if expanded && count > 0 {
                VStack(alignment: .leading, spacing: SQSpace.sm) { replies(for: comment) }
                    .padding(.bottom, SQSpace.sm)
                    .overlay(alignment: .leading) {
                        Capsule().fill(SQColor.separator)
                            .frame(width: 2)
                            .padding(.leading, typeSize.isAccessibilitySize ? 0 : 21)
                            .allowsHitTesting(false)
                    }
                    .transition(.opacity)
            }
        }
        .sqAnimation(SQMotion.standard, value: expanded)
    }

    @ViewBuilder
    private func replies(for parent: SocialComment) -> some View {
        let page = model.repliesByParent[parent.id] ?? CommentsViewModel.ReplyPage()
        Group {
            if page.isLoading && page.comments.isEmpty {
                SQSpinner().tint(SQColor.brandRed)
            }
            ForEach(page.comments) { reply in
                commentRow(reply, isReply: true).id(reply.id)
            }
            ForEach(page.sentComments) { reply in
                commentRow(reply, isReply: true).id(reply.id)
            }
            if page.hasLoaded && page.comments.isEmpty && page.sentComments.isEmpty && page.errorMessage == nil {
                Text("Aucune réponse")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }
            if page.nextCursor != nil && !page.isLoading && page.errorMessage == nil {
                Button("Charger la suite") { Task { await model.loadMoreReplies(for: parent.id) } }
                    .font(SQType.caption(.bold))
                    .foregroundStyle(SQColor.accentInk)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("comments.replies.loadMore.\(parent.id)")
            }
        }
        .padding(.leading, replyIndent)
        if let error = page.errorMessage {
            errorBanner(error).padding(.leading, replyIndent)
            Button("Réessayer") { Task { await model.retryReplies(for: parent.id) } }
                .padding(.leading, replyIndent)
                .frame(minHeight: 44)
        }
    }

    /// L'avatar et le nom forment une seule cible de profil. Le texte garde la
    /// largeur de lecture, surtout au deuxième niveau et en grande taille.
    private func commentRow(_ comment: SocialComment, isReply: Bool = false) -> some View {
        let axis = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.xs))
            : AnyLayout(HStackLayout(spacing: SQSpace.xs))
        return VStack(alignment: .leading, spacing: SQSpace.xxs) {
            axis {
                authorButton(comment) {
                    HStack(spacing: SQSpace.sm) {
                        SQAvatar(url: comment.author.avatarUrl, name: comment.author.displayName, size: isReply ? 30 : 38)
                            .frame(width: 44).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: SQSpace.xxs) {
                            Text(verbatim: comment.author.displayName)
                                .font(SQType.callout(.bold))
                                .foregroundStyle(SQColor.label)
                            if let created = comment.createdAt {
                                Text(created, format: .sqRelative)
                                    .font(SQType.caption)
                                    .foregroundStyle(SQColor.labelSecondary)
                            }
                        }
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                HStack(spacing: SQSpace.xs) {
                    likeButton(comment)
                    moreButton(comment)
                }
            }
            Text(verbatim: comment.text)
                .font(SQType.body)
                .lineSpacing(SQSpace.xxs)
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, typeSize.isAccessibilitySize ? 0 : replyIndent)
        }
        .contextMenu { commentMenu(comment) }
    }

    /// Bouton « ⋯ » visible : supprimer le sien, signaler celui des autres, comme
    /// l'appui long, mais découvrable (modération, App Store règle 1.2).
    @ViewBuilder
    private func moreButton(_ comment: SocialComment) -> some View {
        if comment.author.id == LocalAccountScope.currentUserId || reports != nil {
            SQMenu(Text(verbatim: comment.author.displayName)) {
                SQActionSection {
                    if comment.author.id == LocalAccountScope.currentUserId {
                        SQAction("Supprimer le commentaire", systemImage: "trash", role: .destructive) {
                            pendingCommentDeletion = comment
                        }
                    } else if reports != nil {
                        SQAction("Signaler le commentaire", systemImage: "flag", role: .destructive) { reportedComment = comment }
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(SQElision.apply(
                String(localized: "Options du commentaire de \(comment.author.displayName)"),
                name: comment.author.displayName))
            .accessibilityIdentifier("comment.more.\(comment.id)")
        }
    }

    /// Supprimer le sien, signaler celui des autres : ni l'un ni l'autre
    /// n'était possible (App Store, règle 1.2 ; SOC-12).
    @ViewBuilder
    private func commentMenu(_ comment: SocialComment) -> some View {
        if comment.author.id == LocalAccountScope.currentUserId {
            Button(role: .destructive) {
                pendingCommentDeletion = comment
            } label: {
                Label("Supprimer le commentaire", systemImage: "trash")
            }
        } else if reports != nil {
            Button(role: .destructive) {
                reportedComment = comment
            } label: {
                Label("Signaler le commentaire", systemImage: "flag")
            }
        }
    }

    /// Cœur toujours tappable (like/unlike) ; le compteur n'apparaît qu'à partir
    /// de 1. Bascule optimiste gérée par le view model.
    private func likeButton(_ comment: SocialComment) -> some View {
        let isLiked = comment.likedByMe == true
        let count = comment.likes ?? 0
        return Button {
            model.toggleLike(comment)
        } label: {
            HStack(spacing: SQSpace.xs) {
                Image(systemName: isLiked ? "heart.fill" : "heart")
                    .font(.system(size: 15, weight: .semibold))
                    .sqLikePop(trigger: isLiked)
                    .accessibilityHidden(true)
                if count > 0 {
                    Text("\(count)").monospacedDigit()
                }
            }
            .font(SQType.caption(.semibold))
            .foregroundStyle(isLiked ? SQColor.like : SQColor.labelSecondary)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(SQElision.apply(isLiked
            ? String(localized: "Je n’aime plus le commentaire de \(comment.author.displayName)")
            : String(localized: "J’aime le commentaire de \(comment.author.displayName)"),
            name: comment.author.displayName))
        .accessibilityValue(count > 0 ? "\(count) j’aime" : "")
        .accessibilityIdentifier("comments.like.\(comment.id)")
        .accessibilityAddTraits(isLiked ? .isSelected : [])
    }

    /// Avatar / nom tappable quand le parent fournit `onAuthorTap`.
    @ViewBuilder
    private func authorButton(_ comment: SocialComment, @ViewBuilder content: () -> some View) -> some View {
        if comment.author.id != "?", profileService != nil || onAuthorTap != nil {
            Button {
                Haptics.light()
                inputFocused = false
                if profileService != nil {
                    authorReturnAnchorID = comment.id
                    profileAuthor = comment.author
                } else {
                    dismiss()
                    onAuthorTap?(comment.author)
                }
            } label: {
                content()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(SQElision.apply(String(localized: "Voir le profil de \(comment.author.displayName)"), name: comment.author.displayName))
            .accessibilityValue(Text(verbatim: comment.createdAt?.formatted(.sqRelative) ?? ""))
            .accessibilityIdentifier("comment.author.\(comment.id)")
        } else {
            content()
        }
    }

    /// Bandeau d'erreur (COMMENT-UX-01) — l'échec n'est plus silencieux.
    private func errorBanner(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(SQType.caption)
            .foregroundStyle(SQColor.dangerInk)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SQSpace.md)
            .padding(.vertical, SQSpace.sm)
            .background(SQColor.dangerSoft)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var composer: some View {
        let isDisabled = model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isSending
        return VStack(alignment: .leading, spacing: SQSpace.sm) {
            if let replyTo = model.replyTo {
                HStack(spacing: SQSpace.sm) {
                    Capsule().fill(SQColor.accentInk).frame(width: 3, height: 32)
                    VStack(alignment: .leading, spacing: SQSpace.xxs) {
                        Text("Réponse à \(replyTo.author.displayName)")
                            .font(SQType.caption(.bold)).foregroundStyle(SQColor.accentInk)
                        Text(verbatim: replyTo.text)
                            .font(SQType.caption).foregroundStyle(SQColor.ink2)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    SQIconButton("xmark", label: "Annuler la réponse", identifier: "comments.cancelReply") {
                        model.cancelReply()
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("comments.replyTarget")
            }
            HStack(spacing: SQSpace.sm) {
                if !typeSize.isAccessibilitySize {
                    SQAvatar(url: currentUser?.avatarUrl, name: currentUser?.displayName ?? "", size: 34)
                        .accessibilityHidden(true)
                }
                TextField(model.replyTo == nil
                    ? LocalizedStringKey("Ajouter un commentaire…")
                    : LocalizedStringKey("Répondre…"), text: $model.draft, axis: .vertical)
                    .font(SQType.body)
                    .foregroundStyle(SQColor.label)
                    .lineLimit(1...4)
                    .focused($inputFocused)
                    .padding(.horizontal, SQSpace.md2)
                    .padding(.vertical, SQSpace.sm2)
                    .frame(minHeight: 44)
                    .sqFieldSurface(in: RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
                    .accessibilityIdentifier("comments.input")
                // Envoi rond à l'encre, comme dans la visionneuse photo.
                Button {
                    Task { await model.send() }
                } label: {
                    Image(systemName: model.isSending ? "ellipsis" : "paperplane.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isDisabled ? SQColor.ink2 : SQColor.onAccent)
                        .frame(width: 44, height: 44)
                        .background(isDisabled ? SQColor.fill : SQColor.accent, in: Circle())
                        .sqAnimation(SQMotion.fast, value: isDisabled)
                }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityLabel("Envoyer le commentaire")
                .accessibilityIdentifier("comments.send")
                .disabled(isDisabled)
            }
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.sm2)
        .background { SQPageSurface() }
        .overlay(alignment: .top) { Divider().overlay(SQColor.separator) }
    }

}

#if DEBUG && targetEnvironment(simulator)
actor CommentsQAFixture: CommentsServicing {
    private let singleParent: Bool
    private var failedMoreOnce = false

    init(singleParent: Bool = false) { self.singleParent = singleParent }

    func list(postId: String, cursor: String?) async throws -> SocialCommentsResponse {
        try await Task.sleep(nanoseconds: 180_000_000)
        if cursor == "after-50", !failedMoreOnce {
            failedMoreOnce = true
            throw URLError(.notConnectedToInternet)
        }
        if singleParent {
            return try Self.page(ids: ["parent-0"])
        }
        return try Self.page(
            ids: cursor == nil ? (0..<50).map { "parent-\($0)" } : ["parent-49", "parent-50"],
            next: cursor == nil ? "after-50" : nil
        )
    }

    func replies(postId: String, commentId: String, cursor: String?) async throws -> SocialCommentsResponse {
        try await Task.sleep(nanoseconds: 180_000_000)
        return try Self.page(
            ids: cursor == nil ? (0..<20).map { "reply-\($0)" } : ["reply-19", "reply-20"],
            parentID: commentId, next: cursor == nil ? "after-20" : nil
        )
    }

    func add(postId: String, text: String, parentId: String?) async throws -> SocialComment {
        let body: [String: Any] = [
            "id": "sent-\(UUID().uuidString)", "postId": postId,
            "parentId": parentId as Any? ?? NSNull(),
            "author": ["id": "me", "name": "Moi"], "text": text,
        ]
        return try JSONDecoder.signalQuest.decode(
            SocialComment.self, from: JSONSerialization.data(withJSONObject: body)
        )
    }

    func like(postId: String, commentId: String) async throws -> CommentReactionResponse {
        try JSONDecoder().decode(CommentReactionResponse.self, from: Data(#"{"liked":true,"count":2}"#.utf8))
    }

    func unlike(postId: String, commentId: String) async throws -> CommentReactionResponse {
        try JSONDecoder().decode(CommentReactionResponse.self, from: Data(#"{"liked":false,"count":1}"#.utf8))
    }

    private static func page(ids: [String], parentID: String? = nil, next: String? = nil) throws -> SocialCommentsResponse {
        let rows: [[String: Any]] = ids.map { id in
            ["id": id, "postId": "post-1", "parentId": parentID as Any? ?? NSNull(),
             "author": ["id": "author", "name": "Camille"], "text": id,
             "repliesCount": parentID == nil ? 21 : 0, "likesCount": 1]
        }
        let body: [String: Any] = [
            parentID == nil ? "comments" : "replies": rows,
            "nextCursor": next as Any? ?? NSNull(), "totalCount": ids.count,
        ]
        return try JSONDecoder.signalQuest.decode(
            SocialCommentsResponse.self, from: JSONSerialization.data(withJSONObject: body)
        )
    }
}
#endif

struct CommentsQAScreen: View {
    #if DEBUG && targetEnvironment(simulator)
    @EnvironmentObject private var services: AppServices
    @State private var fixture: CommentsQAFixture
    @State private var showsComments = true

    init() {
        let repliesOnly = AppEnvironment.hasQAFlag("comments-replies")
        _fixture = State(initialValue: CommentsQAFixture(singleParent: repliesOnly))
    }
    #endif

    var body: some View {
        #if DEBUG && targetEnvironment(simulator)
        NavigationStack {
            Button("Ouvrir les commentaires") { showsComments = true }
                .accessibilityIdentifier("comments.qa.open")
                .frame(minHeight: 44)
                .navigationTitle("Commentaires QA")
        }
        .sqPresent(isPresented: $showsComments) {
            CommentsSheet(service: fixture, postId: "post-1", profileService: services.feed)
        }
        #else
        EmptyView()
        #endif
    }
}
