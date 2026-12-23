import XCTest
@testable import SignalQuest

/// Vague 6 de l'audit du 21/12 : fil, composeur, commentaires, profil d'un membre.
private enum Wave6Error: Error { case unused }

/// Attente d'une réponse libérée à la main : aucune durée fixe.
private actor Wave6Gate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false
    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func open() { opened = true; continuation?.resume(); continuation = nil }
}

private final class Wave6Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Int] = [:]
    func increment(_ key: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        values[key, default: 0] += 1
        return values[key] ?? 0
    }
    func count(_ key: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return values[key] ?? 0
    }
}

private final class Wave6FeedFixture: SocialFeedServicing, @unchecked Sendable {
    var onReact: (@Sendable () async throws -> ReactionResponse)?
    var onFavorite: (@Sendable () async throws -> ReactionResponse)?
    var onPost: (@Sendable () async throws -> UnifiedSocialFeedItem?)?
    var onFollowList: (@Sendable (String?) async throws -> SocialFollowPage)?

    func loadFeed(cursor: String?, hashtag: String?, tab: FeedTab?) async throws -> SocialFeedPage { throw Wave6Error.unused }
    func post(id: String) async throws -> UnifiedSocialFeedItem? {
        guard let onPost else { throw Wave6Error.unused }
        return try await onPost()
    }
    func createPost(
        text: String, visibility: String, attachments: [CreatePostAttachment], targetType: String?,
        targetId: String?, extraMetadata: [String: JSONValue]?, poll: CreatePostPoll?
    ) async throws -> UnifiedSocialFeedItem? { throw Wave6Error.unused }
    func uploadImage(data: Data, mimeType: String) async throws -> CreatePostAttachment { throw Wave6Error.unused }
    func publishPost(
        text: String, visibility: String, imageData: Data?, imageMimeType: String, targetType: String?,
        targetId: String?, extraMetadata: [String: JSONValue]?, poll: CreatePostPoll?, locationPrecision: String?
    ) async throws -> UnifiedSocialFeedItem? { throw Wave6Error.unused }
    func retryPendingPosts() async {}
    func react(postId: String, emoji: String) async throws -> ReactionResponse {
        guard let onReact else { throw Wave6Error.unused }
        return try await onReact()
    }
    func favorite(postId: String) async throws -> ReactionResponse {
        guard let onFavorite else { throw Wave6Error.unused }
        return try await onFavorite()
    }
    func repost(postId: String) async throws -> ReactionResponse { throw Wave6Error.unused }
    func muteNotifications(postId: String) async throws -> SuccessResponse { throw Wave6Error.unused }
    func editPost(postId: String, text: String, visibility: String?) async throws -> UnifiedSocialFeedItem? { throw Wave6Error.unused }
    func setVisibility(postId: String, visibility: String) async throws -> UnifiedSocialFeedItem? { throw Wave6Error.unused }
    func setLocationPrecision(postId: String, precision: String) async throws {}
    func deletePost(postId: String) async throws { throw Wave6Error.unused }
    func setPinned(postId: String, pinned: Bool) async throws { throw Wave6Error.unused }
    func votePoll(postId: String, optionId: String?, removing: Bool) async throws -> FeedPoll? { throw Wave6Error.unused }
    func followedHashtags() async throws -> [FollowedHashtag] { throw Wave6Error.unused }
    func setHashtagFollowed(_ tag: String, following: Bool) async throws { throw Wave6Error.unused }
    func mutes() async throws -> SocialMutes { throw Wave6Error.unused }
    func setHashtagMuted(_ tag: String, muted: Bool) async throws { throw Wave6Error.unused }
    func setWordMuted(_ pattern: String, muted: Bool) async throws { throw Wave6Error.unused }
    func explore(query: String?) async throws -> SocialExploreResult { throw Wave6Error.unused }
    func weeklyRecap() async throws -> WeeklyRecapStats? { throw Wave6Error.unused }
    func publishWeeklyRecap() async throws -> WeeklyRecapPublishResponse { throw Wave6Error.unused }
    func share(postId: String, conversationId: String) async throws -> String? { throw Wave6Error.unused }
    func userProfile(userId: String) async throws -> SocialUserProfile { throw Wave6Error.unused }
    func toggleFollow(userId: String) async throws -> SocialFollowResult { throw Wave6Error.unused }
    func setPostNotifications(userId: String, level: PostNotificationLevel) async throws -> PostNotificationLevel { throw Wave6Error.unused }
    func followList(_ kind: SocialFollowListKind, userId: String, cursor: String?, limit: Int) async throws -> SocialFollowPage {
        guard let onFollowList else { throw Wave6Error.unused }
        return try await onFollowList(cursor)
    }
    func userPosts(userId: String, cursor: String?, mine: Bool) async throws -> SocialFeedPage { throw Wave6Error.unused }
    func trendingHashtags() async throws -> [TrendingHashtag] { throw Wave6Error.unused }
    func suggestedUsers() async throws -> [SocialFeedAuthor] { throw Wave6Error.unused }
    func searchUsers(query: String, limit: Int) async throws -> [SocialUserSearchResult] { throw Wave6Error.unused }
    func searchMentionCandidates(query: String, limit: Int) async throws -> [SocialUserSearchResult] { throw Wave6Error.unused }
    func searchHashtags(query: String, limit: Int) async throws -> [HashtagSearchResult] { throw Wave6Error.unused }
    func myLatestSpeedtest() async throws -> SocialShareableSpeedtest? { throw Wave6Error.unused }
    func mySpeedtests(limit: Int) async throws -> [SocialShareableSpeedtest] { throw Wave6Error.unused }
    func mySpeedtests(page: Int, limit: Int) async throws -> (tests: [SocialShareableSpeedtest], hasMore: Bool) { throw Wave6Error.unused }
    func networkPulse(latitude: Double, longitude: Double, radiusMeters: Int?) async throws -> NetworkPulse { throw Wave6Error.unused }
    func nearbyRecentSpeedtests(latitude: Double, longitude: Double, radiusMeters: Int, limit: Int) async throws -> [AndroidSpeedtestMarker] { throw Wave6Error.unused }
}

