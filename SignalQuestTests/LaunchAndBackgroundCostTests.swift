import XCTest
@testable import SignalQuest

/// Coûts de lancement et d'arrière-plan : réveils demandés seulement s'il reste un envoi,
/// capacité biométrique lue une fois, trousseau verrouillé sans fausse alerte, valeurs du
/// profil gardées par compte, session réseau sans cache, déconnexion sans réseau.
@MainActor
final class LaunchAndBackgroundCostTests: XCTestCase {
    private var savedProbe: (@MainActor () async -> Bool)?
    private var savedSubmit: (() -> Void)?
    private var savedCancel: (() -> Void)?

    override func setUp() {
        super.setUp()
        savedProbe = PendingQueueBackgroundTasks.pendingWorkProbe
        savedSubmit = PendingQueueBackgroundTasks.submitWake
        savedCancel = PendingQueueBackgroundTasks.cancelWake
    }

    override func tearDown() {
        PendingQueueBackgroundTasks.pendingWorkProbe = savedProbe
        if let savedSubmit { PendingQueueBackgroundTasks.submitWake = savedSubmit }
        if let savedCancel { PendingQueueBackgroundTasks.cancelWake = savedCancel }
        super.tearDown()
    }

    // MARK: PRF-A1 : réveils

    func testWakeStaysRequestedWhenNoProbeIsInstalled() async {
        var submits = 0, cancels = 0
        PendingQueueBackgroundTasks.pendingWorkProbe = nil
        PendingQueueBackgroundTasks.submitWake = { submits += 1 }
        PendingQueueBackgroundTasks.cancelWake = { cancels += 1 }

        await PendingQueueBackgroundTasks.schedule().value

        XCTAssertEqual(submits, 1)
        XCTAssertEqual(cancels, 0)
    }

    func testWakeIsWithdrawnWhenEveryQueueIsEmpty() async {
        var submits = 0, cancels = 0
        PendingQueueBackgroundTasks.pendingWorkProbe = { false }
        PendingQueueBackgroundTasks.submitWake = { submits += 1 }
        PendingQueueBackgroundTasks.cancelWake = { cancels += 1 }

        await PendingQueueBackgroundTasks.schedule().value

        // Demandé tout de suite (l'app peut être suspendue), retiré dès que la file est dite vide.
        XCTAssertEqual(submits, 1)
        XCTAssertEqual(cancels, 1)
    }

    func testWakeIsKeptWhenAQueueHoldsSomething() async {
        var cancels = 0
        PendingQueueBackgroundTasks.pendingWorkProbe = { true }
        PendingQueueBackgroundTasks.submitWake = {}
        PendingQueueBackgroundTasks.cancelWake = { cancels += 1 }

        await PendingQueueBackgroundTasks.schedule().value

        XCTAssertEqual(cancels, 0)
    }

    /// Une file se remplit pendant qu'une première sonde répond « vide » : le réveil reste.
    func testAnOlderProbeNeverWithdrawsANewerWake() async {
        var cancels = 0
        let gate = AsyncStream<Void>.makeStream()
        var answers = [false, true]
        PendingQueueBackgroundTasks.submitWake = {}
        PendingQueueBackgroundTasks.cancelWake = { cancels += 1 }
        PendingQueueBackgroundTasks.pendingWorkProbe = {
            let answer = answers.removeFirst()
            if !answer { for await _ in gate.stream { break } }
            return answer
        }

        let older = PendingQueueBackgroundTasks.schedule()
        await Task.yield()
        let newer = PendingQueueBackgroundTasks.schedule()
        await newer.value
        gate.continuation.yield()
        gate.continuation.finish()
        await older.value

        XCTAssertEqual(cancels, 0, "La sonde partie avant le remplissage retirait le réveil")
    }

    // MARK: PRF-6 : capacité biométrique

    func testBiometricCapabilityIsReadOnceThenReloadedOnDemand() async {
        let reads = LockedCounter()
        let cache = BiometricAuth.CapabilityCache {
            reads.increment()
            return BiometricAuth.Capability(kind: .faceID, canAuthenticateDeviceOwner: true)
        }

        for _ in 0..<50 { _ = cache.current }
        XCTAssertEqual(reads.value, 1, "Chaque reconstruction d'écran relisait le système")

        _ = await cache.reloadOffMain()
        XCTAssertEqual(reads.value, 2)
        XCTAssertEqual(cache.current.kind, .faceID)
        XCTAssertEqual(reads.value, 2)
    }

    // MARK: BUG-0 : trousseau verrouillé

