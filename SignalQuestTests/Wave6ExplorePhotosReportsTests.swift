import XCTest
@testable import SignalQuest

/// Vague 6 : Explorer (gestes, commentaires, publication introuvable), Photos (filtre, adresse,
/// blocage), signalement (limite des précisions), recherche de messages protégés, salons.
@MainActor
final class Wave6ExplorePhotosReportsTests: XCTestCase {
    // MARK: COM-8 — précisions limitées à 1 000 caractères

    func testReportDetailsAreCutAtTheServerLimitInUTF16Units() {
        let short = String(repeating: "a", count: 40)
        XCTAssertEqual(ReportDetails.clamped(short), short)
        let exact = String(repeating: "a", count: ReportDetails.maxLength)
        XCTAssertEqual(ReportDetails.clamped(exact), exact)
        XCTAssertEqual(ReportDetails.clamped(exact + "b").utf16.count, ReportDetails.maxLength)
        // Un emoji vaut deux unités : on coupe entre deux emojis, jamais au milieu de l'un d'eux.
        let emojis = String(repeating: "😀", count: 600)
        let cut = ReportDetails.clamped(emojis)
        XCTAssertEqual(cut.utf16.count, ReportDetails.maxLength)
        XCTAssertEqual(cut.count, 500)
        XCTAssertLessThan(ReportDetails.counterThreshold, ReportDetails.maxLength)
    }

    // MARK: FIN-14 — la recherche ne lit pas une conversation protégée

    func testAProtectedConversationNeverComesOutOfTheSearch() throws {
        let raw = #"{"id":"m1","kind":"TEXT","content":"mot de passe du wifi","conversation":{"id":"c-protected","title":"Équipe"}}"#
        let hit = try JSONDecoder.signalQuest.decode(MessageSearchResult.self, from: Data(raw.utf8))
        XCTAssertTrue(ExploreViewModel.searchableHits([hit], isProtected: { $0 == "c-protected" }).isEmpty)
        XCTAssertEqual(ExploreViewModel.searchableHits([hit], isProtected: { _ in false }).count, 1)
    }

    // MARK: CMC-7 et COM-7 — Photos