private func wave6Item(_ id: String) -> UnifiedSocialFeedItem {
    let raw = #"{"id":"\#(id)","kind":"post","visibility":"public","author":{"id":"qa-author","name":"Recette"},"text":"\#(id)"}"#
    return try! JSONDecoder.signalQuest.decode(UnifiedSocialFeedItem.self, from: Data(raw.utf8))
}

@MainActor
private func wave6Eventually(_ condition: () -> Bool) async {
    for _ in 0..<1000 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor
final class Wave6ComposerPollTests: XCTestCase {
    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: "ComposerSheet.draftText.\(LocalAccountScope.storageNamespace)")
        UserDefaults.standard.removeObject(forKey: "ComposerSheet.draftVisibility.\(LocalAccountScope.storageNamespace)")
        super.tearDown()
    }

    private func model(options: [String]) -> ComposerViewModel {
        let model = ComposerViewModel(service: Wave6FeedFixture())
        model.text = "Quel opérateur chez vous ?"
        model.pollEnabled = true
        model.pollOptions = options.map { var draft = ComposerViewModel.PollOptionDraft(); draft.text = $0; return draft }
        return model
    }

    func testPollWithOneOptionBlocksPublishing() {
        let model = model(options: ["Orange", ""])
        XCTAssertTrue(model.hasIncompletePoll)
        XCTAssertFalse(model.canPublish)
    }

    func testPollWithTwiceTheSameOptionBlocksPublishing() {
        let model = model(options: ["Oui", "  oui "])
        XCTAssertTrue(model.hasIncompletePoll)
        XCTAssertFalse(model.canPublish)
    }

    func testPollWithTwoDifferentOptionsPublishes() {
        let model = model(options: ["Oui", "Non"])
        XCTAssertFalse(model.hasIncompletePoll)
        XCTAssertTrue(model.canPublish)
    }

    func testDisabledPollDoesNotBlockPublishing() {
        let model = model(options: ["Orange", ""])
        model.pollEnabled = false
        XCTAssertFalse(model.hasIncompletePoll)
        XCTAssertTrue(model.canPublish)
    }
}

final class Wave6CommentLimitTests: XCTestCase {
    func testRemainingCharactersFollowTheServerLimit() {
        XCTAssertEqual(CommentsViewModel.maxLength, 1200)
        XCTAssertEqual(CommentsViewModel.remainingCharacters(for: String(repeating: "a", count: 1200)), 0)
        XCTAssertEqual(CommentsViewModel.remainingCharacters(for: String(repeating: "a", count: 1201)), -1)
    }

    func testSurroundingSpacesAreNotCounted() {
        let text = "  " + String(repeating: "a", count: 1200) + "\n"
        XCTAssertEqual(CommentsViewModel.remainingCharacters(for: text), 0)
    }

