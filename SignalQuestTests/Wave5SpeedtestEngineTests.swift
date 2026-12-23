import XCTest
@testable import SignalQuest

/// Vague 5, moteurs de débit : chauffe HTTPS de 2 s (SPD-5), envoi confirmé par le serveur (SPD-2),
/// réseau très lent (SPD-1), latence écrêtée (SPD-7), pays connu sans position (SPD-8), envoi non mesuré (SPD-10).
final class Wave5SpeedtestEngineTests: XCTestCase {
    // MARK: Port des règles de validation du serveur (apps/web/lib/speedtest-measurement-trace.ts)

    /// Refuse ce que le serveur refuserait (422) : bornes, intervalles contigus, somme des octets,
    /// fenêtre du MAX, moyenne du corps égale à celle de la trace.
    private func assertServerAccepts(_ trace: SpeedtestMeasurementTrace, averageMbps: [String: Double],
                                     file: StaticString = #filePath, line: UInt = #line) {
        for phase in trace.phases {
            XCTAssertLessThanOrEqual(phase.startOffsetMs, phase.warmupEndOffsetMs, file: file, line: line)
            XCTAssertLessThan(phase.warmupEndOffsetMs, phase.measurementEndOffsetMs, file: file, line: line)
            XCTAssertLessThanOrEqual(phase.measurementEndOffsetMs, phase.totalEndOffsetMs, file: file, line: line)
            let duration = phase.measurementEndOffsetMs - phase.warmupEndOffsetMs
            XCTAssertEqual(phase.peakWindowMs, max(1000, Int64(Double(duration) * 0.30)), file: file, line: line)
            XCTAssertGreaterThanOrEqual(phase.totalTransferredBytes, phase.measuredBytes, file: file, line: line)
            var previousEnd = phase.sampleStartMs, sum: Int64 = 0
            for sample in phase.samples {
                XCTAssertEqual(sample.startMs, previousEnd, "intervalles contigus", file: file, line: line)
                previousEnd = sample.endMs; sum += sample.bytes
            }
            XCTAssertEqual(previousEnd, phase.sampleEndMs, file: file, line: line)
            if phase.byteSource == phase.sampleByteSource {
                XCTAssertEqual(sum, phase.measuredBytes, "somme des intervalles", file: file, line: line)
            }
            let average = Double(phase.measuredBytes) * 8 / Double(duration) / 1000
            if let body = averageMbps[phase.phase] {
                XCTAssertEqual(body, average, accuracy: max(0.01, average * 0.001), "moyenne du corps", file: file, line: line)
            }
        }
    }

    private func box(_ intervals: [(Double, Double, Int)]) -> SpeedtestSamplesBox {
        let samples = SpeedtestSamplesBox()
        for (start, end, bytes) in intervals { samples.append(start: start, end: end, bytes: bytes) }
        return samples
    }

    // MARK: SPD-5 — chauffe

    func testDownloadTraceStartsAfterWarmupAndStaysConsistent() {
        let recorder = SpeedtestTraceRecorder()
        // 2 s de chauffe, puis 5 s utiles de 1 000 000 d'octets par seconde.
        let useful = box((0..<5).map { (Double($0) * 1000, Double($0 + 1) * 1000, 1_000_000) })
        let intervals = useful.snapshotIntervals()
        let outcome = SpeedtestService.HTTPTransferOutcome(
            bytes: 5_000_000, duration: 5, samples: useful, loadedPings: [])
        recorder.retain(phase: "download", id: "d", start: recorder.origin, baseline: recorder.origin + 2,
                        end: recorder.origin + 7, measuredBytes: outcome.bytes, totalBytes: 7_500_000,
                        source: "client-received", samples: intervals)
        let trace = try! XCTUnwrap(recorder.snapshot())
        let phase = trace.phases[0]
        XCTAssertEqual(phase.warmupEndOffsetMs, 2000)
        XCTAssertEqual(phase.usefulDurationMs, 5000)
        XCTAssertEqual(outcome.averageMbps, 8, accuracy: 0.0001)
        assertServerAccepts(trace, averageMbps: ["download": outcome.averageMbps])
    }

