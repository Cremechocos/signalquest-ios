import SwiftUI
import PhotosUI
import MapKit
import CoreLocation

// ════════════════════════════════════════════════════════════════
// MARK: - ViewModel
// ════════════════════════════════════════════════════════════════

@MainActor
final class PhotosViewModel: ObservableObject {
    @Published var photos: [Photo] = []
    @Published var selectedPhoto: Photo?
    @Published var comments: [PhotoComment] = []
    @Published var isLoading = false
    @Published var isLoadingMore = false
    @Published var hasMore = false
    /// Total annoncé par le serveur pour le filtre courant ; `nil` s'il ne le donne pas.
    @Published var totalCount: Int?
    @Published var errorMessage: String?
    /// Échec d'une action lancée depuis la fiche d'une photo (like, réseau) :
    /// affiché dans la fiche, pas en « Photos indisponibles » derrière elle
    /// (SOC-14).
    @Published var actionError: String?
    @Published var commentsErrorMessage: String?
    @Published var commentSendErrorMessage: String?
    @Published var isLoadingComments = false
    @Published var draft: String = ""
    @Published var isSending = false
    /// Clé anti-doublon du brouillon, gardée d'un essai à l'autre (réponse perdue puis renvoi).
    private var commentKey = DraftIdempotencyKey()
    /// Galerie affichée : `pending` montre les photos de l'utilisateur encore
    /// en vérification, que la galerie publique ne montre jamais (AF-FIL-10).
    @Published var filter: GalleryFilter = .approved {
        didSet {
            guard filter != oldValue else { return }
            // Le titre change, la liste ne doit pas rester celle de l'ancien filtre : on repart de
            // zéro, et une réponse encore en route pour l'ancien filtre est écartée.
            galleryRequest = UUID()
            photos = []
            totalCount = nil
            hasMore = false
            page = 1
            errorMessage = nil
            retryPagination = false
            isLoadingMore = false
        }
    }

    enum GalleryFilter: String, CaseIterable, Identifiable {
        case approved, mine, pending
        var id: String { rawValue }
        var label: String {
            switch self {
            case .approved: return String(localized: "Toutes")
            case .mine: return String(localized: "Mes photos")
            case .pending: return String(localized: "En vérification")
            }
        }
    }

    private let service: PhotoServicing
    private var page = 1
    private let pageSize = 30
    private var galleryRequest = UUID()
    private var commentsRequest = UUID()
    private var commentContext = UUID()
    private var retryPagination = false

    init(service: PhotoServicing) {
        self.service = service
    }

    /// Membre bloqué : ses commentaires quittent la fiche ouverte, sans attendre une relecture.
    func removeAuthor(_ userId: String) {
        comments.removeAll { $0.userId == userId }
    }

    /// Retire son propre commentaire (le serveur refuse celui d'un autre).
    func deleteComment(_ comment: PhotoComment) async {
        guard let photo = selectedPhoto else { return }
        do {
            try await service.deleteComment(photoId: photo.id, commentId: comment.id)
            comments.removeAll { $0.id == comment.id }
        } catch {
            if !error.isCancellation { actionError = error.userFacingMessage }
        }
    }

    func load() async {
        let request = UUID()
        galleryRequest = request
        isLoadingMore = false
        if AppEnvironment.usesDemoData {
            photos = Photo.demoList
            hasMore = false
            totalCount = nil
            errorMessage = nil
            retryPagination = false
            return
        }
        isLoading = true
        defer { if galleryRequest == request { isLoading = false } }
        do {
            let response = try await service.listPhotos(filter: filter.rawValue, sortBy: "recent", page: 1, limit: pageSize)
            guard galleryRequest == request, !Task.isCancelled else { return }
            photos = response.photos
            page = 1
            totalCount = response.meta?.total
            hasMore = response.meta?.hasMore ?? (response.photos.count >= pageSize)
            errorMessage = nil
            retryPagination = false
        } catch {
            if galleryRequest == request, !error.isCancellation {
                errorMessage = error.userFacingMessage
                retryPagination = false
            }
        }
    }

    /// Charge la page suivante et l'ajoute (dédup par id). Déclenché quand la dernière
    /// vignette apparaît. Sans ça, la galerie restait bloquée sur la 1re page (≈ 31
    /// photos) même quand le serveur en avait davantage — `meta.hasMore` était décodé
    /// mais jamais exploité (PHOTO-PAGINATION-01).
    func loadMore() async {
        guard hasMore, !isLoading, !isLoadingMore, !AppEnvironment.usesDemoData else { return }
        isLoadingMore = true
        let request = galleryRequest
        defer { if galleryRequest == request { isLoadingMore = false } }
        do {
            let response = try await service.listPhotos(filter: filter.rawValue, sortBy: "recent", page: page + 1, limit: pageSize)
            guard galleryRequest == request, !Task.isCancelled else { return }
            var known = Set(photos.map(\.id))
            photos.append(contentsOf: response.photos.filter { known.insert($0.id).inserted })
            page += 1
            totalCount = response.meta?.total ?? totalCount
            hasMore = response.meta?.hasMore ?? (response.photos.count >= pageSize)
            errorMessage = nil
            retryPagination = false
        } catch {
            if galleryRequest == request, !error.isCancellation {
                errorMessage = error.userFacingMessage
                retryPagination = true
            }
        }
    }

    func retryGallery() async {
        if retryPagination { await loadMore() }
        else { await load() }
    }

    /// Photo ouverte par un lien `/gallery/<id>` : lue au serveur, puis présentée
    /// comme une photo touchée dans la grille. Introuvable ou non publique : 404.
    @Published var linkedPhotoError: String?

    func openLinked(id: String) async {
        do {
            let photo = try await service.photo(id: id)
            await open(photo)
        } catch {
            if !error.isCancellation { linkedPhotoError = error.userFacingMessage }
        }
    }

    func open(_ photo: Photo) async {
        commentContext = UUID()
        selectedPhoto = photo
        comments = []
        draft = ""
        isSending = false
        commentSendErrorMessage = nil
        commentsErrorMessage = nil
        await reloadComments()
    }

    func reloadComments() async {
        guard let photo = selectedPhoto else { return }
        let request = UUID()
        commentsRequest = request
        isLoadingComments = true
        defer { if commentsRequest == request { isLoadingComments = false } }
        if AppEnvironment.usesDemoData {
            comments = PhotoComment.demo
            commentsErrorMessage = nil
            return
        }
        do {
            let loaded = try await service.comments(photoId: photo.id)
            guard commentsRequest == request, selectedPhoto?.id == photo.id, !Task.isCancelled else { return }
            comments = loaded
            commentsErrorMessage = nil
        } catch {
            guard commentsRequest == request, selectedPhoto?.id == photo.id, !error.isCancellation else { return }
            commentsErrorMessage = error.userFacingMessage
        }
    }

    func like(_ photo: Photo) async {
        let isLiked = photo.isLikedByMe == true || photo.likedByCurrentUser == true
        let currentLikes = photo.likeCount ?? photo.likes ?? 0
        let newLiked = !isLiked
        let newLikes = max(0, currentLikes + (newLiked ? 1 : -1))

        let updated = photo.updatingLike(liked: newLiked, count: newLikes)
        updatePhotoInState(updated)

        if AppEnvironment.usesDemoData {
            Haptics.light()
            return
        }
        do {
            let response = try await service.toggleLike(photoId: photo.id, reaction: "❤️")
            let finalPhoto = photo.updatingLike(
                liked: response.liked ?? newLiked,
                count: response.likes ?? newLikes
            )
            updatePhotoInState(finalPhoto)
            Haptics.light()
        } catch {
            updatePhotoInState(photo)
            if !error.isCancellation { actionError = error.userFacingMessage }
            Haptics.error()
        }
    }

    func sendComment() async {
        guard let photo = selectedPhoto, !isSending else { return }
        let context = commentContext
        let submittedDraft = draft
        let trimmed = submittedDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSending = true
        commentSendErrorMessage = nil
        defer { if commentContext == context { isSending = false } }
        do {
            if AppEnvironment.usesDemoData {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard commentContext == context, selectedPhoto?.id == photo.id, !Task.isCancelled else { return }
                let comment = PhotoComment(
                    id: "demo-comment-\(UUID().uuidString)",
                    photoId: photo.id,
                    userId: "demo-user",
                    userName: "Moi",
                    content: trimmed,
                    createdAt: Date(),
                    updatedAt: nil,
                    parentId: nil,
                    avatarUrl: nil
                )
                comments.insert(comment, at: 0)
                updatePhotoInState(photo.updatingCommentCount(count: (photo.commentCount ?? 0) + 1))
                if draft == submittedDraft { draft = "" }
                Haptics.success()
                return
            }
            let key = commentKey.key(prefix: "photo-comment", parts: [photo.id, trimmed])
            let saved = try await service.addComment(photoId: photo.id, content: trimmed, idempotencyKey: key)
            commentKey.clear()
            guard commentContext == context, selectedPhoto?.id == photo.id, !Task.isCancelled else { return }
            commentsRequest = UUID()
            isLoadingComments = false
            if let comment = saved {
                comments.insert(comment, at: 0)
                let current = selectedPhoto ?? photo
                updatePhotoInState(current.updatingCommentCount(count: (current.commentCount ?? 0) + 1))
            }
            if draft == submittedDraft { draft = "" }
            Haptics.success()
        } catch {
            guard !error.isCancellation else { return }
            commentKey.release(after: error)
            guard commentContext == context, selectedPhoto?.id == photo.id else { return }
            commentSendErrorMessage = error.userFacingMessage
            Haptics.error()
        }
    }

