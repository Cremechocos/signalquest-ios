import os
import XCTest
@testable import SignalQuest

/// Audit perf du 22/12 : file de rotation, dates ISO partagées, cache photo privé.
final class RotationAndCacheCountingTests: XCTestCase {
    /// CHG-3 : un passage qui retire des conversations de la file n'est pas un échec ; la suite
    /// repart tout de suite, sans tentative comptée ni pause d'une heure.
    func testRotationPassThatAdvancesIsNotCountedAsFailure() async throws {
        let session = LocalAccountSession(ownerScopeId: "user:rotation-progress-fixture", sessionId: UUID().uuidString)
        let clock = OSAllocatedUnfairLock<Int64>(initialState: 1_000)
        let backlog = E2EEV2RotationBacklog(
            store: InMemoryTokenStore(), now: { clock.withLock { $0 } }, current: { $0 == session },
            publish: { _, write in try write() }
        )
        let ids = (0..<45).map { String(format: "conversation_rotation_%04d", $0) }
        try backlog.request(session, conversations: ids)
        let rotated = OSAllocatedUnfairLock<Int>(initialState: 0)
        let drain = E2EEV2RotationDrain()
        let deps = E2EEV2RotationDrainDependencies(
            isCurrent: { true }, activationEnabled: { true },
            pending: { .success([]) },
            rotate: { _, _ in rotated.withLock { $0 += 1 }; return .noAction },
            now: { clock.withLock { $0 } }
        )
        var passes = 0
        while try await drain.run(session: session, backlog: backlog, dependencies: deps, limit: 20) {
            passes += 1
            let state = try backlog.snapshot(session)
            XCTAssertEqual(state.attempts, 0, "Un passage qui avance ne compte pas comme un échec")
            XCTAssertEqual(state.notBeforeMs, 0)
            XCTAssertLessThan(passes, 10)
        }
        XCTAssertEqual(passes, 2)
        XCTAssertEqual(rotated.withLock { $0 }, 45)
        XCTAssertFalse(try backlog.snapshot(session).hasWork)
        XCTAssertEqual(try backlog.snapshot(session).phase, .complete)
    }

    /// PRF-3 : mêmes dates acceptées que les anciens formateurs recréés à chaque appel.
    func testInternetDateParsingAcceptsTheSameFormsAsBefore() {
        XCTAssertEqual(SQDateParsing.parseInternetDate("2026-12-22T10:00:00.250Z")?.timeIntervalSince1970, 1_797_933_600.25)
        XCTAssertEqual(SQDateParsing.parseInternetDate("2026-12-22T10:00:00Z")?.timeIntervalSince1970, 1_797_933_600)
        XCTAssertEqual(SQDateParsing.parseInternetDate("2026-12-22T11:00:00+01:00")?.timeIntervalSince1970, 1_797_933_600)
        XCTAssertNil(SQDateParsing.parseInternetDate("2026-12-22T10:00:00"), "Sans fuseau : refusée, comme avant")
        XCTAssertNil(SQDateParsing.parseInternetDate("2026-12-22"))
        XCTAssertNil(SQDateParsing.parseInternetDate(""))
    }

    /// PRF-4 : le dossier n'est compté qu'une fois, puis balayé seulement au-delà du plafond.
    func testPrivateImageStoreScansTheFolderOnlyWhenOverTheLimit() {
        let namespace = "perf-" + UUID().uuidString
        let owner = "user:" + namespace
        defer { PrivateImageDiskCache.purge(ownerScopeId: owner) }
        let ownerNamespace = LocalAccountScope.storageNamespace(for: owner)
        func url(_ index: Int) -> URL { URL(string: "https://photos.example/\(namespace)/\(index).jpg")! }
        let photo = Data(repeating: 7, count: 100)
        let before = PrivateImageDiskCache.directoryScanCount
        for index in 0..<20 {
            PrivateImageDiskCache.store(photo, for: url(index), ownerNamespace: ownerNamespace, limit: 10_000)
        }
        XCTAssertEqual(PrivateImageDiskCache.directoryScanCount - before, 1, "Un seul compte de départ, aucun balayage ensuite")
        let beforeTrim = PrivateImageDiskCache.directoryScanCount
        for index in 20..<30 {
            PrivateImageDiskCache.store(photo, for: url(index), ownerNamespace: ownerNamespace, limit: 2_500)
        }
        XCTAssertGreaterThan(PrivateImageDiskCache.directoryScanCount, beforeTrim, "Au-delà du plafond, le dossier est balayé")
        var kept = 0
        for index in 0..<30 where PrivateImageDiskCache.data(for: url(index), ownerNamespace: ownerNamespace) != nil { kept += 1 }
        XCTAssertLessThanOrEqual(kept, 25)
        XCTAssertNotNil(PrivateImageDiskCache.data(for: url(29), ownerNamespace: ownerNamespace), "La dernière écrite reste")
    }
}