    func testWarmupDoesNotEnterAverageOrStatistics() {
        // Graphe : 2 s de chauffe lente puis 4 s à pleine vitesse.
        let fast: [(Double, Double, Int)] = [(0, 1000, 2_000_000), (1000, 2000, 2_000_000), (2000, 3000, 2_000_000), (3000, 4000, 2_000_000)]
        let slow: [(Double, Double, Int)] = [(0, 1000, 100_000), (1000, 2000, 400_000)]
        let graph = box(slow + fast.map { ($0.0 + 2000, $0.1 + 2000, $0.2) })
        let useful = box(fast)
        let outcome = SpeedtestService.HTTPTransferOutcome(
            bytes: 8_000_000, duration: 4, samples: useful, loadedPings: [], graph: graph, warmupMs: 2000)
        XCTAssertEqual(outcome.averageMbps, 16, accuracy: 0.0001)
        let stats = useful.publicStats(windowMs: 1000, graceMs: 0, endMs: 4000)
        XCTAssertEqual(stats.p90 ?? 0, 16, accuracy: 0.0001)
        let series = outcome.graphSeries(windowMs: 1000)
        XCTAssertEqual(series.warmup.count, 2)
        XCTAssertEqual(series.useful.count, 4)
        XCTAssertLessThan(series.warmup.max() ?? 99, 16)
    }

    // MARK: SPD-2 — envoi confirmé

    func testUploadCountsOnlyConfirmedBytesAfterWarmup() {
        let upload = SpeedtestHTTPUpload()
        // Chauffe : une sonde, puis un POST confirmé avant la mesure.
        upload.sent(16_384, stream: 0)
        XCTAssertTrue(upload.complete(stream: 0, status: 204, isProbe: true, bytes: 16_384, startMs: 0, endMs: 100))
        upload.sent(500_000, stream: 0)
        XCTAssertTrue(upload.complete(stream: 0, status: 204, bytes: 500_000, startMs: 100, endMs: 1_200))
        // Un POST à cheval sur la fin de la chauffe : seule sa part après 2 s compte.
        upload.sent(1_000_000, stream: 0)
        upload.beginMeasurement(atMs: 2_000)
        XCTAssertEqual(upload.liveBytes(), 0, "l'aiguille repart de zéro")
        XCTAssertTrue(upload.complete(stream: 0, status: 204, bytes: 1_000_000, startMs: 1_500, endMs: 2_500))
        upload.sent(1_000_000, stream: 0)
        XCTAssertTrue(upload.complete(stream: 0, status: 200, bytes: 1_000_000, startMs: 2_500, endMs: 4_900))
        upload.sent(700_000, stream: 0)
        XCTAssertEqual(upload.liveBytes(), 1_700_000, "l'aiguille voit l'envoi en cours, provisoirement")
        XCTAssertFalse(upload.complete(stream: 0, status: nil, bytes: 700_000, startMs: 4_900, endMs: 5_000))
        let end = upload.measurementEnd(closeMs: 5_000, forgiveMs: 1_750)
        XCTAssertEqual(end, 4_900, "la fenêtre s'arrête à la dernière confirmation")
        let intervals = upload.usefulSamples(endMs: end).snapshotIntervals()
        XCTAssertEqual(intervals.first?.startMs, 0, "zéro = fin de la chauffe")
        XCTAssertEqual(intervals.last?.endMs, 2_900)
        XCTAssertEqual(intervals.map(\.bytes).reduce(0, +), 1_500_000, "ni chauffe, ni POST non confirmé")
    }

