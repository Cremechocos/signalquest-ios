import SwiftUI

struct PostDetailView: View {
    let item: UnifiedSocialFeedItem
    let feedService: SocialFeedServicing
    let messagesService: MessagesServicing
    let commentsService: CommentsServicing
    let reportsService: ReportsServicing

    /// Un vote à la fois : deux touchers rapides partaient calculés sur le même état.
    @State private var isVoting = false
    @State private var showSignalSheet = false
    @State private var nextAfterDetail: (@MainActor () -> Void)?
    @State private var showCommentsSheet = false
    @State private var showReportSheet = false
    @State private var showShareSheet = false
    /// Publication ouverte dans le composer (auteur uniquement).
    @State private var editingPost: UnifiedSocialFeedItem?
    /// Composeur de citation (social-quotes r3), ouvert par « Citer » du menu ⋯.
    @State private var quotingPost: UnifiedSocialFeedItem?
    /// Auteur à bloquer depuis le ⋯, en attente de l'alerte.
    @State private var blockingAuthor: SocialFeedAuthor?
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var inAppNotifications: SQInAppNotificationCenter
    @EnvironmentObject private var services: AppServices
    @StateObject private var actions: PostDetailActions
    /// Auteur dont on pousse le profil public.
    @State private var profileAuthor: SocialFeedAuthor?
    /// Post cité ouvert depuis l'encart (social-quotes r3 §A-3).
    @State private var quotedPost: QuotedPostRoute?
    /// Prévenu quand la publication vient d'être supprimée (identifiant du post).
    private let onDeleted: @MainActor (String) -> Void
    /// Suppression confiée à l'écran parent, qui sait la remettre à sa place si l'auteur annule
    /// (le fil). Sans lui, le détail la programme lui-même.
    private let onDelete: (@MainActor (UnifiedSocialFeedItem) -> Void)?

