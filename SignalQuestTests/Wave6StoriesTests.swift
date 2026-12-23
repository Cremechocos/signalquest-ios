import XCTest
@testable import SignalQuest

/// Vague 6 : stories (pause, blocage, brouillon, relevé réseau, durées) et statut personnalisé.
@MainActor
final class Wave6StoriesTests: XCTestCase {
    // MARK: - CMB-1 : le toucher qui termine une pause ne change pas de story

    func testTouchEndingAPauseDoesNotNavigate() {
        XCTAssertFalse(StoryHoldTap.allowsNavigation(isHolding: true, holdJustEnded: false))
        XCTAssertFalse(StoryHoldTap.allowsNavigation(isHolding: false, holdJustEnded: true))
    }

    func testBriefTouchStillNavigates() {
        XCTAssertTrue(StoryHoldTap.allowsNavigation(isHolding: false, holdJustEnded: false))
    }

    // MARK: - COM-7 : après un blocage, la story d'une autre personne

    private func author(_ id: String) -> SocialFeedAuthor {
        SocialFeedAuthor(id: id, name: id, handle: nil, avatarUrl: nil, isFriend: nil, isFollowing: nil, liveRadio: nil)
    }

    private func story(_ id: String, by authorId: String) -> SocialStory {
        SocialStory(id: id, author: author(authorId), text: id, mediaUrl: nil, thumbnailUrl: nil, mediaKind: nil,
                    background: nil, metadata: nil, visibility: nil, status: nil, durationSeconds: nil,
                    createdAt: nil, expiresAt: nil, viewedByMe: nil, isMine: nil)
    }

    func testBlockingMovesToTheNextOtherAuthor() {
        let stories = [story("1", by: "a"), story("2", by: "a"), story("3", by: "b"), story("4", by: "c")]
        XCTAssertEqual(StoryBlockNavigation.nextStoryID(afterBlocking: "a", in: stories, currentID: "1"), "3")
    }

    func testBlockingFallsBackToThePreviousOtherAuthor() {
        let stories = [story("1", by: "b"), story("2", by: "a"), story("3", by: "a")]
        XCTAssertEqual(StoryBlockNavigation.nextStoryID(afterBlocking: "a", in: stories, currentID: "3"), "1")
    }

    func testBlockingTheOnlyAuthorClosesTheViewer() {
        let stories = [story("1", by: "a"), story("2", by: "a")]
        XCTAssertNil(StoryBlockNavigation.nextStoryID(afterBlocking: "a", in: stories, currentID: "1"))
    }

    // MARK: - CPT-2 : pas de cadenas tant que les droits ne sont pas lus

    func testLockOnlyWhenRightsAreKnownAndNotPremium() {
        XCTAssertTrue(StoryTTLPolicy.showsLock(hours: 48, isPremium: false, rightsKnown: true))
        XCTAssertFalse(StoryTTLPolicy.showsLock(hours: 48, isPremium: false, rightsKnown: false))
        XCTAssertFalse(StoryTTLPolicy.showsLock(hours: 72, isPremium: true, rightsKnown: true))
        XCTAssertFalse(StoryTTLPolicy.showsLock(hours: 24, isPremium: false, rightsKnown: true))
    }

    // MARK: - ACC-2 : statut personnalisé

    func testCustomStatusKeepsInnerSpacesAndTrimsTheEnds() {
        XCTAssertEqual(LivePresenceService.normalizedCustomStatus("  En route  "), "En route")
        XCTAssertNil(LivePresenceService.normalizedCustomStatus("   "))
        XCTAssertNil(LivePresenceService.normalizedCustomStatus(nil))
    }

    func testCustomStatusIsBoundedLikeTheServer() {
        let long = String(repeating: "a", count: LivePresenceService.customStatusMaxLength + 20)
        XCTAssertEqual(LivePresenceService.normalizedCustomStatus(long)?.count, LivePresenceService.customStatusMaxLength)
    }

    // MARK: - FIN-10 : relevé réseau