    /// Des octets remis au système par paquets ne gonflent plus le P90, que le serveur garde comme débit d'envoi.
    func testBurstyWritesDoNotInflateTheUploadPercentiles() {
        let upload = SpeedtestHTTPUpload()
        upload.beginMeasurement(atMs: 0)
        // 4 flux, un POST de 1 Mo toutes les 1,6 s chacun : 20 Mb/s réguliers, remis d'un coup au départ.
        for stream in 0..<4 {
            for index in 0..<6 {
                let start = Double(index) * 1_600
                upload.sent(1_000_000, stream: stream)
                XCTAssertTrue(upload.complete(stream: stream, status: 200, bytes: 1_000_000, startMs: start, endMs: start + 1_600))
            }
        }
        let stats = upload.usefulSamples(endMs: 9_600).publicStats(windowMs: 1_000, graceMs: 0, endMs: 9_600)
        XCTAssertEqual(stats.p90 ?? 0, 20, accuracy: 0.2)
    }

    func testLongSilenceBeforeDeadlineIsNotForgiven() {
        let upload = SpeedtestHTTPUpload()
        upload.beginMeasurement(atMs: 2_000)
        upload.sent(100, stream: 0)
        XCTAssertTrue(upload.complete(stream: 0, status: 200, bytes: 100, startMs: 2_000, endMs: 3_000))
        // Rien depuis 7 s : seule la tolérance d'un POST coupé est pardonnée.
        XCTAssertEqual(upload.measurementEnd(closeMs: 10_000, forgiveMs: 1_750), 8_250)
    }

    func testUploadTraceFromConfirmedBytesMatchesServerRules() {
        let upload = SpeedtestHTTPUpload()
        upload.beginMeasurement(atMs: 2_000)
        for second in 1...5 {
            upload.sent(1_250_000, stream: 0)
            let begun = 1_000 + Double(second) * 1_000 - (second == 1 ? 0 : 100)
            XCTAssertTrue(upload.complete(stream: 0, status: 204, bytes: 1_250_000, startMs: begun,
                                          endMs: 2_000 + Double(second) * 1_000 - 100))
        }
        let end = upload.measurementEnd(closeMs: 7_000, forgiveMs: 1_750)
        let samples = upload.usefulSamples(endMs: end)
        let intervals = samples.snapshotIntervals()
        let bytes = intervals.reduce(0) { $0 + Int($1.bytes) }
        let duration = Double(intervals.last!.endMs) / 1000
        let outcome = SpeedtestService.HTTPTransferOutcome(bytes: bytes, duration: duration, samples: samples, loadedPings: [])
        let recorder = SpeedtestTraceRecorder()
        recorder.retain(phase: "upload", id: "u", start: recorder.origin, baseline: recorder.origin + 2,
                        end: recorder.origin + 2 + duration, measuredBytes: bytes, totalBytes: bytes + 40_000,
                        source: "server-received", sampleSource: "server-received", samples: intervals)
        let trace = try! XCTUnwrap(recorder.snapshot())
        XCTAssertEqual(trace.methodologyVersion, 7, "la version de méthodologie ne change pas")
        assertServerAccepts(trace, averageMbps: ["upload": outcome.averageMbps])
        // MAX : la valeur envoyée est celle que le serveur recalcule depuis les intervalles.
        let peak = samples.nperfPeakMbps(usefulDurationMs: duration * 1000, flooredAt: outcome.averageMbps)
        let recomputed = max(outcome.averageMbps, SpeedtestTraceMath.windows(trace.phases[0].samples, windowMs: trace.phases[0].peakWindowMs).map(\.mbps).max() ?? 0)
        XCTAssertEqual(peak, recomputed, accuracy: max(0.01, recomputed * 0.001))
    }