    init(
        item: UnifiedSocialFeedItem,
        feedService: SocialFeedServicing,
        messagesService: MessagesServicing,
        commentsService: CommentsServicing,
        reportsService: ReportsServicing,
        onItemChanged: @escaping @MainActor (UnifiedSocialFeedItem) -> Void = { _ in },
        onDeleted: @escaping @MainActor (String) -> Void = { _ in },
        onDelete: (@MainActor (UnifiedSocialFeedItem) -> Void)? = nil
    ) {
        self.onDeleted = onDeleted
        self.onDelete = onDelete
        self.item = item
        self.feedService = feedService
        self.messagesService = messagesService
        self.commentsService = commentsService
        self.reportsService = reportsService
        _actions = StateObject(wrappedValue: PostDetailActions(
            item: item, service: feedService, onItemChanged: onItemChanged
        ))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: SQSpace.cardPadding) {
                if let errorMessage = actions.errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.dangerInk)
                        .accessibilityIdentifier("post.detail.error")
                }
                if actions.isMutating {
                    ProgressView("En cours")
                        .tint(SQColor.brandRed)
                        .accessibilityIdentifier("post.detail.saving")
                }
                FeedItemCard(
                    item: actions.item,
                    onTap: openSignalOrActivity,
                    onLike: { Task { await actions.mutate(.react) } },
                    onRepost: { Task { await actions.mutate(.repost) } },
                    onComment: { showCommentsSheet = true },
                    onFavorite: { Task { await actions.mutate(.favorite) } },
                    onShare: { showShareSheet = true },
                    onAuthorTap: { profileAuthor = actions.item.author },
                    onReact: react,
                    // Sans ce vote, le sondage disparaissait du détail (AF-FIL-06).
                    onPollVote: { option in Task { await vote(option) } },
                    fullBleed: true
                )
                .environment(\.feedImmersive, true)
                .environment(\.feedQuoteAction, { quotingPost = actions.item })
                .environment(\.feedOpenProfile, { profileAuthor = $0 })
                .environment(\.feedOpenPost, openQuote)
                .environment(\.feedOpenLink, { $0.open(with: services.router) })
                // Le geste principal d'une photo ouvre son zoom. Le détail de la
                // publication et sa légende intégrale restent accessibles au clavier.
                if !actions.item.imageAttachments.isEmpty || actions.item.signal != nil {
                    Button { showSignalSheet = true } label: {
                        HStack(spacing: SQSpace.sm) {
                            Label("Détails de la publication", systemImage: "info.circle")
                            Spacer(minLength: SQSpace.sm)
                            Image(systemName: "chevron.right").font(SQType.caption(.bold))
                        }
                        .font(SQType.callout(.semibold))
                        .foregroundStyle(SQColor.accentInk)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .accessibilityIdentifier("post.detail.openDetails")
                }
                Button { showCommentsSheet = true } label: {
                    HStack(spacing: SQSpace.sm2) {
                        SQIconPastille(systemImage: "bubble.left.and.bubble.right", size: 38)
                        Text(actions.item.commentsCount > 0
                             ? String(localized: "Voir tous les commentaires (\(actions.item.commentsCount))")
                             : String(localized: "Ajouter un commentaire"))
                            .font(SQType.callout(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(SQType.caption(.bold))
                    }
                    .foregroundStyle(SQColor.label)
                    .padding(SQSpace.md)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityIdentifier("post.detail.comments")
            }
            .padding(.horizontal, SQSpace.lg)
            .padding(.bottom, SQSpace.xxl)
            .sqReadableWidth()
        }
        .sqDockAutoMinimize()
        .signalQuestBackground()
        .navigationTitle("Publication")
        // Barre Halo, titre fixe : une publication n'a pas de grand titre (lot UI 1).
        .sqPageBar(title: "Publication", inlineTitle: true, backIdentifier: "post.detail.back") {
                SQMenu("Publication") {
                    // Ordre commun à toutes les surfaces ; le serveur revérifie.
                    PostOptionsMenu(
                        item: actions.item,
                        onViewProfile: { profileAuthor = actions.item.author },
                        onShare: { showShareSheet = true },
                        onQuote: { quotingPost = actions.item },
                        onEdit: { editingPost = actions.item },
                        onSetVisibility: { value in Task { await setVisibility(value) } },
                        onSetLocation: { value in setLocation(value) },
                        onTogglePin: { Task { await togglePin() } },
                        onMute: { Task { await toggleMute() } },
                        onDelete: { deleteWithUndo() },
                        onMuteAuthor: { muteAuthor() },
                        onBlockAuthor: { blockingAuthor = actions.item.author },
                        onReport: { showReportSheet = true },
                        identifierPrefix: "post.detail"
                    )
                } label: { SQIconButtonLabel(systemImage: "ellipsis") }
                .accessibilityLabel("Plus d’options")
        }
        .sqPresent(isPresented: $showSignalSheet, onDismiss: {
            let next = nextAfterDetail
            nextAfterDetail = nil
            next?()
        }) {
            SignalDetailSheet(item: actions.item,
                              onLike: { Task { await actions.mutate(.react) } },
                              onRepost: { Task { await actions.mutate(.repost) } },
                              onFavorite: { Task { await actions.mutate(.favorite) } },
                              onComment: { afterSignalSheetDismiss { showCommentsSheet = true } },
                              onShare: { afterSignalSheetDismiss { showShareSheet = true } },
                              onMute: { Task { await toggleMute() } },
                              onReport: { afterSignalSheetDismiss { showReportSheet = true } },
                              onPollVote: { option in Task { await vote(option) } },
                              onOpenQuotedPost: { id in afterSignalSheetDismiss { openQuote(id) } },
                              onAuthorTap: { afterSignalSheetDismiss { profileAuthor = actions.item.author } },
                              // Mêmes options d'auteur que le ⋯ du détail ; ce qui ouvre un écran
                              // attend la fermeture de la fiche (AF-FIL-02).
                              onEdit: { afterSignalSheetDismiss { editingPost = actions.item } },
                              onSetVisibility: { value in Task { await setVisibility(value) } },
                              onSetLocation: { value in setLocation(value) },
                              onTogglePin: { Task { await togglePin() } },
                              onDelete: { afterSignalSheetDismiss { deleteWithUndo() } },
                              onMuteAuthor: { afterSignalSheetDismiss { muteAuthor() } },
                              onBlockAuthor: { afterSignalSheetDismiss { blockingAuthor = actions.item.author } },
                              actionError: actions.errorMessage,
                              actionBusy: actions.isMutating, onReact: react)
        }
        .sqPresent(isPresented: $showCommentsSheet) {
            CommentsSheet(
                service: commentsService,
                postId: actions.item.backendPostId,
                profileService: feedService,
                reports: reportsService,
                commentsCount: actions.item.commentsCount, post: actions.item,
                // Le compteur du bouton « Voir tous les commentaires » suit les nouveaux commentaires.
                onCommentPosted: { actions.update { $0.commentsCount += 1 } },
                onCommentDeleted: { actions.update { $0.commentsCount = max(0, $0.commentsCount - 1) } }
            )
        }
        .sqPresent(isPresented: $showShareSheet) {
            PostShareSheet(
                post: actions.item,
                messagesService: messagesService,
                onShare: { conversation in await actions.share(to: conversation.id) },
                onShared: { messageId, conversation in presentShareUndo(messageId: messageId, conversation: conversation) }
            )
        }
        .sqPresent(item: $editingPost) { post in
            ComposerSheet(service: feedService, editing: post)
                .onDisappear { Task { await reloadAfterEdit() } }
        }
        .sqPresent(item: $quotingPost) { post in
            ComposerSheet(service: feedService, quoting: post)
        }
        .blockAuthorAlert($blockingAuthor, friends: services.friends, notifications: inAppNotifications)
        // Auteur bloqué (ici ou ailleurs) : sa publication ne reste pas ouverte.
        .onReceive(NotificationCenter.default.publisher(for: .sqMemberBlocked)) { note in
            if note.userInfo?["userId"] as? String == actions.item.author.id { dismiss() }
        }
        .sqPresent(isPresented: $showReportSheet) {
            ReportSheet(target: .post(actions.item.backendPostId), service: reportsService,
                        hideOffer: ReportHideOffer(label: String(localized: "Mettre en sourdine")) { muteAuthor() })
        }
        .sqPushes([
            .item("author", $profileAuthor) { author in
                UserProfileView(userId: author.id, prefill: author, service: feedService)
            },
            .item("quotedPost", $quotedPost) { route in
                PostDetailView(
                    item: route.item, feedService: feedService, messagesService: messagesService,
                    commentsService: commentsService, reportsService: reportsService
                )
            }
        ])
    }

    /// Vote (ou retrait de vote) sur le sondage ; l'échec remonte à l'écran
    /// au lieu d'être avalé.
    /// Un post automatique mène à son objet ; sans lien, la fiche radio n'a
    /// de sens que si le post porte une mesure.
    private func openSignalOrActivity() {
        guard let activity = FeedActivity(item: actions.item) else {
            showSignalSheet = true
            return
        }
        if let link = activity.link {
            follow(link)
        } else if actions.item.signal != nil {
            showSignalSheet = true
        }
    }

    private func follow(_ link: FeedActivity.Link) {
        Haptics.selection()
        link.open(with: services.router)
    }

    private func vote(_ option: FeedPoll.Option) async {
        guard actions.item.poll?.isOpen == true, !isVoting else { return }
        isVoting = true
        defer { isVoting = false }
        do {
            if let poll = try await feedService.votePoll(
                postId: actions.item.backendPostId, optionId: option.id, removing: option.votedByMe
            ) {
                actions.applyPoll(poll)
            }
        } catch {
            if !error.isCancellation { actions.fail(error) }
        }
    }

    /// Épingle ou détache. Le serveur n'en garde qu'un par auteur : le fil se
    /// recharge à la fermeture du détail, il corrige l'autre publication.
    private func togglePin() async {
        let willPin = !actions.item.isPinned
        do {
            try await feedService.setPinned(postId: actions.item.backendPostId, pinned: willPin)
            actions.update { $0.pinnedAt = willPin ? Date() : nil }
        } catch {
            if !error.isCancellation { actions.fail(error) }
        }
    }

    /// Lieu montré aux autres : appliqué tout de suite, remis si le serveur refuse.
    private func setLocation(_ precision: String) {
        let previous = actions.item.locationPrecision
        actions.update { $0.locationPrecision = precision }
        PostLocationPicker.announce(actions.item, precision: precision, in: inAppNotifications)
        Task {
            do { try await feedService.setLocationPrecision(postId: actions.item.backendPostId, precision: precision) }
            catch {
                actions.update { $0.locationPrecision = previous }
                if !error.isCancellation { actions.fail(error) }
            }
        }
    }

    private func setVisibility(_ visibility: SocialVisibility) async {
        let previous = actions.item.visibility
        actions.update { $0.visibility = visibility.rawValue }
        do {
            _ = try await feedService.setVisibility(postId: actions.item.backendPostId, visibility: visibility.rawValue)
        } catch {
            actions.update { $0.visibility = previous }
            if !error.isCancellation { actions.fail(error) }
        }
    }

    /// Sourdine de l'auteur : le détail se ferme, ses publications quittent le fil.
    private func muteAuthor() {
        AuthorModeration.mute(actions.item.author, friends: services.friends, notifications: inAppNotifications) {}
        dismiss()
    }

    /// Supprime la publication comme partout ailleurs : le détail se ferme, « Annuler » reste
    /// le temps du délai et rien ne part avant (choix d'Alexandre du 25/11, plus d'alerte).
    private func deleteWithUndo() {
        let item = actions.item
        Haptics.light()
        if let onDelete {
            onDelete(item)
        } else {
            let delay = PendingPostDeletions.undoDelay
            let notifications = inAppNotifications
            onDeleted(item.id)
            PendingPostDeletions.shared.schedule(postId: item.id, after: delay, service: feedService) { result in
                if case .failure(let error) = result, !error.isCancellation {
                    notifications.showError(error.userFacingMessage)
                }
            }
            notifications.showUndo(
                body: String(localized: "Publication supprimée"),
                actionLabel: String(localized: "Annuler"),
                duration: delay
            ) {
                _ = PendingPostDeletions.shared.cancel(item.id)
            }
        }
        dismiss()
    }

    private func toggleMute() async {
        do {
            _ = try await feedService.muteNotifications(postId: actions.item.backendPostId)
            actions.update { $0.notificationsMutedByMe = !($0.notificationsMutedByMe ?? false) }
        } catch {
            if !error.isCancellation { actions.fail(error) }
        }
    }

    /// Attendre la vraie fin de la fermeture, y compris si l'animation est réduite.
    private func afterSignalSheetDismiss(_ next: @escaping @MainActor () -> Void) {
        nextAfterDetail = next
        showSignalSheet = false
    }

    private func react(_ emoji: String) {
        Task { await actions.mutate(.react, emoji: emoji) }
    }

    private func openQuote(_ id: String) {
        Task {
            do {
                if let post = try await feedService.post(id: id) { quotedPost = QuotedPostRoute(item: post) }
            } catch {
                if !error.isCancellation { actions.fail(error) }
            }
        }
    }

    /// Relit la publication après l'éditeur : le texte modifié remplace l'ancien.
    private func reloadAfterEdit() async {
        guard let fresh = try? await feedService.post(id: actions.item.backendPostId) else { return }
        actions.update { $0 = fresh }
    }

    /// Même proposition d'annulation que dans le fil, juste après un partage.
    private func presentShareUndo(messageId: String, conversation: MessageConversation) {
        let title = conversation.displayTitle.isEmpty ? String(localized: "la conversation") : conversation.displayTitle
        inAppNotifications.showUndo(
            body: String(localized: "Partagé vers \(title)"),
            actionLabel: String(localized: "Annuler")
        ) {
            Task {
                do {
                    try await messagesService.deleteMessage(messageId: messageId, forEveryone: true)
                    Haptics.success()
                } catch {
                    inAppNotifications.showError(String(localized: "Impossible d’annuler le partage. Réessaie."))
                }
            }
        }
    }


}

