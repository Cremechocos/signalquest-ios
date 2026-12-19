import XCTest
@testable import SignalQuest

/// Le rappel `onSample` d'`ICMPPinger` est-il réellement appelé PENDANT la série ?
///
/// La distinction est tout l'objet du correctif : avant, la série n'était rendue
/// qu'à la fin, et l'écran restait vide plusieurs secondes. Un test sur la seule
/// sélection des valeurs ne l'aurait pas vu — il faut exercer le pinger.
///
/// Cible : la boucle locale. Elle répond toujours, sans dépendre du réseau ni du
/// DNS, et rend le test rapide et déterministe. Si l'ICMP n'est pas disponible
/// dans l'environnement d'exécution, le test s'ABSTIENT plutôt que d'échouer :
/// il vérifie un câblage, pas la joignabilité d'un hôte.
final class ICMPPingerLiveCallbackTests: XCTestCase {

    func testOnSampleFiresDuringTheSeriesNotOnlyAtTheEnd() async throws {
        let pinger = ICMPPinger(host: "127.0.0.1", timeout: 1)

        // Chaque appel est horodaté : c'est l'écart entre le PREMIER rappel et la
        // fin de la série qui prouve qu'on n'a pas tout reçu d'un coup.
        let recorder = CallbackRecorder()
        let started = Date()
        let samples = try await pinger.ping(
            count: 4,
            intervalMs: 120,
            onSample: { running in recorder.record(count: running.count) }
        )
        let totalElapsed = Date().timeIntervalSince(started)

        try XCTSkipIf(samples.isEmpty, "ICMP indisponible ici — câblage non exerçable")

        let calls = recorder.snapshot()
        XCTAssertEqual(calls.count, samples.count,
                       "un rappel par écho reçu")
        XCTAssertEqual(calls.map(\.count), Array(1...samples.count),
                       "la série passée doit s'allonger d'un écho à chaque appel")

        // Le cœur : le premier rappel arrive NETTEMENT avant la fin.
        if samples.count >= 2, totalElapsed > 0.05 {
            let firstCallAt = calls[0].elapsed
            XCTAssertLessThan(
                firstCallAt, totalElapsed * 0.8,
                "le 1er rappel doit précéder la fin de la série — sinon on est revenu au comportement d'origine"
            )
        }
    }

    func testNumericLoopbackResolutionHonorsTheRequestedFamily() async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 1.5
        let ipv4 = try await ICMPPinger.resolve(host: "127.0.0.1", family: AF_INET, deadline: deadline)
        let ipv6 = try await ICMPPinger.resolve(host: "::1", family: AF_INET6, deadline: deadline)
        XCTAssertEqual(ipv4.family, AF_INET)
        XCTAssertEqual(ipv6.family, AF_INET6)
        XCTAssertThrowsError(try ICMPPinger.resolve(host: "::1", family: AF_INET))
    }

    func testExpiredSeriesDoesNotStartAProbeOrPublishProgress() async throws {
        let pinger = ICMPPinger(host: "127.0.0.1")
        let series = try await pinger.pingSeries(
            count: 8, intervalMs: 120, deadline: ProcessInfo.processInfo.systemUptime - 1,
            onSample: { _ in XCTFail("rappel après échéance") }
        )
        XCTAssertEqual(series.attempts, 0)
        XCTAssertTrue(series.samples.isEmpty)
    }

    func testCutoffDuringTheIntervalDoesNotCountUnsentProbesAsLosses() async throws {
        let pinger = ICMPPinger(host: "127.0.0.1", timeout: 1)
        let series = try await pinger.pingSeries(
            count: 8, intervalMs: 1_000, deadline: ProcessInfo.processInfo.systemUptime + 0.4
        )
        try XCTSkipIf(series.samples.isEmpty, "ICMP indisponible ici")
        XCTAssertEqual(series.attempts, 1)
        XCTAssertEqual(series.samples.map(\.sequence), [0])
    }

    func testCancellationStopsTheSeriesAfterTheLastCompleteReply() async throws {
        let pinger = ICMPPinger(host: "127.0.0.1", timeout: 1)
        let task = Task {
            try await pinger.pingSeries(
                count: 8, intervalMs: 120, deadline: ProcessInfo.processInfo.systemUptime + 1.5,
                onSample: { _ in withUnsafeCurrentTask { $0?.cancel() } }
            )
        }
        let series = try await task.value
        try XCTSkipIf(series.samples.isEmpty, "ICMP indisponible ici")
        XCTAssertEqual(series.attempts, 1)
        XCTAssertEqual(series.samples.map(\.sequence), [0])
    }

    func testLoadedIcmpSamplesContinuePastHalfTheWindowOnLoopback() async throws {
        let values = await SpeedtestService.collectIPerfLoadedIcmpPings(
            host: "127.0.0.1", deadline: ProcessInfo.processInfo.systemUptime + 0.95
        )
        try XCTSkipIf(values.isEmpty, "ICMP indisponible ici")
        XCTAssertGreaterThanOrEqual(values.count, 3)
    }

    /// Enregistreur simple : le rappel est `@Sendable`, il lui faut un état protégé.
    private final class CallbackRecorder: @unchecked Sendable {
        struct Call { let count: Int; let elapsed: TimeInterval }
        private let lock = NSLock()
        private let origin = Date()
        private var calls: [Call] = []

        func record(count: Int) {
            lock.lock()
            calls.append(Call(count: count, elapsed: Date().timeIntervalSince(origin)))
            lock.unlock()
        }

        func snapshot() -> [Call] {
            lock.lock()
            defer { lock.unlock() }
            return calls
        }
    }
}