    func testUploadBodySizeFollowsMeasuredRateAndFitsBeforeDeadline() {
        let ceiling = 32_000_000
        XCTAssertEqual(speedtestUploadBodySize(rateBytesPerSecond: nil, remainingSeconds: 10, ceiling: ceiling), 16_384)
        // 100 Kio/s : un POST de ~1,5 s.
        XCTAssertEqual(speedtestUploadBodySize(rateBytesPerSecond: 100_000, remainingSeconds: 10, ceiling: ceiling), 150_000)
        // Liaison très rapide : plafonné.
        XCTAssertEqual(speedtestUploadBodySize(rateBytesPerSecond: 200_000_000, remainingSeconds: 10, ceiling: ceiling), ceiling)
        // Près de l'échéance : il rétrécit pour tenir ; à 0,75 s, 0,5 s de transfert.
        XCTAssertEqual(speedtestUploadBodySize(rateBytesPerSecond: 1_000_000, remainingSeconds: 0.75, ceiling: ceiling), 500_000)
        // Plus de place : pas de POST.
        XCTAssertNil(speedtestUploadBodySize(rateBytesPerSecond: 1_000_000, remainingSeconds: 0.2, ceiling: ceiling))
        // Liaison lente : le plus petit corps passe s'il a le temps de finir.
        XCTAssertEqual(speedtestUploadBodySize(rateBytesPerSecond: 2_000, remainingSeconds: 10, ceiling: ceiling), 8_192)
        XCTAssertNil(speedtestUploadBodySize(rateBytesPerSecond: 2_000, remainingSeconds: 3, ceiling: ceiling))
    }

    func testUploadRateGrowthIsBounded() {
        XCTAssertEqual(speedtestUploadRate(previous: nil, bytes: 16_384, seconds: 0.1), 163_840, accuracy: 0.01)
        XCTAssertEqual(speedtestUploadRate(previous: 100_000, bytes: 10_000_000, seconds: 1), 800_000, accuracy: 0.01)
        XCTAssertEqual(speedtestUploadRate(previous: 800_000, bytes: 100_000, seconds: 1), 100_000, accuracy: 0.01)
    }

    func testAnUploadWithNoConfirmedByteIsStalled() {
        // Un envoi sans aucun octet confirmé : P90 nul, donc figé, donc absent.
        let silent = box((0..<6).map { (Double($0) * 1000, Double($0 + 1) * 1000, 0) })
        XCTAssertTrue(iperf3UploadStalled(p90Mbps: silent.publicStats(windowMs: 1000, graceMs: 0, endMs: 6000).p90))
        let alive = box((0..<6).map { (Double($0) * 1000, Double($0 + 1) * 1000, 500_000) })
        XCTAssertFalse(iperf3UploadStalled(p90Mbps: alive.publicStats(windowMs: 1000, graceMs: 0, endMs: 6000).p90))
    }

    // MARK: SPD-1 — réseau très lent

    func testSlowTransferIsMeasuredButNotUsable() {
        func outcome(_ bytes: Int, _ seconds: Double) -> SpeedtestService.HTTPTransferOutcome {
            .init(bytes: bytes, duration: seconds, samples: SpeedtestSamplesBox(), loadedPings: [])
        }
        let slow = outcome(62_000, 10)
        XCTAssertTrue(slow.isMeasured)
        XCTAssertTrue(slow.isSlow)
        XCTAssertFalse(slow.isUsable)
        XCTAssertEqual(slow.averageMbps, 0.0496, accuracy: 0.0001)
        XCTAssertFalse(outcome(0, 10).isMeasured, "aucun octet : serveur muet, pas réseau lent")
        XCTAssertFalse(outcome(5_000, 0.4).isMeasured, "moins d'une seconde utile")
        XCTAssertTrue(outcome(100_001, 10).isUsable)
        XCTAssertFalse(outcome(100_001, 10).isSlow)
    }