/// Même état pour le détail ouvert depuis le fil, une notification ou un message.
/// Un seul appel de mutation à la fois ; les compteurs changent sur reçu serveur.
@MainActor
final class PostDetailActions: ObservableObject {
    enum Mutation { case react, repost, favorite }

    @Published private(set) var item: UnifiedSocialFeedItem
    @Published private(set) var isMutating = false
    @Published private(set) var errorMessage: String?

    private let react: @MainActor (String) async throws -> ReactionResponse
    private var reactEmoji: (@MainActor (String, String) async throws -> ReactionResponse)?
    private let repost: @MainActor (String) async throws -> ReactionResponse
    private let favorite: @MainActor (String) async throws -> ReactionResponse
    private let sendShare: @MainActor (String, String) async throws -> String?
    private let onItemChanged: @MainActor (UnifiedSocialFeedItem) -> Void

    convenience init(
        item: UnifiedSocialFeedItem,
        service: SocialFeedServicing,
        onItemChanged: @escaping @MainActor (UnifiedSocialFeedItem) -> Void = { _ in }
    ) {
        self.init(
            item: item,
            react: { try await service.react(postId: $0, emoji: "❤️") },
            repost: { try await service.repost(postId: $0) },
            favorite: { try await service.favorite(postId: $0) },
            share: { try await service.share(postId: $0, conversationId: $1) },
            onItemChanged: onItemChanged
        )
        self.reactEmoji = { try await service.react(postId: $0, emoji: $1) }
    }

