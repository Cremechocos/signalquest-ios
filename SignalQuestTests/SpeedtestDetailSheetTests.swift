import XCTest
import SwiftUI
@testable import SignalQuest

/// La fiche d'un test passé doit rendre sans crasher et afficher les vrais
/// chiffres, y compris quand des mesures manquent (upload raté, pings chargés
/// absents, pas de position). Rendu exporté pour revue visuelle.
@MainActor
final class SpeedtestDetailSheetTests: XCTestCase {

    private func sample(
        hasUpload: Bool = true,
        hasLoadedPings: Bool = true,
        hasCoordinate: Bool = true,
        download: Double = 487,
        loadedDownloadPing: Double? = 28,
        methodology: Int? = nil,
        pingMin: Double? = 14,
        requestedServer: String? = nil,
        actualServer: String? = nil,
        fallback: String? = nil
    ) -> SpeedtestRunResult {
        var dl: [Double] = []
        var ul: [Double] = []
        for i in 0..<40 {
            let t = Double(i) / 39.0
            dl.append(download * (0.3 + 0.7 * t) + Double((i * 37) % 30))
            ul.append(45.0 * (0.3 + 0.7 * t) + Double((i * 19) % 12))
        }
        return SpeedtestRunResult(
            id: UUID(),
            label: "x",
            downloadMbps: download,
            downloadAverageMbps: download,
            downloadMaxMbps: download + 40,
            downloadP90Mbps: nil, downloadP95Mbps: nil,
            uploadMbps: hasUpload ? 45 : nil,
            uploadAverageMbps: hasUpload ? 45 : nil,
            uploadMaxMbps: hasUpload ? 60 : nil,
            uploadP90Mbps: nil, uploadP95Mbps: nil,
            pingMs: 18, pingMedianMs: 18, pingMinMs: pingMin, pingMaxMs: 30,
            jitterMs: 3,
            pingDlMs: hasLoadedPings ? loadedDownloadPing : nil,
            jitterDlMs: hasLoadedPings ? 4.1 : nil,
            pingUlMs: hasLoadedPings ? 36 : nil,
            jitterUlMs: hasLoadedPings ? 5.2 : nil,
            pingProtocol: "TCP", durationSeconds: 10,
            connectionType: .cellular,
            cellularTechnology: .fiveGSA,
            networkOperatorName: "Orange", wifiSSID: nil,
            city: "Grenoble",
            coordinate: hasCoordinate ? Coordinates(latitude: 45.188, longitude: 5.724) : nil,
            serverName: "Paris BBR (Bouygues)",
            downloadServerName: "Paris BBR (Bouygues)",
            downloadServerId: actualServer, engineFallbackReason: fallback, requestedServerId: requestedServer,
            createdAt: Date(timeIntervalSince1970: 1_780_000_000),
            downloadSeriesMbps: dl,
            uploadSeriesMbps: hasUpload ? ul : nil,
            downloadGraceWindowCount: 4,
            uploadGraceWindowCount: hasUpload ? 4 : nil,
            uploadMeasurementSource: nil,
            deviceModel: "iPhone 17 Pro", osVersion: "iOS 26",
            methodologyVersion: methodology
        )
    }

    func testSummaryCurveExcludesWarmupFromLegacySeries() throws {
        let run = sample()
        let values = try XCTUnwrap(run.downloadSeriesMbps)
        let segments = SpeedtestResultFigures(result: run).downloadSegments
        XCTAssertEqual(segments.count, 1)
        let curve = try XCTUnwrap(segments.first)
        XCTAssertEqual(curve.map { $0.mbps }, Array(values.dropFirst(4)))
        XCTAssertEqual(curve.first?.elapsedMs, 0)
    }

    /// IOS-033 : dès la méthodologie 6, la tuile montre le minimum et le dit, comme
    /// l'écran de résultat ; avant, ou sans minimum servi, elle reste « Latence ».
    func testLatencyTileSaysMinimumFromMethodologySix() {
        XCTAssertTrue(SpeedtestDetailContent.latencyIsMinimum(sample(methodology: 6)))
        XCTAssertTrue(SpeedtestDetailContent.latencyIsMinimum(sample(methodology: 7)))
        XCTAssertFalse(SpeedtestDetailContent.latencyIsMinimum(sample(methodology: 5)))
        XCTAssertFalse(SpeedtestDetailContent.latencyIsMinimum(sample(methodology: nil)))
        XCTAssertFalse(SpeedtestDetailContent.latencyIsMinimum(sample(methodology: 6, pingMin: nil)))
        // La valeur affichée suit la même règle : le minimum dès la v6.
        XCTAssertEqual(sample(methodology: 6).primaryPingMs, 14)
        XCTAssertEqual(sample(methodology: 5).primaryPingMs, 18)
    }