    func testRestoringARetainedPhaseKeepsAttemptIdsUnique() {
        let recorder = SpeedtestTraceRecorder()
        let samples: [SpeedtestMeasurementInterval] = [.init(startMs: 0, endMs: 1000, bytes: 5_000), .init(startMs: 1000, endMs: 2000, bytes: 5_000)]
        recorder.retain(phase: "download", id: "first", start: recorder.origin, baseline: recorder.origin, end: recorder.origin + 2,
                        measuredBytes: 10_000, totalBytes: 10_000, source: "client-received", samples: samples)
        let first = try! XCTUnwrap(recorder.retainedPhase("download"))
        recorder.retain(phase: "download", id: "second", start: recorder.origin, baseline: recorder.origin, end: recorder.origin + 2,
                        measuredBytes: 4_000, totalBytes: 4_000, source: "client-received", samples: samples)
        recorder.restore(first)
        let trace = try! XCTUnwrap(recorder.snapshot())
        XCTAssertEqual(trace.phases.map(\.attemptId), ["first"])
        let ids = trace.phases.map(\.attemptId) + trace.abandonedAttempts.map(\.attemptId)
        XCTAssertEqual(Set(ids).count, ids.count, "le serveur refuse une identité en double")
        XCTAssertEqual(trace.abandonedAttempts.map(\.attemptId), ["second"])
    }

    // MARK: SPD-7 — latence écrêtée

    func testIdleLatencyTrimsLikeAndroid() {
        let raw: [Double] = [10, 11, 12, 13, 14, 15, 16, 17, 18, 200]
        let summary = IdleLatencySummary(raw)
        XCTAssertEqual(summary.averageMs, 14.5)
        XCTAssertEqual(summary.medianMs, 14.5)
        XCTAssertEqual(summary.minMs, 10, "le ping principal reste le minimum")
        XCTAssertEqual(summary.maxMs, 200)
        XCTAssertEqual(summary.jitterMs, SpeedMetricCalculator.jitter(raw), "la gigue garde la série brute")
        // Sous 6 valeurs : rien n'est écarté.
        XCTAssertEqual(IdleLatencySummary([10, 12, 200]).averageMs ?? 0, 74, accuracy: 0.0001)
        // Dès 6 valeurs : une de chaque côté au minimum.
        XCTAssertEqual(IdleLatencySummary([1, 10, 10, 10, 10, 100]).averageMs, 10)
        XCTAssertEqual(IdleLatencySummary.minimumValidSamples, 3)
    }

    // MARK: SPD-8 — pays connu sans position

    func testMarketCentreOnlyForForeignCountriesWithValidCentre() {
        XCTAssertNil(speedtestMarketCentre(countryCode: "FR", mapCenter: [46.6, 2.4]))
        XCTAssertNil(speedtestMarketCentre(countryCode: "CA", mapCenter: []))
        XCTAssertNil(speedtestMarketCentre(countryCode: "CA", mapCenter: [95, 0]))
        let canada = speedtestMarketCentre(countryCode: "ca", mapCenter: [56.1, -106.3])
        XCTAssertEqual(canada?.latitude, 56.1)
        XCTAssertEqual(canada?.longitude, -106.3)
    }

    func testEdgeComparisonWithoutPositionOrCountry() {
        // Serveur muet, ni position ni pays : le bord Cloudflare est préféré.
        XCTAssertTrue(speedtestEdgeBeatsCandidate(edgeMs: 30, candidateMs: nil, countryKnown: false))
        // Pays connu : un serveur muet garde sa place.
        XCTAssertFalse(speedtestEdgeBeatsCandidate(edgeMs: 30, candidateMs: nil, countryKnown: true))
        // Règle habituelle : 20 ms d'avance.
        XCTAssertTrue(speedtestEdgeBeatsCandidate(edgeMs: 10, candidateMs: 40, countryKnown: true))
        XCTAssertFalse(speedtestEdgeBeatsCandidate(edgeMs: 25, candidateMs: 40, countryKnown: true))
    }

    // MARK: SPD-10 — envoi non mesuré