    private func enrollment(deviceError: Error) -> E2EEAutoEnrollment {
        E2EEAutoEnrollment(.init(
            userId: "user_alice_00000000001", label: "iPhone",
            device: { throw deviceError },
            resetDevice: {},
            dueRotation: { nil },
            activateRotation: { _ in },
            sign: { $0 },
            post: { _, _, _ in .failure(.init(kind: .retryable, statusCode: 503, message: "x")) },
            readOwnAccount: { .inconclusive },
            revocation: { nil },
            recordRevocation: { _ in }
        ))
    }

    func testLockedKeychainIsRetriedLaterWithoutAFailureReport() async {
        for error in [E2EEV2DeviceIdentityError.locked as Error, KeychainError.unexpectedStatus(errSecInteractionNotAllowed)] {
            let outcome = await enrollment(deviceError: error).run()
            XCTAssertEqual(outcome, .retryLater)
            XCTAssertFalse(outcome.tracesAsFailure)
        }
    }

    func testARealIdentityFailureIsStillReported() async {
        let outcome = await enrollment(deviceError: E2EEV2DeviceIdentityError.invalidRecord).run()
        XCTAssertEqual(outcome, .failed("e2ee-auto-device-identity-unavailable"))
        XCTAssertTrue(outcome.tracesAsFailure)
    }

    // MARK: ACC-8 : valeurs du profil

    func testProfileSnapshotIsFreshForAMinuteAndOnlyForItsOwnAccount() {
        let cache = ProfileSnapshotCache()
        let start = Date(timeIntervalSince1970: 1_000_000)
        cache.store(userID: "a", stats: nil, progression: nil, weekRank: 3, reputation: nil, overview: nil,
                    unseenBugReplies: 2, statsLoadedAt: start)

        XCTAssertTrue(cache.statsAreFresh(for: "a", now: start.addingTimeInterval(59)))
        XCTAssertFalse(cache.statsAreFresh(for: "a", now: start.addingTimeInterval(61)))
        XCTAssertFalse(cache.statsAreFresh(for: "b", now: start))
        XCTAssertEqual(cache.snapshot(for: "a")?.weekRank, 3)
        XCTAssertNil(cache.snapshot(for: "b"), "Jamais les valeurs d'un autre compte")
    }

    func testProfileSnapshotKeepsTheStatsClockWhenOnlyTheTodoListIsRead() {
        let cache = ProfileSnapshotCache()
        let start = Date(timeIntervalSince1970: 1_000_000)
        cache.store(userID: "a", stats: nil, progression: nil, weekRank: nil, reputation: nil, overview: nil,
                    unseenBugReplies: 0, statsLoadedAt: start)
        cache.store(userID: "a", stats: nil, progression: nil, weekRank: nil, reputation: nil, overview: nil,
                    unseenBugReplies: 1, statsLoadedAt: nil)

        XCTAssertTrue(cache.statsAreFresh(for: "a", now: start.addingTimeInterval(10)))
        // Autre compte : l'heure d'avant ne passe jamais à celui-ci.
        cache.store(userID: "b", stats: nil, progression: nil, weekRank: nil, reputation: nil, overview: nil,
                    unseenBugReplies: 0, statsLoadedAt: nil)
        XCTAssertFalse(cache.statsAreFresh(for: "b", now: start.addingTimeInterval(10)))
    }

    func testProfileSnapshotIsEmptiedByClear() {
        let cache = ProfileSnapshotCache()
        cache.store(userID: "a", stats: nil, progression: nil, weekRank: 1, reputation: nil, overview: nil,
                    unseenBugReplies: 0, statsLoadedAt: Date())
        cache.clear()
        XCTAssertNil(cache.snapshot(for: "a"))
        XCTAssertFalse(cache.statsAreFresh(for: "a"))
    }

    // MARK: SEC-6 : pas de cache disque pour les réponses privées

    func testClientSessionKeepsNoURLCache() {
        XCTAssertNil(APIClient.makeSession().configuration.urlCache)
    }

    // MARK: SEC-7 : déconnexion sans réseau

    func testLogoutOfflineDoesNotAskTheServer() async {
        let service = MockAuthService()
        let session = AuthSessionViewModel(service: service)
        session.isOffline = { true }
        await session.logout()
        XCTAssertEqual(service.logoutReachability, [false])
    }

    func testLogoutOnlineAsksTheServer() async {
        let service = MockAuthService()
        let session = AuthSessionViewModel(service: service)
        session.isOffline = { false }
        await session.logout()
        XCTAssertEqual(service.logoutReachability, [true])
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