    func testRadioAvailabilityRules() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fresh = now.addingTimeInterval(-(LivePresenceService.storyRadioFreshness - 1))
        let stale = now.addingTimeInterval(-(LivePresenceService.storyRadioFreshness + 1))
        func rule(_ loaded: Bool, _ shares: Bool, _ at: Date?) -> StoryRadioAvailability {
            LivePresenceService.radioAvailability(settingsLoaded: loaded, sharesRadio: shares, lastAcceptedAt: at, now: now)
        }
        XCTAssertEqual(rule(true, true, fresh), .ready)
        XCTAssertEqual(rule(true, true, stale), .noRecentReading)
        XCTAssertEqual(rule(true, true, nil), .noRecentReading)
        XCTAssertEqual(rule(true, false, fresh), .sharingOff)
        XCTAssertEqual(rule(false, false, nil), .noRecentReading, "Réglages non lus : on ne prétend pas que le partage est coupé")
    }

    func testRadioFreshnessStaysUnderTheServerLimit() {
        XCTAssertLessThan(LivePresenceService.storyRadioFreshness, 180)
    }

    private final class FakeRadio: StoryRadioSharing {
        var result: StoryRadioAvailability
        private(set) var refreshes = 0
        init(_ result: StoryRadioAvailability) { self.result = result }
        func storyRadioAvailability() -> StoryRadioAvailability { result }
        func refreshRadioForStory() async -> StoryRadioAvailability { refreshes += 1; return result }
    }

    private final class FakeStories: StoriesServicing, @unchecked Sendable {
        private let lock = NSLock()
        private var created = 0
        var createdCount: Int { lock.withLock { created } }
        func list() async throws -> [SocialStory] { [] }
        func create(text: String?, mediaUrl: URL?, thumbnailUrl: URL?, mediaKind: String?, displayDurationSeconds: Int,
                    visibility: String, ttlHours: Int, hiddenUserIds: [String], background: String?, attachRadio: Bool,
                    metadata: [String: JSONValue]?) async throws -> SocialStory? { lock.withLock { created += 1 }; return nil }
        func create(text: String?, mediaUrl: URL?, thumbnailUrl: URL?, mediaKind: String?, displayDurationSeconds: Int,
                    visibility: String, ttlHours: Int, hiddenUserIds: [String], background: String?, attachRadio: Bool,
                    metadata: [String: JSONValue]?, idempotencyKey: String?) async throws -> SocialStory? {
            lock.withLock { created += 1 }
            return nil
        }
        func uploadMedia(data: Data) async throws -> StoryUpload { throw URLError(.badURL) }
        func markViewed(_ storyId: String) async throws {}
        func delete(_ storyId: String) async throws {}
        func viewers(storyId: String) async throws -> [StoryViewerEntry] { [] }
        func closeFriends() async throws -> [CloseFriend] { [] }
        func setCloseFriends(userIds: [String]) async throws -> [String] { [] }
    }

    private func makeModel(_ stories: FakeStories = FakeStories()) -> StoryComposerViewModel {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let api = APIClient(config: .test, credentials: CredentialStore(tokenStore: InMemoryTokenStore()),
                            session: URLSession(configuration: configuration))
        return StoryComposerViewModel(service: stories, friendsService: FriendsService(api: api))
    }

    func testNetworkToolStaysOffWithoutAReading() async {
        let model = makeModel()
        model.radioSource = FakeRadio(.noRecentReading)
        await model.toggleRadio()
        XCTAssertFalse(model.attachRadio)
        XCTAssertNotNil(model.errorMessage)
    }

    func testNetworkToolStaysOffWhenSharingIsOff() async {
        let model = makeModel()
        model.radioSource = FakeRadio(.sharingOff)
        await model.toggleRadio()
        XCTAssertFalse(model.attachRadio)
        XCTAssertNotNil(model.errorMessage)
    }

    func testNetworkToolTurnsOnWithAReadingAndOffAgain() async {
        let model = makeModel()
        model.radioSource = FakeRadio(.ready)
        await model.toggleRadio()
        XCTAssertTrue(model.attachRadio)
        XCTAssertNil(model.errorMessage)
        await model.toggleRadio()
        XCTAssertFalse(model.attachRadio)
    }

    func testStoryDoesNotLeaveWithoutTheReadingItAnnounced() async {
        let stories = FakeStories()
        let model = makeModel(stories)
        let radio = FakeRadio(.ready)
        model.radioSource = radio
        await model.toggleRadio()
        model.text = "Salut"
        radio.result = .noRecentReading
        await model.publish()
        XCTAssertEqual(stories.createdCount, 0)
        XCTAssertFalse(model.didPublish)
        XCTAssertFalse(model.attachRadio)
        XCTAssertNotNil(model.errorMessage)
    }

    func testStoryWithAFreshReadingIsSent() async {
        let stories = FakeStories()
        let model = makeModel(stories)
        model.radioSource = FakeRadio(.ready)
        await model.toggleRadio()
        await model.publish()
        XCTAssertEqual(stories.createdCount, 1)
        XCTAssertTrue(model.didPublish)
    }

    // MARK: - CMB-6 : rien à perdre = fermeture directe

    func testDraftDetection() {
        let model = makeModel()
        XCTAssertFalse(model.hasDraft)
        model.text = "   "
        XCTAssertFalse(model.hasDraft, "Des espaces ne sont pas un texte")
        model.background = .ocean
        model.attachRadio = true
        XCTAssertFalse(model.hasDraft, "Un fond ou un relevé joint ne se perd pas")
        model.text = "Salut"
        XCTAssertTrue(model.hasDraft)
    }

    func testDraftWithAPhoto() throws {
        let model = makeModel()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        model.loadCapturedPhoto(try XCTUnwrap(image.jpegData(compressionQuality: 0.9)))
        XCTAssertTrue(model.hasDraft)
        model.removePhoto()
        XCTAssertFalse(model.hasDraft)
    }
}