    func share(
        _ photo: Photo,
        to conversation: MessageConversation,
        messagesService: MessagesServicing,
        feedService: SocialFeedServicing
    ) async -> Bool {
        do {
            if AppEnvironment.usesDemoData {
                try? await Task.sleep(nanoseconds: 300_000_000)
                Haptics.success()
                return true
            }
            if let postId = photo.socialPostId, !postId.isEmpty {
                _ = try await feedService.share(postId: postId, conversationId: conversation.id)
            } else {
                let attachment = UploadedAttachment(
                    kind: "IMAGE",
                    url: photo.imageUrl?.absoluteString ?? photo.thumbnailUrl?.absoluteString ?? "",
                    fileName: "photo.jpg",
                    contentType: "image/jpeg",
                    size: nil, width: nil, height: nil
                )
                let policy = await ConversationSecretPolicyCache.resolved(conversationId: conversation.id, service: messagesService)
                _ = try await messagesService.sendAttachments(
                    [attachment],
                    caption: photo.displayCaption,
                    in: conversation,
                    replyToId: nil,
                    ttlSeconds: policy?.backgroundSendTTLSeconds ?? 0
                )
            }
            Haptics.success()
            return true
        } catch {
            // La feuille de partage affiche l'échec : ici il s'affichait
            // derrière deux feuilles (SOC-37).
            Haptics.error()
            return false
        }
    }

    /// Conversation v2 : la photo part en pièce jointe chiffrée, jamais par les deux chemins
    /// en clair ci-dessus (IOS-001). Une conversation éphémère garde sa durée.
    func shareEncrypted(
        _ photo: Photo,
        to conversation: MessageConversation,
        messaging: E2EEV2MessagingRuntime,
        messagesService: MessagesServicing
    ) async -> Bool {
        guard let url = photo.imageUrl ?? photo.thumbnailUrl else {
            Haptics.error()
            return false
        }
        let policy = await ConversationSecretPolicyCache.resolved(conversationId: conversation.id, service: messagesService)
        let sent = await E2EEAutoPhotoShare.send(
            imageURL: url, caption: photo.displayCaption, to: conversation,
            ttlSeconds: policy?.backgroundSendTTLSeconds ?? 0, messaging: messaging
        )
        if sent { Haptics.success() } else { Haptics.error() }
        return sent
    }

    /// Renvoie `nil` si l'envoi a réussi, sinon le message à afficher dans la feuille
    /// (session expirée, fichier trop gros, trop de requêtes… ne sont pas la même panne).
    func upload(data: Data, siteId: String, market: String?, description: String, operatorName: String?, exifMetadata: String?) async -> String? {
        do {
            let photo = try await service.uploadPhoto(
                data: data, siteId: siteId, market: market, description: description,
                anfrCode: nil, operatorName: operatorName, exifMetadata: exifMetadata
            )
            photos.insert(photo, at: 0)
            return nil
        } catch {
            // La feuille d'envoi affiche l'échec elle-même.
            return error.isCancellation ? String(localized: "Échec de l'envoi. Réessaie.") : error.userFacingMessage
        }
    }

    func updateOperator(_ photo: Photo, operatorName: String) async -> Bool {
        let normalized = operatorName.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalized.isEmpty, normalized != photo.operator?.uppercased() else { return true }
        let updated = photo.updatingOperator(normalized)
        updatePhotoInState(updated)
        do {
            try await service.updatePhotoOperator(photoId: photo.id, operatorName: normalized)
            Haptics.success()
            return true
        } catch {
            updatePhotoInState(photo)
            if !error.isCancellation { actionError = error.userFacingMessage }
            Haptics.error()
            return false
        }
    }

    private func updatePhotoInState(_ updated: Photo) {
        if let i = photos.firstIndex(where: { $0.id == updated.id }) { photos[i] = updated }
        if selectedPhoto?.id == updated.id { selectedPhoto = updated }
    }
}

// ════════════════════════════════════════════════════════════════
// MARK: - PhotosView — galerie
// ════════════════════════════════════════════════════════════════

struct PhotosView: View {
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var session: AuthSessionViewModel

    private var isSignedIn: Bool {
        if case .authenticated = session.state { return true }
        return false
    }

    private func consumePhotoLink() {
        guard let id = router.openPhotoId else { return }
        router.openPhotoId = nil
        Task { await model.openLinked(id: id) }
    }

    /// Vrai si le filtre personnel a été remis sur « Toutes ».
    @discardableResult
    private func resetPersonalFilterIfSignedOut() -> Bool {
        guard !isSignedIn, model.filter != .approved else { return false }
        model.filter = .approved
        return true
    }
    @StateObject private var model: PhotosViewModel
    @EnvironmentObject private var router: AppRouter
    @State private var showingUpload = false
    @Environment(\.dismiss) private var dismiss

    init(service: PhotoServicing, initialFilter: PhotosViewModel.GalleryFilter = .approved) {
        let model = PhotosViewModel(service: service)
        model.filter = initialFilter
        _model = StateObject(wrappedValue: model)
    }

    @Environment(\.horizontalSizeClass) private var galleryWidth
    @Environment(\.dynamicTypeSize) private var galleryTextSize

