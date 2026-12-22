import XCTest
@testable import SignalQuest

/// Lot trajets-mesures : brouillon de trajet (TRJ-1), précision de position
/// (DEC-2) et libellé réseau du widget (EXP-7).
final class TripCheckpointTests: XCTestCase {
    private var directory: URL!
    private var suiteName = ""
    private var previousUserId: String?

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("trip-checkpoint-\(UUID().uuidString)")
        suiteName = "trip-checkpoint-\(UUID().uuidString)"
        previousUserId = LocalAccountScope.currentUserId
        LocalAccountScope.activate(userId: "trip-checkpoint-user")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        if let previousUserId { LocalAccountScope.activate(userId: previousUserId) } else { LocalAccountScope.deactivate() }
        super.tearDown()
    }

    private func makeService() -> DriveTripSummaryService {
        DriveTripSummaryService(api: OfflineSummaryAPI(), serverId: { _ in nil },
                                defaults: UserDefaults(suiteName: suiteName)!,
                                now: { Date(timeIntervalSince1970: 1_793_000_600) },
                                checkpointDirectory: directory)
    }

    private func draft(id: String = "ios-drive-a", distance: Double = 12_000, tests: Int = 3,
                       endedAt: Date = Date(timeIntervalSince1970: 1_793_000_000)) -> DriveTripSummaryDraft {
        DriveTripSummaryDraft(
            clientTripId: id, ownerScopeId: LocalAccountScope.currentOwnerScopeId,
            startedAt: endedAt.addingTimeInterval(-1_800), endedAt: endedAt,
            distanceMeters: distance, testCount: tests, bytesUsed: 100_000_000,
            stoppedByDataCap: false, vpnActive: false, downloadAvgMbps: 90, downloadMaxMbps: 150,
            marketCode: nil, operatorKey: nil, speedtestClientIds: [], deviceModel: nil, osVersion: nil, appVersion: nil)
    }

    func testInterruptedTripIsClosedAtNextLaunchWithItsLastKeptValues() async {
        let before = makeService()
        await before.saveCheckpoint(draft(distance: 5_000, tests: 1), revision: 1)
        await before.saveCheckpoint(draft(distance: 12_000, tests: 3), revision: 2)
        // Nouveau processus : plus aucun état en mémoire, seul le disque reste.
        let after = makeService()
        let recovered = await after.recoverInterruptedTrip()
        XCTAssertTrue(recovered)
        let queued = await after.queued()
        XCTAssertEqual(queued.count, 1)
        XCTAssertEqual(queued.first?.distanceMeters, 12_000)
        XCTAssertEqual(queued.first?.testCount, 3)
        XCTAssertEqual(queued.first?.endedAt, Date(timeIntervalSince1970: 1_793_000_000))
        let leftover = await after.checkpoint()
        XCTAssertNil(leftover)
        let again = await after.recoverInterruptedTrip()
        XCTAssertFalse(again, "Un trajet n'est clos qu'une fois")
    }

    func testNormalStopLeavesNoDuplicate() async {
        let service = makeService()
        await service.saveCheckpoint(draft(distance: 5_000), revision: 1)
        await service.complete(draft(distance: 12_500))
        // Une écriture en retard après l'arrêt ne ressuscite pas le brouillon.
        await service.saveCheckpoint(draft(distance: 6_000), revision: 2)
        let leftover = await service.checkpoint()
        XCTAssertNil(leftover)
        let relaunched = makeService()
        let recovered = await relaunched.recoverInterruptedTrip()
        XCTAssertFalse(recovered)
        let queued = await relaunched.queued()
        XCTAssertEqual(queued.map(\.distanceMeters), [12_500])
    }

    func testRunningTripIsNotClosedByAFlush() async {
        let service = makeService()
        await service.saveCheckpoint(draft(), revision: 1)
        await service.flush()
        let queued = await service.queued()
        XCTAssertTrue(queued.isEmpty, "Un trajet suivi par ce processus tourne encore")
        let kept = await service.checkpoint()
        XCTAssertNotNil(kept)
        let running = await service.runningCount(ownerScopeId: LocalAccountScope.currentOwnerScopeId)
        XCTAssertEqual(running, 1, "la déconnexion doit l'annoncer")
        let other = await service.runningCount(ownerScopeId: "user:autre")
        XCTAssertEqual(other, 0)
    }

    func testOutOfOrderWriteIsIgnored() async {
        let service = makeService()
        await service.saveCheckpoint(draft(distance: 9_000), revision: 2)
        await service.saveCheckpoint(draft(distance: 4_000), revision: 1)
        let kept = await service.checkpoint()
        XCTAssertEqual(kept?.distanceMeters, 9_000)
    }

    func testEmptyInterruptedTripIsDropped() async {
        let before = makeService()
        await before.saveCheckpoint(draft(distance: 10, tests: 0), revision: 1)
        let after = makeService()
        let recovered = await after.recoverInterruptedTrip()
        XCTAssertFalse(recovered)
        let queued = await after.queued()
        XCTAssertTrue(queued.isEmpty)
        let leftover = await after.checkpoint()
        XCTAssertNil(leftover)
    }

    /// Un nouveau trajet lancé avant la reprise ne remplace pas le trajet interrompu sans le clore.
    func testANewTripFirstClosesTheInterruptedOne() async {
        let before = makeService()
        await before.saveCheckpoint(draft(id: "ios-drive-a"), revision: 4)
        let after = makeService()
        await after.saveCheckpoint(draft(id: "ios-drive-b", distance: 800, tests: 1), revision: 1)
        let queued = await after.queued()
        XCTAssertEqual(queued.map(\.clientTripId), ["ios-drive-a"])
        let kept = await after.checkpoint()
        XCTAssertEqual(kept?.clientTripId, "ios-drive-b")
    }

    /// Le trajet interrompu compte dans ce que la déconnexion supprimerait.
    func testInterruptedTripCountsAsUnsent() async {
        let before = makeService()
        await before.saveCheckpoint(draft(), revision: 1)
        let count = await makeService().pendingCount(ownerScopeId: LocalAccountScope.currentOwnerScopeId)
        XCTAssertEqual(count, 1)
    }

    /// Un trajet jamais parti après 7 jours est annoncé ; déjà reçu par le serveur, non.
    func testATripAbandonedAfterSevenDaysIsAnnouncedOnce() async {
        let service = makeService()
        let old = Date(timeIntervalSince1970: 1_793_000_600 - 8 * 24 * 3_600)
        await service.enqueue(draft(id: "ios-drive-old", endedAt: old))
        var received = draft(id: "ios-drive-known", endedAt: old)
        received.sentServerIdCount = 1
        await service.enqueue(received)
        let announced = expectation(forNotification: SQReturnedSubmission.didReturn, object: nil)
        await service.flush()
        await fulfillment(of: [announced], timeout: 2)
        let queued = await service.queued()
        XCTAssertTrue(queued.isEmpty)
    }

    func testCheckpointIsPerAccount() async {
        let service = makeService()
        await service.saveCheckpoint(draft(), revision: 1)
        LocalAccountScope.activate(userId: "trip-checkpoint-other")
        let other = makeService()
        let otherCheckpoint = await other.checkpoint()
        XCTAssertNil(otherCheckpoint)
        LocalAccountScope.activate(userId: "trip-checkpoint-user")
        let own = await makeService().checkpoint()
        XCTAssertNotNil(own)
    }
}

