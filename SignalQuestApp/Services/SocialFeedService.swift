import CryptoKit
import os
import Foundation

/// Un envoi gardé hors ligne que le serveur n'a finalement pas pris (publication, site,
/// signalement) : le membre doit le savoir et en lire la raison, au lieu de le voir
/// disparaître. Les services n'ont pas accès à l'écran ; ils postent cet événement et
/// l'app l'affiche dans le bandeau commun (`SQInAppNotificationCenter`).
enum SQReturnedSubmission {
    static let didReturn = Notification.Name("SignalQuest.OfflineSubmissionReturned")
    private static let titleKey = "title"
    private static let bodyKey = "body"

    /// Phrase complète : un message serveur sans point final se collerait à la suite.
    static func sentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last, !".!?…".contains(last) else { return trimmed }
        return trimmed + "."
    }

    static func announce(title: String, body: String, center: NotificationCenter = .default) {
        center.post(name: didReturn, object: nil, userInfo: [titleKey: title, bodyKey: body])
    }

    static func content(from note: Notification) -> (title: String, body: String)? {
        guard let title = note.userInfo?[titleKey] as? String,
              let body = note.userInfo?[bodyKey] as? String else { return nil }
        return (title, body)
    }
}

extension DraftIdempotencyKey {
    /// À appeler dans le `catch` d'un envoi. Après un refus définitif, le serveur rejouerait la même
    /// réponse 4xx 24 h pour la même clé et le même corps : la clé est relâchée, le prochain essai
    /// en prend une neuve. Après une coupure, un 5xx, un 401, 408, 425 ou 429, elle reste (la première
    /// requête a pu aboutir). `409 IDEMPOTENCY_IN_PROGRESS` aussi : la première requête tourne encore.
    /// Renvoie vrai si la clé a été relâchée.
    @discardableResult
    mutating func release(after error: Error) -> Bool {
        guard Self.isFinalRefusal(error) else { return false }
        clear()
        return true
    }

    /// Vrai si le refus est définitif et que la clé ne doit plus servir.
    static func isFinalRefusal(_ error: Error) -> Bool {
        guard error.isPermanentRequestFailure else { return false }
        if let api = error as? APIError, case .http(409, let code, _, _, _) = api,
           code == "IDEMPOTENCY_IN_PROGRESS" { return false }
        return true
    }
}

protocol SocialFeedServicing: Sendable {
    func loadFeed(cursor: String?, hashtag: String?, tab: FeedTab?) async throws -> SocialFeedPage
    /// Les posts seuls : la page suivante, la revérification du flux et le fil d'un
    /// hashtag jetaient stories, tendances et suggestions (audit perf, E2).
    func loadFeedItems(cursor: String?, hashtag: String?, tab: FeedTab?) async throws -> SocialFeedPage
    /// Mêmes lectures avec le point de l'onglet « Autour » (`tab.needsPosition`).
    func loadFeed(cursor: String?, hashtag: String?, tab: FeedTab?, near: FeedNearPoint?) async throws -> SocialFeedPage
    func loadFeedItems(cursor: String?, hashtag: String?, tab: FeedTab?, near: FeedNearPoint?) async throws -> SocialFeedPage
    /// Mêmes lectures avec le tri choisi pour l'onglet (Fil Communauté, C8).
    func loadFeed(cursor: String?, hashtag: String?, tab: FeedTab?, near: FeedNearPoint?, sort: FeedSortChoice?) async throws -> SocialFeedPage
    func loadFeedItems(cursor: String?, hashtag: String?, tab: FeedTab?, near: FeedNearPoint?, sort: FeedSortChoice?) async throws -> SocialFeedPage
    /// Préférence `feedSort` du compte (`GET /api/user/preferences`), choix explicites et défauts.
    func feedSortPreference() async throws -> [FeedTab: FeedSortChoice]
    /// Enregistre le tri d'un onglet (`PATCH /api/user/preferences`) ; renvoie la préférence servie.
    func setFeedSort(_ sort: FeedSortChoice, for tab: FeedTab) async throws -> [FeedTab: FeedSortChoice]
    /// Récupère un post unique (deep-link / notification) par son identifiant.
    func post(id: String) async throws -> UnifiedSocialFeedItem?
    /// Détail d'un test d'expérience (`GET /api/experience-tests/{id}`), nil si
    /// le serveur ne le montre pas à ce lecteur (404).
    func experienceTest(id: String) async throws -> ExperienceTestDetail?
    func createPost(
        text: String,
        visibility: String,
        attachments: [CreatePostAttachment],
        targetType: String?,
        targetId: String?,
        extraMetadata: [String: JSONValue]?,
        poll: CreatePostPoll?
    ) async throws -> UnifiedSocialFeedItem?
    func uploadImage(data: Data, mimeType: String) async throws -> CreatePostAttachment
    /// `locationPrecision` : lieu montré aux autres, `city` ou `none` (contrat
    /// social-post-author-options §B-2) ; nil laisse le serveur appliquer son défaut.
    func publishPost(
        text: String,
        visibility: String,
        imageData: Data?,
        imageMimeType: String,
        targetType: String?,
        targetId: String?,
        extraMetadata: [String: JSONValue]?,
        poll: CreatePostPoll?,
        locationPrecision: String?
    ) async throws -> UnifiedSocialFeedItem?
    /// Citation (social-quotes r3 §A-1) : la même publication, avec `quotedPostId`, par la même file.
    func publishPost(
        text: String,
        visibility: String,
        imageData: Data?,
        imageMimeType: String,
        poll: CreatePostPoll?,
        locationPrecision: String?,
        quotedPostId: String
    ) async throws -> UnifiedSocialFeedItem?
    /// Note vocale (m4a, 60 s au plus) : le fichier reste dans la file d'envoi avec la publication,
    /// part sur /api/social/uploads/audio puis est joint en `audio` avec sa durée.
    func publishPost(
        text: String,
        visibility: String,
        imageData: Data?,
        imageMimeType: String,
        targetType: String?,
        targetId: String?,
        extraMetadata: [String: JSONValue]?,
        voiceNote: SocialVoiceNoteDraft,
        poll: CreatePostPoll?,
        locationPrecision: String?
    ) async throws -> UnifiedSocialFeedItem?
    func retryPendingPosts() async
    func react(postId: String, emoji: String) async throws -> ReactionResponse
    func favorite(postId: String) async throws -> ReactionResponse
    func repost(postId: String) async throws -> ReactionResponse
    func muteNotifications(postId: String) async throws -> SuccessResponse
    /// Édite un post dont on est l'auteur. Le serveur vérifie la propriété et
    /// répond 403 sinon — on ne s'appuie donc pas sur le seul masquage de l'UI.
    func editPost(postId: String, text: String, visibility: String?) async throws -> UnifiedSocialFeedItem?
    /// Change seulement la visibilité : seul champ qu'un post automatique accepte (#694).
    func setVisibility(postId: String, visibility: String) async throws -> UnifiedSocialFeedItem?
    /// Lieu montré aux autres en haut du post, `city` ou `none` (contrat
    /// social-post-author-options §B-2) ; accepté aussi sur un post automatique.
    func setLocationPrecision(postId: String, precision: String) async throws
    /// Suppression définitive. Irréversible côté serveur.
    func deletePost(postId: String) async throws
    /// Épingle ou détache un post sur son profil. Le serveur ne garde qu'un seul
    /// post épinglé par auteur : épingler ailleurs détache automatiquement.
    func setPinned(postId: String, pinned: Bool) async throws
    /// Vote (ou retire son vote) sur le sondage d'une publication.
    /// `optionId == nil` retire tous les votes de l'utilisateur.
    func votePoll(postId: String, optionId: String?, removing: Bool) async throws -> FeedPoll?
    /// Hashtags suivis par l'utilisateur.
    func followedHashtags() async throws -> [FollowedHashtag]
    /// Suit ou arrête de suivre un hashtag.
    func setHashtagFollowed(_ tag: String, following: Bool) async throws
    /// Inventaire des masquages (hashtags + mots) en un appel.
    func mutes() async throws -> SocialMutes
    /// Masque ou démasque un hashtag.
    func setHashtagMuted(_ tag: String, muted: Bool) async throws
    /// Masque ou démasque un mot-clé.
    func setWordMuted(_ pattern: String, muted: Bool) async throws
    /// Exploration unifiée : publications, personnes et hashtags en UN appel.
    /// iOS n'interrogeait que les utilisateurs, et la recherche de publications
    /// n'existait pas.
    func explore(query: String?) async throws -> SocialExploreResult
    /// Publications par pertinence (GET /api/social/search) : plein texte en français, publiques
    /// seulement, 50 au plus ; un aperçu par publication.
    func searchPosts(query: String, limit: Int) async throws -> [SocialSearchHit]
    /// Bilan hebdomadaire de l'utilisateur (mis en cache 5 min côté serveur).
    func weeklyRecap() async throws -> WeeklyRecapStats?
    /// Publie le bilan sous forme de story. Idempotent sur la semaine : le
    /// serveur renvoie la story existante plutôt que d'en créer une seconde.
    func publishWeeklyRecap() async throws -> WeeklyRecapPublishResponse
    /// Partage un post vers une conversation. Renvoie l'id du message créé (pour
    /// permettre l'annulation), ou nil si le backend ne l'a pas fourni.
    func share(postId: String, conversationId: String) async throws -> String?