    private var galleryColumns: [GridItem] {
        let count = galleryTextSize.isAccessibilitySize ? 1 : (galleryWidth == .regular ? 3 : 2)
        return Array(repeating: GridItem(.flexible(), spacing: SQSpace.sm), count: count)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                galleryHeader
                if model.isLoading && model.photos.isEmpty {
                    gallerySkeleton
                } else if model.photos.isEmpty && model.errorMessage == nil {
                    EmptyStateView(
                        title: "Aucune photo",
                        message: model.filter == .pending
                            ? "Aucune de tes photos n’attend de vérification."
                            : model.filter == .mine
                                ? "Les photos que tu envoies apparaîtront ici."
                                : "Les photos validées apparaîtront ici.",
                        systemImage: "photo.on.rectangle"
                    )
                } else {
                    galleryContent
                }
                if let error = model.errorMessage {
                    ErrorStateView(title: "Photos indisponibles", message: error, retry: { Task { await model.retryGallery() } })
                        .disabled(model.isLoading || model.isLoadingMore)
                }
            }
            .padding(.horizontal, SQSpace.lg)
            .padding(.top, SQSpace.sm)
            .padding(.bottom, 96)
            .sqReadableWidth()
        }
        .navigationTitle("Photos")
        .toolbar(.hidden, for: .navigationBar)
        // Barre masquée : le balayage retour est rétabli, comme sur les autres écrans Halo.
        .sqKeepsSwipeBack()
        .signalQuestBackground()
        .sqRefreshable { await model.load() }
        .task {
            if resetPersonalFilterIfSignedOut() || model.photos.isEmpty { await model.load() }
        }
        // « Mes photos » et « En vérification » exigent une session (401 sans elle) :
        // sans compte, on revient à la galerie publique au lieu d'afficher une erreur.
        .onChangeCompat(of: isSignedIn) { _, _ in
            guard resetPersonalFilterIfSignedOut() else { return }
            Task { await model.load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sqMemberBlocked)) { note in
            if let userId = note.userInfo?["userId"] as? String { model.removeAuthor(userId) }
        }
        .onAppear(perform: consumePhotoLink)
        .onChangeCompat(of: router.openPhotoId) { _, _ in consumePhotoLink() }
        .alert(
            "Photo indisponible",
            isPresented: Binding(
                get: { model.linkedPhotoError != nil },
                set: { if !$0 { model.linkedPhotoError = nil } }
            ),
            actions: { Button("OK", role: .cancel) {} },
            message: { Text(model.linkedPhotoError ?? "") }
        )
        .sqPresent(item: $model.selectedPhoto, onDismiss: { model.actionError = nil }) { _ in
            if let selected = model.selectedPhoto {
                PhotoDetailView(
                    photo: Binding(
                        get: { model.selectedPhoto ?? selected },
                        set: { model.selectedPhoto = $0 }
                    ),
                    comments: model.comments,
                    isLoadingComments: model.isLoadingComments,
                    commentsError: model.commentsErrorMessage,
                    commentSendError: model.commentSendErrorMessage,
                    onRetryComments: { Task { await model.reloadComments() } },
                    draft: $model.draft,
                    isSending: model.isSending,
                    onLike: { Task { await model.like(model.selectedPhoto ?? selected) } },
                    onSend: { Task { await model.sendComment() } },
                    onShareToConversation: { conversation in
                        let photo = model.selectedPhoto ?? selected
                        let messaging = services.e2eeV2Messaging
                        if !AppEnvironment.usesDemoData,
                           E2EEAutoPhotoShare.applies(to: conversation, writesEnabled: messaging.writesEnabled) {
                            return await model.shareEncrypted(
                                photo, to: conversation, messaging: messaging, messagesService: services.messages
                            )
                        }
                        return await model.share(
                            photo,
                            to: conversation,
                            messagesService: services.messages,
                            feedService: services.feed
                        )
                    },
                    onChangeOperator: { photo, networkOperator in
                        await model.updateOperator(photo, operatorName: networkOperator)
                    },
                    actionError: model.actionError,
                    onDeleteComment: { comment in await model.deleteComment(comment) }
                )
                .presentationDetents([.large])
                .presentationBackgroundCompat(SQColor.bg)
                .presentationDragIndicator(.visible)
            }
        }
        .sqPresent(isPresented: $showingUpload) {
            PhotoUploadView(antennas: services.antennas, markets: services.markets) { data, siteId, market, desc, op, exif in
                await model.upload(data: data, siteId: siteId, market: market, description: desc, operatorName: op, exifMetadata: exif)
            }
            .presentationDetents([.large])
            .presentationBackgroundCompat(SQColor.bg)
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: Header

    private var galleryHeader: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            HStack {
                SQIconButton("chevron.left", label: "Retour", identifier: "photos.back") { dismiss() }
                Spacer()
                SQIconButton("plus", label: "Ajouter une photo", identifier: "photos.add") { showingUpload = true }
            }
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                Text("Photos")
                    .font(SQFont.display(28, .bold, relativeTo: .largeTitle))
                    .foregroundStyle(SQColor.label)
                    .sqHeader()
                    .accessibilityIdentifier("photos.title")
                Text("Les photos d’antennes partagées par la communauté, et les tiennes.")
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // « Mes photos » et « En vérification » n'ont de sens qu'avec un compte.
            if case .authenticated = session.state {
                // Le choix défile dans la marge de la page (petit écran, texte agrandi) au lieu de sortir de l'écran.
                MapSegmented(
                    selection: $model.filter,
                    options: PhotosViewModel.GalleryFilter.allCases.map { ($0, $0.label) },
                    identifier: "photos.filter"
                )
                .onChangeCompat(of: model.filter) { _, _ in
                    Task { await model.load() }
                }
            }
            if !model.photos.isEmpty {
                // Le total serveur quand il existe ; sinon, tant que d'autres pages restent,
                // le nombre de photos chargées plutôt qu'un total qu'on ne connaît pas.
                Group {
                    if let total = model.totalCount, total >= model.photos.count {
                        Text("\(total) photos · les plus récentes d’abord")
                    } else if model.hasMore {
                        Text("\(model.photos.count) photos chargées")
                    } else {
                        Text("\(model.photos.count) photos · les plus récentes d’abord")
                    }
                }
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .padding(.horizontal, SQSpace.xs)
                .accessibilityIdentifier("photos.summary")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Content

    @ViewBuilder
    private var galleryContent: some View {
        if let first = model.photos.first {
            featuredTile(first)
                .onTapGesture { Task { await model.open(first) } }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Photo \(first.displayCaption)")
                .accessibilityValue(Self.tileAccessibilityValue(first))
                .accessibilityAction { Task { await model.open(first) } }
                .sqFadeUp()
        }
        if model.photos.count > 1 {
            LazyVGrid(columns: galleryColumns, spacing: SQSpace.sm) {
                ForEach(model.photos.dropFirst()) { photo in
                    gridTile(photo)
                        .onTapGesture { Task { await model.open(photo) } }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("Photo \(photo.displayCaption)")
                        .accessibilityValue(Self.tileAccessibilityValue(photo))
                        .accessibilityAction { Task { await model.open(photo) } }
                        .sqFadeUp()
                        // Scroll infini : la dernière vignette visible tire la page suivante.
                        .onAppear {
                            if photo.id == model.photos.last?.id { Task { await model.loadMore() } }
                        }
                }
            }
        }
        if model.isLoadingMore {
            SQSpinner()
                .tint(SQColor.brandRed)
                .frame(maxWidth: .infinity)
                .padding(.vertical, SQSpace.md)
        }
    }

    // MARK: Featured tile — pleine largeur, 16:9

    private func featuredTile(_ photo: Photo) -> some View {
        let isLiked = photo.isLikedByMe == true || photo.likedByCurrentUser == true
        return ZStack(alignment: .bottom) {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    RemoteImage(url: photo.imageUrl ?? photo.thumbnailUrl, maxDimension: 800, contentMode: .fill, showsFailureUI: true) {
                        Rectangle().fill(SQColor.fill).sqShimmer()
                    }
                }
            // Scrim + métadonnées
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(photo.displayCaption)
                        .font(SQType.subhead)
                        .foregroundStyle(SQColor.onGlass)
                        .lineLimit(2)
                    if let address = AntennaAddress.readable(photo.siteAddress, market: photo.marketCode ?? "FR") {
                        Label(address, systemImage: "mappin")
                            .font(SQFont.body(12, .medium))
                            .foregroundStyle(SQColor.onGlass)
                            .sqSingleLine()
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Label("\(photo.likeCount ?? photo.likes ?? 0)", systemImage: isLiked ? "heart.fill" : "heart")
                        .font(SQFont.body(12, .semibold))
                        .foregroundStyle(SQColor.onGlass)
                    Label("\(photo.commentCount ?? 0)", systemImage: "bubble.left")
                        .font(SQFont.body(12, .semibold))
                        .foregroundStyle(SQColor.onGlass)
                }
            }
            .padding(SQSpace.md2)
            .background(SQColor.glassDense)
            // Posées sur l'image, les métadonnées plafonnent leur taille : au-delà,
            // elles la recouvraient entière. Le détail de la photo les reprend en grand.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .overlay(alignment: .topLeading) {
            HStack(spacing: SQSpace.xs) {
                if photo.approved == false { Self.pendingTag }
                Spacer(minLength: 0)
                if let op = photo.operator, !op.isEmpty { Self.operatorChip(op) }
            }
            .padding(SQSpace.sm)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .clipShape(RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
        // L'image remplie déborde de son cadre : le toucher s'arrête à la tuile.
        .contentShape(RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
        .sqShadowCard()
    }

    // MARK: Grid tile — 2 colonnes, format 3:4

    private func gridTile(_ photo: Photo) -> some View {
        let opColor = SQBrand.operatorColor(photo.operator)
        let isLiked = photo.isLikedByMe == true || photo.likedByCurrentUser == true
        return ZStack(alignment: .bottom) {
            Color.clear
                .aspectRatio(3 / 4, contentMode: .fit)
                .overlay {
                    RemoteImage(url: photo.thumbnailUrl ?? photo.imageUrl, maxDimension: 300, contentMode: .fill, showsFailureUI: true) {
                        Rectangle().fill(SQColor.fill).sqShimmer()
                    }
                }
            // Légende + opérateur + likes
            VStack(alignment: .leading, spacing: 3) {
                Text(photo.displayCaption)
                    .font(SQType.micro)
                    .foregroundStyle(SQColor.onGlass)
                    .lineLimit(2)
                HStack(spacing: SQSpace.xs) {
                    Circle()
                        .fill(opColor)
                        .frame(width: 6, height: 6)
                    if let op = photo.operator, !op.isEmpty {
                        // Nom complet, ou le court quand la vignette est trop étroite.
                        ViewThatFits(in: .horizontal) {
                            ForEach(Self.operatorLabels(op), id: \.self) { label in
                                Text(verbatim: label)
                                    .font(SQFont.body(12, .medium))
                                    .foregroundStyle(SQColor.onGlass)
                                    .sqSingleLine()
                            }
                        }
                    }
                    Spacer()
                    Image(systemName: isLiked ? "heart.fill" : "heart")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SQColor.onGlass)
                    Text("\(photo.likeCount ?? photo.likes ?? 0)")
                        .font(SQFont.body(12, .semibold))
                        .foregroundStyle(SQColor.onGlass)
                }
            }
            .padding(SQSpace.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SQColor.glassDense)
            // Même plafond que la grande tuile : la vignette garde son format 3:4.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .overlay(alignment: .topLeading) {
            if photo.approved == false {
                Self.pendingTag
                    .padding(SQSpace.sm)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        // L'image remplie déborde de son cadre : le toucher s'arrête à la tuile.
        .contentShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        .sqShadowSoft()
    }

    /// Ce que la tuile montre en plus de la légende : état de vérification, opérateur, J'aime, commentaires.
    static func tileAccessibilityValue(_ photo: Photo) -> String {
        var parts: [String] = []
        if photo.approved == false { parts.append(String(localized: "En vérification")) }
        if let op = photo.operator, !op.isEmpty { parts.append(operatorLabel(op)) }
        let likes = photo.likeCount ?? photo.likes ?? 0
        parts.append(likes == 1 ? String(localized: "1 mention J’aime") : String(localized: "\(likes) j’aime"))
        parts.append(String(localized: "\(photo.commentCount ?? 0) commentaires"))
        return parts.joined(separator: ", ")
    }

    /// « Orange » plutôt que la clé brute « ORANGE » ; une clé inconnue reste telle quelle.
    static func operatorLabel(_ raw: String) -> String {
        SQBrand.operatorName(raw) ?? raw
    }

    /// Nom complet puis nom court (« Bouygues Telecom », « Bouygues »), pour `ViewThatFits`.
    static func operatorLabels(_ raw: String) -> [String] {
        let full = operatorLabel(raw)
        guard let short = SQBrand.operatorShortName(raw), short != full else { return [full] }
        return [full, short]
    }

    /// Puce claire posée sur l'image : la pastille de l'opérateur et son nom.
    static func operatorChip(_ raw: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(SQBrand.operatorColor(raw)).frame(width: 8, height: 8)
            ViewThatFits(in: .horizontal) {
                ForEach(operatorLabels(raw), id: \.self) { label in
                    Text(verbatim: label)
                        .font(SQFont.body(12, .bold, relativeTo: .caption2))
                        .foregroundStyle(SQColor.label)
                        .sqSingleLine()
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(SQColor.surface.opacity(0.94), in: Capsule(style: .continuous))
    }

    /// Une photo pas encore validée par la modération.
    static var pendingTag: some View {
        Label("En vérification", systemImage: "hourglass")
            .font(SQFont.body(12, .bold, relativeTo: .caption2))
            .foregroundStyle(OutageTint.degradedInk)
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(SQColor.surface.opacity(0.94), in: Capsule(style: .continuous))
    }

    // MARK: Skeleton

    private var gallerySkeleton: some View {
        VStack(spacing: SQSpace.sm) {
            RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous)
                .fill(SQColor.fill)
                .aspectRatio(16 / 9, contentMode: .fit)
                .sqShimmer()
            LazyVGrid(columns: galleryColumns, spacing: SQSpace.sm) {
                ForEach(0..<6, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous)
                        .fill(SQColor.fill)
                        .aspectRatio(3 / 4, contentMode: .fit)
                        .sqShimmer()
                }
            }
        }
    }
}

// ════════════════════════════════════════════════════════════════
// MARK: - PhotoDetailView
// ════════════════════════════════════════════════════════════════

struct PhotoCommentsFeedback: View {
    let isLoading: Bool
    let error: String?
    let isEmpty: Bool
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: SQSpace.md) {
            if isLoading && isEmpty {
                ProgressView("Chargement des commentaires…")
                    .foregroundStyle(SQColor.labelSecondary)
                    .tint(SQColor.accentInk)
                    .accessibilityIdentifier("photo.comments.loading")
            } else if let error {
                ErrorStateView(title: "Commentaires indisponibles", message: error, retry: onRetry)
                    .disabled(isLoading)
                    .accessibilityIdentifier("photo.comments.error")
            } else if isEmpty {
                EmptyStateView(title: "Aucun commentaire", message: "Sois le premier à commenter cette photo.",
                               systemImage: "bubble.right")
                    .accessibilityIdentifier("photo.comments.empty")
            }
            if isLoading && !isEmpty { SQSpinner().accessibilityIdentifier("photo.comments.loading") }
        }
    }
}

struct PhotoDetailView: View {
    @Binding var photo: Photo
    let comments: [PhotoComment]
    let isLoadingComments: Bool
    let commentsError: String?
    let commentSendError: String?
    let onRetryComments: () -> Void
    @Binding var draft: String
    let isSending: Bool
    let onLike: () -> Void
    let onSend: () -> Void
    let onShareToConversation: (MessageConversation) async -> Bool
    let onChangeOperator: (Photo, String) async -> Bool
    var actionError: String? = nil
    /// Supprimer son commentaire ; les autres se signalent (AF-FIL-11).
    var onDeleteComment: ((PhotoComment) async -> Void)? = nil

    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var session: AuthSessionViewModel
    @EnvironmentObject private var inAppNotifications: SQInAppNotificationCenter
    @Environment(\.dismiss) private var dismiss
    @State private var showReport = false
    @State private var reportedComment: PhotoComment?
    /// Auteur d'un commentaire à bloquer, en attente de l'alerte.
    @State private var blockingAuthor: SocialFeedAuthor?
    @State private var showShareSheet = false
    @State private var showNativeShare = false
    @State private var showAntennaDetail = false
    @State private var showOperatorPicker = false
    @State private var viewerTarget: MessageImageTarget?
    @FocusState private var commentFocused: Bool

    private var isLiked: Bool { photo.isLikedByMe == true || photo.likedByCurrentUser == true }
    private var likeCount: Int { photo.likeCount ?? photo.likes ?? 0 }
    private var commentCount: Int { photo.commentCount ?? comments.count }
    private var photoMarketCode: String? {
        let normalized = photo.marketCode?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        return normalized?.isEmpty == false ? normalized : nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        heroSection
                        if let actionError {
                            Label(actionError, systemImage: "exclamationmark.triangle")
                                .font(SQType.caption)
                                .foregroundStyle(SQColor.dangerInk)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, SQSpace.lg)
                                .padding(.top, SQSpace.md)
                                .accessibilityIdentifier("photo.actionError")
                        }
                        infoSection
                    }
                }
                composerBar
            }
            .signalQuestBackground()
            .overlay(alignment: .top) { floatingBar }
            .toolbar(.hidden, for: .navigationBar)
            .sqPresent(isPresented: $showReport) {
                ReportSheet(target: .photo(photo.id), service: services.reports)
            }
            .sqPresent(item: $reportedComment) { comment in
                ReportSheet(target: .photoComment(comment.id), service: services.reports)
            }
            .blockAuthorAlert($blockingAuthor, friends: services.friends, notifications: inAppNotifications)
            .sqPresent(isPresented: $showShareSheet) {
                PhotoShareSheet(
                    photo: photo, messagesService: services.messages,
                    sharesEncrypted: { E2EEAutoPhotoShare.applies(to: $0, writesEnabled: services.e2eeV2Messaging.writesEnabled) },
                    onShare: onShareToConversation
                )
            }
            .sqPresent(isPresented: $showNativeShare) {
                let shareText = String(localized: "\(photo.displayCaption) — Partagé via SignalQuest")
                if let url = photo.imageUrl {
                    ShareSheet(items: [shareText, url])
                } else {
                    ShareSheet(items: [shareText])
                }
            }
            .sqPresent(isPresented: $showAntennaDetail) {
                if let site = photo.minimalSite, let marketCode = photoMarketCode {
                    AntennaDetailSheet(
                        site: site,
                        market: marketCode,
                        operatorName: photo.operator ?? "ALL",
                        service: services.antennas
                    )
                    .presentationDetents([.medium, .large])
                    .presentationBackgroundCompat(SQColor.bg)
                } else {
                    EmptyStateView(
                        title: "Détails du site indisponibles",
                        message: "Cette ancienne photo ne contient pas de marché vérifiable. SignalQuest ne l’attribue pas automatiquement à la France.",
                        systemImage: "globe.europe.africa"
                    )
                    .padding(SQSpace.lg)
                    .presentationDetents([.medium])
                    .presentationBackgroundCompat(SQColor.bg)
                }
            }
            .sqActionSheet("Réseau concerné", isPresented: $showOperatorPicker) {
                SQActionSection {
                    ForEach(operatorChoices, id: \.self) { networkOperator in
                        SQAction(PhotosView.operatorLabel(networkOperator)) {
                            Task { _ = await onChangeOperator(photo, networkOperator) }
                        }
                    }
                }
            } message: {
                Text("Cette photo est rattachée à un support mutualisé. Choisis le réseau réellement concerné.")
            }
        }
    }

    /// Fermer et options, en boutons ronds posés sur la photo.
    private var floatingBar: some View {
        HStack {
            SQIconButton("xmark", label: "Fermer", identifier: "photo.close") { dismiss() }
            Spacer()
            SQMenu("Photo") {
                SQActionSection {
                    SQAction("Partager sur SignalQuest", systemImage: "bubble.left.and.bubble.right") { showShareSheet = true }
                    SQAction("Partager ailleurs…", systemImage: "square.and.arrow.up") { showNativeShare = true }
                }
                // On ne signale pas sa propre photo.
                if ownsPhoto, operatorChoices.count > 1 {
                    SQActionSection {
                        SQAction("Modifier le réseau", systemImage: "antenna.radiowaves.left.and.right") { showOperatorPicker = true }
                    }
                }
                if !ownsPhoto {
                    SQActionSection {
                        SQAction("Signaler la photo", systemImage: "flag", role: .destructive) { showReport = true }
                    }
                }
            } label: {
                SQIconButtonLabel(systemImage: "ellipsis")
            }
            .accessibilityLabel("Plus d'options")
            .accessibilityIdentifier("photo.more")
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.top, SQSpace.md)
    }

    private var operatorChoices: [String] {
        Array(Set((photo.siteOperators ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }))
            .sorted()
    }

    private var ownsPhoto: Bool {
        guard case let .authenticated(user) = session.state else { return false }
        return photo.authorId == user.id
    }

    // MARK: Hero image

    private var heroSection: some View {
        ZStack(alignment: .bottomLeading) {
            // La photo entière (portrait compris) sur un fond neutre ; le toucher l'ouvre avec le zoom.
            Color.clear
                .aspectRatio(4 / 3, contentMode: .fit)
                .background(SQColor.fill)
                .overlay {
                    RemoteImage(url: photo.imageUrl ?? photo.thumbnailUrl, maxDimension: 1200, contentMode: .fit, showsFailureUI: true) {
                        Rectangle().fill(SQColor.fill).sqShimmer()
                    }
                }
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture { openViewer() }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: photo.displayCaption))
                .accessibilityHint("Agrandir")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { openViewer() }
                .accessibilityIdentifier("photo.hero")
            HStack(spacing: SQSpace.sm) {
                if let op = photo.operator, !op.isEmpty { PhotosView.operatorChip(op) }
                if photo.approved == false { PhotosView.pendingTag }
            }
            .padding(SQSpace.md)
        }
        .sqCover(item: $viewerTarget) { target in
            MessageImageViewer(targets: [target])
        }
    }

    private func openViewer() {
        guard let url = photo.imageUrl ?? photo.thumbnailUrl else { return }
        viewerTarget = MessageImageTarget(id: photo.id, url: url, accountSession: nil)
    }

    // MARK: Info panel

    private var infoSection: some View {
        VStack(alignment: .leading, spacing: SQSpace.xl) {
            photoMeta
            actionsRow
            // Le titre reprend déjà la légende : on n'ajoute que ce qu'il ne dit pas.
            if let cap = [photo.caption, photo.description].compactMap({ $0 }).first(where: { !$0.isEmpty && $0 != photo.displayCaption }) {
                Text(cap)
                    .font(SQType.body)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if photo.siteId != nil {
                antennaCard
            }
            commentsSection
        }
        .padding(SQSpace.lg)
        .padding(.bottom, SQSpace.xxl)
    }

    // MARK: Titre + auteur

    private var photoMeta: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text(photo.displayCaption)
                .font(SQFont.display(24, .bold, relativeTo: .title2))
                .foregroundStyle(SQColor.label)
                .sqHeader()

            // Adresse seule : l'identifiant du support se lit dans la fiche de l'antenne.
            if let address = Self.addressLine(of: photo) {
                Label(address, systemImage: "mappin")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .lineLimit(2)
            }

            // Auteur
            HStack(spacing: SQSpace.sm) {
                SQAvatar(url: photo.authorAvatar, name: photo.authorName ?? "?", size: 28)
                Text(photo.authorName ?? String(localized: "Contributeur"))
                    .font(SQType.callout(.medium))
                    .foregroundStyle(SQColor.label)
                Spacer()
                if let date = photo.uploadedAt ?? photo.createdAt {
                    Text(date, format: .sqRelative)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                }
            }
        }
    }

    // MARK: Barre d'actions

    private var actionsRow: some View {
        HStack(spacing: SQSpace.xl) {
            // Like
            Button(action: onLike) {
                HStack(spacing: SQSpace.xs2) {
                    Image(systemName: isLiked ? "heart.fill" : "heart")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(isLiked ? SQColor.like : SQColor.labelSecondary)
                        .sqLikePop(trigger: isLiked)
                    Text("\(likeCount)")
                        .font(SQFont.body(14, .semibold))
                        .foregroundStyle(SQColor.label)
                        .contentTransition(.numericText())
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityLabel(isLiked ? String(localized: "Retirer le like") : String(localized: "Liker"))

            // Commentaire
            Button { commentFocused = true } label: {
                HStack(spacing: SQSpace.xs2) {
                    Image(systemName: "bubble.left")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(SQColor.labelSecondary)
                    Text("\(commentCount)")
                        .font(SQFont.body(14, .semibold))
                        .foregroundStyle(SQColor.label)
                        .contentTransition(.numericText())
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityLabel("Commenter")

            Spacer()

            // Partager
            SQMenu("Partager") {
                SQActionSection {
                    SQAction("Partager sur SignalQuest", systemImage: "bubble.left.and.bubble.right") { showShareSheet = true }
                    SQAction("Partager ailleurs…", systemImage: "square.and.arrow.up") { showNativeShare = true }
                }
            } label: {
                Image(systemName: "paperplane")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityLabel("Partager")
        }
        .padding(SQSpace.md2)
        .sqCardBackground()
    }

    // MARK: Lien vers l'antenne

    private var antennaCard: some View {
        Button {
            Haptics.light()
            showAntennaDetail = true
        } label: {
            HStack(spacing: SQSpace.md) {
                SQIconPastille(systemImage: "antenna.radiowaves.left.and.right", size: 44, font: .system(size: 18, weight: .semibold))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Voir l'antenne")
                        .font(SQType.subhead)
                        .foregroundStyle(SQColor.label)
                    if let address = Self.addressLine(of: photo) {
                        Text(address)
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                            .lineLimit(2)
                    }
                    if photoMarketCode == nil {
                        Text("Marché non renseigné · attribution automatique désactivée")
                            .font(SQType.micro)
                            .foregroundStyle(SQColor.warningInk)
                            .lineLimit(2)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(SQColor.labelTertiary)
                    .accessibilityHidden(true)
            }
            .padding(SQSpace.md2)
            .sqCardBackground()
        }
        .buttonStyle(SQPressButtonStyle())
    }

    // MARK: Commentaires

    private var commentsSection: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            SQSectionHeader("Commentaires") {
                EmptyView()
            }
            PhotoCommentsFeedback(isLoading: isLoadingComments, error: commentsError,
                                  isEmpty: comments.isEmpty, onRetry: onRetryComments)
            if let commentSendError {
                ErrorStateView(title: "Commentaire non envoyé", message: commentSendError)
                    .accessibilityIdentifier("photo.comments.sendError")
            }
            if !comments.isEmpty {
                VStack(spacing: SQSpace.sm) {
                    ForEach(comments) { comment in
                        commentBubble(comment)
                    }
                }
            }
        }
    }

    private func commentBubble(_ comment: PhotoComment) -> some View {
        HStack(alignment: .top, spacing: SQSpace.sm) {
            SQAvatar(url: comment.avatarUrl, name: comment.userName ?? "?", size: 32)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(comment.userName ?? MemberIdentity.someone)
                        .font(SQType.callout(.semibold))
                        .foregroundStyle(SQColor.label)
                    Spacer()
                    if let date = comment.createdAt {
                        Text(date, format: .sqRelative)
                            .font(SQFont.body(12, relativeTo: .caption2))
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                }
                Text(comment.content ?? "")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(SQSpace.md)
            .sqCardBackground(cornerRadius: SQRadius.md, elevation: .rest)
        }
        // Contenu d'utilisateurs : il se signale, comme les commentaires des
        // publications (règle 1.2) ; le sien se supprime.
        .contextMenu {
            if isMine(comment) {
                if let onDeleteComment {
                    Button(role: .destructive) {
                        Task { await onDeleteComment(comment) }
                    } label: {
                        Label("Supprimer", systemImage: "trash")
                    }
                }
            } else if case .authenticated = session.state {
                Button(role: .destructive) { reportedComment = comment } label: {
                    Label("Signaler le commentaire", systemImage: "flag")
                }
                if let author = Self.author(of: comment) {
                    Button(role: .destructive) { blockingAuthor = author } label: {
                        Label("Bloquer", systemImage: "hand.raised")
                    }
                }
            }
        }
    }

    /// L'adresse du site, sans l'identifiant du support ; nil si elle est absente ou vide.
    static func addressLine(of photo: Photo) -> String? {
        AntennaAddress.readable(photo.siteAddress, market: photo.marketCode ?? "FR")
    }

    /// L'auteur d'un commentaire, pour l'alerte de blocage ; nil sans identifiant.
    static func author(of comment: PhotoComment) -> SocialFeedAuthor? {
        guard let id = comment.userId, !id.isEmpty else { return nil }
        return SocialFeedAuthor(id: id, name: comment.userName, handle: nil, avatarUrl: comment.avatarUrl,
                                isFriend: nil, isFollowing: nil, liveRadio: nil)
    }

    private func isMine(_ comment: PhotoComment) -> Bool {
        guard case let .authenticated(user) = session.state else { return false }
        return comment.userId == user.id
    }

    // MARK: Composer

    private var composerBar: some View {
        let canSend = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: SQSpace.sm) {
            TextField("Ajouter un commentaire…", text: $draft, axis: .vertical)
                .font(SQType.body)
                .foregroundStyle(SQColor.label)
                .lineLimit(1...4)
                .padding(.horizontal, SQSpace.lg)
                .padding(.vertical, SQSpace.sm2)
                .frame(minHeight: 44)
                .sqFieldSurface(in: RoundedRectangle(cornerRadius: SQRadius.pill, style: .continuous))
                .focused($commentFocused)
            Button {
                onSend()
                commentFocused = false
            } label: {
                ZStack {
                    Circle()
                        .fill(canSend ? SQColor.brandRed : SQColor.surfaceMuted)
                        .frame(width: 44, height: 44)
                    if isSending {
                        SQSpinner()
                            .tint(SQColor.onAccent)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(canSend ? SQColor.onAccent : SQColor.labelTertiary)
                    }
                }
            }
            .disabled(!canSend || isSending)
            .buttonStyle(SQPressButtonStyle())
            .accessibilityLabel("Envoyer le commentaire")
        }
        .padding(.horizontal, SQSpace.md2)
        .padding(.vertical, SQSpace.sm2)
        .background(SQColor.surface)
        .overlay(alignment: .top) {
            Rectangle().fill(SQColor.separator).frame(height: 1)
        }
    }
}

// ════════════════════════════════════════════════════════════════
// MARK: - PhotoUploadView
// ════════════════════════════════════════════════════════════════

@MainActor
struct PhotoUploadView: View {
    let antennas: AntennasServicing
    let markets: MarketRegistryServicing
    /// Renvoie `nil` si l'upload a réussi (la feuille se ferme alors), sinon le
    /// message d'échec à afficher. Le dernier paramètre est le JSON `exifMetadata`
    /// extrait de l'original.
    /// Image, site, marché du site, légende, opérateur, EXIF.
    var onUpload: (Data, String, String?, String, String?, String?) async -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var pickerItem: PhotosPickerItem?
    @State private var image: UIImage?
    @State private var imageData: Data?
    /// Retouches (« Modifier »), appliquées à l'envoi sur l'original : ses
    /// métadonnées (position, date) restent celles de l'original.
    @State private var photoEdits = PhotoEdits()
    /// Aperçu retouché ; `image` reste la photo choisie, base de l'éditeur.
    @State private var editedPreview: UIImage?
    @State private var showBlurEditor = false
    @State private var isUploading = false
    @State private var uploadError: String?
    @State private var selectedSite: AntennaSite?
    /// Marché dans lequel le sélecteur a trouvé ce site.
    @State private var selectedSiteMarket: String?
    @State private var selectedOperator: String?
    @State private var description = ""
    @State private var showSitePicker = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: SQSpace.lg) {
                    uploadHeader
                    // Aperçu image
                    ZStack {
                        if let image {
                            Image(uiImage: editedPreview ?? image)
                                .resizable()
                                .scaledToFill()
                                .frame(height: 260)
                                .clipShape(RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
                                .sqShadowCard()
                                .overlay(alignment: .topLeading) {
                                    PhotoEditButton { showBlurEditor = true }
                                        .accessibilityIdentifier("photoUpload.edit")
                                }
                        } else {
                            RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous)
                                .fill(SQColor.surfaceMuted)
                                .frame(height: 260)
                                .overlay {
                                    VStack(spacing: SQSpace.sm) {
                                        Image(systemName: "photo.badge.plus")
                                            .font(.system(size: 22, weight: .medium))
                                            .foregroundStyle(SQColor.brandRed)
                                            .frame(width: 46, height: 46)
                                            .background(SQColor.accentSoft, in: Circle())
                                        Text("Aperçu photo")
                                            .font(SQType.caption)
                                            .foregroundStyle(SQColor.labelSecondary)
                                    }
                                }
                        }
                    }

                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        HStack(spacing: SQSpace.sm2) {
                            Image(systemName: "photo")
                                .font(.system(size: 16, weight: .semibold))
                            Text("Choisir une photo")
                                .font(SQType.button)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 56)
                        .foregroundStyle(SQColor.label)
                        .sqSurface(SQColor.surface, in: Capsule(style: .continuous))
                        .sqShadowSoft()
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .onChangeCompat(of: pickerItem) { _, newItem in
                        Task {
                            guard let newItem else { return }
                            // Aperçu décodé réduit ; l'envoi garde l'original (SOC-36).
                            let data: Data?
                            do {
                                data = try await newItem.loadTransferable(type: Data.self)
                            } catch {
                                if !error.isCancellation { uploadError = error.userFacingMessage }
                                return
                            }
                            guard let data, let loaded = ImagePipeline.downsample(data: data, maxPixel: 1600) else {
                                uploadError = String(localized: "Image illisible.")
                                return
                            }
                            uploadError = nil
                            imageData = data
                            image = loaded
                            photoEdits = PhotoEdits()
                            editedPreview = nil
                        }
                    }
                    .sqCover(isPresented: $showBlurEditor) {
                        if let image {
                            PhotoEditorView(image: image, edits: photoEdits, allowsColor: false) { edited, edits in
                                photoEdits = edits
                                editedPreview = edits.isIdentity ? nil : edited
                            }
                        }
                    }

                    // Sélection du site
                    Button { showSitePicker = true } label: {
                        HStack(spacing: SQSpace.md) {
                            SQIconPastille(systemImage: "antenna.radiowaves.left.and.right", size: 40, font: .system(size: 16, weight: .medium))
                            VStack(alignment: .leading, spacing: 2) {
                                // L'adresse nomme le site quand on la connaît ; le code passe en second.
                                Text(selectedSite.map { AntennaAddress.readable($0.address, market: selectedSiteMarket ?? "FR") ?? String(localized: "Site \($0.siteId ?? $0.id)") } ?? String(localized: "Choisir un site"))
                                    .font(SQFont.body(15, .semibold, relativeTo: .subheadline))
                                    .foregroundStyle(SQColor.label)
                                    .lineLimit(2)
                                if let site = selectedSite, site.address != nil {
                                    Text("Site \(site.siteId ?? site.id)")
                                        .font(SQType.caption)
                                        .foregroundStyle(SQColor.labelSecondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(SQColor.labelTertiary)
                                .accessibilityHidden(true)
                        }
                        .padding(SQSpace.md2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .sqCardBackground()
                    }
                    .buttonStyle(SQPressButtonStyle())

                    if availableOperators.count > 1 {
                        VStack(alignment: .leading, spacing: SQSpace.xs) {
                            Text("Cette photo concerne quel réseau ?")
                                .font(SQType.subhead)
                                .foregroundStyle(SQColor.label)
                            Text("Le support est mutualisé : choisis le réseau visible sur la photo.")
                                .font(SQType.caption)
                                .foregroundStyle(SQColor.labelSecondary)
                            SQChoiceButton("Réseau concerné", selection: $selectedOperator, identifier: "photos.upload.operator") {
                                Text("Choisir un réseau").tag(String?.none)
                                ForEach(availableOperators, id: \.self) { networkOperator in
                                    Text(verbatim: PhotosView.operatorLabel(networkOperator)).tag(Optional(networkOperator))
                                }
                            } label: {
                                HStack(spacing: SQSpace.sm) {
                                    if let selectedOperator {
                                        Text(verbatim: PhotosView.operatorLabel(selectedOperator))
                                            .foregroundStyle(SQColor.label)
                                    } else {
                                        Text("Choisir un réseau")
                                            .foregroundStyle(SQColor.accentInk)
                                    }
                                    Spacer(minLength: SQSpace.sm)
                                    SQChoiceChevron()
                                }
                                .font(SQType.body)
                                .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                                .padding(SQSpace.md)
                                .sqSurface(SQColor.surfaceMuted, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .accessibilityHint("Choisis l'opérateur réellement concerné par la photo")
                        }
                    } else if let networkOperator = availableOperators.first {
                        Label("Réseau concerné : \(PhotosView.operatorLabel(networkOperator))", systemImage: "antenna.radiowaves.left.and.right")
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                    }

                    TextField("Légende (facultatif)", text: $description, axis: .vertical)
                        .font(SQType.body)
                        .foregroundStyle(SQColor.label)
                        .lineLimit(2...5)
                        .padding(SQSpace.md2)
                        .sqFieldSurface(in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))

                    GradientButton("Envoyer la photo", systemImage: "arrow.up.circle", isBusy: isUploading) {
                        guard let original = imageData, let site = selectedSite else { return }
                        let edits = photoEdits
                        Task {
                            isUploading = true
                            uploadError = nil
                            // Extraction EXIF + downscale hors du main thread (PHOTO-PERF-01/SEC-01).
                            let prepared = await Task.detached(priority: .userInitiated) {
                                PhotoUploadPreparation.prepare(from: original, edits: edits)
                            }.value
                            guard let prepared else {
                                isUploading = false
                                uploadError = String(localized: "Image illisible.")
                                return
                            }
                            // Aucun réseau connu sur le support : on ne l'invente
                            // pas. Le serveur conserve alors l'attribution vide ;
                            // seul un support réellement mutualisé impose le choix.
                            let networkOperator = selectedOperator ?? availableOperators.first
                            let failure = await onUpload(prepared.jpeg, site.writeSiteId, selectedSiteMarket, description, networkOperator, prepared.exifJSON)
                            isUploading = false
                            if let failure { uploadError = failure } else { dismiss() }
                        }
                    }
                    .disabled(uploadDisabled)

                    if let uploadError {
                        SQInlineError(message: uploadError)
                    }
                }
                .padding(SQSpace.lg)
            }
            .sqSheetBar("Nouvelle photo", closeIdentifier: "photoUpload.close", closeLabel: "Annuler")
            .navigationTitle("Nouvelle photo")
            .signalQuestBackground()
            .sqPresent(isPresented: $showSitePicker) {
                AntennaSitePickerSheet(antennas: antennas, markets: markets) { site, market in
                    selectedSite = site
                    selectedSiteMarket = market
                    selectedOperator = nil
                    showSitePicker = false
                }
            }
        }
    }

    private var uploadHeader: some View {
        Text("Elle rejoint la galerie une fois vérifiée par la modération.")
            .font(SQType.callout)
            .foregroundStyle(SQColor.labelSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var availableOperators: [String] {
        Array(Set((selectedSite?.operators ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }))
            .sorted()
    }

    private var requiresOperatorChoice: Bool { availableOperators.count > 1 }

    private var uploadDisabled: Bool {
        imageData == nil || selectedSite == nil || (requiresOperatorChoice && selectedOperator == nil) || isUploading
    }
}

// ════════════════════════════════════════════════════════════════
// MARK: - PhotoShareSheet
// ════════════════════════════════════════════════════════════════

struct PhotoShareSheet: View {
    let photo: Photo
    let messagesService: MessagesServicing
    /// Vrai pour une conversation v2 : la photo y part en pièce jointe chiffrée (IOS-001).
    var sharesEncrypted: (MessageConversation) -> Bool = { _ in false }
    let onShare: (MessageConversation) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var conversations: [MessageConversation] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var busyConversationId: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: SQSpace.md) {
                        RemoteImage(url: photo.thumbnailUrl ?? photo.imageUrl, maxDimension: 120, contentMode: .fill, showsFailureUI: true) {
                            Rectangle().fill(SQColor.fill)
                        }
                        .frame(width: 60, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                        VStack(alignment: .leading, spacing: SQSpace.xs) {
                            Text(photo.displayCaption)
                                .font(SQFont.body(15, .semibold, relativeTo: .subheadline))
                                .foregroundStyle(SQColor.label)
                                .lineLimit(2)
                            if let op = photo.operator {
                                Text(verbatim: PhotosView.operatorLabel(op))
                                    .font(SQType.caption)
                                    .foregroundStyle(SQColor.labelSecondary)
                            }
                        }
                    }
                    .listRowBackground(SQColor.surface)
                } header: {
                    Text("Photo")
                        .font(SQType.subhead)
                        .foregroundStyle(SQColor.labelSecondary)
                        .textCase(nil)
                }

                Section {
                    if isLoading {
                        SQSpinner().tint(SQColor.brandRed)
                            .listRowBackground(SQColor.surface)
                    } else if conversations.isEmpty {
                        Text("Aucune conversation active")
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                            .listRowBackground(SQColor.surface)
                    }
                    ForEach(conversations) { conversation in
                        // En v2, la photo part chiffrée par l'app (IOS-001). Vers une autre
                        // conversation chiffrée, le partage reste indisponible : la carte
                        // passerait en clair (SEC-1), la pièce jointe échouerait (UX-3).
                        // On désactive plutôt qu'échouer après coup sous un badge « Chiffrée ».
                        let encrypted = sharesEncrypted(conversation)
                        let isE2EE = conversation.e2eeEnabled == true && !encrypted
                        Button {
                            Task { await share(conversation) }
                        } label: {
                            HStack(spacing: SQSpace.md) {
                                // IOS-011 : sans soi-même, comme la liste des messages et la feuille des publications.
                                let title = conversation.displayTitle(excluding: LocalAccountScope.currentUserId)
                                SQAvatar(
                                    url: conversation.displayAvatarURL(excluding: LocalAccountScope.currentUserId),
                                    name: title,
                                    size: 40
                                )
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(title.isEmpty ? String(localized: "Conversation") : title)
                                        .font(SQFont.body(15, .semibold, relativeTo: .subheadline))
                                        .foregroundStyle(SQColor.label)
                                    Text(isE2EE ? String(localized: "Chiffrée · partage indisponible")
                                        : encrypted ? String(localized: "Conversation chiffrée") : String(localized: "Conversation"))
                                        .font(SQType.caption)
                                        .foregroundStyle(SQColor.labelSecondary)
                                }
                                Spacer()
                                if busyConversationId == conversation.id {
                                    SQSpinner().tint(SQColor.brandRed)
                                } else {
                                    Image(systemName: isE2EE ? "lock.slash" : "paperplane.fill")
                                        .foregroundStyle(isE2EE ? SQColor.labelTertiary : SQColor.brandRed)
                                }
                            }
                        }
                        .disabled(busyConversationId != nil || isE2EE)
                        .listRowBackground(SQColor.surface)
                    }
                } header: {
                    Text("Partager sur SignalQuest")
                        .font(SQType.subhead)
                        .foregroundStyle(SQColor.labelSecondary)
                        .textCase(nil)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.dangerInk)
                            .listRowBackground(SQColor.dangerSoft)
                    }
                }
            }
            .listRowSeparatorTint(SQColor.separator)
            .scrollContentBackground(.hidden)
            .signalQuestBackground()
            .sqSheetBar("Partager", closeIdentifier: "photos.share.close")
            .task { await load() }
        }
        .presentationDetents([.medium, .large])
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            conversations = AppEnvironment.usesDemoData ? .demo : try await messagesService.conversations()
        } catch {
            errorMessage = error.userFacingMessage
        }
    }

    private func share(_ conversation: MessageConversation) async {
        busyConversationId = conversation.id
        defer { busyConversationId = nil }
        errorMessage = nil
        if await onShare(conversation) {
            dismiss()
        } else {
            errorMessage = String(localized: "Échec de l'envoi. Réessaie.")
        }
    }
}

