import XCTest
import os
@testable import SignalQuest

/// Le dernier aller-retour, la gigue et le minimum publié s'appuient sur les
/// mêmes réponses valides. Une tentative perdue ne crée aucun point.
final class SpeedtestIcmpLiveProgressTests: XCTestCase {

    private func sample(_ rtt: Double, _ seq: UInt16) -> ICMPPinger.Sample {
        ICMPPinger.Sample(rttMs: rtt, sequence: seq)
    }

    func testFirstEchoIsDroppedAsWarmup() {
        // Le premier écho paie le réveil du chemin radio : 180 ms puis ~20 ms est
        // le profil typique en cellulaire. Le retenir décalerait la latence
        // affichée vers le haut, et le minimum publié avec elle.
        let values = speedtestIcmpMeasuredValues([
            sample(180, 0), sample(21, 1), sample(19, 2), sample(20, 3),
        ])
        XCTAssertEqual(values, [21, 19, 20])
        XCTAssertEqual(values.min(), 19)
    }

    func testLostWarmupPreservesTheFirstMeasuredReplyInLiveAndFinalStats() {
        let first = sample(12, 1)
        XCTAssertEqual(speedtestIcmpMeasuredValues([first]), [12])
        let measured = speedtestIcmpMeasuredValues([first, sample(12, 3)])
        XCTAssertEqual(measured, [12, 12])
        XCTAssertEqual(SpeedMetricCalculator.jitter(measured), 0)
        XCTAssertEqual(speedtestPacketLoss(sent: 3, received: measured.count)?.percent, 33.3)
    }

    func testWarmupIsExcludedBySequenceEvenWhenDeliveredLate() {
        let measured = speedtestIcmpMeasuredValues([sample(11, 1), sample(180, 0), sample(17, 2)])
        XCTAssertEqual(measured, [11, 17])
        XCTAssertEqual(SpeedMetricCalculator.jitter(measured), 6)
    }

    func testLostEchoesAreExcluded() {
        // Un RTT nul ou négatif est un écho PERDU, pas une latence de 0 ms.
        let values = speedtestIcmpMeasuredValues([
            sample(180, 0), sample(21, 1), sample(0, 2), sample(-1, 3), sample(23, 4),
        ])
        XCTAssertEqual(values, [21, 23])
    }

    func testSingleEchoYieldsNothingMeasurable() {
        // Un seul écho = uniquement l'échauffement : rien à afficher, et surtout
        // pas 180 ms. C'est ce cas qui justifie le `guard !measured.isEmpty` du
        // rappel live — sans lui, la jauge afficherait 0.
        XCTAssertTrue(speedtestIcmpMeasuredValues([sample(180, 0)]).isEmpty)
        XCTAssertTrue(speedtestIcmpMeasuredValues([]).isEmpty)
    }

    /// La série en direct doit contenir exactement les réponses du bilan.
    func testLiveSeriesConvergesToFinalSeries() {
        let full = [
            sample(180, 0), sample(21, 1), sample(19, 2), sample(0, 3), sample(20, 4),
        ]
        // Le rappel live reçoit la série accumulée, écho après écho.
        var lastLive: [Double] = []
        for count in 1...full.count {
            let running = Array(full.prefix(count))
            let measured = speedtestIcmpMeasuredValues(running)
            if !measured.isEmpty { lastLive = measured }
        }
        XCTAssertEqual(lastLive, speedtestIcmpMeasuredValues(full),
                       "la dernière valeur affichée doit égaler le résultat publié")
    }

    func testLiveSeriesOnlyGrows() {
        // Chaque rappel doit ajouter, jamais retirer : une série qui rétrécirait
        // ferait reculer la gigue et le compteur d'échantillons à l'écran.
        let full = [sample(180, 0), sample(21, 1), sample(19, 2), sample(20, 3)]
        var previous = 0
        for count in 1...full.count {
            let measured = speedtestIcmpMeasuredValues(Array(full.prefix(count)))
            XCTAssertGreaterThanOrEqual(measured.count, previous)
            previous = measured.count
        }
    }

    func testLiveSamplesKeepEveryRTTAndCumulativeJitterAlongsideTheMinimum() {
        let rtts: [Double] = [19, 15, 14, 18, 12, 13, 14]
        let jitter: [Double?] = [nil, 4, 2.5, 3, 3.8, 3.2, 2.8]
        let minima: [Double] = [19, 15, 14, 14, 12, 12, 12]
        let echoes = [sample(180, 0)] + rtts.enumerated().map { sample($0.element, UInt16($0.offset + 1)) }
        var state = SpeedtestLiveProgress(phase: .ping, serverName: "A", stage: "preparation")
        for count in 1...rtts.count {
            let values = speedtestIcmpMeasuredValues(Array(echoes.prefix(count + 1)))
            state = state.merging(.idlePing(values: values, protocolName: "ICMP", target: 7, serverName: "A"))
            XCTAssertEqual(state.pingSamples.map(\.pingMs), Array(rtts.prefix(count)))
            XCTAssertEqual(state.pingSamples.map(\.jitterMs), Array(jitter.prefix(count)))
            XCTAssertEqual(state.pingSamples.map(\.minimumMs), Array(minima.prefix(count)))
            XCTAssertEqual(state.pingSampleCount, count)
            XCTAssertEqual(state.pingSampleTarget, 7)
            XCTAssertEqual(state.pingLiveMs, values.min())
            XCTAssertEqual(state.pingFinalMs, count == 1 ? nil : values.min())
            XCTAssertEqual(state.jitterMs, SpeedMetricCalculator.jitter(values))
        }
        let download = state.merging(.init(phase: .download, stage: "preparation"))
        XCTAssertTrue(download.pingSamples.isEmpty)
        XCTAssertEqual(download.pingFinalMs, 12)
        XCTAssertEqual(download.jitterMs, 2.8)
    }