    // MARK: Réseau social (profils, follow, exploration)

    func userProfile(userId: String) async throws -> SocialUserProfile
    /// La route backend est un toggle unique (POST /api/social/follows/[userId]) :
    /// le même appel suit ou désabonne selon l'état courant.
    func toggleFollow(userId: String) async throws -> SocialFollowResult
    func setPostNotifications(userId: String, level: PostNotificationLevel) async throws -> PostNotificationLevel
    /// Une page des abonnés ou des abonnements d'un membre. `cursor` est le
    /// `nextCursor` de la page précédente, renvoyé tel quel (nil pour la première).
    /// Refus : 403 PROFILE_PRIVATE, 403 FOLLOW_LISTS_HIDDEN, 403 FORBIDDEN, 404.
    func followList(_ kind: SocialFollowListKind, userId: String, cursor: String?, limit: Int) async throws -> SocialFollowPage
    /// Posts d'un utilisateur. `mine` bascule sur filter=mine (pagination native) ;
    /// sinon le flux public est balayé côté client (pas de route auteur backend).
    func userPosts(userId: String, cursor: String?, mine: Bool) async throws -> SocialFeedPage
    func trendingHashtags() async throws -> [TrendingHashtag]
    /// Accueil : les derniers posts de « Pour toi » et les tendances, en une requête.
    func homePreview(limit: Int) async throws -> SocialFeedPage
    func suggestedUsers() async throws -> [SocialFeedAuthor]
    func searchUsers(query: String, limit: Int) async throws -> [SocialUserSearchResult]
    /// Membres à mentionner (contrat social-hashtag-mention-search §B, servi le 29/11) :
    /// début de nom d'abord, puis amis, puis suivis ; jamais un bloqué ni un membre sans pseudo.
    func searchMentionCandidates(query: String, limit: Int) async throws -> [SocialUserSearchResult]
    /// Hashtags par préfixe (même contrat, §A) : posts publics seulement, tendance d'abord.
    func searchHashtags(query: String, limit: Int) async throws -> [HashtagSearchResult]
    /// Dernier speedtest sauvegardé côté backend (pour l'attacher à un post).
    func myLatestSpeedtest() async throws -> SocialShareableSpeedtest?
    /// Derniers speedtests du compte, tous appareils confondus (onglet Tester).
    func mySpeedtests(limit: Int) async throws -> [SocialShareableSpeedtest]
    /// Une page des speedtests du compte, et s'il en reste après.
    func mySpeedtests(page: Int, limit: Int) async throws -> (tests: [SocialShareableSpeedtest], hasMore: Bool)
    /// Pouls réseau autour d'une position : `GET /api/social/network-pulse`.
    /// `radiusMeters` optionnel (défaut backend 3 km si nil/≤0).
    func networkPulse(latitude: Double, longitude: Double, radiusMeters: Int?) async throws -> NetworkPulse
    /// Derniers speedtests communautaires HORODATÉS dans un rayon, triés par date
    /// (décroissante) côté serveur : `GET /api/social/nearby-speedtests`.
    func nearbyRecentSpeedtests(latitude: Double, longitude: Double, radiusMeters: Int, limit: Int) async throws -> [AndroidSpeedtestMarker]
}

extension SocialFeedServicing {
    /// Démo et doublures de test : pas de recherche classée, Explorer garde sa recherche.
    func searchPosts(query: String, limit: Int) async throws -> [SocialSearchHit] {
        throw CancellationError()
    }

    func loadFeedItems(cursor: String?, hashtag: String?, tab: FeedTab?) async throws -> SocialFeedPage {
        try await loadFeed(cursor: cursor, hashtag: hashtag, tab: tab)
    }

    /// Un service sans position (démo, doublures de test) lit l'onglet sans point.
    func loadFeed(cursor: String?, hashtag: String?, tab: FeedTab?, near: FeedNearPoint?) async throws -> SocialFeedPage {
        try await loadFeed(cursor: cursor, hashtag: hashtag, tab: tab)
    }

    func loadFeedItems(cursor: String?, hashtag: String?, tab: FeedTab?, near: FeedNearPoint?) async throws -> SocialFeedPage {
        try await loadFeedItems(cursor: cursor, hashtag: hashtag, tab: tab)
    }

    /// Un service sans tri (démo, doublures de test) lit l'onglet dans son ordre par défaut.
    func loadFeed(cursor: String?, hashtag: String?, tab: FeedTab?, near: FeedNearPoint?, sort: FeedSortChoice?) async throws -> SocialFeedPage {
        try await loadFeed(cursor: cursor, hashtag: hashtag, tab: tab, near: near)
    }

    func loadFeedItems(cursor: String?, hashtag: String?, tab: FeedTab?, near: FeedNearPoint?, sort: FeedSortChoice?) async throws -> SocialFeedPage {
        try await loadFeedItems(cursor: cursor, hashtag: hashtag, tab: tab, near: near)
    }

    func feedSortPreference() async throws -> [FeedTab: FeedSortChoice] { [:] }

    func setFeedSort(_ sort: FeedSortChoice, for tab: FeedTab) async throws -> [FeedTab: FeedSortChoice] { [tab: sort] }

    func retryPendingPosts() async {}

    func homePreview(limit: Int) async throws -> SocialFeedPage {
        try await loadFeedItems(cursor: nil, hashtag: nil, tab: .forYou)
    }

    func experienceTest(id: String) async throws -> ExperienceTestDetail? { nil }

    /// Démo et doublures de test : pas de citation.
    func publishPost(
        text: String, visibility: String, imageData: Data?, imageMimeType: String,
        poll: CreatePostPoll?, locationPrecision: String?, quotedPostId: String
    ) async throws -> UnifiedSocialFeedItem? {
        throw CancellationError()
    }

    /// Démo et doublures de test : pas de note vocale.
    func publishPost(
        text: String, visibility: String, imageData: Data?, imageMimeType: String,
        targetType: String?, targetId: String?, extraMetadata: [String: JSONValue]?,
        voiceNote: SocialVoiceNoteDraft, poll: CreatePostPoll?, locationPrecision: String?
    ) async throws -> UnifiedSocialFeedItem? {
        throw CancellationError()
    }

    /// Sans choix de lieu : le serveur applique son défaut.
    func publishPost(
        text: String,
        visibility: String,
        imageData: Data?,
        imageMimeType: String,
        targetType: String?,
        targetId: String?,
        extraMetadata: [String: JSONValue]?,
        poll: CreatePostPoll?
    ) async throws -> UnifiedSocialFeedItem? {
        try await publishPost(text: text, visibility: visibility, imageData: imageData, imageMimeType: imageMimeType,
                              targetType: targetType, targetId: targetId, extraMetadata: extraMetadata,
                              poll: poll, locationPrecision: nil)
    }

    func publishPost(
        text: String,
        visibility: String,
        imageData: Data?,
        imageMimeType: String,
        targetType: String?,
        targetId: String?,
        extraMetadata: [String: JSONValue]?,
        poll: CreatePostPoll?,
        locationPrecision: String?
    ) async throws -> UnifiedSocialFeedItem? {
        var attachments: [CreatePostAttachment] = []
        if let imageData {
            attachments.append(try await uploadImage(data: imageData, mimeType: imageMimeType))
        }
        return try await createPost(
            text: text,
            visibility: visibility,
            attachments: attachments,
            targetType: targetType,
            targetId: targetId,
            extraMetadata: extraMetadata,
            poll: poll
        )
    }

    /// Surcharge de compatibilité — post simple sans cible télécom.
    func createPost(
        text: String,
        visibility: String,
        attachments: [CreatePostAttachment]
    ) async throws -> UnifiedSocialFeedItem? {
        try await createPost(
            text: text,
            visibility: visibility,
            attachments: attachments,
            targetType: nil,
            targetId: nil,
            extraMetadata: nil,
            poll: nil
        )
    }
}

/// Réponse de `POST /api/social/posts/{id}/share` : `{ message: { id, … } }`.
/// On n'a besoin que de l'id du message créé (pour l'annulation).
struct SharePostResponse: Decodable {
    let messageId: String?