// ════════════════════════════════════════════════════════════════
// MARK: - AntennaSitePickerSheet
// ════════════════════════════════════════════════════════════════

struct AntennaSitePickerSheet: View {
    let antennas: AntennasServicing
    let markets: MarketRegistryServicing
    /// Site choisi et marché dans lequel il a été chargé.
    let onSelect: (AntennaSite, String?) -> Void

    @StateObject private var locationService = LocationService()
    @State private var region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 48.8566, longitude: 2.3522),
        span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
    )
    @State private var sites: [AntennaSite] = []
    @State private var visibleBox: BoundingBox?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var sitesLoadTask: Task<Void, Never>?
    @State private var marketLabel: String?
    /// Marché des sites affichés : il part avec la photo (#831).
    @State private var sitesMarket: String?
    @State private var isCommunityFallback = false

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                SQRegionMap(
                    region: Binding(get: { region }, set: { newRegion in
                        region = newRegion
                        scheduleSitesLoad(for: newRegion)
                    }),
                    items: sites.filter { $0.latitude != nil && $0.longitude != nil }
                ) { site in
                    MapAnnotation(coordinate: CLLocationCoordinate2D(latitude: site.latitude!, longitude: site.longitude!)) {
                        Button {
                            onSelect(site, sitesMarket)
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(SQColor.brandRed)
                                    .frame(width: 28, height: 28)
                                    .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
                                Image(systemName: "antenna.radiowaves.left.and.right")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                            }
                            // Cible de 44 pt autour du repère de 28 pt (TRX-14).
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Choisir le site \(site.siteId ?? site.id)"))
                    }
                }
                .ignoresSafeArea(edges: [.bottom, .horizontal])
                // Ne charge pas Paris par défaut : le centre initial est seulement
                // un cadrage visuel. Le premier fetch suit un déplacement explicite
                // ou une position autorisée, jamais un marché supposé.

                VStack(spacing: SQSpace.sm) {
                    HStack(spacing: SQSpace.sm) {
                        if isLoading { SQSpinner().tint(SQColor.brandRed) }
                        Text(sites.isEmpty ? String(localized: "Déplace la carte pour charger") : String(localized: "\(sites.count) site visible"))
                            .font(SQFont.body(13, .semibold, relativeTo: .footnote))
                            .foregroundStyle(SQColor.label)
                    }
                    .padding(.horizontal, SQSpace.md2)
                    .padding(.vertical, SQSpace.sm2)
                    .sqSurface(SQColor.surface, in: Capsule(style: .continuous))
                    .sqShadowSoft()

                    if let marketLabel {
                        Text(isCommunityFallback ? String(localized: "\(marketLabel) · sites communautaires") : marketLabel)
                            .font(SQType.micro)
                            .foregroundStyle(SQColor.labelSecondary)
                            .padding(.horizontal, SQSpace.md)
                            .padding(.vertical, SQSpace.xs)
                            .sqSurface(SQColor.surface, in: Capsule(style: .continuous))
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.dangerInk)
                            .padding(.horizontal, SQSpace.md)
                            .padding(.vertical, SQSpace.xs2)
                            .background(SQColor.dangerSoft, in: Capsule(style: .continuous))
                    }
                }
                .padding(.top, SQSpace.md)
            }
            .sqSheetBar("Choisir un site", closeIdentifier: "photos.sitePicker.close") {
                SQIconButton("location.fill", label: "Recentrer sur ma position",
                             identifier: "photos.sitePicker.locate") {
                    if let location = locationService.cachedLocation() {
                        let target = MKCoordinateRegion(
                            center: location.coordinate,
                            span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
                        )
                        region = target
                        scheduleSitesLoad(for: target)
                    } else {
                        locationService.requestOneShotLocation()
                    }
                }
            }
            // Ne PAS déclencher le prompt système à l'apparition (hors contexte) :
            // on ne demande une position que si l'autorisation est déjà accordée.
            // Sinon l'utilisateur reste maître (le bouton localisation de la barre
            // déclenche la demande sur action explicite) — UXP-11.
            .task {
                let status = locationService.authorizationStatus
                if status == .authorizedWhenInUse || status == .authorizedAlways {
                    locationService.requestOneShotLocation()
                }
            }
            .onReceive(locationService.$lastLocation.compactMap { $0 }) { location in
                guard locationService.isUsable(location) else { return }
                let target = MKCoordinateRegion(
                    center: location.coordinate,
                    span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
                )
                region = target
                scheduleSitesLoad(for: target)
            }
        }
    }

    private func scheduleSitesLoad(for region: MKCoordinateRegion) {
        visibleBox = BoundingBox(
            north: region.center.latitude + region.span.latitudeDelta / 2,
            south: region.center.latitude - region.span.latitudeDelta / 2,
            east: region.center.longitude + region.span.longitudeDelta / 2,
            west: region.center.longitude - region.span.longitudeDelta / 2
        )
        sitesLoadTask?.cancel()
        sitesLoadTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await loadSites()
        }
    }

    private func loadSites() async {
        guard let box = visibleBox else { return }
        isLoading = true
        defer { isLoading = false }
        isCommunityFallback = false

        guard let market = await markets.marketForLocation(
            latitude: region.center.latitude,
            longitude: region.center.longitude
        ) else {
            sites = []
            marketLabel = nil
            errorMessage = String(localized: "Pays non référencé à cet emplacement. Déplace la carte vers une zone terrestre connue.")
            return
        }
        guard !Task.isCancelled else { return }
        let marketCode = market.marketCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !marketCode.isEmpty else {
            sites = []
            marketLabel = nil
            errorMessage = String(localized: "Le registre ne fournit pas de code marché fiable pour cette zone.")
            return
        }
        marketLabel = market.label

        do {
            let operatorKeys = market.selectableOperators
                .map(\.key)
                .filter { !$0.isEmpty && $0.uppercased() != "ALL" }
            var merged: [AntennaSite] = []
            var seen = Set<String>()
            for operatorKey in operatorKeys.isEmpty ? ["ALL"] : operatorKeys {
                guard !Task.isCancelled else { return }
                let batch = try await antennas.list(
                    bbox: box,
                    market: marketCode,
                    operatorName: operatorKey,
                    technologies: []
                )
                for site in batch {
                    let key = site.writeSiteId
                    if seen.insert(key).inserted { merged.append(site) }
                }
            }
            if merged.isEmpty {
                let community = try await antennas.listCommunitySites(
                    bbox: box,
                    market: marketCode,
                    operatorName: nil
                )
                for site in community {
                    let key = site.writeSiteId
                    if seen.insert(key).inserted { merged.append(site) }
                }
                isCommunityFallback = !merged.isEmpty
            }
            sites = merged
            sitesMarket = marketCode
            errorMessage = nil
        } catch {
            if !error.isCancellation { errorMessage = error.userFacingMessage }
        }
    }
}