    func testPhotoShowsItsAddressAloneNeverTheSiteIdentifier() throws {
        let withBoth = try Self.photo(#"{"id":"p1","siteId":"0381234","siteAddress":"12 rue des Lilas"}"#)
        XCTAssertEqual(PhotoDetailView.addressLine(of: withBoth), "12 rue des Lilas")
        let idOnly = try Self.photo(#"{"id":"p2","siteId":"0381234"}"#)
        XCTAssertNil(PhotoDetailView.addressLine(of: idOnly))
        let blank = try Self.photo(#"{"id":"p3","siteId":"0381234","siteAddress":"  "}"#)
        XCTAssertNil(PhotoDetailView.addressLine(of: blank))
    }

    func testAPhotoCommentCanBeBlockedOnlyWithAnAuthorIdentifier() {
        let known = PhotoComment(id: "c1", photoId: "p1", userId: "u9", userName: "Léa", content: "x",
                                 createdAt: nil, updatedAt: nil, parentId: nil, avatarUrl: nil)
        XCTAssertEqual(PhotoDetailView.author(of: known)?.id, "u9")
        let anonymous = PhotoComment(id: "c2", photoId: "p1", userId: nil, userName: nil, content: "x",
                                     createdAt: nil, updatedAt: nil, parentId: nil, avatarUrl: nil)
        XCTAssertNil(PhotoDetailView.author(of: anonymous))
    }

    func testBlockingAMemberRemovesTheirPhotoComments() async {
        let model = PhotosViewModel(service: Wave6PhotoFixture())
        model.comments = [
            PhotoComment(id: "c1", photoId: "p", userId: "bad", userName: "A", content: "x", createdAt: nil, updatedAt: nil, parentId: nil, avatarUrl: nil),
            PhotoComment(id: "c2", photoId: "p", userId: "ok", userName: "B", content: "y", createdAt: nil, updatedAt: nil, parentId: nil, avatarUrl: nil),
        ]
        model.removeAuthor("bad")
        XCTAssertEqual(model.comments.map(\.id), ["c2"])
    }

    /// CMB-2 : changer de filtre vide la liste et le total sur-le-champ ; hors ligne, l'erreur
    /// seule reste, jamais les photos de l'autre filtre.
    func testChangingTheFilterStartsFromScratchAndOfflineShowsTheErrorOnly() async throws {
        let service = Wave6PhotoFixture()
        let first = try Self.photo(#"{"id":"p1"}"#)
        service.handler = { filter in
            if filter == "approved" {
                return PhotoListResponse(photos: [first], meta: PhotoPaginationMeta(page: 1, limit: 30, total: 212, hasMore: true))
            }
            throw URLError(.notConnectedToInternet)
        }
        let model = PhotosViewModel(service: service)
        await model.load()
        XCTAssertEqual(model.photos.map(\.id), ["p1"])
        XCTAssertEqual(model.totalCount, 212)
        XCTAssertTrue(model.hasMore)

        model.filter = .mine
        XCTAssertTrue(model.photos.isEmpty, "plus de photos de l'ancien filtre sous le nouveau titre")
        XCTAssertNil(model.totalCount)
        XCTAssertFalse(model.hasMore)
        await model.load()
        XCTAssertTrue(model.photos.isEmpty)
        XCTAssertNotNil(model.errorMessage)
    }

    func testALateAnswerFromTheOldFilterIsDiscarded() async throws {
        let service = Wave6PhotoFixture()
        let gate = Wave6Gate()
        let late = try Self.photo(#"{"id":"late"}"#)
        service.handler = { filter in
            if filter == "approved" {
                await gate.wait()
                return PhotoListResponse(photos: [late], meta: nil)
            }
            return PhotoListResponse(photos: [], meta: PhotoPaginationMeta(page: 1, limit: 30, total: 0, hasMore: false))
        }
        let model = PhotosViewModel(service: service)
        let first = Task { await model.load() }
        await waitUntilWaiting(gate)
        model.filter = .pending
        await gate.open()
        await first.value
        XCTAssertTrue(model.photos.isEmpty, "la réponse de « Toutes » n'a rien à faire sous « En vérification »")
    }

    // MARK: COM-7 — salon : bloquer retire les messages tout de suite

    func testRoomMessagesOfABlockedMemberLeaveTheScreen() async {
        let rooms = Wave6RoomsFixture()
        rooms.messages = [Self.roomMessage("m1", author: "bad"), Self.roomMessage("m2", author: "ok")]
        let model = RoomThreadModel(roomId: "r1", service: rooms)
        await model.load()
        XCTAssertEqual(model.messages.count, 2)
        model.removeAuthor("bad")
        XCTAssertEqual(model.messages.map(\.id), ["m2"])
    }

    // MARK: CMC-1 — le compteur suit un commentaire supprimé

    func testADeletedCommentLowersTheCardCounterWithoutGoingBelowZero() throws {
        let model = ExploreViewModel(service: Wave6FeedFixture())
        var item = try Self.postItem("c1")
        item.commentsCount = 2
        model.hashtagItems = [item]
        model.commentDeleted(on: item)
        XCTAssertEqual(model.currentItem(item).commentsCount, 1)
        model.commentDeleted(on: item)
        model.commentDeleted(on: item)
        XCTAssertEqual(model.currentItem(item).commentsCount, 0)
    }

    // MARK: COM-5 — un geste à la fois par publication et par action

    func testTwoQuickLikesSendOneRequestAndTheStateIsTheServerAnswer() async throws {
        let service = Wave6FeedFixture()
        let gate = Wave6Gate()
        let counter = Wave6Counter()
        service.onReact = { _, _ in
            await counter.increment()
            await gate.wait()
            return ReactionResponse(reactions: [SocialReactionSummary(emoji: "❤️", count: 1, reactedByMe: true)],
                                    favorited: nil, favoritesCount: nil, reposted: nil, repostsCount: nil, requestId: nil)
        }
        let model = ExploreViewModel(service: service)
        let item = try Self.postItem("l1")
        model.hashtagItems = [item]
        model.react(item)
        model.react(item)
        XCTAssertTrue(model.currentItem(item).likedByMe, "bascule immédiate, une seule")
        await waitUntilWaiting(gate)
        await gate.open()
        await eventually { model.currentItem(item).reactions.first?.count == 1 }
        let sent = await counter.value
        XCTAssertEqual(sent, 1)
        XCTAssertTrue(model.currentItem(item).likedByMe)
    }

    func testAFailedLikeRestoresOnlyItsOwnFields() async throws {
        let service = Wave6FeedFixture()
        let gate = Wave6Gate()
        service.onReact = { _, _ in
            await gate.wait()
            throw URLError(.notConnectedToInternet)
        }
        service.onRepost = { _ in
            ReactionResponse(reactions: nil, favorited: nil, favoritesCount: nil, reposted: true, repostsCount: 1, requestId: nil)
        }
        let model = ExploreViewModel(service: service)
        let item = try Self.postItem("l2")
        model.hashtagItems = [item]
        model.react(item)
        await waitUntilWaiting(gate)
        model.repost(item)
        await eventually { model.currentItem(item).repostsCount == 1 }
        await gate.open()
        await eventually { !model.currentItem(item).likedByMe && model.actionError != nil }
        XCTAssertFalse(model.currentItem(item).likedByMe)
        XCTAssertTrue(model.currentItem(item).repostedByMe, "le repartage fait entre-temps reste")
    }

    // MARK: COM-6 — une publication qui ne s'ouvre pas le dit

    func testAMissingPostSaysWhyItDoesNotOpen() async throws {
        let notFound = String(localized: "Publication introuvable ou supprimée.")
        let http404 = APIError.http(status: 404, code: nil, message: "", requestId: nil, retryAfter: nil)
        XCTAssertEqual(ExploreViewModel.openFailureMessage(for: http404), notFound)
        XCTAssertEqual(ExploreViewModel.openFailureMessage(for: URLError(.notConnectedToInternet)),
                       URLError(.notConnectedToInternet).userFacingMessage)
        XCTAssertNotEqual(URLError(.notConnectedToInternet).userFacingMessage, notFound)

        let service = Wave6FeedFixture()
        let model = ExploreViewModel(service: service)
        service.onPost = { _ in nil }
        let missing = await model.openablePost(id: "gone")
        XCTAssertNil(missing)
        XCTAssertEqual(model.actionError, notFound)

        model.actionError = nil
        service.onPost = { _ in throw URLError(.notConnectedToInternet) }
        _ = await model.openablePost(id: "offline")
        XCTAssertEqual(model.actionError, URLError(.notConnectedToInternet).userFacingMessage)

        model.actionError = nil
        let item = try Self.postItem("here")
        service.onPost = { _ in item }
        let opened = await model.openablePost(id: "here")
        XCTAssertEqual(opened?.id, item.id)
        XCTAssertNil(model.actionError)
        XCTAssertEqual(model.currentItem(item).id, item.id)
    }

    // MARK: Aides

    private func waitUntilWaiting(_ gate: Wave6Gate) async {
        for _ in 0..<500 {
            if await gate.isWaiting { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("la requête n'est jamais partie")
    }

    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<500 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }

    private static func photo(_ json: String) throws -> Photo {
        try JSONDecoder.signalQuest.decode(Photo.self, from: Data(json.utf8))
    }

    private static func postItem(_ id: String) throws -> UnifiedSocialFeedItem {
        let raw = #"{"id":"\#(id)","kind":"post","visibility":"public","author":{"id":"qa-author","name":"Recette"},"text":"\#(id)"}"#
        return try JSONDecoder.signalQuest.decode(UnifiedSocialFeedItem.self, from: Data(raw.utf8))
    }

    private static func roomMessage(_ id: String, author: String) -> RoomMessage {
        RoomMessage(
            id: id, text: id, createdAt: nil, radio: nil,
            author: SocialFeedAuthor(id: author, name: author, handle: nil, avatarUrl: nil,
                                     isFriend: nil, isFollowing: nil, liveRadio: nil),
            own: false, canDelete: false
        )
    }
}

// MARK: - Doubles

private actor Wave6Gate {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var isWaiting = false
    func wait() async {
        isWaiting = true
        await withCheckedContinuation { continuation = $0 }
    }
    func open() { continuation?.resume(); continuation = nil }
}

private actor Wave6Counter {
    private(set) var value = 0
    func increment() { value += 1 }
}

private final class Wave6PhotoFixture: PhotoServicing, @unchecked Sendable {
    var handler: @Sendable (String) async throws -> PhotoListResponse = { _ in PhotoListResponse(photos: [], meta: nil) }
    func listPhotos(filter: String, sortBy: String, page: Int, limit: Int) async throws -> PhotoListResponse { try await handler(filter) }
    func photo(id: String) async throws -> Photo { throw URLError(.badURL) }
    func comments(photoId: String) async throws -> [PhotoComment] { [] }
    func addComment(photoId: String, content: String) async throws -> PhotoComment? { nil }
    func deleteComment(photoId: String, commentId: String) async throws {}
    func toggleLike(photoId: String, reaction: String) async throws -> PhotoLikeResponse { throw URLError(.badURL) }
    func updatePhotoOperator(photoId: String, operatorName: String) async throws {}
    func uploadPhoto(data: Data, siteId: String, market: String?, description: String?, anfrCode: String?, operatorName: String?, exifMetadata: String?) async throws -> Photo { throw URLError(.badURL) }
}

private final class Wave6RoomsFixture: RoomsServicing, @unchecked Sendable {
    var messages: [RoomMessage] = []
    func rooms(market: String) async throws -> [RoomSummary] { [] }
    func messages(roomId: String, cursor: String?) async throws -> RoomMessagesPage {
        RoomMessagesPage(messages: messages, nextCursor: nil)
    }
    func post(roomId: String, text: String) async throws -> RoomMessage { throw URLError(.badURL) }
    func delete(messageId: String) async throws {}
    func live(roomId: String) async throws -> [RoomLiveShare] { [] }
}

private enum Wave6FeedError: Error { case unused }
private final class Wave6FeedFixture: SocialFeedServicing, @unchecked Sendable {
    var onReact: (@Sendable (String, String) async throws -> ReactionResponse)?
    var onRepost: (@Sendable (String) async throws -> ReactionResponse)?
    var onPost: (@Sendable (String) async throws -> UnifiedSocialFeedItem?)?

    func loadFeed(cursor: String?, hashtag: String?, tab: FeedTab?) async throws -> SocialFeedPage { throw Wave6FeedError.unused }
    func post(id: String) async throws -> UnifiedSocialFeedItem? {
        guard let onPost else { throw Wave6FeedError.unused }
        return try await onPost(id)
    }
    func createPost(
        text: String,
        visibility: String,
        attachments: [CreatePostAttachment],
        targetType: String?,
        targetId: String?,
        extraMetadata: [String: JSONValue]?,
        poll: CreatePostPoll?
    ) async throws -> UnifiedSocialFeedItem? { throw Wave6FeedError.unused }
    func uploadImage(data: Data, mimeType: String) async throws -> CreatePostAttachment { throw Wave6FeedError.unused }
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
    ) async throws -> UnifiedSocialFeedItem? { throw Wave6FeedError.unused }
    func retryPendingPosts() async {}
    func react(postId: String, emoji: String) async throws -> ReactionResponse {
        guard let onReact else { throw Wave6FeedError.unused }
        return try await onReact(postId, emoji)
    }
    func favorite(postId: String) async throws -> ReactionResponse { throw Wave6FeedError.unused }
    func repost(postId: String) async throws -> ReactionResponse {
        guard let onRepost else { throw Wave6FeedError.unused }
        return try await onRepost(postId)
    }
    func muteNotifications(postId: String) async throws -> SuccessResponse { throw Wave6FeedError.unused }
    func editPost(postId: String, text: String, visibility: String?) async throws -> UnifiedSocialFeedItem? { throw Wave6FeedError.unused }
    func setVisibility(postId: String, visibility: String) async throws -> UnifiedSocialFeedItem? { throw Wave6FeedError.unused }
    func setLocationPrecision(postId: String, precision: String) async throws {}
    func deletePost(postId: String) async throws { throw Wave6FeedError.unused }
    func setPinned(postId: String, pinned: Bool) async throws { throw Wave6FeedError.unused }
    func votePoll(postId: String, optionId: String?, removing: Bool) async throws -> FeedPoll? { throw Wave6FeedError.unused }
    func followedHashtags() async throws -> [FollowedHashtag] { throw Wave6FeedError.unused }
    func setHashtagFollowed(_ tag: String, following: Bool) async throws { throw Wave6FeedError.unused }
    func mutes() async throws -> SocialMutes { throw Wave6FeedError.unused }
    func setHashtagMuted(_ tag: String, muted: Bool) async throws { throw Wave6FeedError.unused }
    func setWordMuted(_ pattern: String, muted: Bool) async throws { throw Wave6FeedError.unused }
    func explore(query: String?) async throws -> SocialExploreResult { throw Wave6FeedError.unused }
    func weeklyRecap() async throws -> WeeklyRecapStats? { throw Wave6FeedError.unused }
    func publishWeeklyRecap() async throws -> WeeklyRecapPublishResponse { throw Wave6FeedError.unused }
    func share(postId: String, conversationId: String) async throws -> String? { throw Wave6FeedError.unused }
    func userProfile(userId: String) async throws -> SocialUserProfile { throw Wave6FeedError.unused }
    func toggleFollow(userId: String) async throws -> SocialFollowResult { throw Wave6FeedError.unused }
    func setPostNotifications(userId: String, level: PostNotificationLevel) async throws -> PostNotificationLevel { throw Wave6FeedError.unused }
    func followList(_ kind: SocialFollowListKind, userId: String, cursor: String?, limit: Int) async throws -> SocialFollowPage { throw Wave6FeedError.unused }
    func userPosts(userId: String, cursor: String?, mine: Bool) async throws -> SocialFeedPage { throw Wave6FeedError.unused }
    func trendingHashtags() async throws -> [TrendingHashtag] { throw Wave6FeedError.unused }
    func suggestedUsers() async throws -> [SocialFeedAuthor] { throw Wave6FeedError.unused }
    func searchUsers(query: String, limit: Int) async throws -> [SocialUserSearchResult] { throw Wave6FeedError.unused }
    func searchMentionCandidates(query: String, limit: Int) async throws -> [SocialUserSearchResult] { throw Wave6FeedError.unused }
    func searchHashtags(query: String, limit: Int) async throws -> [HashtagSearchResult] { throw Wave6FeedError.unused }
    func myLatestSpeedtest() async throws -> SocialShareableSpeedtest? { throw Wave6FeedError.unused }
    func mySpeedtests(limit: Int) async throws -> [SocialShareableSpeedtest] { throw Wave6FeedError.unused }
    func mySpeedtests(page: Int, limit: Int) async throws -> (tests: [SocialShareableSpeedtest], hasMore: Bool) { throw Wave6FeedError.unused }
    func networkPulse(latitude: Double, longitude: Double, radiusMeters: Int?) async throws -> NetworkPulse { throw Wave6FeedError.unused }
    func nearbyRecentSpeedtests(latitude: Double, longitude: Double, radiusMeters: Int, limit: Int) async throws -> [AndroidSpeedtestMarker] { throw Wave6FeedError.unused }
}