    /// Le serveur compte en unités UTF-16 : un emoji en vaut deux.
    func testEmojiCountsAsTwoUnits() {
        XCTAssertEqual(CommentsViewModel.remainingCharacters(for: "😀"), 1198)
    }
}

@MainActor
final class Wave6ProfileActionsTests: XCTestCase {
    func testDoubleTapOnReactionSendsOneRequest() async {
        let service = Wave6FeedFixture()
        let gate = Wave6Gate()
        let calls = Wave6Counter()
        service.onReact = {
            _ = calls.increment("react")
            await gate.wait()
            return ReactionResponse(reactions: [SocialReactionSummary(emoji: "❤️", count: 1, reactedByMe: true)],
                                    favorited: nil, favoritesCount: nil, reposted: nil, repostsCount: nil, requestId: nil)
        }
        let model = UserProfileViewModel(userId: "qa-author", prefill: nil, service: service)
        let item = wave6Item("post-1")
        model.items = [item]
        model.react(item)
        model.react(item)
        await wave6Eventually { calls.count("react") >= 1 }
        await gate.open()
        await wave6Eventually { model.currentItem(item).likedByMe && model.currentItem(item).reactions.first?.count == 1 }
        XCTAssertEqual(calls.count("react"), 1)
        XCTAssertTrue(model.currentItem(item).likedByMe)
    }

    func testFailedReactionRestoresOnlyItsOwnFields() async {
        let service = Wave6FeedFixture()
        let gate = Wave6Gate()
        service.onReact = {
            await gate.wait()
            throw URLError(.notConnectedToInternet)
        }
        service.onFavorite = {
            ReactionResponse(reactions: nil, favorited: true, favoritesCount: 1, reposted: nil, repostsCount: nil, requestId: nil)
        }
        let model = UserProfileViewModel(userId: "qa-author", prefill: nil, service: service)
        let item = wave6Item("post-1")
        model.items = [item]
        model.react(item)
        model.favorite(item)
        await wave6Eventually { model.currentItem(item).favoritedByMe && model.currentItem(item).favoritesCount == 1 }
        await gate.open()
        await wave6Eventually { !model.currentItem(item).likedByMe && model.actionError != nil }
        XCTAssertFalse(model.currentItem(item).likedByMe)
        XCTAssertTrue(model.currentItem(item).favoritedByMe, "le favori donné entre-temps ne revient pas en arrière")
        XCTAssertEqual(model.actionError, SQOfflineText.message)
    }

    func testMissingQuotedPostSaysItIsUnavailable() async {
        let service = Wave6FeedFixture()
        service.onPost = { nil }
        let model = UserProfileViewModel(userId: "qa-author", prefill: nil, service: service)
        let post = await model.fetchPost(id: "gone")
        XCTAssertNil(post)
        XCTAssertEqual(model.actionError, String(localized: "Publication introuvable ou supprimée."))
    }

    func testQuotedPostOfflineSaysItIsOffline() async {
        let service = Wave6FeedFixture()
        service.onPost = { throw URLError(.notConnectedToInternet) }
        let model = UserProfileViewModel(userId: "qa-author", prefill: nil, service: service)
        let post = await model.fetchPost(id: "any")
        XCTAssertNil(post)
        XCTAssertEqual(model.actionError, SQOfflineText.message)
    }

    func testStaleFollowPageIsDroppedAfterRefresh() async {
        let service = Wave6FeedFixture()
        let counter = Wave6Counter()
        let gate = Wave6Gate()
        @Sendable func person(_ id: String) -> SocialFollowPerson { SocialFollowPerson(id: id, name: id, handle: id, avatarUrl: nil) }
        service.onFollowList = { cursor in
            if cursor == "c1" {
                _ = counter.increment("page2")
                await gate.wait()
                return SocialFollowPage(people: [person("old")], nextCursor: "stale")
            }
            let call = counter.increment("first")
            return SocialFollowPage(people: [person(call == 1 ? "a" : "b")], nextCursor: "c1")
        }
        let model = FollowListViewModel(
            route: FollowListRoute(userId: "u", displayName: "U", kind: .followers, isSelf: false), service: service
        )
        await model.load()
        let more = Task { await model.loadMore() }
        await wave6Eventually { counter.count("page2") == 1 }
        await model.load()
        await gate.open()
        await more.value
        XCTAssertEqual(model.current.people.map(\.id), ["b"])
        XCTAssertEqual(model.current.nextCursor, "c1")
    }
}