// ════════════════════════════════════════════════════════════════
// MARK: - Photo extensions
// ════════════════════════════════════════════════════════════════

extension Photo {
    /// Construit un `AntennaSite` minimal pour ouvrir la fiche depuis une photo.
    var minimalSite: AntennaSite? {
        guard let siteId else { return nil }
        return AntennaSite(
            id: siteId,
            siteId: siteId,
            latitude: latitude,
            longitude: longitude,
            operators: [self.operator].compactMap { $0 },
            technologies: [],
            bands: [],
            azimuths: [],
            sharingType: nil,
            crozonLeader: nil,
            address: siteAddress,
            height: nil,
            owner: nil
        )
    }

    func updatingLike(liked: Bool, count: Int) -> Photo {
        Photo(
            id: id, siteId: siteId, enb: enb,
            imageUrl: imageUrl, thumbnailUrl: thumbnailUrl, ogImageUrl: ogImageUrl,
            uploadedAt: uploadedAt, createdAt: createdAt,
            description: description, caption: caption,
            likes: count, likeCount: count,
            socialPostId: socialPostId, approved: approved,
            operator: self.operator, marketCode: marketCode, siteOperators: siteOperators,
            commentCount: commentCount, repostsCount: repostsCount,
            favoritesCount: favoritesCount, reactions: reactions,
            likedByCurrentUser: liked, isLikedByMe: liked,
            userReaction: userReaction,
            authorId: authorId, authorName: authorName, authorAvatar: authorAvatar,
            siteAddress: siteAddress, latitude: latitude, longitude: longitude
        )
    }

