import XCTest
@testable import SignalQuest

/// Vague 6 : droits gardés pendant une coupure, lus au lancement, onglet retouché,
/// valeur d'avant du repli iOS 16, « Ma semaine », amis en direct et badges.
@MainActor
final class Wave6AccountStateTests: XCTestCase {
    private let readAt = Date(timeIntervalSince1970: 1_800_000_000)

    private static let premium = #"""
    {"version":1,"tier":"premium","subscription":{"channel":"stripe","state":"active","tier":"premium",
     "autoRenew":true,"currentPeriodEnd":"2027-06-15T11:00:00Z"}}
    """#
    /// Fin d'accès servie 24 h après la lecture (1 800 000 000 = 15/01/2027 08:00 UTC).
    private static let endingSoon = #"""
    {"version":1,"tier":"premium","subscription":{"channel":"stripe","state":"active","tier":"premium",
     "autoRenew":false,"currentPeriodEnd":"2027-01-16T08:00:00Z"}}
    """#
    private static let free = #"{"version":1,"tier":"free","subscription":null}"#

    private func makeStore(_ replies: [String?], clock: Clock = Clock()) -> (EntitlementsStore, EntitlementsReplyStub) {
        let api = EntitlementsReplyStub(replies: replies)
        return (EntitlementsStore(api: api, observesTransactions: false, now: { clock.now }), api)
    }

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.withLock { value } }
        func advance(by seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
    }

    private func activate(_ name: String) {
        LocalAccountScope.deactivate()
        LocalAccountScope.activate(userId: "wave6-\(name)-\(UUID().uuidString)")
    }

    // MARK: CPT-2

    func testFailedReadKeepsTheLastKnownPremiumButStillBlocksPurchase() async {
        defer { LocalAccountScope.deactivate() }
        activate("keep")
        let (store, _) = makeStore([Self.premium, nil])
        await store.refreshBackendSnapshot()
        await store.refreshBackendSnapshot()
        XCTAssertEqual(store.confirmedServerTier, .premium, "Une coupure ne rend pas gratuit un abonné")
        XCTAssertEqual(store.eligibility, .backendUnavailable, "Sans lecture fiable, aucun achat n'est proposé")
    }

    func testAServedEndOfSubscriptionAlwaysApplies() async {
        defer { LocalAccountScope.deactivate() }
        activate("end")
        let (store, _) = makeStore([Self.premium, Self.free])
        await store.refreshBackendSnapshot()
        await store.refreshBackendSnapshot()
        XCTAssertEqual(store.confirmedServerTier, .free)
    }

    func testLastKnownRightsStopAtTheServedEndDateAndAfterTheOfflineWindow() async {
        defer { LocalAccountScope.deactivate() }
        activate("bounds")
        let clock = Clock()
        let (store, _) = makeStore([Self.premium, nil, nil, nil], clock: clock)
        await store.refreshBackendSnapshot()
        clock.advance(by: LastServedEntitlements.offlineWindow - 60)
        await store.refreshBackendSnapshot()
        XCTAssertEqual(store.confirmedServerTier, .premium)
        clock.advance(by: 120)
        await store.refreshBackendSnapshot()
        XCTAssertEqual(store.confirmedServerTier, .free, "Au-delà de la borne hors ligne")
    }

    func testLastKnownRightsStopAtTheServedEndDate() async {
        defer { LocalAccountScope.deactivate() }
        activate("end-date")
        let clock = Clock()
        let (store, _) = makeStore([Self.endingSoon, nil, nil], clock: clock)
        await store.refreshBackendSnapshot()
        clock.advance(by: 23 * 3600)
        await store.refreshBackendSnapshot()
        XCTAssertEqual(store.confirmedServerTier, .premium)
        clock.advance(by: 2 * 3600)
        await store.refreshBackendSnapshot()
        XCTAssertEqual(store.confirmedServerTier, .free, "La date de fin servie est dépassée, dans la fenêtre hors ligne")
    }

    func testACancelledReadDoesNotExtendTheOfflineWindow() async {
        defer { LocalAccountScope.deactivate() }
        activate("cancelled")
        let clock = Clock()
        let (store, _) = makeStore([Self.premium, EntitlementsReplyStub.cancelled, nil], clock: clock)
        await store.refreshBackendSnapshot()
        clock.advance(by: LastServedEntitlements.offlineWindow - 60)
        await store.refreshBackendSnapshot()
        clock.advance(by: 120)
        await store.refreshBackendSnapshot()
        XCTAssertEqual(store.confirmedServerTier, .free, "Seule une réponse du serveur redonne trois jours")
    }

    func testAnotherAccountNeverInheritsTheLastKnownRights() async {
        defer { LocalAccountScope.deactivate() }
        activate("A")
        let (store, _) = makeStore([Self.premium, nil])
        await store.refreshBackendSnapshot()
        activate("B")
        XCTAssertEqual(store.confirmedServerTier, .free)
        await store.refreshBackendSnapshot()
        XCTAssertEqual(store.confirmedServerTier, .free, "Lecture en échec pour B : rien venu de A")
    }

    func testVisibleStateKeepsRightsWhileReadingOnlyForTheSameAccount() throws {
        defer { LocalAccountScope.deactivate() }
        activate("loading")
        let session = try XCTUnwrap(LocalAccountScope.sessionSnapshot())
        let snapshot = EntitlementSnapshot(tier: .premium, source: .backend, period: nil, status: .active, expiresAt: nil)
        let served = LastServedEntitlements(snapshot: snapshot, session: session, readAt: readAt)
        XCTAssertEqual(EntitlementsStore.visibleState(stored: .loading, lastServed: served, session: session, now: readAt),
                       .available(snapshot))
        XCTAssertEqual(EntitlementsStore.visibleState(stored: .loading, lastServed: nil, session: session, now: readAt), .loading)
        activate("other")
        let other = try XCTUnwrap(LocalAccountScope.sessionSnapshot())
        XCTAssertEqual(EntitlementsStore.visibleState(stored: .unavailable("x"), lastServed: served, session: other, now: readAt),
                       .unavailable("x"))
    }

    // MARK: CPT-1

    func testRightsAreReadAtLaunchWithoutAnyAppleTransaction() async {
        defer { LocalAccountScope.deactivate() }
        activate("launch")
        let (store, api) = makeStore([nil, Self.premium])
        let first = await store.reconcileAppStoreTransactions()
        XCTAssertTrue(first)
        XCTAssertEqual(api.reads, 1)
        let retried = await store.reconcileAppStoreTransactions()
        XCTAssertTrue(retried, "Une lecture en échec est retentée au retour au premier plan")
        XCTAssertEqual(store.confirmedServerTier, .premium)
        let again = await store.reconcileAppStoreTransactions()
        XCTAssertFalse(again)
        XCTAssertEqual(api.reads, 2, "Des droits servis ne sont pas relus à chaque retour")
    }

    // MARK: CPB-1

    /// iPad, deux colonnes : la liste remonte, jamais la conversation ouverte, plus large.
    func testMessagesScrollsItsListNotTheOpenConversation() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 1000, height: 700))
        let list = UIScrollView(frame: CGRect(x: 0, y: 0, width: 340, height: 700))
        let thread = UIScrollView(frame: CGRect(x: 340, y: 0, width: 660, height: 700))
        let carousel = UIScrollView(frame: CGRect(x: 0, y: 0, width: 340, height: 80))
        carousel.contentSize = CGSize(width: 900, height: 80)
        [list, thread].forEach { $0.contentSize = CGSize(width: $0.bounds.width, height: 2000); root.addSubview($0) }
        list.addSubview(carousel)
        XCTAssertIdentical(SQTabReselectionAnchor.Controller.primaryScrollView(in: root, leading: true), list)
        XCTAssertIdentical(SQTabReselectionAnchor.Controller.primaryScrollView(in: root), thread)
    }

    func testReselectionActions() {
        func resolve(_ tab: AppRouter.AppTab, depth: Int, modal: Bool = false, text: Bool = false, busy: Bool = false) -> SQTabReselectionAction {
            SQTabReselectionAction.resolve(tab: tab, stackDepth: depth, hasModal: modal,
                                           hasTextInProgress: text, hasWorkInProgress: busy)
        }
        XCTAssertEqual(resolve(.home, depth: 3), .popToRoot)
        XCTAssertEqual(resolve(.messages, depth: 2), .popToRoot)
        XCTAssertEqual(resolve(.home, depth: 1), .scrollToTop)
        XCTAssertEqual(resolve(.speed, depth: 1), .scrollToTop)
        XCTAssertEqual(resolve(.map, depth: 1), .nothing, "À la racine, la carte ne bouge pas")
        XCTAssertEqual(resolve(.map, depth: 2), .popToRoot)
        XCTAssertEqual(resolve(.community, depth: 2), .nothing, "Communauté garde son geste")
        XCTAssertEqual(resolve(.speed, depth: 2, busy: true), .nothing, "Un test en cours n'est jamais coupé")
        XCTAssertEqual(resolve(.messages, depth: 2, text: true), .nothing, "Un texte en cours n'est jamais perdu")
        XCTAssertEqual(resolve(.home, depth: 2, modal: true), .nothing)
        XCTAssertEqual(resolve(.home, depth: 1, modal: true), .nothing)
        XCTAssertEqual(resolve(.speed, depth: 1, busy: true), .scrollToTop)
    }

    // MARK: AG4-1

    func testPreviousValueStartsAtTheCreationValue() {
        var tracker = SQPreviousValue<String?>(startingAt: nil)
        XCTAssertNil(tracker.advance(to: "a"), "Le premier changement part de la valeur de départ, pas de la nouvelle")
        XCTAssertEqual(tracker.advance(to: "b"), "a")
        XCTAssertEqual(tracker.advance(to: nil), "b")
    }

    // MARK: CPB-6

    func testWeekWithoutTheMemberReadsZeroAndInvitesOnlyWithoutFriends() {
        let others = [
            PointsLeaderboardEntry(rank: 1, userId: "f1", name: "A", avatarUrl: nil, points: 900, periodPoints: 40, level: 3),
        ]
        let result = PointsLeaderboardResult(scope: "friends", period: "week", entries: others, currentUserRank: nil)
        let withFriends = SignalQuestHomeView.WeekSummary.make(result: result, userId: "me", friendCount: 20)
        XCTAssertEqual(withFriends.points, 0, "Le serveur a répondu : zéro point, pas un tiret")
        XCTAssertEqual(withFriends.hasFriends, true)
        XCTAssertEqual(withFriends.friendsCount, 1)
        let alone = SignalQuestHomeView.WeekSummary.make(
            result: PointsLeaderboardResult(scope: "friends", period: "week", entries: [], currentUserRank: nil),
            userId: "me", friendCount: 0)
        XCTAssertEqual(alone.hasFriends, false)
        let unknown = SignalQuestHomeView.WeekSummary.make(result: result, userId: "me", friendCount: nil)
        XCTAssertNil(unknown.hasFriends, "Liste d'amis illisible : pas d'invitation")
        let mine = PointsLeaderboardEntry(rank: 2, userId: "me", name: "Moi", avatarUrl: nil, points: 500, periodPoints: 12, level: 2)
        let present = SignalQuestHomeView.WeekSummary.make(
            result: PointsLeaderboardResult(scope: "friends", period: "week", entries: others + [mine], currentUserRank: 2),
            userId: "me", friendCount: 1)
        XCTAssertEqual(present.points, 12)
        XCTAssertEqual(present.rank, 2)
    }

    // MARK: FIN-2

    func testFailedFriendsReadKeepsTheLastListAndSaysItIsStale() {
        let friend = SocialFriendLive(id: "f", name: "Camille", avatarUrl: nil, presence: nil, location: nil,
                                      radio: nil, privacy: nil)
        let failed = HomeLiveFriendsRefresh.apply(fetched: nil, current: [friend])
        XCTAssertEqual(failed.friends, [friend])
        XCTAssertTrue(failed.failed)
        let ok = HomeLiveFriendsRefresh.apply(fetched: [], current: [friend])
        XCTAssertEqual(ok.friends, [])
        XCTAssertFalse(ok.failed, "Une réponse vide est une réponse")
        XCTAssertNil(HomeLiveFriendsRefresh.apply(fetched: nil, current: nil).friends)
    }

    // MARK: FIN-1

    func testBadgeTotalWaitsForTheCatalog() async {
        let earned = GamificationBadge(id: "b1", title: "Un", description: nil, iconUrl: nil, unlockedAt: Date(), tier: nil)
        let service = BadgeServiceStub(profile: GamificationProfile(level: 1, points: 10, xpToNextLevel: nil,
                                                                    consecutiveDays: 0, badges: [earned]))
        let model = GamificationViewModel(service: service)
        service.catalogFails = true
        await model.load()
        XCTAssertFalse(model.catalogLoaded, "Sans catalogue, ni total ni barre")
        XCTAssertTrue(model.catalogFailed)
        service.catalogFails = false
        await model.reloadCatalog()
        XCTAssertTrue(model.catalogLoaded)
        XCTAssertFalse(model.catalogFailed)
        service.catalogFails = true
        await model.load()
        XCTAssertTrue(model.catalogLoaded, "Un catalogue déjà lu reste")
        XCTAssertFalse(model.catalogFailed)
    }
}

private final class EntitlementsReplyStub: APIClientProtocol, @unchecked Sendable {
    private let lock = NSLock()
    static let cancelled = "annulée"
    private let replies: [String?]
    private var count = 0
    var reads: Int { lock.withLock { count } }
    init(replies: [String?]) { self.replies = replies }

    func request<T: Decodable>(_ endpoint: APIEndpoint, as type: T.Type) async throws -> T {
        guard endpoint.path == EntitlementsStore.entitlementsEndpoint else { throw URLError(.badURL) }
        let index = lock.withLock { count += 1; return count - 1 }
        if replies[min(index, replies.count - 1)] == Self.cancelled { throw CancellationError() }
        guard let payload = replies[min(index, replies.count - 1)] else {
            throw APIError.http(status: 503, code: nil, message: "", requestId: nil, retryAfter: nil)
        }
        return try JSONDecoder.signalQuest.decode(type, from: Data(payload.utf8))
    }

    func request(_ endpoint: APIEndpoint) async throws { throw URLError(.badURL) }

    func uploadMultipart<T: Decodable>(
        path: String, fields: [String: String], fileField: String,
        fileName: String, mimeType: String, data: Data, as type: T.Type
    ) async throws -> T { throw URLError(.badURL) }
}

private final class BadgeServiceStub: GamificationServicing, @unchecked Sendable {
    private let lock = NSLock()
    private let storedProfile: GamificationProfile
    private var failsCatalog = false
    var catalogFails: Bool {
        get { lock.withLock { failsCatalog } }
        set { lock.withLock { failsCatalog = newValue } }
    }
    init(profile: GamificationProfile) { storedProfile = profile }

    func profile() async throws -> GamificationProfile { storedProfile }
    func catalog() async throws -> [GamificationBadge] {
        if catalogFails { throw URLError(.notConnectedToInternet) }
        return storedProfile.badges
    }
    func events() async throws -> [GamificationEvent] { [] }
    func territories(south: Double, west: Double, north: Double, east: Double,
                     marketCode: String?, operatorKey: String?) async throws -> TerritoryGrid {
        throw URLError(.badURL)
    }
}