    private enum RootKeys: String, CodingKey { case message }
    private enum MessageKeys: String, CodingKey { case id }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: RootKeys.self)
        let message = try? root.nestedContainer(keyedBy: MessageKeys.self, forKey: .message)
        messageId = try? message?.decode(String.self, forKey: .id)
    }
}

/// Audit IOS-054 : suivre est une bascule côté serveur. Un profil ouvert pendant un suivi
/// lancé ailleurs (Explorer) lisait l'état d'avant et montrait « Suivre » : un appui
/// désabonnait. Les bascules d'un même membre partent l'une après l'autre, et la lecture
/// de son profil attend celle en cours.
final class FollowToggleQueue: Sendable {
    private let toggles = OSAllocatedUnfairLock<[String: Task<SocialFollowResult, Error>]>(initialState: [:])

    func run(userId: String, _ operation: @escaping @Sendable () async throws -> SocialFollowResult) async throws -> SocialFollowResult {
        let task: Task<SocialFollowResult, Error> = toggles.withLock { toggles in
            let previous = toggles[userId]
            let next = Task {
                _ = try? await previous?.value
                return try await operation()
            }
            toggles[userId] = next
            return next
        }
        defer { toggles.withLock { if $0[userId] == task { $0[userId] = nil } } }
        return try await task.value
    }

    func waitForPending(userId: String) async {
        if let pending = toggles.withLock({ $0[userId] }) { _ = try? await pending.value }
    }
}

final class SocialFeedService: SocialFeedServicing {
    private let api: APIClient
    private let postOutbox: SocialPostOutboxStore

    init(api: APIClient, postOutbox: SocialPostOutboxStore = SocialPostOutboxStore()) {
        self.api = api
        self.postOutbox = postOutbox
    }

    /// Le feed unifié renvoie des ids préfixés ("post-…") alors que les routes
    /// d'action (/api/social/posts/[id]/…) attendent l'id brut.
    private func normalizedPostId(_ raw: String) -> String {
        raw.hasPrefix("post-") ? String(raw.dropFirst("post-".count)) : raw
    }

    /// `tab` porte le couple filtre/classement. Les valeurs par défaut
    /// reproduisent exactement l'ancien comportement (`all` + `smart`), pour que
    /// les appelants non migrés soient inchangés.
    func loadFeed(
        cursor: String? = nil,
        hashtag: String? = nil,
        tab: FeedTab? = nil
    ) async throws -> SocialFeedPage {
        try await feed(cursor: cursor, hashtag: hashtag, tab: tab, include: "items,stories,trends,suggestions")
    }

    func loadFeedItems(cursor: String?, hashtag: String?, tab: FeedTab?) async throws -> SocialFeedPage {
        try await feed(cursor: cursor, hashtag: hashtag, tab: tab, include: "items")
    }

    func loadFeed(cursor: String?, hashtag: String?, tab: FeedTab?, near: FeedNearPoint?) async throws -> SocialFeedPage {
        try await feed(cursor: cursor, hashtag: hashtag, tab: tab, near: near, include: "items,stories,trends,suggestions")
    }

    func loadFeedItems(cursor: String?, hashtag: String?, tab: FeedTab?, near: FeedNearPoint?) async throws -> SocialFeedPage {
        try await feed(cursor: cursor, hashtag: hashtag, tab: tab, near: near, include: "items")
    }

    func loadFeed(cursor: String?, hashtag: String?, tab: FeedTab?, near: FeedNearPoint?, sort: FeedSortChoice?) async throws -> SocialFeedPage {
        try await feed(cursor: cursor, hashtag: hashtag, tab: tab, near: near, sort: sort, include: "items,stories,trends,suggestions")
    }

    func loadFeedItems(cursor: String?, hashtag: String?, tab: FeedTab?, near: FeedNearPoint?, sort: FeedSortChoice?) async throws -> SocialFeedPage {
        try await feed(cursor: cursor, hashtag: hashtag, tab: tab, near: near, sort: sort, include: "items")
    }

    private struct FeedSortPreferences: Decodable { let feedSort: [String: String]? }
    private struct FeedSortPatch: Encodable { let feedSort: [String: String] }

    func feedSortPreference() async throws -> [FeedTab: FeedSortChoice] {
        let response = try await api.request(APIEndpoint(path: "/api/user/preferences"), as: FeedSortPreferences.self)
        return FeedTab.sortPreference(from: response.feedSort)
    }

    func setFeedSort(_ sort: FeedSortChoice, for tab: FeedTab) async throws -> [FeedTab: FeedSortChoice] {
        guard let key = tab.sortKey else { return [:] }
        let response: FeedSortPreferences = try await api.requestJSON(
            "/api/user/preferences", method: .patch, body: FeedSortPatch(feedSort: [key: sort.rawValue])
        )
        return FeedTab.sortPreference(from: response.feedSort)
    }

    private func feed(cursor: String?, hashtag: String?, tab: FeedTab?, near: FeedNearPoint? = nil,
                      sort: FeedSortChoice? = nil, include: String) async throws -> SocialFeedPage {
        // Enregistrés : la route des favoris, le dernier enregistré en tête, comme Android
        // (choix d'Alexandre du 01/12) ; `filter=saved` suivait la date des publications.
        if tab == .saved, hashtag?.isEmpty ?? true {
            var favorites = [URLQueryItem(name: "limit", value: "20")]
            if let cursor { favorites.append(URLQueryItem(name: "cursor", value: cursor)) }
            return try await api.request(
                APIEndpoint(path: "/api/social/favorites", query: favorites, responseDeadline: .seconds(30)),
                as: SocialFeedPage.self
            )
        }
        var query = [
            URLQueryItem(name: "limit", value: "20"),
            URLQueryItem(name: "filter", value: tab?.filter ?? "all"),
            URLQueryItem(name: "ranking", value: tab?.ranking(for: sort) ?? "smart"),
            URLQueryItem(name: "include", value: include)
        ]
        // Contrat B3 v1.1 : la fenêtre de Pertinence, seulement pour le fil qui a choisi son tri
        // (sa pastille détecte en `latest`), à chaque page. L'accueil et le profil ne l'envoient pas.
        if let sort, tab?.sendsRankWindow(for: sort) == true { query.append(URLQueryItem(name: "rankWindow", value: "1")) }
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        if let hashtag, !hashtag.isEmpty { query.append(URLQueryItem(name: "hashtag", value: hashtag)) }
        if tab?.needsPosition == true, let near { query += near.queryItems }
        if Self.servesReposts(tab: tab, hashtag: hashtag) { query.append(URLQueryItem(name: "reposts", value: "1")) }
        return try await api.request(APIEndpoint(path: "/api/social/feed", query: query, responseDeadline: .seconds(30)), as: SocialFeedPage.self)
    }

    /// social-quotes r3 §B-1 et §B-3 : les repartages ne sont demandés que pour Pour toi et Suivis
    /// (et le profil d'un membre) ; jamais Autour, Photos ni un hashtag, ni l'accueil.
    nonisolated static func servesReposts(tab: FeedTab?, hashtag: String?) -> Bool {
        guard hashtag?.isEmpty ?? true else { return false }
        return tab == .forYou || tab == .following
    }

    func post(id: String) async throws -> UnifiedSocialFeedItem? {
        struct SinglePostResponse: Decodable { let item: UnifiedSocialFeedItem? }
        let response: SinglePostResponse = try await api.request(
            APIEndpoint(path: "/api/social/posts/\(normalizedPostId(id))"),
            as: SinglePostResponse.self
        )
        return response.item
    }

    func experienceTest(id: String) async throws -> ExperienceTestDetail? {
        struct Response: Decodable { let experienceTest: ExperienceTestDetail? }
        do {
            let response: Response = try await api.request(
                APIEndpoint(path: "/api/experience-tests/\(id)"),
                as: Response.self
            )
            return response.experienceTest
        } catch let error as APIError {
            if case .http(404, _, _, _, _) = error { return nil }
            throw error
        }
    }

    func createPost(
        text: String,
        visibility: String,
        attachments: [CreatePostAttachment],
        targetType: String?,
        targetId: String?,
        extraMetadata: [String: JSONValue]?,
        poll: CreatePostPoll? = nil
    ) async throws -> UnifiedSocialFeedItem? {
        var metadata: [String: JSONValue] = ["platform": .string("ios")]
        if let extraMetadata {
            for (key, value) in extraMetadata { metadata[key] = value }
        }
        let request = CreatePostRequest(
            text: text,
            visibility: visibility,
            targetType: targetType,
            targetId: targetId,
            placeLabel: nil,
            latitude: nil,
            longitude: nil,
            metadata: metadata,
            attachments: attachments.isEmpty ? nil : attachments,
            attachRadio: false,
            poll: poll
        )
        let response: CreatePostResponse = try await api.requestJSON("/api/social/v2/posts", body: request)
        return response.post
    }