    func updatingCommentCount(count: Int) -> Photo {
        Photo(
            id: id, siteId: siteId, enb: enb,
            imageUrl: imageUrl, thumbnailUrl: thumbnailUrl, ogImageUrl: ogImageUrl,
            uploadedAt: uploadedAt, createdAt: createdAt,
            description: description, caption: caption,
            likes: likes, likeCount: likeCount,
            socialPostId: socialPostId, approved: approved,
            operator: self.operator, marketCode: marketCode, siteOperators: siteOperators,
            commentCount: count, repostsCount: repostsCount,
            favoritesCount: favoritesCount, reactions: reactions,
            likedByCurrentUser: likedByCurrentUser, isLikedByMe: isLikedByMe,
            userReaction: userReaction,
            authorId: authorId, authorName: authorName, authorAvatar: authorAvatar,
            siteAddress: siteAddress, latitude: latitude, longitude: longitude
        )
    }

    func updatingOperator(_ operatorName: String) -> Photo {
        Photo(
            id: id, siteId: siteId, enb: enb,
            imageUrl: imageUrl, thumbnailUrl: thumbnailUrl, ogImageUrl: ogImageUrl,
            uploadedAt: uploadedAt, createdAt: createdAt,
            description: description, caption: caption,
            likes: likes, likeCount: likeCount,
            socialPostId: socialPostId, approved: approved,
            operator: operatorName, marketCode: marketCode, siteOperators: siteOperators,
            commentCount: commentCount, repostsCount: repostsCount,
            favoritesCount: favoritesCount, reactions: reactions,
            likedByCurrentUser: likedByCurrentUser, isLikedByMe: isLikedByMe,
            userReaction: userReaction,
            authorId: authorId, authorName: authorName, authorAvatar: authorAvatar,
            siteAddress: siteAddress, latitude: latitude, longitude: longitude
        )
    }