final class SpeedtestAccuracyAndWidgetLabelTests: XCTestCase {
    func testAccuracyBeyondServerCeilingIsNotSent() {
        let coarse = Coordinates(latitude: 48.85, longitude: 2.35, accuracy: 25_000)
        XCTAssertNil(coarse.withReportableAccuracy.accuracy)
        XCTAssertEqual(coarse.withReportableAccuracy.latitude, 48.85)
        let edge = Coordinates(latitude: 48.85, longitude: 2.35, accuracy: 10_000)
        XCTAssertEqual(edge.withReportableAccuracy.accuracy, 10_000)
        let precise = Coordinates(latitude: 48.85, longitude: 2.35, accuracy: 12)
        XCTAssertEqual(precise.withReportableAccuracy.accuracy, 12)
        let unknown = Coordinates(latitude: 48.85, longitude: 2.35)
        XCTAssertNil(unknown.withReportableAccuracy.accuracy)
        let invalid = Coordinates(latitude: 48.85, longitude: 2.35, accuracy: .nan)
        XCTAssertNil(invalid.withReportableAccuracy.accuracy)
    }

    func testWidgetNeverCarriesTheWifiName() {
        let wifi = SpeedtestRunResult(label: "iOS speedtest", downloadMbps: 100, downloadAverageMbps: 100,
                                      downloadMaxMbps: 100, uploadMbps: 50, pingMs: 10, durationSeconds: 10,
                                      connectionType: .wifi, wifiSSID: "MaisonDupont", createdAt: Date())
        XCTAssertEqual(SpeedtestService.widgetNetworkLabel(for: wifi), "Wi-Fi")
        let cellular = SpeedtestRunResult(label: "iOS speedtest", downloadMbps: 100, downloadAverageMbps: 100,
                                          downloadMaxMbps: 100, uploadMbps: 50, pingMs: 10, durationSeconds: 10,
                                          connectionType: .cellular, createdAt: Date())
        XCTAssertFalse(SpeedtestService.widgetNetworkLabel(for: cellular).isEmpty)
    }
}

private final class OfflineSummaryAPI: APIClientProtocol, @unchecked Sendable {
    func request<T: Decodable>(_ endpoint: APIEndpoint, as type: T.Type) async throws -> T { throw APIError.transport("offline") }
    func request(_ endpoint: APIEndpoint) async throws { throw APIError.transport("offline") }
    func uploadMultipart<T: Decodable>(
        path: String, fields: [String: String], fileField: String,
        fileName: String, mimeType: String, data: Data, as type: T.Type
    ) async throws -> T { throw APIError.cancelled }
}