    func uploadImage(data: Data, mimeType _: String = "image/jpeg") async throws -> CreatePostAttachment {
        guard let sanitized = await Task.detached(priority: .userInitiated, operation: {
            SocialImagePrivacy.sanitizedJPEG(from: data, maxSide: 1600, quality: 0.84)
        }).value else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let response: SocialUploadResponse = try await api.uploadMultipart(
            path: "/api/social/uploads",
            fields: ["platform": "ios"],
            fileField: "file",
            fileName: "signalquest-social-\(UUID().uuidString).jpg",
            mimeType: "image/jpeg",
            data: sanitized,
            as: SocialUploadResponse.self
        )
        return response.upload
    }

    func publishPost(
        text: String,
        visibility: String,
        imageData: Data?,
        imageMimeType: String,
        targetType: String?,
        targetId: String?,
        extraMetadata: [String: JSONValue]?,
        poll: CreatePostPoll?,
        locationPrecision: String?
    ) async throws -> UnifiedSocialFeedItem? {
        try await publish(text: text, visibility: visibility, imageData: imageData, imageMimeType: imageMimeType,
                          targetType: targetType, targetId: targetId, extraMetadata: extraMetadata, poll: poll,
                          locationPrecision: locationPrecision, quotedPostId: nil)
    }

    func publishPost(
        text: String, visibility: String, imageData: Data?, imageMimeType: String,
        poll: CreatePostPoll?, locationPrecision: String?, quotedPostId: String
    ) async throws -> UnifiedSocialFeedItem? {
        try await publish(text: text, visibility: visibility, imageData: imageData, imageMimeType: imageMimeType,
                          targetType: nil, targetId: nil, extraMetadata: nil, poll: poll,
                          locationPrecision: locationPrecision, quotedPostId: quotedPostId)
    }

    func publishPost(
        text: String, visibility: String, imageData: Data?, imageMimeType: String,
        targetType: String?, targetId: String?, extraMetadata: [String: JSONValue]?,
        voiceNote: SocialVoiceNoteDraft, poll: CreatePostPoll?, locationPrecision: String?
    ) async throws -> UnifiedSocialFeedItem? {
        try await publish(text: text, visibility: visibility, imageData: imageData, imageMimeType: imageMimeType,
                          targetType: targetType, targetId: targetId, extraMetadata: extraMetadata, poll: poll,
                          locationPrecision: locationPrecision, quotedPostId: nil, voiceNote: voiceNote)
    }

    /// Une publication, citation (`quotedPostId`) et note vocale comprises, gardée dans la file
    /// d'envoi jusqu'à l'accusé.
    private func publish(
        text: String,
        visibility: String,
        imageData: Data?,
        imageMimeType: String,
        targetType: String?,
        targetId: String?,
        extraMetadata: [String: JSONValue]?,
        poll: CreatePostPoll?,
        locationPrecision: String?,
        quotedPostId: String?,
        voiceNote: SocialVoiceNoteDraft? = nil
    ) async throws -> UnifiedSocialFeedItem? {
        guard let session = LocalAccountScope.sessionSnapshot() else {
            throw CancellationError()
        }
        // La photo est ré-encodée AVANT la mise en file : l'image gardée sur
        // disque, son empreinte et l'envoi portent déjà sur la version réduite
        // et sans métadonnées (même contrat que `uploadImage` et les stories).
        var imageData = imageData
        var imageMimeType = imageMimeType
        if let original = imageData {
            guard let sanitized = await Self.sanitizedImageForPublication(original) else {
                throw SocialPostOutboxError.imageUnreadable
            }
            imageData = sanitized
            imageMimeType = "image/jpeg"
        }
        let imageSha256 = imageData.map(Self.sha256Hex)
        if let voiceNote, voiceNote.data.count > SocialPostOutboxStore.maximumAudioBytes {
            throw SocialPostOutboxError.audioTooLarge
        }
        let audioSha256 = voiceNote.map { Self.sha256Hex($0.data) }
        // SOC-02 : un second appui sur « Publier » après un échec créait un
        // second envoi, et le premier repartait plus tard tout seul : doublon.
        // Si le même contenu attend déjà dans la file, on le renvoie avec son
        // identifiant d'origine, que le serveur dédoublonne (clé d'idempotence).
        if let existing = try? await postOutbox.pending(session: session).first(where: { staged in
            staged.request.text == text
                && staged.request.visibility == visibility
                && staged.request.targetType == targetType
                && staged.request.targetId == targetId
                && staged.request.poll == poll
                && staged.request.locationPrecision == locationPrecision
                && staged.request.quotedPostId == quotedPostId
                && staged.imageSha256 == imageSha256
                && staged.audioSha256 == audioSha256
        }) {
            return try await submitPreparedPost(existing, session: session)
        }
        let requestId = "post:\(UUID().uuidString.lowercased())"
        var metadata: [String: JSONValue] = ["platform": .string("ios")]
        if let extraMetadata {
            for (key, value) in extraMetadata { metadata[key] = value }
        }
        let request = CreatePostRequest(
            text: text,
            visibility: visibility,
            targetType: targetType,
            targetId: targetId,
            placeLabel: nil,
            latitude: nil,
            longitude: nil,
            metadata: metadata,
            attachments: nil,
            attachRadio: false,
            poll: poll,
            clientRequestId: requestId,
            locationPrecision: locationPrecision,
            quotedPostId: quotedPostId
        )
        let record = SocialPostOutboxRecord(
            ownerScopeId: session.ownerScopeId,
            sessionId: session.sessionId,
            clientRequestId: requestId,
            request: request,
            imageMimeType: imageData == nil ? nil : imageMimeType,
            imageSha256: imageSha256,
            uploadedAttachment: nil,
            createdAt: Date(),
            audioSha256: audioSha256,
            audioDurationMs: voiceNote?.durationMs
        )
        try await postOutbox.stage(record, imageData: imageData, audioData: voiceNote?.data, session: session)
        return try await submitPreparedPost(record, session: session)
    }