    static var demoList: [Photo] {
        [
            Photo(
                id: "demo-photo-1", siteId: "PAR-001", enb: nil,
                imageUrl: nil, thumbnailUrl: nil, ogImageUrl: nil,
                uploadedAt: Date(), createdAt: Date(),
                description: "Site urbain validé par la communauté",
                caption: "Paris centre",
                likes: 12, likeCount: 12,
                socialPostId: nil, approved: true,
                operator: "Orange", marketCode: "FR", siteOperators: ["ORANGE", "SFR"],
                commentCount: 2, repostsCount: 0, favoritesCount: 4,
                reactions: [], likedByCurrentUser: false, isLikedByMe: false,
                userReaction: nil,
                authorId: "demo", authorName: "SignalQuest", authorAvatar: nil,
                siteAddress: "Paris", latitude: 48.8566, longitude: 2.3522
            ),
            Photo(
                id: "demo-photo-2", siteId: "LYO-002", enb: nil,
                imageUrl: nil, thumbnailUrl: nil, ogImageUrl: nil,
                uploadedAt: Date(), createdAt: Date(),
                description: "Photo de support antenne",
                caption: "Lyon Presqu'île",
                likes: 8, likeCount: 8,
                socialPostId: nil, approved: true,
                operator: "SFR", marketCode: "FR", siteOperators: ["SFR"],
                commentCount: 1, repostsCount: 0, favoritesCount: 2,
                reactions: [], likedByCurrentUser: false, isLikedByMe: false,
                userReaction: nil,
                authorId: "demo", authorName: "SignalQuest", authorAvatar: nil,
                siteAddress: "Lyon", latitude: 45.764, longitude: 4.8357
            ),
            Photo(
                id: "demo-photo-3", siteId: "MAR-003", enb: nil,
                imageUrl: nil, thumbnailUrl: nil, ogImageUrl: nil,
                uploadedAt: Date(), createdAt: Date(),
                description: "Antenne en toiture",
                caption: "Marseille Vieux-Port",
                likes: 5, likeCount: 5,
                socialPostId: nil, approved: true,
                operator: "Bouygues", marketCode: "FR", siteOperators: ["BOUYGUES"],
                commentCount: 0, repostsCount: 0, favoritesCount: 1,
                reactions: [], likedByCurrentUser: false, isLikedByMe: false,
                userReaction: nil,
                authorId: "demo", authorName: "SignalQuest", authorAvatar: nil,
                siteAddress: "Marseille", latitude: 43.2965, longitude: 5.3698
            )
        ]
    }
}

extension PhotoComment {
    static var demo: [PhotoComment] {
        [
            PhotoComment(
                id: "demo-comment-1", photoId: "demo-photo-1",
                userId: "demo-user", userName: "Camille",
                content: "Photo claire, site facile à reconnaître.",
                createdAt: Date(), updatedAt: nil, parentId: nil, avatarUrl: nil
            ),
            PhotoComment(
                id: "demo-comment-2", photoId: "demo-photo-1",
                userId: "demo-user-2", userName: "Thomas",
                content: "Bon angle, on voit bien les secteurs.",
                createdAt: Date(), updatedAt: nil, parentId: nil, avatarUrl: nil
            )
        ]
    }
}
