import XCTest
@testable import SignalQuest

/// Latence sous charge iPerf3 sans ICMP (choix d'Alexandre du 09/11, méthode
/// d'Android) : jamais le port actif, le haut de la plage d'abord.
final class IPerfLoadedProbePortTests: XCTestCase {
    func testTopOfRangeUnlessItIsTheActivePort() {
        XCTAssertEqual(iperfLoadedProbePort(active: 9210, min: 9200, max: 9240), 9240)
        XCTAssertEqual(iperfLoadedProbePort(active: 9240, min: 9200, max: 9240), 9239)
        XCTAssertEqual(iperfLoadedProbePort(active: nil, min: 9200, max: 9240), 9240)
    }

    func testSinglePortRangeSkipsTheSample() {
        XCTAssertNil(iperfLoadedProbePort(active: 5201, min: 5201, max: 5201))
    }

    func testTwoPortRangeNeverHitsTheActivePort() {
        XCTAssertEqual(iperfLoadedProbePort(active: 5202, min: 5201, max: 5202), 5201)
        XCTAssertEqual(iperfLoadedProbePort(active: 5201, min: 5201, max: 5202), 5202)
    }

    func testReplyAfterTheLoadedWindowIsIgnored() async {
        struct LateProbe: SpeedtestTCPProbing {
            func connectLatencyMs(host: String, port: UInt16, timeoutSeconds: TimeInterval) async throws -> Double {
                XCTAssertLessThanOrEqual(timeoutSeconds, 0.05)
                try await Task.sleep(nanoseconds: 120_000_000)
                return 120
            }
        }
        let values = await SpeedtestService.collectIPerfLoadedTcpPings(
            host: "127.0.0.1",
            deadline: ProcessInfo.processInfo.systemUptime + 0.05,
            tcpProbe: LateProbe(),
            port: { 5202 }
        )
        XCTAssertTrue(values.isEmpty)
    }

    /// Un refus immédiat compte comme un aller-retour ; un silence reste perdu.
    func testRefusalCountsAsReplyButSilenceDoesNot() async {
        struct Probe: SpeedtestTCPProbing {
            let outcome: Result<Double, Error>
            func connectLatencyMs(host: String, port: UInt16, timeoutSeconds: TimeInterval) async throws -> Double {
                try outcome.get()
            }
        }
        let accepted = await iperfLoadedConnectRttMs(tcpProbe: Probe(outcome: .success(7.4)), host: "192.0.2.1", port: 9240)
        let refused = await iperfLoadedConnectRttMs(
            tcpProbe: Probe(outcome: .failure(SpeedtestTCPRefusal(elapsedMs: 7.6))), host: "192.0.2.1", port: 9240
        )
        let silent = await iperfLoadedConnectRttMs(
            tcpProbe: Probe(outcome: .failure(URLError(.timedOut))), host: "192.0.2.1", port: 9240
        )
        XCTAssertEqual(accepted, 7.4)
        XCTAssertEqual(refused, 7.6)
        XCTAssertNil(silent)
    }
}

/// Ping TCP des moteurs HTTPS, sans requête réseau.
final class SpeedtestIdleTCPTests: XCTestCase {
    func testCancellationDuringAProbeDoesNotPublishOrRetry() async {
        actor CancelOnSecondProbe: SpeedtestTCPProbing {
            private(set) var attempts = 0
            func connectLatencyMs(host: String, port: UInt16, timeoutSeconds: TimeInterval) async throws -> Double {
                attempts += 1
                if attempts == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                return 12
            }
        }
        let probe = CancelOnSecondProbe()
        let task = Task {
            await SpeedtestService.measureIdleTcpSeries(
                host: "127.0.0.1", port: 443, serverName: "loopback",
                progress: { _ in XCTFail("progression après annulation") },
                minimumValidSamples: 2, tcpProbe: probe,
                deadline: ProcessInfo.processInfo.systemUptime + 6
            )
        }
        let result = await task.value
        let attempted = await probe.attempts
        XCTAssertEqual(attempted, 2)
        XCTAssertTrue(result.values.isEmpty)
        XCTAssertNil(result.loss)
    }

    func testWarmupRespectsRemainingBudgetAndDoesNotBecomeAMeasurement() async {
        actor Probe: SpeedtestTCPProbing {
            private(set) var timeouts: [TimeInterval] = []
            func connectLatencyMs(host: String, port: UInt16, timeoutSeconds: TimeInterval) async throws -> Double {
                timeouts.append(timeoutSeconds)
                return 5
            }
        }
        let probe = Probe()
        let result = await SpeedtestService.measureIdleTcpSeries(
            host: "127.0.0.1", port: 443, serverName: "loopback",
            progress: { _ in XCTFail("aucune mesure après la chauffe") },
            minimumValidSamples: 2, tcpProbe: probe,
            deadline: ProcessInfo.processInfo.systemUptime + 0.2
        )
        let timeouts = await probe.timeouts
        XCTAssertEqual(timeouts.count, 1)
        XCTAssertLessThanOrEqual(timeouts.first ?? .infinity, 0.2)
        XCTAssertTrue(result.values.isEmpty)
        XCTAssertNil(result.loss)
    }
}