    /// JPEG réduit à 1600 px, orientation rendue dans les pixels et sans EXIF/GPS,
    /// calculé hors du main thread ; nil si les octets ne sont pas une image.
    static func sanitizedImageForPublication(_ data: Data) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            SocialImagePrivacy.sanitizedJPEG(from: data, maxSide: 1600, quality: 0.84)
        }.value
    }

    /// Au-delà, un envoi resté en attente n'est plus d'actualité : le publier des
    /// jours plus tard surprendrait l'auteur, qui l'a peut-être abandonné (SOC-02).
    static let pendingPostLifetime: TimeInterval = 7 * 24 * 3600

    /// Une seule reprise à la fois. Au lancement, l'app et le fil la demandent en même
    /// temps : deux reprises envoyaient la même publication deux fois, et celle qui
    /// perdait (refusée) la retirait de la file, même si l'autre échouait ensuite.
    private let pendingRetry = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

    func retryPendingPosts() async {
        let task: Task<Void, Never> = pendingRetry.withLock { running in
            if let running { return running }
            let next = Task { [weak self] in
                guard let self else { return }
                await self.drainPendingPosts()
            }
            running = next
            return next
        }
        await task.value
        pendingRetry.withLock { running in
            if running == task { running = nil }
        }
    }

    private func drainPendingPosts() async {
        guard let session = LocalAccountScope.sessionSnapshot(), session.isCurrent else { return }
        guard let records = try? await postOutbox.pending(session: session) else { return }
        for record in records {
            guard session.isCurrent else { return }
            if Date().timeIntervalSince(record.createdAt) > Self.pendingPostLifetime {
                returnToDraft(record, reason: String(localized: "Elle attendait le réseau depuis plus de 7 jours : elle n’a pas été envoyée."))
                try? await postOutbox.acknowledge(session: session, clientRequestId: record.clientRequestId)
                continue
            }
            do {
                _ = try await submitPreparedPost(record, session: session)
            } catch where DraftIdempotencyKey.isFinalRefusal(error) {
                // Déjà retiré de la file par `submitPreparedPost` : on passe au
                // suivant au lieu de bloquer toute la file derrière un refus.
                // Le texte revient dans le brouillon et le membre en lit la raison.
                returnToDraft(record, reason: error.userFacingMessage)
                continue
            } catch {
                // Réseau ou serveur indisponible : les suivants échoueraient aussi.
                return
            }
        }
    }

    /// Publication gardée hors ligne puis abandonnée : son texte revient dans le brouillon du
    /// composeur (sans écraser celui qui s'y trouve) et le membre est prévenu avec la raison.
    /// Ce qui l'accompagnait (photo, note vocale, sondage, speedtest, citation) ne revient pas :
    /// le brouillon ne garde que le texte.
    private func returnToDraft(_ record: SocialPostOutboxRecord, reason: String) {
        // Le texte de repli d'une publication sans texte n'est pas celui du membre : on ne le rend pas.
        let wroteText = !ComposerViewModel.isFallbackBody(record.request.text, poll: record.request.poll)
        let restored = wroteText && ComposerViewModel.restoreDraft(
            text: record.request.text, visibility: record.request.visibility, ownerScopeId: record.ownerScopeId
        )
        let request = record.request
        let hadMore = record.imageSha256 != nil || record.audioSha256 != nil || request.poll != nil
            || request.targetId != nil || request.quotedPostId != nil
        var body = SQReturnedSubmission.sentence(reason)
        if restored {
            body += " " + (hadMore
                ? String(localized: "Ton texte est dans ton brouillon, mais pas ce qui l’accompagnait.")
                : String(localized: "Ton texte est dans ton brouillon."))
        } else if hadMore {
            body += " " + String(localized: "Son contenu n’a pas été gardé.")
        }
        ComposerViewModel.announceReturn(reason: body, ownerScopeId: record.ownerScopeId)
        SQReturnedSubmission.announce(title: String(localized: "Publication non envoyée"), body: body)
    }

    private func submitPreparedPost(
        _ staged: SocialPostOutboxRecord,
        session: LocalAccountSession
    ) async throws -> UnifiedSocialFeedItem? {
        guard session.isCurrent,
              staged.ownerScopeId == session.ownerScopeId,
              staged.sessionId == session.sessionId else {
            throw CancellationError()
        }
        do {
            return try await sendPreparedPost(staged, session: session)
        } catch where DraftIdempotencyKey.isFinalRefusal(error) {
            // Refus définitif, avant ou pendant la création (e-mail non vérifié,
            // image refusée, contenu invalide…) : le texte reste dans le
            // brouillon du composer. Garder l'envoi en file le rejouerait sans
            // geste explicite, puis un second tap sur Publier ferait un doublon ;
            // et il bloquerait les envois suivants (SOC-02).
            try? await postOutbox.acknowledge(
                session: session,
                clientRequestId: staged.clientRequestId
            )
            SQDiagnostics.record(error, area: .postOutbox)
            throw error
        }
    }

    private func sendPreparedPost(
        _ staged: SocialPostOutboxRecord,
        session: LocalAccountSession
    ) async throws -> UnifiedSocialFeedItem? {
        var record = try await postOutbox.record(
            session: session,
            clientRequestId: staged.clientRequestId
        ) ?? staged
        var attachment = record.uploadedAttachment
        if attachment == nil, record.imageSha256 != nil {
            let source = try await postOutbox.imageData(record, session: session)
            let response: SocialUploadResponse = try await api.uploadMultipart(
                path: "/api/social/uploads",
                fields: [
                    "platform": "ios",
                    "clientRequestId": record.clientRequestId,
                    "attachmentSlot": "image-0",
                ],
                fileField: "file",
                fileName: "signalquest-social-\(record.clientRequestId).jpg",
                mimeType: record.imageMimeType ?? "image/jpeg",
                data: source,
                as: SocialUploadResponse.self
            )
            attachment = response.upload
            try await postOutbox.markUploaded(
                session: session,
                clientRequestId: record.clientRequestId,
                attachment: response.upload
            )
            // Copie complète : reconstruire champ par champ perdait ce qui n'était pas recopié (IOS-106).
            record = record.with(uploadedAttachment: response.upload)
        }
        var audio = record.uploadedAudio
        if audio == nil, record.audioSha256 != nil {
            let source = try await postOutbox.audioData(record, session: session)
            let durationMs = record.audioDurationMs ?? 0
            let response: SocialAudioUploadResponse = try await api.uploadMultipart(
                path: "/api/social/uploads/audio",
                fields: ["durationMs": String(durationMs)],
                fileField: "file",
                fileName: "signalquest-voice-\(record.clientRequestId).m4a",
                mimeType: "audio/mp4",
                data: source,
                as: SocialAudioUploadResponse.self
            )
            let uploaded = try response.attachment(fallbackDurationMs: durationMs)
            try await postOutbox.markUploadedAudio(
                session: session,
                clientRequestId: record.clientRequestId,
                attachment: uploaded
            )
            audio = uploaded
            record = record.with(uploadedAudio: uploaded)
        }
        let attachments = [attachment, audio].compactMap { $0 }
        let request = CreatePostRequest(
            text: record.request.text,
            visibility: record.request.visibility,
            targetType: record.request.targetType,
            targetId: record.request.targetId,
            placeLabel: record.request.placeLabel,
            latitude: record.request.latitude,
            longitude: record.request.longitude,
            metadata: record.request.metadata,
            attachments: attachments.isEmpty ? nil : attachments,
            attachRadio: record.request.attachRadio,
            poll: record.request.poll,
            clientRequestId: record.clientRequestId,
            // IOS-106 : sans eux, une citation partait en post ordinaire et « Sans lieu » restait
            // sans effet (le serveur appliquait son défaut, la commune).
            locationPrecision: record.request.locationPrecision,
            quotedPostId: record.request.quotedPostId
        )
        let response: CreatePostResponse = try await api.requestJSON(
            "/api/social/v2/posts",
            body: request,
            idempotencyKey: record.clientRequestId
        )
        try await postOutbox.acknowledge(
            session: session,
            clientRequestId: record.clientRequestId
        )
        return response.post
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func react(postId: String, emoji: String = "❤️") async throws -> ReactionResponse {
        try await api.requestJSON("/api/social/posts/\(normalizedPostId(postId))/reactions", body: ["emoji": emoji])
    }

    func favorite(postId: String) async throws -> ReactionResponse {
        try await api.request(APIEndpoint(path: "/api/social/posts/\(normalizedPostId(postId))/favorite", method: .post), as: ReactionResponse.self)
    }

    func repost(postId: String) async throws -> ReactionResponse {
        try await api.request(APIEndpoint(path: "/api/social/posts/\(normalizedPostId(postId))/repost", method: .post), as: ReactionResponse.self)
    }

    func muteNotifications(postId: String) async throws -> SuccessResponse {
        try await api.request(APIEndpoint(path: "/api/social/posts/\(normalizedPostId(postId))/notifications", method: .post), as: SuccessResponse.self)
    }

    func editPost(postId: String, text: String, visibility: String?) async throws -> UnifiedSocialFeedItem? {
        // Le schéma backend est `.strict()` : n'envoyer QUE les champs modifiés.
        // Une clé inconnue ferait échouer tout le patch en 400.
        struct Patch: Encodable {
            let text: String
            let visibility: String?
        }
        struct Response: Decodable { let item: UnifiedSocialFeedItem? }
        let body = try JSONEncoder.signalQuest.encode(Patch(text: text, visibility: visibility))
        let response: Response = try await api.request(
            APIEndpoint(
                path: "/api/social/posts/\(normalizedPostId(postId))",
                method: .patch,
                headers: ["Content-Type": "application/json"],
                body: body
            ),
            as: Response.self
        )
        return response.item
    }

    func setLocationPrecision(postId: String, precision: String) async throws {
        // Seul champ envoyé : sur un post automatique, toute clé hors visibilité et lieu vaut un 403.
        struct Patch: Encodable { let locationPrecision: String }
        _ = try await api.request(
            APIEndpoint(
                path: "/api/social/posts/\(normalizedPostId(postId))",
                method: .patch,
                headers: ["Content-Type": "application/json"],
                body: try JSONEncoder.signalQuest.encode(Patch(locationPrecision: precision))
            ),
            as: JSONValue.self
        )
    }

    func setVisibility(postId: String, visibility: String) async throws -> UnifiedSocialFeedItem? {
        // Sans `text` : sur un post automatique, toute autre clé vaut un 403.
        struct Patch: Encodable { let visibility: String }
        struct Response: Decodable { let item: UnifiedSocialFeedItem? }
        let response: Response = try await api.request(
            APIEndpoint(
                path: "/api/social/posts/\(normalizedPostId(postId))",
                method: .patch,
                headers: ["Content-Type": "application/json"],
                body: try JSONEncoder.signalQuest.encode(Patch(visibility: visibility))
            ),
            as: Response.self
        )
        return response.item
    }

    func deletePost(postId: String) async throws {
        try await api.request(
            APIEndpoint(path: "/api/social/posts/\(normalizedPostId(postId))", method: .delete)
        )
    }

    func followedHashtags() async throws -> [FollowedHashtag] {
        struct Response: Decodable { let follows: [FollowedHashtag]? }
        let response: Response = try await api.request(
            APIEndpoint(path: "/api/social/hashtags/follows"),
            as: Response.self
        )
        return response.follows ?? []
    }

    func setHashtagFollowed(_ tag: String, following: Bool) async throws {
        let normalized = tag.normalizedHashtag
        guard !normalized.isEmpty else { return }
        try await api.request(
            APIEndpoint(
                path: "/api/social/hashtags/\(normalized)/follow",
                method: following ? .post : .delete
            )
        )
    }

    func mutes() async throws -> SocialMutes {
        try await api.request(APIEndpoint(path: "/api/social/mutes"), as: SocialMutes.self)
    }

    func setHashtagMuted(_ tag: String, muted: Bool) async throws {
        let normalized = tag.normalizedHashtag
        guard !normalized.isEmpty else { return }
        try await api.request(
            APIEndpoint(
                path: "/api/social/mutes/hashtag/\(normalized)",
                method: muted ? .post : .delete
            )
        )
    }

    func setWordMuted(_ pattern: String, muted: Bool) async throws {
        // Le motif voyage dans le CHEMIN : sans encodage, un mot accentué ou
        // espacé produirait une URL invalide.
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { return }
        try await api.request(
            APIEndpoint(
                path: "/api/social/mutes/word/\(encoded)",
                method: muted ? .post : .delete
            )
        )
    }

    func searchPosts(query: String, limit: Int) async throws -> [SocialSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await api.request(
            APIEndpoint(path: "/api/social/search", query: [
                URLQueryItem(name: "q", value: trimmed),
                URLQueryItem(name: "limit", value: String(min(50, max(1, limit))))
            ]),
            as: SocialSearchResponse.self
        ).results
    }

    func explore(query: String?) async throws -> SocialExploreResult {
        var items: [URLQueryItem] = []
        if let query, !query.trimmingCharacters(in: .whitespaces).isEmpty {
            items.append(URLQueryItem(name: "q", value: query))
        }
        return try await api.request(
            APIEndpoint(path: "/api/social/explore", query: items),
            as: SocialExploreResult.self
        )
    }

    func weeklyRecap() async throws -> WeeklyRecapStats? {
        struct Response: Decodable { let stats: WeeklyRecapStats? }
        let response: Response = try await api.request(
            APIEndpoint(path: "/api/social/recap"),
            as: Response.self
        )
        return response.stats
    }

    func publishWeeklyRecap() async throws -> WeeklyRecapPublishResponse {
        try await api.request(
            APIEndpoint(path: "/api/social/recap", method: .post),
            as: WeeklyRecapPublishResponse.self
        )
    }

    func votePoll(postId: String, optionId: String?, removing: Bool) async throws -> FeedPoll? {
        struct Body: Encodable { let optionId: String? }
        struct Response: Decodable { let poll: FeedPoll? }
        // POST vote, DELETE retire — `optionId` est requis au vote, facultatif
        // au retrait (absent = retirer tous ses votes).
        let body = try JSONEncoder.signalQuest.encode(Body(optionId: optionId))
        let response: Response = try await api.request(
            APIEndpoint(
                path: "/api/social/posts/\(normalizedPostId(postId))/poll/vote",
                method: removing ? .delete : .post,
                headers: ["Content-Type": "application/json"],
                body: body
            ),
            as: Response.self
        )
        return response.poll
    }

    func setPinned(postId: String, pinned: Bool) async throws {
        // POST épingle, DELETE détache — deux verbes sur la même route, sans corps.
        try await api.request(
            APIEndpoint(
                path: "/api/social/posts/\(normalizedPostId(postId))/pin",
                method: pinned ? .post : .delete
            )
        )
    }

    func share(postId: String, conversationId: String) async throws -> String? {
        let response: SharePostResponse = try await api.requestJSON(
            "/api/social/posts/\(normalizedPostId(postId))/share",
            body: ["conversationId": conversationId]
        )
        return response.messageId
    }

    /// Trois décimales (~110 m) suffisent pour un pouls sur 3 km : la position exacte
    /// n'a pas à figurer dans l'URL, que proxys et serveurs journalisent (AF-FIL-25).
    static func pulseCoordinate(_ value: Double) -> String {
        String(format: "%.3f", value)
    }

    /// `radiusMeters` nil/≤0 → le backend applique 3 km par défaut. Un radius > 0
    /// est transmis tel quel (le zod backend rejette 0, on ne l'envoie donc jamais).
    func networkPulse(latitude: Double, longitude: Double, radiusMeters: Int? = nil) async throws -> NetworkPulse {
        var query = [
            URLQueryItem(name: "lat", value: Self.pulseCoordinate(latitude)),
            URLQueryItem(name: "lng", value: Self.pulseCoordinate(longitude))
        ]
        if let radiusMeters, radiusMeters > 0 {
            query.append(URLQueryItem(name: "radius", value: String(radiusMeters)))
        }
        return try await api.request(
            APIEndpoint(
                path: "/api/social/network-pulse",
                query: query,
                headers: ["Cache-Control": "no-cache"]
            ),
            as: NetworkPulse.self
        )
    }

    func nearbyRecentSpeedtests(latitude: Double, longitude: Double, radiusMeters: Int, limit: Int) async throws -> [AndroidSpeedtestMarker] {
        struct Response: Decodable {
            let speedtests: [AndroidSpeedtestMarker]
            let timestampPrecision: String?
        }
        let response: Response = try await api.request(
            APIEndpoint(path: "/api/social/nearby-speedtests", query: [
                URLQueryItem(name: "lat", value: String(latitude)),
                URLQueryItem(name: "lng", value: String(longitude)),
                URLQueryItem(name: "radius", value: String(radiusMeters)),
                URLQueryItem(name: "limit", value: String(limit))
            ]),
            as: Response.self
        )
        // Règle A (public-map-tiles v1.1) : la précision est en tête de la réponse.
        guard response.timestampPrecision == "hour" else { return response.speedtests }
        return response.speedtests.map { var marker = $0; marker.hourPrecision = true; return marker }
    }

    // MARK: - Profils & follow

    func userProfile(userId: String) async throws -> SocialUserProfile {
        // Un suivi en cours sur ce membre passe d'abord : sinon le profil montrerait l'état d'avant.
        await followQueue.waitForPending(userId: userId)
        let response: SocialUserProfileResponse = try await api.request(
            APIEndpoint(path: "/api/users/\(userId)/profile"),
            as: SocialUserProfileResponse.self
        )
        return response.profile
    }

    private let followQueue = FollowToggleQueue()

    func toggleFollow(userId: String) async throws -> SocialFollowResult {
        let api = api
        return try await followQueue.run(userId: userId) {
            try await api.request(
                APIEndpoint(path: "/api/social/follows/\(userId)", method: .post),
                as: SocialFollowResult.self
            )
        }
    }

    /// Cloche du profil (SOCIAL-BELL-1) : renvoie le niveau posé par le serveur.
    func setPostNotifications(userId: String, level: PostNotificationLevel) async throws -> PostNotificationLevel {
        let result: PostNotificationsResult = try await api.requestJSON(
            "/api/social/follows/\(userId)/notifications", method: .put, body: ["level": level.rawValue]
        )
        return PostNotificationLevel(served: result.postNotifications)
    }

    func followList(_ kind: SocialFollowListKind, userId: String, cursor: String?, limit: Int) async throws -> SocialFollowPage {
        let encodedId = userId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? userId
        var query = [URLQueryItem(name: "limit", value: String(min(max(limit, 1), 50)))]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        // `code` est à la racine de la réponse d'erreur : APIClient le lit déjà
        // (BackendErrorResponse) et le range dans APIError.http.
        return try await api.request(
            APIEndpoint(path: "/api/users/\(encodedId)/\(kind.rawValue)", query: query),
            as: SocialFollowPage.self
        )
    }

    func userPosts(userId: String, cursor: String?, mine: Bool) async throws -> SocialFeedPage {
        if mine {
            // filter=mine : pagination cursor native côté backend.
            var query = [
                URLQueryItem(name: "limit", value: "20"),
                URLQueryItem(name: "filter", value: "mine"),
                URLQueryItem(name: "ranking", value: "latest"),
                URLQueryItem(name: "include", value: "items")
            ]
            if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            return try await api.request(APIEndpoint(path: "/api/social/feed", query: query), as: SocialFeedPage.self)
        }

        // Publications d'un autre membre : route dédiée, même enveloppe que le
        // fil (épinglées en tête de la première page). Refus de profil privé :
        // 403 PROFILE_PRIVATE, comme le profil lui-même.
        let encodedId = userId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? userId
        // §B-3 : le profil montre aussi les repartages du membre.
        var query = [URLQueryItem(name: "limit", value: "20"), URLQueryItem(name: "reposts", value: "1")]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await api.request(
            APIEndpoint(path: "/api/social/users/\(encodedId)/posts", query: query),
            as: SocialFeedPage.self
        )
    }

    // MARK: - Exploration

    func trendingHashtags() async throws -> [TrendingHashtag] {
        let query = [
            URLQueryItem(name: "limit", value: "1"),
            URLQueryItem(name: "include", value: "trends")
        ]
        let page = try await api.request(APIEndpoint(path: "/api/social/feed", query: query), as: SocialFeedPage.self)
        return page.trendingHashtags
    }

    func homePreview(limit: Int) async throws -> SocialFeedPage {
        let query = [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "filter", value: FeedTab.forYou.filter),
            URLQueryItem(name: "ranking", value: FeedTab.forYou.ranking),
            URLQueryItem(name: "include", value: "items,trends")
        ]
        return try await api.request(APIEndpoint(path: "/api/social/feed", query: query), as: SocialFeedPage.self)
    }

    func suggestedUsers() async throws -> [SocialFeedAuthor] {
        let query = [
            URLQueryItem(name: "limit", value: "1"),
            URLQueryItem(name: "include", value: "suggestions")
        ]
        let page = try await api.request(APIEndpoint(path: "/api/social/feed", query: query), as: SocialFeedPage.self)
        return page.suggestedUsers
    }

    func searchMentionCandidates(query: String, limit: Int) async throws -> [SocialUserSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return try await api.request(
            APIEndpoint(path: "/api/users/search", query: [
                URLQueryItem(name: "q", value: trimmed),
                URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "context", value: "mention")
            ]),
            as: [SocialUserSearchResult].self
        )
    }

    func searchHashtags(query: String, limit: Int) async throws -> [HashtagSearchResult] {
        let response: HashtagSearchResponse = try await api.request(
            APIEndpoint(path: "/api/social/hashtags/search", query: [
                URLQueryItem(name: "q", value: query.trimmingCharacters(in: .whitespacesAndNewlines)),
                URLQueryItem(name: "limit", value: String(limit))
            ]),
            as: HashtagSearchResponse.self
        )
        return response.hashtags
    }

    func searchUsers(query: String, limit: Int = 10) async throws -> [SocialUserSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return try await api.request(
            APIEndpoint(path: "/api/users/search", query: [
                URLQueryItem(name: "q", value: trimmed),
                URLQueryItem(name: "limit", value: String(limit))
            ]),
            as: [SocialUserSearchResult].self
        )
    }

    // MARK: - Speedtest joignable au composer

    func myLatestSpeedtest() async throws -> SocialShareableSpeedtest? {
        try await mySpeedtests(limit: 1).first
    }

    func mySpeedtests(limit: Int) async throws -> [SocialShareableSpeedtest] {
        try await mySpeedtests(page: 1, limit: limit).tests
    }

    func mySpeedtests(page: Int, limit: Int) async throws -> (tests: [SocialShareableSpeedtest], hasMore: Bool) {
        let response: UserSpeedtestsResponse = try await api.request(
            APIEndpoint(path: "/api/user/speedtests", query: [
                URLQueryItem(name: "period", value: "all"),
                URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "page", value: String(page))
            ]),
            as: UserSpeedtestsResponse.self
        )
        return (response.speedtests, response.meta?.hasMore ?? false)
    }
}