    /// Les formats suivent le lexique (formateur commun `SQUnits`) : virgule
    /// française, « Mb/s », Gb/s au-delà de 1000, tiret quand la mesure manque.
    func testSpeedFormattingMatchesShareCard() {
        XCTAssertEqual(SpeedtestDetailSheet.formatSpeedParts(487).value, "487")
        XCTAssertEqual(SpeedtestDetailSheet.formatSpeedParts(487).unit, "Mb/s")
        XCTAssertEqual(SpeedtestDetailSheet.formatSpeedParts(45.3).value, "45")
        XCTAssertEqual(SpeedtestDetailSheet.formatSpeedParts(4.53).value, "4,5")
        XCTAssertEqual(SpeedtestDetailSheet.formatSpeedParts(1_420).value, "1,420")
        XCTAssertEqual(SpeedtestDetailSheet.formatSpeedParts(1_420).unit, "Gb/s")
        // Upload raté : pas de zéro trompeur.
        XCTAssertEqual(SpeedtestDetailSheet.formatSpeedParts(nil).value, "—")
        XCTAssertEqual(SpeedtestDetailSheet.formatSpeedParts(0).value, "—")
    }

    /// Rendu réel du contenu, cas nominal et dégradés.
    ///
    /// ⚠️ On rend `SpeedtestDetailContent`, PAS la sheet : `ImageRenderer` ne
    /// sait pas rendre un `NavigationStack` et renvoie une image de
    /// remplacement. Un test qui se contente de `width > 0` passe alors sur ce
    /// placeholder et ne prouve rien — c'est arrivé.
    func testContentRendersInAllStates() throws {
        let cases: [(String, SpeedtestRunResult)] = [
            ("nominal", sample()),
            ("noupload", sample(hasUpload: false)),
            ("noloadedping", sample(hasLoadedPings: false)),
            ("nocoordinate", sample(hasCoordinate: false)),
            ("gigabit", sample(download: 1_420)),
        ]
        for (name, result) in cases {
            let view = SpeedtestDetailContent(result: result, onShowOnMap: { _ in })
                .frame(width: 393)
                .background(Color.white)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage, "rendu nil pour \(name)")
            XCTAssertEqual(image.size.width, 393, accuracy: 1, "largeur inattendue pour \(name)")
            // Une fiche complète est longue : le placeholder de SwiftUI, lui,
            // prend la hauteur imposée. Ce seuil distingue les deux.
            XCTAssertGreaterThan(image.size.height, 600, "contenu trop court pour \(name) — placeholder ?")
            let data = try XCTUnwrap(image.pngData())
            try data.write(to: URL(fileURLWithPath: "/tmp/sq_detail_\(name).png"))
            print("DETAIL_SHEET_WRITTEN /tmp/sq_detail_\(name).png")
        }
    }

    /// Le PATCH de visibilité doit porter EXACTEMENT ce que le backend lit.
    /// Un POST re-soumis renverrait sa réponse idempotente sans rien changer :
    /// la publication serait silencieusement sans effet.
    func testVisibilityUpdateEncodesBackendContract() throws {
        let body = SpeedtestVisibilityUpdate(isVisibleOnMap: true, shareExactLocation: false)
        let data = try JSONEncoder().encode(body)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["isVisibleOnMap"] as? Bool, true)
        XCTAssertEqual(json["shareExactLocation"] as? Bool, false)
        XCTAssertEqual(json.keys.count, 2, "aucun champ parasite : le PATCH ne doit rien écraser d'autre")
    }

    /// Un test antérieur à la mémorisation de l'id serveur n'est pas publiable :
    /// l'erreur doit l'expliquer, pas échouer en silence.
    func testUnknownServerIdIsExplained() {
        let message = SpeedtestPublishError.unknownServerId.errorDescription ?? ""
        // Indépendant de la langue : on vérifie qu'une EXPLICATION est fournie —
        // une vraie phrase, pas le nom de cas brut — et non sa formulation.
        XCTAssertFalse(message.isEmpty)
        XCTAssertGreaterThan(message.count, 20, "Un motif d'échec doit être explicité, pas nommé")
        XCTAssertFalse(message.contains("unknownServerId"))
    }

    // MARK: - Page Speedtest (piste A, 20/10)

    func testResultsDistinguishAnActualServerFallbackFromAutomaticRanking() {
        XCTAssertFalse(SpeedtestResultFigures(result: sample()).usedFallbackServer)
        XCTAssertFalse(SpeedtestResultFigures(result: sample(requestedServer: "a", actualServer: "a")).usedFallbackServer)
        XCTAssertTrue(SpeedtestResultFigures(result: sample(requestedServer: "a", actualServer: "b")).usedFallbackServer)
        XCTAssertTrue(SpeedtestResultFigures(result: sample(fallback: "librespeed_failed")).usedFallbackServer)
        let fastest = sample(requestedServer: "a", actualServer: "cloudflare_edge", fallback: "auto_latency")
        XCTAssertFalse(SpeedtestResultFigures(result: fastest).usedFallbackServer)
    }

    func testBurstAndDriveDifferentiateMissingLatencyFromMeasuredZero() {
        let absent = sample(methodology: 7, pingMin: nil)
        let zero = sample(methodology: 7, pingMin: 0)
        let normal = sample(methodology: 7, pingMin: 12)
        var drive = ContinuousSessionAccumulator()
        drive.add(absent)
        XCTAssertNil(drive.summary(truncatedAt: nil).minPing)
        XCTAssertNil(SpeedtestBurstSummary(results: [absent]).minPing)
        drive.add(normal)
        XCTAssertEqual(drive.summary(truncatedAt: nil).minPing, 12)
        drive.add(zero)
        XCTAssertEqual(drive.summary(truncatedAt: nil).minPing, 0)
        XCTAssertEqual(SpeedtestBurstSummary(results: [absent, normal, zero]).minPing, 0)
    }

    func testLiveActivityHidesTheInitialRateWithoutChangingMeasuredZeroFormatting() {
        XCTAssertEqual(WidgetUnits.liveThroughputValue(mbps: 0), "—")
        XCTAssertEqual(WidgetUnits.liveThroughputValue(mbps: 0, compact: true), "—")
        XCTAssertEqual(WidgetUnits.liveThroughputValue(mbps: 87), "87")
        XCTAssertEqual(WidgetUnits.throughputValue(mbps: 0), "0")
    }

    func testSelectionDiscardsPreviousTargetAndKeepsTheNewNotice() {
        let first = SpeedtestLiveProgress(
            phase: .download, downloadLiveMbps: 99, downloadAverageMbps: 88,
            pingLiveMs: 11, pingFinalMs: 10, jitterMs: 3, pingProtocol: "ICMP",
            pingSampleCount: 6, pingSampleTarget: 6, serverName: "A", notice: "A"
        )
        let preparing = first.merging(.init(phase: .ping, stage: "preparation"))
        XCTAssertNil(preparing.serverName)
        XCTAssertNil(preparing.notice)
        XCTAssertNil(preparing.pingFinalMs)
        XCTAssertNil(preparing.downloadLiveMbps)
        XCTAssertNil(preparing.gaugeValue)
        XCTAssertTrue(preparing.isSelectingServer)

        // Deux destinations peuvent avoir le même nom dans le catalogue.
        let change = first.merging(.init(phase: .ping, serverName: "A", notice: "B", stage: "serverChange"))
        XCTAssertNotEqual(change.displayTitle, preparing.displayTitle)
        let next = change.merging(.init(phase: .ping, pingSampleTarget: 8, serverName: "A"))
        XCTAssertFalse(next.isSelectingServer)
        XCTAssertEqual(next.notice, "B")
        XCTAssertNil(next.pingLiveMs)
        XCTAssertNil(next.pingFinalMs)
        XCTAssertNil(next.pingProtocol)
        XCTAssertNil(next.jitterMs)
        XCTAssertEqual(next.pingSampleCount, 0)
        XCTAssertEqual(next.pingSampleTarget, 8)
        XCTAssertNil(next.downloadAverageMbps)
        XCTAssertNil(next.downloadLiveMbps)
        let zero = next.merging(.init(phase: .ping, pingLiveMs: 0, pingFinalMs: 0, jitterMs: 0))
        XCTAssertEqual(zero.gaugeValue, 0)
        XCTAssertEqual(zero.jitterMs, 0)
        XCTAssertEqual(zero.merging(.init(phase: .download, stage: "preparation")).notice, "B")
    }

    func testPortRetryClearsOnlyTheCurrentTransfer() {
        let first = SpeedtestLiveProgress(
            phase: .upload, downloadAverageMbps: 88, uploadLiveMbps: 27, uploadAverageMbps: 22,
            pingFinalMs: 10, jitterMs: 0, pingProtocol: "ICMP", serverName: "A"
        )
        let retry = first.merging(.init(phase: .upload, stage: "portChange"))
        XCTAssertNil(retry.gaugeValue)
        XCTAssertNil(retry.uploadLiveMbps)
        XCTAssertNil(retry.uploadAverageMbps)
        XCTAssertEqual(retry.downloadAverageMbps, 88)
        XCTAssertEqual(retry.pingFinalMs, 10)
        XCTAssertEqual(retry.jitterMs, 0)
        XCTAssertEqual(retry.serverName, "A")
        XCTAssertNotEqual(retry.displayTitle, first.displayTitle)
        let download = SpeedtestLiveProgress(phase: .download, downloadLiveMbps: 50, pingFinalMs: 12)
        let replacement = download.merging(.init(phase: .download, stage: "portChange"))
        XCTAssertNil(replacement.downloadLiveMbps)
        XCTAssertEqual(replacement.pingFinalMs, 12)
    }

    func testUploadWaitsForUsefulDataAndDiscardsAnUnconfirmedRate() {
        let setup = SpeedtestLiveProgress(phase: .upload, downloadAverageMbps: 88, stage: "preparation")
        let warmup = setup.merging(.init(phase: .upload, uploadLiveMbps: 0, uploadAverageMbps: 0, stage: "warmup"))
        XCTAssertNil(warmup.gaugeValue)
        let empty = warmup.merging(.init(phase: .upload, uploadLiveMbps: 0, uploadAverageMbps: 0, stage: "measurement"))
        XCTAssertNil(empty.gaugeValue)
        let active = empty.merging(.init(phase: .upload, uploadLiveMbps: 25, uploadAverageMbps: 20, stage: "measurement"))
        XCTAssertEqual(active.gaugeValue, 25)
        let saving = active.merging(.init(phase: .saving, downloadAverageMbps: 88))
        XCTAssertNil(saving.uploadLiveMbps)
        XCTAssertNil(saving.uploadAverageMbps)
        XCTAssertEqual(saving.downloadAverageMbps, 88)
    }

    func testRejectedSinglePingDoesNotBecomeAnIdleResultWhenDownloadBegins() {
        let progress = SpeedtestLiveProgress(
            phase: .ping, pingLiveMs: 12, pingProtocol: "ICMP", pingSampleCount: 1, pingSampleTarget: 7
        )
        let transfer = progress.merging(.init(phase: .download, stage: "preparation"))
        XCTAssertNil(transfer.pingLiveMs)
        XCTAssertNil(transfer.pingFinalMs)
        XCTAssertNil(transfer.pingProtocol)
        XCTAssertEqual(transfer.pingSampleCount, 0)
    }

    func testStabilityCurveIsContinuousWithoutOvershootOrFutureSamples() throws {
        let points = [
            CGPoint(x: 0, y: 1), CGPoint(x: 18, y: 9), CGPoint(x: 41, y: 13),
            CGPoint(x: 52, y: 4), CGPoint(x: 100, y: 4)
        ]
        for (a, b) in zip(points, points.dropFirst()) {
            for x in stride(from: a.x, through: b.x, by: 1) {
                let current = try XCTUnwrap(StabilityPlot.trace(points, through: x).currentPoint)
                XCTAssertEqual(current.x, x, accuracy: 1e-6)
                XCTAssertGreaterThanOrEqual(current.y, min(a.y, b.y) - 1e-6)
                XCTAssertLessThanOrEqual(current.y, max(a.y, b.y) + 1e-6)
                if x == b.x { XCTAssertEqual(current.y, b.y, accuracy: 1e-6) }
            }
        }
        let line = StabilityPlot.trace(points, through: 100)
        XCTAssertEqual(line.boundingRect.maxY, 13, accuracy: 1e-6)
        XCTAssertTrue(StabilityPlot.trace([], through: 0).isEmpty)
    }

    func testStabilityKeepsAnEarlierPeakAndRendersTwoDistinctTraces() throws {
        func sample(_ values: [Double]) -> [SpeedtestPingSample] {
            SpeedtestLiveProgress.idlePing(values: values, protocolName: "ICMP", target: 7, serverName: "QA").pingSamples
        }
        XCTAssertEqual(StabilityPlot.ceiling(sample([0, 0])), 4)
        XCTAssertEqual(StabilityPlot.ceiling(sample([1, 21, 12])), 50)
        XCTAssertEqual(StabilityPlot.ceiling(sample([1_109, 12])), 2_000)
        let points = sample([19, 15, 14, 18, 12, 13, 14])
        XCTAssertEqual(StabilityPlot.ceiling(points), 20)
        for scheme in [ColorScheme.light, .dark] {
            let view = StabilityPlot(samples: points, target: 7, protocolName: "ICMP")
                .frame(width: 360, height: 176)
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            let image = try XCTUnwrap(renderer.cgImage)
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let ctx = try XCTUnwrap(CGContext(
                data: nil, width: 360, height: 176, bitsPerComponent: 8, bytesPerRow: 360 * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 360, height: 176))
            let bytes = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
            func pixel(_ column: Int, _ ms: Double) -> (red: Int, green: Int) {
                let x = 16 + column * 328 / 6
                let y = 9 + Int((158 * (1 - ms / 20)).rounded())
                let offset = 4 * (360 * y + x)
                return (Int(bytes[offset]), Int(bytes[offset + 1]))
            }
            // Le tracé atteint les marges de 16 pt, sans colonne réservée à un axe.
            let first = pixel(0, 19)
            XCTAssertGreaterThan(first.green, first.red)
            let ping = pixel(6, 14)
            let jitter = pixel(6, 2.8)
            XCTAssertGreaterThan(ping.green, ping.red)
            XCTAssertGreaterThan(jitter.red, jitter.green)
            let missing = pixel(0, 2.8)
            XCTAssertLessThanOrEqual(missing.red, missing.green)
        }
    }

    func testLiveRingUsesDisplayedMbpsAtBoundaries() throws {
        for invalid in [nil, -1, Double.nan, Double.infinity] {
            XCTAssertNil(SpeedtestRingReading(invalid))
        }
        let cases: [(Double, Double)] = [
            (0, 1_000), (0.1, 1_000), (999.5, 1_000), (1_000, 1_000),
            (1_000.4, 1_000), (1_000.5, 2_500), (2_500, 2_500), (2_501, 5_000),
            (5_000, 5_000), (5_001, 10_000), (10_000, 10_000), (12_000, 10_000)
        ]
        for (rate, expectedLimit) in cases {
            let reading = try XCTUnwrap(SpeedtestRingReading(rate))
            let scale = SpeedtestRingScale(limit: SpeedtestRingScale.limit(for: reading.mbps))
            XCTAssertEqual(scale.limit, expectedLimit)
            XCTAssertEqual(scale.fraction(reading.mbps),
                           min(1, log1p(reading.mbps / 10) / log1p(expectedLimit / 10)), accuracy: 1e-8)
            if rate >= 100 { XCTAssertEqual(reading.number, rate.rounded().formatted(.number.precision(.fractionLength(0)))) }
        }
    }

    func testLiveRingMovesMarksAndArcTogetherAndIgnoresBriefDips() throws {
        let tracker = SpeedtestScaleTracker()
        func step(_ rate: Double, _ t: Double, key: String = "download", animated: Bool = true) throws -> SpeedtestRingScale {
            let reading = try XCTUnwrap(SpeedtestRingReading(rate))
            return tracker.step(reading, key: key, at: Date(timeIntervalSinceReferenceDate: t), animated: animated)
        }
        XCTAssertEqual(try step(1_000, 0).limit, 1_000)
        for (i, threshold) in [1_000.0, 2_500, 5_000].enumerated() {
            let time = Double(i)
            let next = [2_500.0, 5_000, 10_000][i]
            var last = SpeedtestRingScale.coordinate(threshold)
            for frame in 0...45 {
                let sample = threshold + 1
                let scale = try step(sample, time + Double(frame) / 60)
                XCTAssertEqual(scale.limit, next)
                XCTAssertGreaterThanOrEqual(scale.extent, last)
                XCTAssertLessThan(scale.extent - last, 0.04)
                XCTAssertGreaterThan(scale.fraction(sample), scale.fraction(threshold))
                XCTAssertEqual(scale.fraction(sample) * scale.extent, log1p(sample / 10), accuracy: 1e-8)
                if frame == 20 { XCTAssertFalse(scale.settled) }
                if frame == 45 { XCTAssertTrue(scale.settled) }
                last = scale.extent
            }
        }
        XCTAssertEqual(try step(842, 3).limit, 10_000)
        XCTAssertEqual(try step(8_640, 3.8).limit, 10_000)
        XCTAssertEqual(try step(842, 4).limit, 10_000)
        XCTAssertFalse(try step(842, 5.1).settled)
        XCTAssertEqual(try step(842, 6.1).extent, log1p(100.0))
        for (i, rate) in [1_040.0, 960, 1_040, 960, 950].enumerated() {
            XCTAssertEqual(try step(rate, 7 + Double(i)).limit, 2_500)
        }
        XCTAssertEqual(try step(8_640, 12).limit, 10_000)
        XCTAssertEqual(try step(120, 12.1, key: "upload").extent, log1p(100.0))
        let reduced = try step(4_200, 12.2, key: "upload", animated: false)
        XCTAssertTrue(reduced.settled)
        XCTAssertEqual(reduced.limit, 5_000)
    }

    func testLiveRingHandlesMultiGigabitBurstAndIntermediateDrop() throws {
        let tracker = SpeedtestScaleTracker()
        let glide = SpeedtestGlide()
        var last = SpeedtestRingScale(limit: 1_000)
        for frame in 0...240 {
            let time = Date(timeIntervalSinceReferenceDate: Double(frame) / 60)
            let sample = glide.step(toward: frame < 60 ? 842 : 8_640, key: "download", at: time)
            let reading = try XCTUnwrap(SpeedtestRingReading(sample))
            let scale = tracker.step(reading, key: "download", at: time, animated: true)
            XCTAssertLessThan(abs(scale.extent - last.extent), 0.07)
            XCTAssertGreaterThanOrEqual(scale.extent, SpeedtestRingScale.coordinate(reading.mbps))
            last = scale
        }
        XCTAssertEqual(last.limit, 10_000)
        XCTAssertTrue(last.settled)
        for i in 0...6 {
            let time = Date(timeIntervalSinceReferenceDate: 5 + Double(i) / 2)
            let reading = try XCTUnwrap(SpeedtestRingReading(i.isMultiple(of: 2) ? 2_240 : 2_260))
            last = tracker.step(reading, key: "download", at: time, animated: true)
        }
        XCTAssertEqual(last.limit, 5_000)
        XCTAssertTrue(last.settled)
    }

    /// Échantillonner le tracé rendu permet de détecter un retour au remplissage
    /// temporel même si le chiffre et son libellé VoiceOver restent corrects.
    func testLiveRingRendersThroughputIndependentlyOfElapsedTime() throws {
        func render(_ rate: Double?, progress: Double) throws -> CGImage {
            let ring = SpeedtestRunRing(
                label: progress == 0 ? "Chauffe" : "Réception", target: rate,
                phase: .download, glideKey: "1-2-1", progress: progress,
                elapsedSeconds: progress == 0 ? nil : 10 * progress, reduceMotion: true
            )
            .frame(width: 428, height: 404)
            .background(Color.white)
            let renderer = ImageRenderer(content: ring)
            renderer.scale = 1
            return try XCTUnwrap(renderer.cgImage)
        }
        func color(_ image: CGImage, at mbps: Double, limit: Double = 1_000) throws -> UInt32 {
            let sweep = limit == 1_000 ? 272.0 : 294.0
            let angle = (132 + sweep * log1p(mbps / 10) / log1p(limit / 10)) * Double.pi / 180
            let pixel = CGRect(x: floor(214 + 159 * cos(angle)), y: floor(204 + 159 * sin(angle)),
                               width: 1, height: 1)
            let crop = try XCTUnwrap(image.cropping(to: pixel))
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let rgb = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            return (UInt32(rgb[0]) << 16) | (UInt32(rgb[1]) << 8) | UInt32(rgb[2])
        }

        let empty = try render(nil, progress: 0)
        let warmup = try render(120, progress: 0)
        let steady = try render(120, progress: 0.3)
        let slower = try render(40, progress: 0.6)
        XCTAssertNotEqual(try color(warmup, at: 70), try color(empty, at: 70))
        XCTAssertEqual(try color(steady, at: 70), try color(warmup, at: 70))
        XCTAssertEqual(try color(slower, at: 70), try color(empty, at: 70))
        // Le bout est de la même couleur que le reste de l'arc, sans point.
        XCTAssertEqual(try color(slower, at: 40), try color(steady, at: 40))
        let full = try render(10_000, progress: 0.1)
        for rate in [1.0, 12, 35, 115, 340, 3_000] {
            let actual = try color(full, at: rate, limit: 10_000)
            let expected = SQQualityScale.Throughput(mbps: rate).hex
            // Le rendu du dégradé puis la conversion sRGB arrondissent chaque
            // composante à l'octet le plus proche.
            for shift in [0, 8, 16] {
                XCTAssertEqual(Int((actual >> shift) & 255), Int((expected >> shift) & 255), accuracy: 1)
            }
        }
    }

    /// Le chiffre de l'anneau rejoint sa cible au rythme e^(-dt/180 ms), repart de
    /// zéro à chaque phase et ne saute pas après une pause de l'écran.
    func testGlideFollowsTheTargetWithTimeConstant() {
        let glide = SpeedtestGlide()
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(glide.step(toward: 100, key: "1-2", at: start), 0)
        let afterOneTau = glide.step(toward: 100, key: "1-2", at: start.addingTimeInterval(SpeedtestGlide.timeConstant))
        XCTAssertEqual(afterOneTau, 100 * (1 - exp(-1)), accuracy: 0.001)
        // Une pause de 10 s compte pour 0,5 s : la valeur approche sans bondir d'un coup.
        let afterPause = glide.step(toward: 100, key: "1-2", at: start.addingTimeInterval(10))
        XCTAssertLessThan(afterPause, 100)
        XCTAssertGreaterThan(afterPause, afterOneTau)
        // Nouvelle phase : repart de zéro.
        XCTAssertEqual(glide.step(toward: 40, key: "1-3", at: start.addingTimeInterval(11)), 0)
    }

    /// « Sous charge » = latences totales mesurées pendant chaque phase (règle du
    /// 20/10, plus d'écart « +N ms ») ; un seul sens si l'autre manque ; rien sans
    /// mesure chargée ; pas de note sans preuve que le ping visait le serveur du test.
    func testUnderLoadShowsTotalLatencyPerDirection() {
        let loaded = SpeedtestResultFigures(result: sample())
        XCTAssertEqual(loaded.latencyMs, 18)
        XCTAssertEqual(loaded.underLoad?.receivingMs, 28)
        XCTAssertEqual(loaded.underLoad?.sendingMs, 36)
        XCTAssertNil(loaded.underLoad?.grade)

        let uploadOnly = SpeedtestResultFigures(result: sample(loadedDownloadPing: nil))
        XCTAssertNil(uploadOnly.underLoad?.receivingMs)
        XCTAssertEqual(uploadOnly.underLoad?.sendingMs, 36)

        XCTAssertNil(SpeedtestResultFigures(result: sample(hasLoadedPings: false)).underLoad)
    }

    /// Les données comptées par l'appareil servent de repli quand la trace manque.
    func testTransferredBytesFallsBackToTheDeviceCounter() {
        let figures = SpeedtestResultFigures(result: sample())
        XCTAssertEqual(figures.transferredBytes(deviceCount: 52_000_000), 52_000_000)
        XCTAssertNil(figures.transferredBytes(deviceCount: nil))
        XCTAssertNil(figures.transferredBytes(deviceCount: 0))
    }

    /// Un ancien test (pas de courbe, pas de latence, pas d'envoi) ne garde que
    /// ce qui a été mesuré : ni tuile « — », ni cadre de courbe vide, ni carte
    /// Latence remplie de tirets. Sa fiche est donc nettement plus courte.
    func testHistoricalTestHidesWhatWasNotMeasured() throws {
        let full = sample()
        let old = SpeedtestRunResult(
            id: UUID(), label: "x",
            downloadMbps: 148, downloadAverageMbps: 148, downloadMaxMbps: 161,
            downloadP90Mbps: nil, downloadP95Mbps: nil,
            uploadMbps: nil, uploadAverageMbps: nil, uploadMaxMbps: nil,
            uploadP90Mbps: nil, uploadP95Mbps: nil,
            pingMs: nil, pingMedianMs: nil, pingMinMs: nil, pingMaxMs: nil,
            jitterMs: nil, pingDlMs: nil, jitterDlMs: nil, pingUlMs: nil, jitterUlMs: nil,
            pingProtocol: nil, durationSeconds: 10,
            connectionType: .cellular, cellularTechnology: .fourG,
            networkOperatorName: "ORANGE", wifiSSID: nil,
            city: nil, coordinate: nil, serverName: nil, downloadServerName: nil,
            createdAt: Date(timeIntervalSince1970: 1_780_000_000),
            downloadSeriesMbps: nil, uploadSeriesMbps: nil,
            downloadGraceWindowCount: nil, uploadGraceWindowCount: nil,
            uploadMeasurementSource: nil, deviceModel: nil, osVersion: nil
        )
        func height(_ result: SpeedtestRunResult, _ name: String) throws -> CGFloat {
            let view = SpeedtestDetailContent(result: result)
                .frame(width: 393)
                .background(Color.white)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            try XCTUnwrap(image.pngData()).write(to: URL(fileURLWithPath: "/tmp/sq_detail_\(name).png"))
            return image.size.height
        }
        let fullHeight = try height(full, "full")
        let oldHeight = try height(old, "historical")
        XCTAssertLessThan(oldHeight, fullHeight - 300, "courbe et latence absentes : leurs cartes ne doivent pas s'afficher")
    }

    func testPlmnIsSplitAfterTheCountryCode() {
        XCTAssertEqual(SpeedtestDetailContent.plmn("20801"), "208-01")
        XCTAssertEqual(SpeedtestDetailContent.plmn("302720"), "302-720")
        XCTAssertEqual(SpeedtestDetailContent.plmn("—"), "—")
    }

    /// Revue du détail (22/11) : le bloc « Signal » et l'adresse ne s'affichent que
    /// s'ils ont quelque chose à dire ; un résumé vide ne laisse pas de cadre.
    func testSignalCardAndAddressShowOnlyWithData() throws {
        func height(_ radio: SpeedtestServedRadio?, _ name: String) throws -> CGFloat {
            let view = SpeedtestDetailContent(result: sample(), radio: radio)
                .frame(width: 393)
                .background(Color.white)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            try XCTUnwrap(image.pngData()).write(to: URL(fileURLWithPath: "/tmp/sq_detail_\(name).png"))
            return image.size.height
        }
        let radio = SpeedtestServedRadio(bands: "B3 + B7 · n78", readings: [
            .init(label: "RSRP", value: "-95 dBm", level: .fair),
            .init(label: "RSRQ", value: "-11 dB", level: .good),
            .init(label: "SINR", value: "14 dB", level: .good),
        ])
        let without = try height(nil, "nosignal")
        XCTAssertEqual(try height(SpeedtestServedRadio(bands: nil, readings: []), "emptysignal"), without, accuracy: 1)
        XCTAssertGreaterThan(try height(radio, "signal"), without + 120, "bandes et trois mesures : le bloc doit s'afficher")
    }

    /// QA-063 : la médiane s'écrit sous la courbe quand la trace en donne une, et rien ne
    /// la remplace sinon. Les deux textes existent dans la langue du test.
    func testThroughputMedianShowsUnderTheCurveOnlyWhenMeasured() throws {
        func result(_ samples: [SpeedtestMeasurementInterval], _ name: String) throws -> CGFloat {
            let phase = SpeedtestPhaseTrace(phase: "download", attemptId: "median", startOffsetMs: 0, warmupEndOffsetMs: 0,
                measurementEndOffsetMs: 4000, totalEndOffsetMs: 4000, measuredBytes: 16_000_000,
                totalTransferredBytes: 16_000_000, byteSource: "client-received", sampleByteSource: "client-received",
                liveWindowMs: 1000, peakWindowMs: 1200, samples: samples)
            let trace = SpeedtestMeasurementTrace(runId: "median-run", phases: [phase], abandonedAttempts: [])
            let run = SpeedtestRunResult(label: "median", downloadMbps: 32, downloadAverageMbps: 32,
                downloadMaxMbps: 80, uploadAverageMbps: nil, uploadMaxMbps: nil, durationSeconds: 4,
                connectionType: .wifi, measurementTrace: trace, methodologyVersion: 7)
            let view = SpeedtestDetailContent(result: run)
                .frame(width: 393)
                .background(Color.white)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            try XCTUnwrap(image.pngData()).write(to: URL(fileURLWithPath: "/tmp/sq_detail_\(name).png"))
            return image.size.height
        }
        let measured = try result([
            .init(startMs: 0, endMs: 1000, bytes: 1_000_000), .init(startMs: 1000, endMs: 2000, bytes: 2_000_000),
            .init(startMs: 2000, endMs: 3000, bytes: 3_000_000), .init(startMs: 3000, endMs: 4000, bytes: 10_000_000),
        ], "median")
        // Un seul échantillon : une fenêtre, pas de courbe découpée, pas de médiane.
        let single = try result([.init(startMs: 0, endMs: 4000, bytes: 16_000_000)], "nomedian")
        XCTAssertGreaterThan(measured, single + 10, "la ligne Médiane doit s'afficher sous la courbe")

        let english = Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true
        XCTAssertEqual(String(localized: "Médiane \("20") \("Mb/s")"), english ? "Median 20 Mb/s" : "Médiane 20 Mb/s")
        XCTAssertEqual(String(localized: "Médiane : la moitié des secondes mesurées est au-dessus, l’autre moitié au-dessous."),
                       english ? "Median: half of the measured seconds are above it, half below."
                               : "Médiane : la moitié des secondes mesurées est au-dessus, l’autre moitié au-dessous.")
    }
}
