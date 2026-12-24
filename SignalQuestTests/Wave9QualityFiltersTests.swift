import os
import XCTest
@testable import SignalQuest

/// Vague 9 : filets de qualité (QLT-5, QLT-6), format d'`op` du journal (CHG-7) et file des rotations d'époque.
@MainActor
final class Wave9QualityFiltersTests: XCTestCase {
    private var repository: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    // MARK: QLT-5

    /// Chaque chemin de la liste de couverture doit viser un fichier qui existe : un fichier renommé
    /// sortirait sinon du contrôle sans bruit.
    func testCoveragePathsAllPointToExistingFiles() throws {
        let list = try String(contentsOf: repository.appendingPathComponent("ci_scripts/critical_coverage_paths.txt"), encoding: .utf8)
        let paths = list.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && $0 != "[surveillés]" }
        XCTAssertGreaterThan(paths.count, 6, "La liste ne surveille plus que les six fichiers d'origine")
        for path in paths {
            XCTAssertTrue(FileManager.default.fileExists(atPath: repository.appendingPathComponent(path).path), path)
        }
    }

    // MARK: QLT-6

    /// Point d'entrée de rejeu déclaré dans `Services/` → files qu'il alimente dans `makePendingQueues`.
    /// Un nouveau `retryPending…` absent d'ici fait échouer le test : l'ajouter aussi à `pendingQueueSteps`.
    private let entryPoints: [String: [String]] = [
        "retryPendingSaves": ["speedtests"],
        "retryPendingSavesReporting": [],
        "retryPendingPosts": ["posts"],
        "retryPendingTextMessages": ["texts"],
        "retryPendingAttachments": ["attachments"],
        "retryPendingMediaSends": ["media"],
        "retryPending": ["sites", "experiences", "bugReports"],
    ]
    /// Files rejouées sans point d'entrée `retryPending…`.
    private let otherQueues = ["tripSummaries", "postDeletions", "v2Texts"]

    func testPendingQueuesMatchTheDurableQueuesThatExist() throws {
        let folder = repository.appendingPathComponent("SignalQuestApp/Services")
        var declaredIn: [String: Set<String>] = [:]
        let pattern = try NSRegularExpression(pattern: #"func (retryPending\w*)\([^)]*\)[^{\n]*\{\s*$"#)
        for file in try FileManager.default.contentsOfDirectory(atPath: folder.path) where file.hasSuffix(".swift") {
            let source = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
            for line in source.components(separatedBy: "\n") {
                let range = NSRange(line.startIndex..., in: line)
                guard let match = pattern.firstMatch(in: line, range: range), let name = Range(match.range(at: 1), in: line) else { continue }
                declaredIn[String(line[name]), default: []].insert(file)
            }
        }
        XCTAssertEqual(Set(declaredIn.keys), Set(entryPoints.keys),
                       "Point d'entrée de rejeu ajouté, retiré ou renommé : mettre à jour pendingQueueSteps puis ce test")
        XCTAssertEqual(declaredIn["retryPending"]?.count, entryPoints["retryPending"]?.count,
                       "Un service de plus (ou de moins) porte retryPending() : une file manque")

        let expected = Set(entryPoints.values.flatMap { $0 } + otherQueues)
        let names = AppServices(config: .test).pendingQueueNames()
        XCTAssertEqual(names.count, Set(names).count, "File renvoyée deux fois")
        XCTAssertEqual(Set(names), expected, "Files renvoyées différentes des files existantes")
        XCTAssertLessThan(try XCTUnwrap(names.firstIndex(of: "speedtests")), try XCTUnwrap(names.firstIndex(of: "tripSummaries")),
                          "Le récap de trajet traduit les ids des speedtests : ils partent d'abord")
    }

    // MARK: CHG-7

    func testUnknownOpFollowsTheSpecificationShape() {
        func entry(op: String) -> String {
            var lines = Array(repeating: "x", count: 13)
            lines[0] = "SQ-E2EE-AUTO-LOG-ENTRY"
            lines[1] = E2EEAutoLog.entryVersion
            lines[5] = op
            return lines.joined(separator: "\n")
        }
        XCTAssertTrue(E2EEAutoLog.hasUnknownOp(entry(op: "OP2")), "Un chiffre après la première lettre est permis")
        XCTAssertTrue(E2EEAutoLog.hasUnknownOp(entry(op: "FUTURE_KEY_V2")))
        XCTAssertTrue(E2EEAutoLog.hasUnknownOp(entry(op: "A" + String(repeating: "B", count: 63))), "64 octets au plus")
        XCTAssertFalse(E2EEAutoLog.hasUnknownOp(entry(op: "A" + String(repeating: "B", count: 64))))
        XCTAssertFalse(E2EEAutoLog.hasUnknownOp(entry(op: "_X")), "La première lettre est A-Z")
        XCTAssertFalse(E2EEAutoLog.hasUnknownOp(entry(op: "2OP")))
        XCTAssertFalse(E2EEAutoLog.hasUnknownOp(entry(op: "")))
        XCTAssertFalse(E2EEAutoLog.hasUnknownOp(entry(op: "OP-2")))
        XCTAssertFalse(E2EEAutoLog.hasUnknownOp(entry(op: "op2")))
    }

    // MARK: Rotations d'époque

    private final class Fixture: @unchecked Sendable {
        let session = LocalAccountSession(ownerScopeId: "user:wave9-rotation-fixture", sessionId: UUID().uuidString)
        let clock = OSAllocatedUnfairLock<Int64>(initialState: 1_000)
        let rotated = OSAllocatedUnfairLock<[String]>(initialState: [])
        let backlog: E2EEV2RotationBacklog
        let drain = E2EEV2RotationDrain()

        init() {
            let session = session, clock = clock
            backlog = E2EEV2RotationBacklog(
                store: InMemoryTokenStore(), now: { clock.withLock { $0 } }, current: { $0 == session },
                publish: { _, write in try write() }
            )
        }

        func run(limit: Int = 20,
                 pending: @escaping @Sendable () async -> Result<[E2EEV2EpochRotationRequirement], E2EEV2TransportFailure> = { .success([]) },
                 rotate: @escaping @Sendable (String) -> E2EEV2EpochRotationResult) async throws -> Bool {
            let session = session, clock = clock, rotated = rotated
            return try await drain.run(session: session, backlog: backlog, dependencies: .init(
                isCurrent: { true }, activationEnabled: { true }, pending: pending,
                rotate: { id, _ in rotated.withLock { $0.append(id) }; return rotate(id) },
                now: { clock.withLock { $0 } }
            ), limit: limit)
        }
    }

    nonisolated private static func id(_ number: Int) -> String { String(format: "conversation_rotation_%04d", number) }

    nonisolated private static func throttle(_ retryAfter: Int?) -> E2EEV2EpochRotationResult {
        .failure(.init(kind: .retryable, statusCode: 429, code: "RATE_LIMITED", message: "e2ee-http-429", retryAfterSeconds: retryAfter))
    }

    func testFirst429StopsThePassAndKeepsTheRest() async throws {
        let f = Fixture()
        let ids = (1...3).map(Self.id)
        try f.backlog.request(f.session, conversations: ids)
        let retry = try await f.run(rotate: { $0 == ids[0] ? .noAction : Self.throttle(120) })
        XCTAssertTrue(retry)
        XCTAssertEqual(f.rotated.withLock { $0 }, [ids[0], ids[1]], "La troisième n'est pas tentée après le 429")
        let state = try f.backlog.snapshot(f.session)
        XCTAssertEqual(Set(state.pending.keys), Set(ids[1...]), "Seule la conversation traitée quitte la file")
        XCTAssertEqual(state.notBeforeMs, 1_000 + 120_000, "Attente d'au moins Retry-After")
        XCTAssertEqual(state.attempts, 0, "Un 429 ne consomme pas le budget de reprises")
        XCTAssertEqual(state.phase, .retryPending)
    }

    func testRetryAfterLongerThanTheBackoffWinsAndNothingRunsBeforeIt() async throws {
        let f = Fixture()
        try f.backlog.request(f.session, conversations: [Self.id(1)])
        _ = try await f.run(rotate: { _ in Self.throttle(900) })
        f.clock.withLock { $0 = 1_000 + 899_000 }
        let early = try await f.run(rotate: { _ in XCTFail("Rien ne part avant la fin de l'attente"); return .noAction })
        XCTAssertTrue(early)
        XCTAssertEqual(f.rotated.withLock { $0.count }, 1)
        f.clock.withLock { $0 = 1_000 + 900_000 }
        let done = try await f.run(rotate: { _ in .noAction })
        XCTAssertFalse(done)
        XCTAssertFalse(try f.backlog.snapshot(f.session).hasWork)
    }

    func testThrottleWithoutRetryAfterKeepsTheAttemptsAlreadySpent() async throws {
        let f = Fixture()
        try f.backlog.request(f.session, conversations: [Self.id(1)])
        _ = try await f.run(pending: { .failure(.init(kind: .retryable, message: "offline")) }, rotate: { _ in .noAction })
        var state = try f.backlog.snapshot(f.session)
        XCTAssertEqual(state.attempts, 1)
        let resumesAt = state.notBeforeMs
        f.clock.withLock { $0 = resumesAt }
        _ = try await f.run(rotate: { _ in Self.throttle(nil) })
        state = try f.backlog.snapshot(f.session)
        XCTAssertEqual(state.attempts, 1, "Les tentatives sont gardées, ni remises à zéro ni augmentées")
        XCTAssertEqual(state.notBeforeMs, f.clock.withLock { $0 } + 30_000)
    }

    func testThrottledDiscoveryWaitsRetryAfterWithoutRotating() async throws {
        let f = Fixture()
        try f.backlog.request(f.session, conversations: [Self.id(1)])
        let retry = try await f.run(
            pending: { .failure(.init(kind: .retryable, statusCode: 429, message: "e2ee-http-429", retryAfterSeconds: 90)) },
            rotate: { _ in XCTFail("Aucune rotation sans relevé"); return .noAction }
        )
        XCTAssertTrue(retry)
        let state = try f.backlog.snapshot(f.session)
        XCTAssertEqual(state.notBeforeMs, 1_000 + 90_000)
        XCTAssertEqual(state.attempts, 0)
        XCTAssertEqual(state.pending.count, 1)
    }

    /// Le plafond quotidien de demandes est classé définitif : il garde son chemin, sans pause de 429.
    func testPermanent429KeepsItsOwnPath() async throws {
        let f = Fixture()
        let ids = (1...2).map(Self.id)
        try f.backlog.request(f.session, conversations: ids)
        _ = try await f.run(rotate: { _ in
            .failure(.init(kind: .permanent, statusCode: 429, code: "MESSAGE_REQUEST_LIMIT", message: "limit", retryAfterSeconds: 600))
        })
        XCTAssertEqual(f.rotated.withLock { $0 }, ids)
        XCTAssertEqual(try f.backlog.snapshot(f.session).phase, .needsAttention)
    }

    func testMostRecentRequirementsRunFirstWhenTheOrderIsKnown() async throws {
        let f = Fixture()
        // Ordre des identifiants différent de l'ordre des dates : sans tri par date, 1 passerait avant 2.
        let dates = [Self.id(1): "2026-11-01T10:00:00.000Z", Self.id(2): "2026-12-01T10:00:00.000Z", Self.id(3): "2026-11-20T10:00:00.000Z"]
        let served = dates.map { id, date in
            E2EEV2EpochRotationRequirement(conversationId: id, reason: "DEVICE_REVOKED", revision: 1, triggeredAt: date,
                                           currentEpochNumber: 3, currentEpochStatus: "active")
        }
        try f.backlog.request(f.session, conversations: [Self.id(4)])
        _ = try await f.run(limit: 3, pending: { .success(served) }, rotate: { _ in .noAction })
        XCTAssertEqual(f.rotated.withLock { $0 }, [Self.id(2), Self.id(3), Self.id(1)])
        f.rotated.withLock { $0 = [] }
        _ = try await f.run(pending: { .success([]) }, rotate: { _ in .noAction })
        XCTAssertEqual(f.rotated.withLock { $0 }, [Self.id(4)], "Sans date connue : à la suite, par identifiant")
    }
}