enum SocialPostOutboxError: Error, Equatable {
    case requestConflict
    case sessionChanged
    case imageMissing
    case imageCorrupted
    case imageTooLarge
    case imageUnreadable
    case audioMissing
    case audioCorrupted
    case audioTooLarge
}

extension SocialPostOutboxError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .imageTooLarge:
            return String(localized: "Photo trop lourde. Choisis-en une plus légère.")
        case .imageUnreadable:
            return String(localized: "Photo illisible")
        case .audioTooLarge:
            return String(localized: "Note vocale trop volumineuse. Limite : 5 Mo.")
        default:
            return nil
        }
    }
}

struct SocialPostOutboxRecord: Codable, Equatable, Sendable {
    let ownerScopeId: String
    let sessionId: String
    let clientRequestId: String
    let request: CreatePostRequest
    let imageMimeType: String?
    let imageSha256: String?
    let uploadedAttachment: CreatePostAttachment?
    let createdAt: Date
    /// Note vocale (m4a) gardée avec la publication jusqu'à l'accusé ; nil sans note. Absents des
    /// envois mis en file avant la 191, d'où les valeurs par défaut.
    var audioSha256: String? = nil
    var audioDurationMs: Int? = nil
    var uploadedAudio: CreatePostAttachment? = nil

    /// Même envoi (même identifiant, même contenu), repris par la session suivante du compte.
    func adopted(by sessionId: String) -> SocialPostOutboxRecord {
        SocialPostOutboxRecord(ownerScopeId: ownerScopeId, sessionId: sessionId, clientRequestId: clientRequestId,
                               request: request, imageMimeType: imageMimeType, imageSha256: imageSha256,
                               uploadedAttachment: uploadedAttachment, createdAt: createdAt,
                               audioSha256: audioSha256, audioDurationMs: audioDurationMs, uploadedAudio: uploadedAudio)
    }