    /// Accord de Backend du 23/12 : une ligne par test, aucune si un envoi a finalement été mesuré.
    func testAFailedUploadIsCountedOnceAndOnlyWhenNoUploadWasMeasured() {
        let probe = SpeedtestFailureProbe()
        XCTAssertNil(probe.uploadLine(uploadMeasured: false), "aucun envoi raté")
        probe.uploadFailed(code: "TEMPORARILY_UNAVAILABLE", engine: "iperf3")
        probe.uploadFailed(code: "UPLOAD_UNVERIFIED", engine: "iperf3")
        XCTAssertEqual(probe.uploadLine(uploadMeasured: false)?.code, "UPLOAD_UNVERIFIED", "le dernier essai, une seule fois")
        XCTAssertNil(probe.uploadLine(uploadMeasured: true), "un autre envoi a réussi")
        for engine in ["iperf3", "cloudflare", "librespeed"] {
            XCTAssertTrue(SpeedtestFailure.engines.contains(engine), "moteur admis par le contrat")
        }
    }

    func testUploadFailureCodesFollowTheContract() {
        XCTAssertEqual(SpeedtestFailure.uploadCode(for: IPerf3Error.accessDenied, budgetSpent: false), "TEMPORARILY_UNAVAILABLE")
        XCTAssertEqual(SpeedtestFailure.uploadCode(for: IPerf3Error.connectionClosed(got: 1, expected: 2), budgetSpent: false), "CONNECTION_UNSTABLE")
        XCTAssertEqual(SpeedtestFailure.uploadCode(for: nil, budgetSpent: true), "TIMEOUT")
        XCTAssertEqual(SpeedtestFailure.uploadCode(for: IPerf3Error.timeout, budgetSpent: true), "TIMEOUT")
        XCTAssertEqual(SpeedtestFailure.uploadCode(for: IPerf3Error.timeout, budgetSpent: false), "CONNECTION_UNSTABLE")
        for error in [IPerf3Error.invalidJSON, .incomplete, .serverError] {
            XCTAssertTrue(SpeedtestFailure.codes.contains(SpeedtestFailure.uploadCode(for: error, budgetSpent: false)))
        }
    }

    func testASlowNetworkGetsOnlyOneOtherTry() {
        XCTAssertTrue(speedtestSlowRelaunches(isSlow: true, canRelaunch: true, secondTryStarted: false))
        XCTAssertFalse(speedtestSlowRelaunches(isSlow: true, canRelaunch: true, secondTryStarted: true), "jamais deux")
        XCTAssertFalse(speedtestSlowRelaunches(isSlow: true, canRelaunch: false, secondTryStarted: false), "serveur choisi à la main")
        XCTAssertFalse(speedtestSlowRelaunches(isSlow: false, canRelaunch: true, secondTryStarted: false), "panne : la valeur mesurée suffit")
    }

    func testUploadFailureMessagesAreDistinctAndKeptLocally() {
        let messages = [SpeedtestUploadFailure.stalled, .interrupted, .tooLittleData].map(\.message)
        XCTAssertEqual(Set(messages).count, 3)
        let none = SpeedtestRunResult(label: "t", downloadMbps: 50, downloadAverageMbps: 50, downloadMaxMbps: 60,
                                      durationSeconds: 20, connectionType: .cellular)
        XCTAssertNil(none.uploadNotMeasuredMessage, "sans raison connue, rien n'est affiché")
        var failed = none
        failed.uploadFailureReason = SpeedtestUploadFailure.stalled.rawValue
        XCTAssertEqual(failed.uploadNotMeasuredMessage, SpeedtestUploadFailure.stalled.message)
        let decoded = try? JSONDecoder().decode(SpeedtestRunResult.self, from: JSONEncoder().encode(failed))
        XCTAssertEqual(decoded?.uploadFailureReason, "stalled", "gardée dans l'historique local")
    }
}