    func testConfirmedLastReplySurvivesOnlyUntilWarmupOnTheSameServer() {
        let series = SpeedtestLiveProgress.idlePing(values: [19, 12, 14], protocolName: "ICMP", target: 7, serverName: "A")
        let preparing = series.merging(.init(phase: .download, pingFinalMs: 12, pingProtocol: "ICMP",
                                             serverName: "A", stage: "preparation"))
        XCTAssertTrue(preparing.showsStability)
        XCTAssertEqual(preparing.pingSamples.last?.pingMs, 14)
        XCTAssertEqual(preparing.pingFinalMs, 12)
        let warmup = preparing.merging(.init(phase: .download, downloadLiveMbps: 1_800, stage: "warmup"))
        XCTAssertFalse(warmup.showsStability)
        XCTAssertTrue(warmup.pingSamples.isEmpty)
        XCTAssertEqual(warmup.gaugeValue, 1_800)
        for (host, method) in [("A", "TCP"), ("B", "ICMP")] {
            let other = series.merging(.init(phase: .download, pingFinalMs: 12, pingProtocol: method,
                                             serverName: host, stage: "preparation"))
            XCTAssertFalse(other.showsStability)
            XCTAssertTrue(other.pingSamples.isEmpty)
        }
    }

    func testLatencySnapshotCannotInheritAnotherSeriesOrAStreamConnection() {
        let measured = SpeedtestLiveProgress.idlePing(values: [15, 12], protocolName: "ICMP", target: 7, serverName: "A")
        let restart = measured.merging(.init(phase: .ping, serverName: "A", stage: "serverChange"))
        XCTAssertTrue(restart.pingSamples.isEmpty)
        XCTAssertNil(restart.pingFinalMs)
        let retry = measured.merging(.idlePing(values: [31], protocolName: "TCP", target: 7, serverName: "A"))
        XCTAssertEqual(retry.pingSamples, [.init(pingMs: 31, jitterMs: nil, minimumMs: 31)])
        XCTAssertEqual(retry.pingProtocol, "TCP")
        XCTAssertNil(retry.pingFinalMs)
        XCTAssertNil(retry.jitterMs)
        let empty = retry.merging(.idlePing(values: [], protocolName: "TCP", target: 7, attempts: 1, serverName: "A"))
        XCTAssertTrue(empty.pingSamples.isEmpty)
        XCTAssertNil(empty.pingLiveMs)
        XCTAssertEqual(empty.pingSampleCount, 0)
        let connection = retry.merging(.init(phase: .download, pingLiveMs: 9, pingFinalMs: 9,
                                             pingProtocol: "TCP", pingSampleCount: 1, stage: "preparation"))
        XCTAssertTrue(connection.pingSamples.isEmpty)
        XCTAssertEqual(connection.pingFinalMs, 9)
    }

    func testHTTPIdleProbeDoesNotDrawWarmupOrTimeoutButKeepsRepeatedRTTs() async throws {
        actor Probe: SpeedtestTCPProbing {
            var replies: [Double?] = [180, 19, nil, 15, 15, 14, 18, 12]
            func connectLatencyMs(host: String, port: UInt16, timeoutSeconds: TimeInterval) async throws -> Double {
                guard !replies.isEmpty, let reply = replies.removeFirst() else { throw URLError(.timedOut) }
                return reply
            }
        }
        let events = OSAllocatedUnfairLock(initialState: [SpeedtestLiveProgress]())
        let result = await SpeedtestService.measureIdleTcpSeries(
            host: "127.0.0.1", port: 443, serverName: "A",
            progress: { event in events.withLock { $0.append(event) } },
            minimumValidSamples: 2, tcpProbe: Probe(), deadline: .infinity
        )
        let updates = events.withLock { $0 }
        XCTAssertEqual(updates.map(\.pingSampleCount), [1, 1, 2, 3, 4, 5, 6])
        let lost = try XCTUnwrap(updates.dropFirst().first)
        XCTAssertEqual(lost.pingSamples.map(\.pingMs), [19])
        XCTAssertEqual(lost.fraction, 2.0 / 7)
        let final = try XCTUnwrap(updates.last)
        XCTAssertEqual(result.values, [19, 15, 15, 14, 18, 12])
        XCTAssertEqual(final.pingSamples.map(\.pingMs), result.values)
        XCTAssertEqual(final.pingSamples.last?.jitterMs, 3)
        XCTAssertEqual(final.pingFinalMs, result.values.min())
    }
}