    init(
        item: UnifiedSocialFeedItem,
        react: @escaping @MainActor (String) async throws -> ReactionResponse,
        repost: @escaping @MainActor (String) async throws -> ReactionResponse,
        favorite: @escaping @MainActor (String) async throws -> ReactionResponse,
        share: @escaping @MainActor (String, String) async throws -> String?,
        onItemChanged: @escaping @MainActor (UnifiedSocialFeedItem) -> Void = { _ in }
    ) {
        self.item = item
        self.react = react
        self.repost = repost
        self.favorite = favorite
        self.sendShare = share
        self.onItemChanged = onItemChanged
    }

    func mutate(_ action: Mutation, emoji: String? = nil) async {
        guard !isMutating else { return }
        if case .repost = action, !item.allowsRepost { return }
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }
        do {
            let response: ReactionResponse
            switch action {
            case .react:
                if let emoji, let reactEmoji {
                    response = try await reactEmoji(item.backendPostId, emoji)
                } else {
                    response = try await react(item.backendPostId)
                }
            case .repost: response = try await repost(item.backendPostId)
            case .favorite: response = try await favorite(item.backendPostId)
            }
            item = item.applying(response)
            onItemChanged(item)
            Haptics.success()
        } catch {
            guard !error.isCancellation else { return }
            errorMessage = error.userFacingMessage
            Haptics.error()
        }
    }

    /// Applique un changement local confirmé (épinglage, commentaire, relecture) et prévient le fil d'origine.
    func update(_ change: (inout UnifiedSocialFeedItem) -> Void) {
        var copy = item
        change(&copy)
        item = copy
        onItemChanged(copy)
    }

    /// Remonte l'échec d'une action menée hors de `mutate`.
    func fail(_ error: Error) {
        errorMessage = error.userFacingMessage
        Haptics.error()
    }

    /// Sondage relu après un vote : la carte et le fil d'origine suivent.
    func applyPoll(_ poll: FeedPoll) {
        var copy = item
        copy.poll = poll
        item = copy
        onItemChanged(item)
    }

    func share(to conversationID: String) async -> String? {
        guard item.offersFeedShare else { return nil }
        do {
            guard let messageID = try await sendShare(item.id, conversationID), !messageID.isEmpty else {
                return nil
            }
            Haptics.success()
            return messageID
        } catch {
            if !error.isCancellation { Haptics.error() }
            return nil
        }
    }
}