    /// Le même envoi, avec la photo déjà envoyée.
    func with(uploadedAttachment: CreatePostAttachment) -> SocialPostOutboxRecord {
        SocialPostOutboxRecord(ownerScopeId: ownerScopeId, sessionId: sessionId, clientRequestId: clientRequestId,
                               request: request, imageMimeType: imageMimeType, imageSha256: imageSha256,
                               uploadedAttachment: uploadedAttachment, createdAt: createdAt,
                               audioSha256: audioSha256, audioDurationMs: audioDurationMs, uploadedAudio: uploadedAudio)
    }

    /// Le même envoi, avec la note vocale déjà envoyée.
    func with(uploadedAudio: CreatePostAttachment) -> SocialPostOutboxRecord {
        SocialPostOutboxRecord(ownerScopeId: ownerScopeId, sessionId: sessionId, clientRequestId: clientRequestId,
                               request: request, imageMimeType: imageMimeType, imageSha256: imageSha256,
                               uploadedAttachment: uploadedAttachment, createdAt: createdAt,
                               audioSha256: audioSha256, audioDurationMs: audioDurationMs, uploadedAudio: uploadedAudio)
    }
}

/// Note vocale enregistrée dans le composeur : le fichier m4a et sa durée mesurée.
struct SocialVoiceNoteDraft: Equatable, Sendable {
    let data: Data
    let durationMs: Int
}

/// Réponse de POST /api/social/uploads/audio.
struct SocialAudioUploadResponse: Decodable {
    struct Upload: Decodable {
        let url: URL?
        let contentType: String?
        let durationMs: Int?
    }
    let upload: Upload

    /// La pièce jointe `audio` du post, avec `metadata { durationMs, contentType }` comme Android :
    /// le serveur garde ces deux clés, et le lecteur du fil les lit.
    func attachment(fallbackDurationMs: Int) throws -> CreatePostAttachment {
        guard let url = upload.url else { throw APIError.decoding("Envoi audio sans adresse") }
        let duration = upload.durationMs.flatMap { $0 > 0 ? $0 : nil } ?? fallbackDurationMs
        return CreatePostAttachment(
            kind: "audio",
            url: url,
            thumbnailUrl: nil,
            altText: String(localized: "Note vocale"),
            metadata: ["durationMs": .number(Double(duration)), "contentType": .string(upload.contentType ?? "audio/mp4")]
        )
    }
}