@MainActor
final class Wave6SmallRulesTests: XCTestCase {
    func testCancelingAReplyRemovesTheMentionTheAppWrote() {
        XCTAssertEqual(OutageThreadSection.draftRemovingMention("@marc salut", prefilled: "@marc "), "salut")
        XCTAssertEqual(OutageThreadSection.draftRemovingMention("@marc ", prefilled: "@marc "), "")
    }

    func testCancelingAReplyKeepsAMentionTheMemberEdited() {
        XCTAssertEqual(OutageThreadSection.draftRemovingMention("@marcel salut", prefilled: "@marc "), "@marcel salut")
        XCTAssertEqual(OutageThreadSection.draftRemovingMention("@marc salut", prefilled: nil), "@marc salut")
    }

    func testNearbyRadiusFollowsTheUnitsOfTheMember() {
        let metric = FeedTab.nearbyRadiusText(kilometers: 30, system: .metric)
        let imperial = FeedTab.nearbyRadiusText(kilometers: 30, system: .imperial)
        XCTAssertTrue(metric.contains("km"))
        XCTAssertTrue(imperial.contains("mi"))
        XCTAssertFalse(imperial.contains("km"))
    }

    func testVoiceNoteSessionRemembersOnlyExistingFiles() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wave6-\(UUID().uuidString).m4a")
        try Data([1]).write(to: url)
        let key = "wave6-note-\(UUID().uuidString)"
        FeedVoiceNoteSession.remember(VoiceNoteFile(url: url, levels: [], duration: 1), for: key)
        XCTAssertEqual(FeedVoiceNoteSession.file(for: key)?.url, url)
        XCTAssertTrue(FeedVoiceNoteSession.owns(key: key, playingURL: url))
        XCTAssertFalse(FeedVoiceNoteSession.owns(key: key, playingURL: URL(fileURLWithPath: "/tmp/autre.m4a")))
        XCTAssertFalse(FeedVoiceNoteSession.owns(key: key, playingURL: nil))
        try FileManager.default.removeItem(at: url)
        XCTAssertNil(FeedVoiceNoteSession.file(for: key))
    }
}

final class Wave6FeedSignalsResetTests: XCTestCase {
    private actor Recorder {
        private(set) var bodies: [Data] = []
        func append(_ data: Data) { bodies.append(data) }
    }

    private final class SpyAPI: APIClientProtocol, @unchecked Sendable {
        let recorder = Recorder()
        func request<T: Decodable>(_ endpoint: APIEndpoint, as type: T.Type) async throws -> T {
            throw APIError.http(status: 500, code: nil, message: "", requestId: nil, retryAfter: nil)
        }
        func request(_ endpoint: APIEndpoint) async throws { await recorder.append(endpoint.body ?? Data()) }
        func uploadMultipart<T: Decodable>(
            path: String, fields: [String: String], fileField: String,
            fileName: String, mimeType: String, data: Data, as type: T.Type
        ) async throws -> T {
            throw APIError.http(status: 500, code: nil, message: "", requestId: nil, retryAfter: nil)
        }
    }

    private struct Batch: Decodable {
        struct Signal: Decodable { let postId: String; let signalType: String }
        let signals: [Signal]
    }

    private func sent(_ api: SpyAPI, atLeast count: Int) async -> [[String]] {
        for _ in 0..<1000 {
            let batches = await api.recorder.bodies.compactMap { try? JSONDecoder().decode(Batch.self, from: $0) }
            if batches.count >= count { return batches.map { $0.signals.map { "\($0.signalType) \($0.postId)" } } }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return []
    }

    func testResetForgetsWhatTheOldAccountHadSeen() async {
        let api = SpyAPI()
        let collector = FeedSignalsCollector(api: api)
        await collector.didAppear("p1")          // compte A
        await collector.flushNow()
        let first = await sent(api, atLeast: 1)
        XCTAssertEqual(first, [["view p1"]])
        await collector.reset()                  // changement de compte
        await collector.didAppear("p1")          // compte B voit le même post : sa première vue compte
        await collector.flushNow()
        let both = await sent(api, atLeast: 2)
        XCTAssertEqual(both, [["view p1"], ["view p1"]])
    }

    func testResetNeverSendsTheOldAccountSignals() async {
        let api = SpyAPI()
        let collector = FeedSignalsCollector(api: api)
        await collector.didAppear("p-ancien")    // compte A : en attente d'envoi
        await collector.reset()
        await collector.didAppear("p-nouveau")   // compte B
        await collector.flushNow()
        let batches = await sent(api, atLeast: 1)
        XCTAssertEqual(batches, [["view p-nouveau"]])
    }
}