extension UnifiedSocialFeedItem {
    /// Projette uniquement les interactions validées, sans écraser un commentaire
    /// ou un autre champ plus récent déjà présent dans le fil ou le message.
    func adoptingInteractions(from detail: Self) -> Self {
        var updated = self
        updated.reactions = detail.reactions
        updated.likedByMe = detail.likedByMe
        updated.favoritedByMe = detail.favoritedByMe
        updated.favoritesCount = detail.favoritesCount
        updated.repostedByMe = detail.repostedByMe
        updated.repostsCount = detail.repostsCount
        return updated
    }

    func applying(_ response: ReactionResponse) -> Self {
        var updated = self
        if let reactions = response.reactions {
            updated.reactions = reactions
            updated.likedByMe = reactions.first(where: { $0.emoji == "❤️" })?.reactedByMe ?? false
        }
        if let favorited = response.favorited { updated.favoritedByMe = favorited }
        if let favoritesCount = response.favoritesCount { updated.favoritesCount = favoritesCount }
        if let reposted = response.reposted { updated.repostedByMe = reposted }
        if let repostsCount = response.repostsCount { updated.repostsCount = repostsCount }
        return updated
    }
}

/// Post cité poussé depuis l'encart du détail : identifié par son id.
struct QuotedPostRoute: Hashable {
    let item: UnifiedSocialFeedItem
    static func == (lhs: QuotedPostRoute, rhs: QuotedPostRoute) -> Bool { lhs.item.id == rhs.item.id }
    func hash(into hasher: inout Hasher) { hasher.combine(item.id) }
}