actor SocialPostOutboxStore {
    private static let maximumImageBytes = 20 * 1_024 * 1_024
    /// Limite du serveur pour une note vocale (AUDIO_TOO_LARGE au-delà).
    static let maximumAudioBytes = 5 * 1_024 * 1_024
    private let root: URL
    private let currentSession: MessageTextOutboxStore.CurrentSession
    private let publisher: MessageTextOutboxStore.Publisher
    private let encoder = JSONEncoder.signalQuest
    private let decoder = JSONDecoder.signalQuest

    init(
        baseDirectory: URL? = nil,
        currentSession: @escaping MessageTextOutboxStore.CurrentSession = { $0.isCurrent },
        publisher: @escaping MessageTextOutboxStore.Publisher = { session, write in
            try LocalAccountScope.publish(for: session, write)
        }
    ) {
        let base = baseDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        root = base.appendingPathComponent("SignalQuestSocialPostOutbox", isDirectory: true)
        self.currentSession = currentSession
        self.publisher = publisher
    }

    /// Déconnexion volontaire : les publications en attente de ce compte partent avec lui.
    nonisolated static func erase(ownerScopeId: String, baseDirectory: URL? = nil) {
        let base = baseDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        try? FileManager.default.removeItem(
            at: base
                .appendingPathComponent("SignalQuestSocialPostOutbox", isDirectory: true)
                .appendingPathComponent(LocalAccountScope.storageNamespace(for: ownerScopeId), isDirectory: true)
        )
    }

    func stage(
        _ record: SocialPostOutboxRecord,
        imageData: Data?,
        audioData: Data? = nil,
        session: LocalAccountSession
    ) throws {
        guard currentSession(session),
              record.ownerScopeId == session.ownerScopeId,
              record.sessionId == session.sessionId else {
            throw SocialPostOutboxError.sessionChanged
        }
        if let imageData {
            guard imageData.count <= Self.maximumImageBytes else { throw SocialPostOutboxError.imageTooLarge }
            guard Self.sha256Hex(imageData) == record.imageSha256 else {
                throw SocialPostOutboxError.imageCorrupted
            }
        } else if record.imageSha256 != nil {
            throw SocialPostOutboxError.imageMissing
        }
        if let audioData {
            guard audioData.count <= Self.maximumAudioBytes else { throw SocialPostOutboxError.audioTooLarge }
            guard Self.sha256Hex(audioData) == record.audioSha256 else {
                throw SocialPostOutboxError.audioCorrupted
            }
        } else if record.audioSha256 != nil {
            throw SocialPostOutboxError.audioMissing
        }
        if let existing = try self.record(session: session, clientRequestId: record.clientRequestId) {
            guard existing == record else { throw SocialPostOutboxError.requestConflict }
            if existing.imageSha256 != nil { _ = try self.imageData(existing, session: session) }
            if existing.audioSha256 != nil { _ = try self.audioData(existing, session: session) }
            return
        }

        let directory = ownerDirectory(session.ownerNamespace)
        let metadataURL = self.metadataURL(record.clientRequestId, ownerNamespace: session.ownerNamespace)
        let imageURL = self.imageURL(record.clientRequestId, ownerNamespace: session.ownerNamespace)
        let audioURL = self.audioURL(record.clientRequestId, ownerNamespace: session.ownerNamespace)
        let metadata = try encoder.encode(record)
        try publisher(session) {
            try Self.prepareDirectory(directory)
            do {
                if let imageData { try imageData.write(to: imageURL, options: [.atomic]) }
                if let audioData { try audioData.write(to: audioURL, options: [.atomic]) }
                try metadata.write(to: metadataURL, options: [.atomic])
                if imageData != nil { Self.protect(imageURL) }
                if audioData != nil { Self.protect(audioURL) }
                Self.protect(metadataURL)
            } catch {
                try? FileManager.default.removeItem(at: imageURL)
                try? FileManager.default.removeItem(at: audioURL)
                try? FileManager.default.removeItem(at: metadataURL)
                throw error
            }
        }
    }

    func pending(session: LocalAccountSession) throws -> [SocialPostOutboxRecord] {
        guard currentSession(session) else { throw SocialPostOutboxError.sessionChanged }
        let directory = ownerDirectory(session.ownerNamespace)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ).filter { $0.pathExtension == "json" }
        var active: [SocialPostOutboxRecord] = []
        for url in files {
            guard let value = try? decoder.decode(SocialPostOutboxRecord.self, from: Data(contentsOf: url)) else {
                // Un fichier illisible (écriture interrompue, format ancien) ne
                // doit pas bloquer toute la file : on le met de côté, sans le
                // supprimer, pour pouvoir l'examiner.
                try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("corrupt"))
                continue
            }
            if value.ownerScopeId != session.ownerScopeId {
                try remove(value, session: session)
            } else if value.sessionId == session.sessionId {
                active.append(value)
            } else {
                // Nouvelle session du même compte (cookie expiré, mot de passe changé) : l'envoi
                // en attente est repris tel quel, sous le même identifiant.
                let adopted = value.adopted(by: session.sessionId)
                try write(adopted, session: session)
                active.append(adopted)
            }
        }
        return active.sorted {
            if $0.createdAt == $1.createdAt { return $0.clientRequestId < $1.clientRequestId }
            return $0.createdAt < $1.createdAt
        }
    }

    func record(session: LocalAccountSession, clientRequestId: String) throws -> SocialPostOutboxRecord? {
        try pending(session: session).first { $0.clientRequestId == clientRequestId }
    }

    func imageData(_ record: SocialPostOutboxRecord, session: LocalAccountSession) throws -> Data {
        guard currentSession(session), record.ownerScopeId == session.ownerScopeId,
              record.sessionId == session.sessionId else { throw SocialPostOutboxError.sessionChanged }
        guard let expected = record.imageSha256 else { throw SocialPostOutboxError.imageMissing }
        let url = imageURL(record.clientRequestId, ownerNamespace: session.ownerNamespace)
        guard FileManager.default.fileExists(atPath: url.path) else { throw SocialPostOutboxError.imageMissing }
        let data = try Data(contentsOf: url)
        guard Self.sha256Hex(data) == expected else { throw SocialPostOutboxError.imageCorrupted }
        return data
    }

    func audioData(_ record: SocialPostOutboxRecord, session: LocalAccountSession) throws -> Data {
        guard currentSession(session), record.ownerScopeId == session.ownerScopeId,
              record.sessionId == session.sessionId else { throw SocialPostOutboxError.sessionChanged }
        guard let expected = record.audioSha256 else { throw SocialPostOutboxError.audioMissing }
        let url = audioURL(record.clientRequestId, ownerNamespace: session.ownerNamespace)
        guard FileManager.default.fileExists(atPath: url.path) else { throw SocialPostOutboxError.audioMissing }
        let data = try Data(contentsOf: url)
        guard Self.sha256Hex(data) == expected else { throw SocialPostOutboxError.audioCorrupted }
        return data
    }

    func markUploaded(
        session: LocalAccountSession,
        clientRequestId: String,
        attachment: CreatePostAttachment
    ) throws {
        guard let current = try record(session: session, clientRequestId: clientRequestId) else {
            throw SocialPostOutboxError.imageMissing
        }
        try write(current.with(uploadedAttachment: attachment), session: session)
    }

    func markUploadedAudio(
        session: LocalAccountSession,
        clientRequestId: String,
        attachment: CreatePostAttachment
    ) throws {
        guard let current = try record(session: session, clientRequestId: clientRequestId) else {
            throw SocialPostOutboxError.audioMissing
        }
        try write(current.with(uploadedAudio: attachment), session: session)
    }

    private func write(_ updated: SocialPostOutboxRecord, session: LocalAccountSession) throws {
        let url = metadataURL(updated.clientRequestId, ownerNamespace: session.ownerNamespace)
        let data = try encoder.encode(updated)
        try publisher(session) {
            try data.write(to: url, options: [.atomic])
            Self.protect(url)
        }
    }

    func acknowledge(session: LocalAccountSession, clientRequestId: String) throws {
        guard currentSession(session) else { throw SocialPostOutboxError.sessionChanged }
        if let value = try record(session: session, clientRequestId: clientRequestId) {
            try remove(value, session: session)
        }
    }

    private func remove(_ record: SocialPostOutboxRecord, session: LocalAccountSession) throws {
        let metadata = metadataURL(record.clientRequestId, ownerNamespace: session.ownerNamespace)
        let image = imageURL(record.clientRequestId, ownerNamespace: session.ownerNamespace)
        let audio = audioURL(record.clientRequestId, ownerNamespace: session.ownerNamespace)
        try publisher(session) {
            if FileManager.default.fileExists(atPath: metadata.path) {
                try FileManager.default.removeItem(at: metadata)
            }
            if FileManager.default.fileExists(atPath: image.path) {
                try FileManager.default.removeItem(at: image)
            }
            if FileManager.default.fileExists(atPath: audio.path) {
                try FileManager.default.removeItem(at: audio)
            }
        }
    }

    private func ownerDirectory(_ namespace: String) -> URL {
        root.appendingPathComponent(namespace, isDirectory: true)
    }

    private func metadataURL(_ requestId: String, ownerNamespace: String) -> URL {
        ownerDirectory(ownerNamespace).appendingPathComponent(Self.fileStem(requestId)).appendingPathExtension("json")
    }

    private func imageURL(_ requestId: String, ownerNamespace: String) -> URL {
        ownerDirectory(ownerNamespace).appendingPathComponent(Self.fileStem(requestId)).appendingPathExtension("blob")
    }

    private func audioURL(_ requestId: String, ownerNamespace: String) -> URL {
        ownerDirectory(ownerNamespace).appendingPathComponent(Self.fileStem(requestId)).appendingPathExtension("audio")
    }

    private static func fileStem(_ requestId: String) -> String {
        sha256Hex(Data(requestId.utf8))
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func prepareDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
    }

    private static func protect(_ url: URL) {
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
    }
}
