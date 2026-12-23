import XCTest
import CoreTelephony
import Network
import os
import SwiftUI
@testable import SignalQuest

final class SpeedtestTests: XCTestCase {
    func testDataNoticeFollowsCurrentNetworkAndBurstWithoutRequiringConsent() throws {
        func wifi(constrained: Bool) -> NetworkPathStatus {
            NetworkPathStatus(connection: .wifi, cellularTechnology: nil, operatorName: nil,
                              operatorMcc: nil, operatorMnc: nil, isExpensive: false, isConstrained: constrained)
        }
        XCTAssertNil(SpeedtestDataNotice.message(for: wifi(constrained: false), tests: 1))
        let mobile = try XCTUnwrap(SpeedtestDataNotice.message(for: .demoCellular, tests: 1))
        let amount = SpeedtestDataNotice.amount(megabytes: SpeedtestDataNotice.maxMegabytes(durationSeconds: 10))
        XCTAssertEqual(mobile, String(localized: "Ce test peut consommer jusqu’à environ \(amount) en 5G très rapide."))
        let burst = try XCTUnwrap(SpeedtestDataNotice.message(for: .demoCellular, tests: 10))
        XCTAssertTrue(burst.contains("10"))
        XCTAssertNotEqual(mobile, burst)
        let lowData = try XCTUnwrap(SpeedtestDataNotice.message(for: wifi(constrained: true), tests: 1))
        XCTAssertTrue(lowData.hasPrefix(String(localized: "Le Mode données faibles est activé.")))
        XCTAssertTrue(lowData.hasSuffix(mobile))
        XCTAssertNil(SpeedtestDataNotice.message(for: wifi(constrained: false), tests: 10))
    }

    func testCloudflareFallbackPolicyQuarantinesOnlyForConfiguredCooldown() {
        final class TestClock: @unchecked Sendable {
            var value = Date(timeIntervalSince1970: 1_000)
        }

        let clock = TestClock()
        let policy = CloudflareAutoFallbackPolicy(cooldown: 90, now: { clock.value })

        XCTAssertFalse(policy.shouldAvoidCloudflare())
        policy.recordTemporaryFailure()
        XCTAssertTrue(policy.shouldAvoidCloudflare())

        clock.value = clock.value.addingTimeInterval(90)
        XCTAssertFalse(policy.shouldAvoidCloudflare())
        XCTAssertFalse(policy.shouldAvoidCloudflare(), "La quarantaine expirée doit être nettoyée")
    }

    func testMetricMath() throws {
        XCTAssertEqual(SpeedMetricCalculator.mbps(bytes: 1_000_000, seconds: 1), 8, accuracy: 0.001)
        XCTAssertEqual(SpeedMetricCalculator.average([10, 20, 30]), 20, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(SpeedMetricCalculator.median([10, 30, 20])), 20)
        // Moyenne des écarts successifs : (|14 − 10| + |11 − 14|) / 2 = 3,5.
        XCTAssertEqual(try XCTUnwrap(SpeedMetricCalculator.jitter([10, 14, 11])), 3.5, accuracy: 0.001)
    }

    func testJitterRequiresAtLeastTwoSamples() throws {
        XCTAssertNil(SpeedMetricCalculator.jitter([]))
        XCTAssertNil(SpeedMetricCalculator.jitter([18]))
        // Deux échantillons : l'écart brut.
        XCTAssertEqual(try XCTUnwrap(SpeedMetricCalculator.jitter([10, 14])), 4, accuracy: 0.001)
    }

    func testIdlePingWindowFitsEighteenRepliesAfterWarmup() {
        XCTAssertEqual(SpeedtestIdlePingWindow.duration, 3)
        XCTAssertEqual(SpeedtestIdlePingWindow.interval, 0.16)
        XCTAssertEqual(SpeedtestIdlePingWindow.target, 18)
        XCTAssertEqual(SpeedtestIdlePingWindow.attempts, 19)
        let lastStart = Double(SpeedtestIdlePingWindow.attempts - 1) * SpeedtestIdlePingWindow.interval
        XCTAssertLessThan(lastStart, SpeedtestIdlePingWindow.duration)
        XCTAssertGreaterThan(lastStart + SpeedtestIdlePingWindow.interval, SpeedtestIdlePingWindow.duration)
    }

    func testLiveSamplerTracksInstantaneousRateOverSlidingWindow() {
        // smoothing 1.0 → valeur brute de la fenêtre glissante (sans EMA), pour
        // vérifier la fenêtre elle-même.
        let sampler = SpeedtestLiveSampler(windowMs: 1_000, smoothing: 1.0)
        var total = 0
        var value = 0.0
        // 12,5 Mo/s (= 100 Mbps) pendant 3 s, tick toutes les 150 ms.
        for tick in 1...20 {
            total += 1_875_000
            value = sampler.observe(totalBytes: total, elapsedMs: Double(tick) * 150)
        }
        XCTAssertEqual(value, 100, accuracy: 5)
        XCTAssertEqual(sampler.lastInstantMbps, 100, accuracy: 5)

        // Le débit DOUBLE : l'aiguille doit suivre le débit INSTANTANÉ (~200),
        // pas la moyenne cumulée (~150 après autant de temps à 100 puis 200).
        for tick in 21...40 {
            total += 3_750_000
            value = sampler.observe(totalBytes: total, elapsedMs: Double(tick) * 150)
        }
        XCTAssertEqual(value, 200, accuracy: 10)
    }

    func testNetworkPathMapping() {
        let cellular = NetworkPathStatus.map(NetworkPathSnapshot(usesWiFi: false, usesCellular: true, usesWired: false, isExpensive: true, isConstrained: false))
        XCTAssertEqual(cellular.connection, .cellular)
        XCTAssertTrue(cellular.isExpensive)
        XCTAssertEqual(NetworkPathStatus.map(NetworkPathSnapshot(usesWiFi: false, usesCellular: true, usesWired: false, isExpensive: true, isConstrained: false), cellularTechnology: .fiveGNSA).displayName, "5G NSA")
        XCTAssertEqual(NetworkPathStatus.map(NetworkPathSnapshot(usesWiFi: false, usesCellular: true, usesWired: false, isExpensive: true, isConstrained: false), cellularTechnology: .fiveGNSA, operatorName: "SFR").shareDisplayName, "SFR 5G NSA")
        XCTAssertEqual(NetworkPathStatus.map(NetworkPathSnapshot(usesWiFi: true, usesCellular: false, usesWired: false, isExpensive: false, isConstrained: false), cellularTechnology: .fiveGNSA, operatorName: "SFR").shareDisplayName, "Wi‑Fi")
        XCTAssertEqual(CellularRadioTechnology.map(CTRadioAccessTechnologyEdge), .twoG)
        XCTAssertEqual(CellularRadioTechnology.map(CTRadioAccessTechnologyWCDMA), .threeG)
        XCTAssertEqual(CellularRadioTechnology.map(CTRadioAccessTechnologyLTE), .fourG)
        XCTAssertEqual(CellularRadioTechnology.map(CTRadioAccessTechnologyNRNSA), .fiveGNSA)
        XCTAssertEqual(CellularRadioTechnology.map(CTRadioAccessTechnologyNR), .fiveGSA)
    }

    func testNetworkShareDisplayNameFallsBackToTechnology() {
        // Opérateur connu → « Orange 5G NSA ».
        let withOperator = makeSpeedtestResult(downloadSeries: nil, uploadSeries: nil, connectionType: .cellular, cellularTechnology: .fiveGNSA, networkOperatorName: "Orange")
        XCTAssertEqual(withOperator.networkShareDisplayName, "Orange 5G NSA")

        // Opérateur indisponible (API iOS muette) → techno seule, JAMAIS le
        // parasite « Cellulaire 5G NSA » de l'ancien fallback.
        let noOperator = makeSpeedtestResult(downloadSeries: nil, uploadSeries: nil, connectionType: .cellular, cellularTechnology: .fiveGNSA, networkOperatorName: nil)
        XCTAssertEqual(noOperator.networkShareDisplayName, "5G NSA")
        XCTAssertFalse(noOperator.networkShareDisplayName.contains("Cellulaire"))

        // Ni opérateur ni techno → « Cellulaire » seul.
        let bare = makeSpeedtestResult(downloadSeries: nil, uploadSeries: nil, connectionType: .cellular, cellularTechnology: nil, networkOperatorName: nil)
        XCTAssertEqual(bare.networkShareDisplayName, "Cellulaire")

        // WiFi : affiche le FAI (résolu par IP), pas le SSID (plus parlant + évite
        // d'exposer le nom du réseau privé).
        let wifi = makeSpeedtestResult(downloadSeries: nil, uploadSeries: nil, connectionType: .wifi, networkOperatorName: "Orange", wifiSSID: "Livebox-1234")
        XCTAssertEqual(wifi.networkShareDisplayName, "Wi‑Fi · Orange")
        XCTAssertFalse(wifi.networkShareDisplayName.contains("Livebox"))

        // Wi‑Fi sans FAI résolu → « Wi‑Fi » seul (pas de SSID exposé).
        let wifiNoFai = makeSpeedtestResult(downloadSeries: nil, uploadSeries: nil, connectionType: .wifi, networkOperatorName: nil, wifiSSID: "Livebox-1234")
        XCTAssertEqual(wifiNoFai.networkShareDisplayName, "Wi‑Fi")

        XCTAssertEqual(
            SpeedtestServerBar(operatorName: "SFR", network: "Wi‑Fi", server: "Lyon BBR").label,
            "Wi‑Fi · SFR · Lyon BBR"
        )
        XCTAssertEqual(SpeedtestPhase.finished.dialTitle, "Résultat")
    }

    /// « Dernier test » : l'unité après chaque débit, même quand les deux la partagent
    /// (choix d'Alexandre du 14/11, comme la légende de partage), sans coupure dans une valeur.
    @MainActor
    func testLastTestSummaryWritesTheUnitAfterEachRate() {
        func summary(down: Double, up: Double?, ping: Double?) -> String {
            SpeedtestLastTestCard(result: SpeedtestRunResult(
                label: "iOS speedtest", downloadMbps: down, downloadAverageMbps: down, downloadMaxMbps: down,
                uploadMbps: up, uploadAverageMbps: up, pingMs: ping, durationSeconds: 10, connectionType: .cellular
            ), action: {}).summary
        }
        let rate = { "\(SQUnits.throughputValue(mbps: $0))\u{00A0}\(SQUnits.throughputUnit(mbps: $0))" }
        XCTAssertEqual(summary(down: 612, up: 74, ping: 21), "↓\u{00A0}\(rate(612)) · ↑\u{00A0}\(rate(74)) · 21\u{00A0}ms")
        XCTAssertEqual(summary(down: 1_172, up: 95, ping: nil), "↓\u{00A0}\(rate(1_172)) · ↑\u{00A0}\(rate(95))")
        XCTAssertEqual(summary(down: 48, up: nil, ping: 30), "↓\u{00A0}\(rate(48)) · 30\u{00A0}ms")
        XCTAssertEqual(SQUnits.throughputUnit(mbps: 612), SQUnits.throughputUnit(mbps: 74))
    }

    @MainActor
    func testSpeedtestPrimaryMetricsKeepUnitsAndDialBreathingRoom() {
        let progress = SpeedtestLiveProgress(
            phase: .download,
            downloadAverageMbps: 198.4,
            uploadAverageMbps: 64.2,
            pingFinalMs: 21
        )
        let metrics = SpeedtestTriMetric(activePhase: .download, progress: progress, result: nil)
        XCTAssertEqual(metrics.pingText, "21")
        XCTAssertEqual(metrics.mbpsText(metrics.downloadMbps), "198")
        XCTAssertEqual(metrics.mbpsText(metrics.uploadMbps), SpeedtestDetailSheet.formatSpeedParts(64.2).value)

        // Pendant sa phase, la cellule lit le même débit instantané que l'aiguille.
        let liveProgress = SpeedtestLiveProgress(
            phase: .download,
            downloadLiveMbps: 240,
            downloadAverageMbps: 198.4
        )
        XCTAssertEqual(SpeedtestTriMetric(activePhase: .download, progress: liveProgress, result: nil).downloadMbps, 240)
        XCTAssertEqual(SpeedtestTriMetric(activePhase: .upload, progress: liveProgress, result: nil).downloadMbps, 198.4)

        let dial = SignatureSpeedDial(
            value: 198.4,
            unit: "Mbps",
            phaseTitle: "Téléchargement",
            phase: .download,
            completionLabel: nil
        )
        XCTAssertEqual(dial.width, 340)
        XCTAssertEqual(dial.arcRadius, 124)
        XCTAssertEqual(dial.decades, 3)
        XCTAssertEqual(dial.ticks.map(\.label), ["1", "10", "100", "1 G"])

        // Au-delà du gigabit, l'échelle passe à 10 G et la valeur en Gbit/s.
        let gigabit = SignatureSpeedDial(
            value: 2_350,
            unit: "Mbps",
            phaseTitle: "Téléchargement",
            phase: .download,
            completionLabel: nil
        )
        XCTAssertEqual(gigabit.decades, 4)
        XCTAssertEqual(gigabit.ticks.last?.label, "10 G")
        XCTAssertEqual(gigabit.normalized, log10(2_350) / 4, accuracy: 0.0001)
        XCTAssertEqual(gigabit.displayUnit, SQUnits.throughputUnit(mbps: 2_350))

        // L'écran garde l'échelle étendue pendant un creux sous le gigabit.
        let extended = SignatureSpeedDial(
            value: 640,
            unit: "Mbps",
            phaseTitle: "Téléchargement",
            phase: .download,
            completionLabel: nil,
            extendsToTenGigabits: true
        )
        XCTAssertEqual(extended.decades, 4)
    }

    func testSpeedtestPayloadEncodesNullRadioFields() throws {
        let result = SpeedtestRunResult(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            label: "iOS speedtest — métriques radio non disponibles",
            downloadMbps: 100,
            downloadAverageMbps: 92,
            downloadMaxMbps: 110,
            downloadP90Mbps: 104,
            downloadP95Mbps: 108,
            uploadMbps: 24,
            uploadAverageMbps: 22,
            uploadMaxMbps: 28,
            uploadP90Mbps: 26,
            uploadP95Mbps: 27,
            pingMs: 18,
            pingMedianMs: 17,
            pingMinMs: 15,
            pingMaxMs: 24,
            jitterMs: 2.4,
            pingProtocol: "TCP",
            durationSeconds: 8,
            connectionType: .wifi,
            cellularTechnology: nil,
            networkOperatorName: nil,
            wifiSSID: nil,
            city: "Paris",
            coordinate: Coordinates(latitude: 48.8566, longitude: 2.3522),
            serverName: "Paris",
            createdAt: Date(),
            downloadSeriesMbps: nil,
            uploadSeriesMbps: nil,
            uploadMeasurementSource: nil,
            deviceModel: nil,
            osVersion: nil
        )
        let payload = SpeedtestSubmission.iosPayload(from: result, streams: 4, deviceModel: "iPhone")
        let data = try JSONEncoder.signalQuest.encode(payload)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["connectionType"] as? String, "WIFI")
        XCTAssertTrue(json["rsrp"] is NSNull)
        XCTAssertTrue(json["rsrq"] is NSNull)
        XCTAssertTrue(json["snr"] is NSNull)
        XCTAssertTrue(json["cellId"] is NSNull)
        XCTAssertTrue(json["pci"] is NSNull)
        XCTAssertTrue(json["enb"] is NSNull)
        XCTAssertTrue(json["gnb"] is NSNull)
        XCTAssertTrue(json["radioSnapshots"] is NSNull)
    }

    func testSpeedtestPayloadUsesCellularTechnologyAsConnectionType() throws {
        let result = SpeedtestRunResult(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            label: "iOS speedtest",
            downloadMbps: 120,
            downloadAverageMbps: 112,
            downloadMaxMbps: 130,
            downloadP90Mbps: 124,
            downloadP95Mbps: 128,
            uploadMbps: 20,
            uploadAverageMbps: 18,
            uploadMaxMbps: 24,
            uploadP90Mbps: 22,
            uploadP95Mbps: 23,
            pingMs: 21,
            pingMedianMs: 20,
            pingMinMs: 17,
            pingMaxMs: 27,
            jitterMs: 3,
            pingProtocol: "HTTP",
            durationSeconds: 10,
            connectionType: .cellular,
            cellularTechnology: .fiveGNSA,
            networkOperatorName: "SFR",
            networkOperatorMcc: 208,
            networkOperatorMnc: 10,
            simPlmn: "20810",
            marketCode: "FR",
            operatorKey: "SFR",
            wifiSSID: nil,
            city: nil,
            coordinate: nil,
            serverName: "AWS CloudFront",
            createdAt: Date(),
            downloadSeriesMbps: nil,
            uploadSeriesMbps: nil,
            uploadMeasurementSource: nil,
            deviceModel: nil,
            osVersion: nil
        )
        let payload = SpeedtestSubmission.iosPayload(from: result, streams: 16, deviceModel: "iPhone")
        let data = try JSONEncoder.signalQuest.encode(payload)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["connectionType"] as? String, "5G NSA")
        XCTAssertEqual(json["networkType"] as? String, "CELLULAR")
        XCTAssertEqual(json["mobileOperator"] as? String, "SFR")
        XCTAssertNil(json["mcc"])
        XCTAssertNil(json["mnc"])
        XCTAssertNil(json["observedPlmn"])
        XCTAssertEqual(json["simPlmn"] as? String, "20810")
        XCTAssertEqual(json["marketCode"] as? String, "FR")
        XCTAssertEqual(json["operatorKey"] as? String, "SFR")
    }

    func testMvnoPayloadKeepsHostNetworkAndSimPlmnSeparate() throws {
        let result = SpeedtestRunResult(
            label: "MVNO", downloadMbps: 50, downloadAverageMbps: 48,
            downloadMaxMbps: 55, durationSeconds: 10, connectionType: .cellular,
            cellularTechnology: .fourG, networkOperatorName: "Bouygues Telecom",
            networkOperatorMcc: 208, networkOperatorMnc: 20,
            simPlmn: "20820",
            marketCode: "FR", operatorKey: "BOUYGUES",
            carrierName: "Lebara Mobile", mvnoKey: "LEBARA", mvnoName: "Lebara"
        )
        let payload = SpeedtestSubmission.iosPayload(from: result, streams: 4, deviceModel: "iPhone")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder.signalQuest.encode(payload)) as? [String: Any])

        XCTAssertNil(json["mcc"])
        XCTAssertNil(json["mnc"])
        XCTAssertNil(json["observedPlmn"])
        XCTAssertEqual(json["simPlmn"] as? String, "20820")
        XCTAssertEqual(json["operatorKey"] as? String, "BOUYGUES")
        XCTAssertEqual(json["mobileOperator"] as? String, "Lebara Mobile")
        XCTAssertEqual(json["carrierName"] as? String, "Lebara Mobile")
        XCTAssertEqual(json["mvnoKey"] as? String, "LEBARA")
        XCTAssertEqual(json["mvnoName"] as? String, "Lebara")
    }

    func testSilentCoreTelephonyDoesNotInventPlmn() throws {
        let result = SpeedtestRunResult(
            label: "No PLMN", downloadMbps: 50, downloadAverageMbps: 48,
            downloadMaxMbps: 55, durationSeconds: 10, connectionType: .cellular,
            networkOperatorName: "SFR", networkOperatorMcc: nil, networkOperatorMnc: nil,
            marketCode: "FR", operatorKey: "SFR", carrierName: "Lebara Mobile"
        )
        let payload = SpeedtestSubmission.iosPayload(from: result, streams: 4, deviceModel: "iPhone")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder.signalQuest.encode(payload)) as? [String: Any])

        XCTAssertNil(json["mcc"])
        XCTAssertNil(json["mnc"])
        XCTAssertEqual(json["operatorKey"] as? String, "SFR")
        XCTAssertEqual(json["carrierName"] as? String, "Lebara Mobile")
    }

    func testExplicitServingPlmnPreservesThreeDigitMncInSpeedtestPayload() throws {
        let evidence = SpeedtestRadioEvidence(observedPlmn: "310001", rat: "NR", is5gNsa: true)
        let result = SpeedtestRunResult(
            label: "US serving network", downloadMbps: 75, downloadAverageMbps: 70,
            downloadMaxMbps: 82, durationSeconds: 10, connectionType: .cellular,
            cellularTechnology: .fiveGNSA, networkOperatorName: "T-Mobile US",
            networkOperatorMcc: 310, networkOperatorMnc: 1,
            observedPlmn: "310001", simPlmn: "20815",
            radioEvidence: evidence,
            marketCode: "US", operatorKey: "T_MOBILE_US", carrierName: "Free"
        )
        let payload = SpeedtestSubmission.iosPayload(from: result, streams: 4, deviceModel: "iPhone")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder.signalQuest.encode(payload)) as? [String: Any])

        XCTAssertEqual(json["observedPlmn"] as? String, "310001")
        XCTAssertEqual(json["mcc"] as? Int, 310)
        XCTAssertEqual(json["mnc"] as? Int, 1)
        XCTAssertEqual(json["simPlmn"] as? String, "20815")
        XCTAssertEqual(json["operatorKey"] as? String, "T_MOBILE_US")
        let nested = try XCTUnwrap(json["radioEvidence"] as? [String: Any])
        XCTAssertEqual(nested["observedPlmn"] as? String, "310001")
    }

    func testSpeedtestRadioEvidenceV2KeepsExplicitNSAIdentitiesAndFreshness() throws {
        let evidence = SpeedtestRadioEvidence(
            observedPlmn: "20810",
            rat: "NR",
            is5gNsa: true,
            is5gSa: false,
            enb: "6506",
            gnb: "16383",
            eci: "1665538",
            nci: "268419074",
            eciSource: "modem_cell_identity",
            nciSource: "modem_cell_identity",
            localCellId: "2",
            pci: 253,
            tac: "A001",
            earfcn: 2850,
            nrarfcn: 428000,
            timingAdvance: 4,
            timingAdvanceSourceTechnology: "LTE_ANCHOR",
            timingAdvanceSourceCellId: "1665538",
            radioAgeMs: 250,
            locationAgeMs: 500,
            locationAccuracyMeters: 12,
            radioObservedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let result = SpeedtestRunResult(
            label: "NSA explicite",
            downloadMbps: 100,
            downloadAverageMbps: 95,
            downloadMaxMbps: 110,
            durationSeconds: 10,
            connectionType: .cellular,
            cellularTechnology: .fiveGNSA,
            observedPlmn: "20810",
            radioEvidence: evidence
        )

        let payload = SpeedtestSubmission.iosPayload(from: result, streams: 4, deviceModel: "iPhone")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder.signalQuest.encode(payload)) as? [String: Any])
        let nested = try XCTUnwrap(json["radioEvidence"] as? [String: Any])
        XCTAssertEqual(nested["observedPlmn"] as? String, "20810")
        XCTAssertEqual(nested["rat"] as? String, "NR")
        XCTAssertEqual(nested["is5gNsa"] as? Bool, true)
        XCTAssertEqual(nested["enb"] as? String, "6506")
        XCTAssertEqual(nested["gnb"] as? String, "16383")
        XCTAssertEqual(nested["eci"] as? String, "1665538")
        XCTAssertEqual(nested["nci"] as? String, "268419074")
        XCTAssertEqual(nested["localCellId"] as? String, "2")
        XCTAssertEqual(nested["timingAdvanceSourceTechnology"] as? String, "LTE_ANCHOR")
        XCTAssertEqual(nested["radioAgeMs"] as? Int, 250)
        XCTAssertEqual(nested["locationAccuracyMeters"] as? Double, 12)
        XCTAssertEqual(json["cellId"] as? String, "2")
        XCTAssertEqual(json["gnb"] as? String, "16383")
    }

    func testSpeedtestRadioEvidenceNeverDerivesGnbFromLteEci() throws {
        let evidence = SpeedtestRadioEvidence(
            observedPlmn: "20810",
            rat: "NR",
            is5gNsa: true,
            enb: "12197",
            eci: "3112966",
            eciSource: "modem_cell_identity"
        )
        let result = SpeedtestRunResult(
            label: "Ancre NSA",
            downloadMbps: 50,
            downloadAverageMbps: 48,
            downloadMaxMbps: 55,
            durationSeconds: 10,
            connectionType: .cellular,
            cellularTechnology: .fiveGNSA,
            observedPlmn: "20810",
            radioEvidence: evidence
        )
        let payload = SpeedtestSubmission.iosPayload(from: result, streams: 4, deviceModel: "iPhone")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder.signalQuest.encode(payload)) as? [String: Any])
        let nested = try XCTUnwrap(json["radioEvidence"] as? [String: Any])
        XCTAssertNil(nested["gnb"])
        XCTAssertEqual(nested["eci"] as? String, "3112966")
        XCTAssertTrue(json["gnb"] is NSNull)
    }

    func testDriveTestSplitsNSACellsAndKeepsLteAnchorTimingAdvanceOffNr() throws {
        let evidence = SpeedtestRadioEvidence(
            observedPlmn: "20810",
            rat: "NR",
            is5gNsa: true,
            enb: "6506",
            gnb: "16383",
            eci: "1665538",
            nci: "268419074",
            localCellId: "2",
            pci: 253,
            earfcn: 2850,
            nrarfcn: 428000,
            timingAdvance: 4,
            timingAdvanceSourceTechnology: "LTE_ANCHOR",
            timingAdvanceSourceCellId: "1665538"
        )
        let cells = CoverageCellEvidenceUpload.cells(from: evidence)
        XCTAssertEqual(cells.count, 2)
        let lte = try XCTUnwrap(cells.first { $0.cellType == "LTE" })
        let nr = try XCTUnwrap(cells.first { $0.cellType == "NR" })
        XCTAssertTrue(lte.isPrimary)
        XCTAssertEqual(lte.enb, "6506")
        XCTAssertEqual(lte.eci, "1665538")
        XCTAssertEqual(lte.timingAdvance, 4)
        XCTAssertEqual(lte.timingAdvanceSourceTechnology, "LTE_ANCHOR")
        XCTAssertFalse(nr.isPrimary)
        XCTAssertEqual(nr.gnb, "16383")
        XCTAssertEqual(nr.nci, "268419074")
        XCTAssertNil(nr.timingAdvance)
        XCTAssertNil(nr.timingAdvanceSourceTechnology)

        let point = CoveragePointUpload(
            latitude: 50.6292,
            longitude: 3.0573,
            timestamp: 1_700_000_000_000,
            technology: "5G NSA",
            observedPlmn: "20810",
            enb: evidence.enb,
            gnb: evidence.gnb,
            cellId: evidence.localCellId,
            eci: evidence.eci,
            nci: evidence.nci,
            timingAdvance: evidence.timingAdvance,
            timingAdvanceSourceTechnology: evidence.timingAdvanceSourceTechnology,
            timingAdvanceSourceCellId: evidence.timingAdvanceSourceCellId,
            cells: cells
        )
        let pointJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder.signalQuest.encode(point)) as? [String: Any])
        XCTAssertEqual((pointJSON["cells"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual(pointJSON["eci"] as? String, "1665538")
        XCTAssertEqual(pointJSON["nci"] as? String, "268419074")
    }

    func testSpeedtestDetailDecodesBackendShape() throws {
        let data = Data("""
        {
          "id": "speed-1",
          "timestamp": "2026-03-07T11:49:23.967",
          "downloadSpeed": 180,
          "averageSpeed": 150,
          "downloadP90": 180,
          "uploadAvg": 40,
          "pingMin": 24,
          "connectionType": "4G",
          "networkType": "CELLULAR",
          "mobileOperator": "SFR",
          "latitude": 48.8575,
          "longitude": 2.3525,
          "deviceType": "android",
          "deviceModel": "Pixel 10",
          "locationBlurred": true,
          "rsrp": null
        }
        """.utf8)
        let detail = try JSONDecoder.signalQuest.decode(SpeedtestDetail.self, from: data)
        XCTAssertEqual(detail.id, "speed-1")
        XCTAssertEqual(detail.averageSpeed, 150)
        XCTAssertEqual(detail.uploadAvg, 40)
        XCTAssertEqual(detail.mobileOperator, "SFR")
        XCTAssertNotNil(detail.timestamp)
        XCTAssertNil(detail.rsrp)
    }

    func testLiveProgressCarriesRealTimeMetrics() {
        let progress = SpeedtestLiveProgress(
            phase: .download,
            currentMbps: 420,
            fraction: 0.5,
            downloadLiveMbps: 430,
            downloadAverageMbps: 410,
            uploadLiveMbps: 90,
            uploadAverageMbps: 82,
            pingLiveMs: 18,
            pingFinalMs: 16,
            jitterMs: 2.2,
            pingProtocol: "TCP",
            pingSampleCount: 4,
            pingSampleTarget: SpeedtestIdlePingWindow.target,
            serverName: "Paris"
        )
        XCTAssertEqual(progress.downloadLiveMbps, 430)
        XCTAssertEqual(progress.uploadAverageMbps, 82)
        XCTAssertEqual(progress.pingProtocol, "TCP")
        XCTAssertEqual(progress.pingSampleCount, 4)
        XCTAssertEqual(progress.pingSampleTarget, 18)
        XCTAssertEqual(progress.serverName, "Paris")
    }

    func testQualityPaletteRunsRedToGreen() {
        // Palette qualité (worst→best) : ratio bas = rouge, ratio haut = vert.
        let low = UIColor(SpeedtestQualityPalette.color(forRatio: 0.0))
        let high = UIColor(SpeedtestQualityPalette.color(forRatio: 1.0))
        var lr: CGFloat = 0, lg: CGFloat = 0, lb: CGFloat = 0, la: CGFloat = 0
        var hr: CGFloat = 0, hg: CGFloat = 0, hb: CGFloat = 0, ha: CGFloat = 0
        low.getRed(&lr, green: &lg, blue: &lb, alpha: &la)
        high.getRed(&hr, green: &hg, blue: &hb, alpha: &ha)
        XCTAssertGreaterThan(lr, lg) // rouge dominant au ratio 0
        XCTAssertGreaterThan(hg, hr) // vert dominant au ratio 1
    }

    func testGaugeScaleFollowsTechnology() {
        let fiveG = makeSpeedtestResult(downloadSeries: nil, uploadSeries: nil, connectionType: .cellular, cellularTechnology: .fiveGSA)
        let wifi = makeSpeedtestResult(downloadSeries: nil, uploadSeries: nil, connectionType: .wifi)
        XCTAssertEqual(SpeedtestGaugeScale.maxSpeed(for: fiveG, upload: false), 2_000)
        XCTAssertEqual(SpeedtestGaugeScale.maxSpeed(for: wifi, upload: false), 1_000)
    }

    /// Contrat presentation-v1 (#1010, c7da1be3) : la légende porte les chiffres de l'image
    /// et se termine par « #SignalQuest », jamais par l'adresse du site.
    func testShareTextIsTheCaptionSignedWithTheHashtag() {
        let result = makeSpeedtestResult(downloadSeries: [120, 480], uploadSeries: [40, 90])
        let text = SpeedtestShareImageRenderer.shareText(for: result)
        XCTAssertFalse(text.contains("signalquest.fr"))
        XCTAssertTrue(text.contains("#SignalQuest"))
    }

    func testShareImageLocationKeepsMeasuredCityAndDoesNotInventCountry() {
        let withCity = makeSpeedtestResult(downloadSeries: [120, 180], uploadSeries: [40, 90])
        XCTAssertEqual(SpeedtestShareImageRenderer.location(for: withCity), "Paris")

        let withoutCity = SpeedtestRunResult(
            label: "Lieu inconnu",
            downloadMbps: 120,
            downloadAverageMbps: 110,
            downloadMaxMbps: 130,
            durationSeconds: 10,
            connectionType: .cellular,
            city: nil
        )
        XCTAssertNil(SpeedtestShareImageRenderer.location(for: withoutCity))
    }

    func testWifiSSIDNormalizationRejectsPlaceholders() {
        XCTAssertEqual(WiFiSSIDProvider.normalizedSSID(" Livebox-1234 "), "Livebox-1234")
        XCTAssertNil(WiFiSSIDProvider.normalizedSSID(""))
        XCTAssertNil(WiFiSSIDProvider.normalizedSSID("--"))
        XCTAssertNil(WiFiSSIDProvider.normalizedSSID("Wi-Fi"))
        XCTAssertNil(WiFiSSIDProvider.normalizedSSID("WLAN"))
    }

    func testDiskCacheRoundtrip() async throws {
        let cache = DiskCache(folderName: "SignalQuestTests-\(UUID().uuidString)")
        try await cache.write(["a", "b"], for: "letters")
        let value = try await cache.read([String].self, for: "letters", maxAge: 60)
        XCTAssertEqual(value, ["a", "b"])
    }

    func testLoadedPingAndJitterSerialization() throws {
        let result = SpeedtestRunResult(
            label: "iOS speedtest with loaded metrics",
            downloadMbps: 100,
            downloadAverageMbps: 92,
            downloadMaxMbps: 110,
            pingMs: 18,
            jitterMs: 2.4,
            pingDlMs: 35.5,
            jitterDlMs: 4.2,
            pingUlMs: 45.1,
            jitterUlMs: 5.8,
            durationSeconds: 10,
            connectionType: .wifi
        )
        XCTAssertEqual(result.pingDlMs, 35.5)
        XCTAssertEqual(result.jitterDlMs, 4.2)
        XCTAssertEqual(result.pingUlMs, 45.1)
        XCTAssertEqual(result.jitterUlMs, 5.8)

        let payload = SpeedtestSubmission.iosPayload(from: result, streams: 4, deviceModel: "iPhone")
        XCTAssertEqual(payload.pingDl, 35.5)
        XCTAssertEqual(payload.jitterDl, 4.2)
        XCTAssertEqual(payload.pingUl, 45.1)
        XCTAssertEqual(payload.jitterUl, 5.8)

        let data = try JSONEncoder.signalQuest.encode(payload)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["pingDl"] as? Double, 35.5)
        XCTAssertEqual(json["jitterDl"] as? Double, 4.2)
        XCTAssertEqual(json["pingUl"] as? Double, 45.1)
        XCTAssertEqual(json["jitterUl"] as? Double, 5.8)
    }

    // MARK: - Sprint 0 : confidentialité & identité serveur

    /// Construit un résultat avec serveur de mesure ≠ origine de download et des
    /// coordonnées pleine précision, pour vérifier la minimisation et la séparation.
    func testIndependentStreamSettingsAndAutomaticUploadLadder() {
        var settings = SpeedtestRunSettings(downloadTarget: .hybridAuto, durationSeconds: 5,
                                            streams: 0, uploadStreams: 0, reliabilityMode: true)
        XCTAssertEqual(settings.resolvedDownloadStreams, 16)
        XCTAssertEqual(settings.iperfUploadAttempts, [16, 8, 4])
        XCTAssertEqual(settings.cloudflareStreams, .init(download: 6, upload: 4))
        XCTAssertEqual(settings.libreSpeedStreams, .init(download: 6, upload: 6))
        for dl in [1, 2, 4, 8, 16] {
            settings.streams = dl
            settings.uploadStreams = 0
            XCTAssertEqual(settings.iperfUploadAttempts, [16, 8, 4])
            for ul in [1, 2, 4, 8, 16] {
                settings.uploadStreams = ul
                XCTAssertEqual(settings.resolvedDownloadStreams, dl)
                XCTAssertEqual(settings.iperfUploadAttempts, [ul])
                XCTAssertEqual(settings.cloudflareStreams, .init(download: min(dl, 6), upload: min(ul, 4)))
                XCTAssertEqual(settings.libreSpeedStreams, .init(download: min(dl, 6), upload: min(ul, 6)))
                XCTAssertEqual(settings.cloudflareStreams.connectionLimit, max(min(dl, 6), min(ul, 4)) + 2)
            }
        }
        settings.streams = 0
        settings.uploadStreams = 1
        XCTAssertEqual(settings.resolvedDownloadStreams, 16)
        XCTAssertEqual(settings.iperfUploadAttempts, [1])
        XCTAssertEqual(SpeedtestRunSettings.androidDefault.iperfUploadAttempts, [16, 8, 4])
    }

    func testLegacyStreamSettingsAndLocalCountsDoNotAlterSubmissionSchema() throws {
        let json = Data(#"{"downloadTarget":"hybrid_auto","durationSeconds":10,"streams":8,"reliabilityMode":true}"#.utf8)
        var settings = try JSONDecoder().decode(SpeedtestRunSettings.self, from: json)
        XCTAssertEqual(settings.resolvedDownloadStreams, 8)
        XCTAssertEqual(settings.iperfUploadAttempts, [8, 4])
        settings.uploadStreams = 1
        let roundTrip = try JSONDecoder().decode(SpeedtestRunSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(roundTrip.iperfUploadAttempts, [1])

        var result = makeResultForPrivacy()
        result.streamCount = 2
        result.uploadStreamCount = 1
        let local = try JSONDecoder().decode(SpeedtestRunResult.self, from: JSONEncoder().encode(result))
        XCTAssertEqual(local.streamCount, 2)
        XCTAssertEqual(local.uploadStreamCount, 1)
        let payload = SpeedtestSubmission.iosPayload(from: local, streams: 0, deviceModel: "iPhone")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        XCTAssertEqual(body["streams"] as? Int, 2)
        XCTAssertNil(body["uploadStreamCount"])
        XCTAssertNil(body["uploadStreams"])
    }

    private func makeResultForPrivacy() -> SpeedtestRunResult {
        SpeedtestRunResult(
            label: "iOS speedtest",
            downloadMbps: 100, downloadAverageMbps: 100, downloadMaxMbps: 120,
            durationSeconds: 10,
            connectionType: .wifi,
            city: "Paris",
            coordinate: Coordinates(latitude: 48.8566, longitude: 2.3522),
            serverName: "VPS OVH Gravelines",        // serveur de MESURE
            downloadServerName: "AWS CloudFront"      // origine du DOWNLOAD (CDN)
        )
    }

    func testSpeedtestPayloadRequestsPublicExactCoordinatesByDefault() {
        let payload = SpeedtestSubmission.iosPayload(from: makeResultForPrivacy(), streams: 4, deviceModel: "iPhone")
        XCTAssertTrue(payload.isVisibleOnMap)
        XCTAssertTrue(payload.shareExactLocation)
        XCTAssertEqual(payload.coordinates, makeResultForPrivacy().coordinate)
    }

    func testSpeedtestPayloadHonorsPublishOptIn() {
        let payload = SpeedtestSubmission.iosPayload(from: makeResultForPrivacy(), streams: 4, deviceModel: "iPhone", isVisibleOnMap: true)
        XCTAssertTrue(payload.isVisibleOnMap)
    }

    func testSpeedtestPayloadKeepsExplicitLegacyPrecisionChoice() {
        let blurred = SpeedtestSubmission.iosPayload(
            from: makeResultForPrivacy(),
            streams: 4,
            deviceModel: "iPhone",
            isVisibleOnMap: true,
            shareExactLocation: false
        )
        let exact = SpeedtestSubmission.iosPayload(
            from: makeResultForPrivacy(),
            streams: 4,
            deviceModel: "iPhone",
            isVisibleOnMap: true,
            shareExactLocation: true
        )

        XCTAssertFalse(blurred.shareExactLocation)
        XCTAssertTrue(exact.shareExactLocation)
        // Ce qui compte est le CONTRASTE entre les deux, pas la valeur arrondie :
        // la grille de publication a changé une fois (111 m → ~50 m) et figer un
        // nombre ici ne testait plus que la constante du jour.
        XCTAssertEqual(exact.coordinates?.latitude ?? 0, 48.8566, accuracy: 0.000001)
        XCTAssertNotEqual(blurred.coordinates?.latitude ?? 0, exact.coordinates?.latitude ?? 0)
        XCTAssertLessThanOrEqual(
            abs((blurred.coordinates?.latitude ?? 0) - 48.8566),
            CoordinateGrid.publicationStep,
            "La position floutée s'écarte de plus d'un pas de grille de la position réelle"
        )
    }

    func testGuestSpeedtestPayloadCarriesClientOwnedDeletionReceipt() throws {
        let token = String(repeating: "a", count: 43)
        let payload = SpeedtestSubmission.iosPayload(
            from: makeResultForPrivacy(),
            streams: 4,
            deviceModel: "iPhone",
            guestDeleteToken: token
        )
        let data = try JSONEncoder.signalQuest.encode(payload)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(payload.guestDeleteToken, token)
        XCTAssertEqual(json["guestDeleteToken"] as? String, token)
    }

    func testGuestSaveResponseResolvesCreationAndReplayIdentifiers() throws {
        let creation = try JSONDecoder.signalQuest.decode(
            SpeedtestSaveResponse.self,
            from: Data(#"{"success":true,"data":{"id":"created-id"},"deleteToken":"receipt"}"#.utf8)
        )
        let replay = try JSONDecoder.signalQuest.decode(
            SpeedtestSaveResponse.self,
            from: Data(#"{"success":true,"id":"replayed-id","data":{"id":"created-id"}}"#.utf8)
        )

        XCTAssertEqual(creation.resolvedID, "created-id")
        XCTAssertEqual(replay.resolvedID, "replayed-id")
        XCTAssertNil(creation.physicalSiteAssociation)
        XCTAssertNil(replay.physicalSiteAssociation)
    }

    func testSaveResponseDecodesVersionedPhysicalSiteAssociationSeparately() throws {
        let response = try JSONDecoder.signalQuest.decode(
            SpeedtestSaveResponse.self,
            from: Data(#"""
            {
              "success":true,
              "id":"speed-physical-1",
              "physicalSiteAssociation":{
                "physicalSiteId":"site-lille-1",
                "status":"resolved",
                "method":"explicit_full_cell",
                "distanceMeters":84.5,
                "resolverVersion":"physical-site-v1",
                "resolvedAt":"2026-08-30T00:00:00.000Z",
                "fullCellIdentity":{
                  "value":"1665538",
                  "kind":"eci",
                  "source":"modem_cell_identity"
                }
              }
            }
            """#.utf8)
        )
        let association = try XCTUnwrap(response.physicalSiteAssociation)
        XCTAssertEqual(association.physicalSiteId, "site-lille-1")
        XCTAssertEqual(association.status, "resolved")
        XCTAssertEqual(association.method, "explicit_full_cell")
        XCTAssertEqual(association.distanceMeters, 84.5)
        XCTAssertEqual(association.resolverVersion, "physical-site-v1")
        XCTAssertEqual(association.fullCellIdentity?.value, "1665538")
        XCTAssertEqual(association.fullCellIdentity?.kind, "eci")
        XCTAssertEqual(association.fullCellIdentity?.source, "modem_cell_identity")
    }

    func testSaveResponseParsesResolvedMvnoIdentity() throws {
        let response = try JSONDecoder.signalQuest.decode(
            SpeedtestSaveResponse.self,
            from: Data(#"{"success":true,"data":{"id":"speed-1","operatorKey":"BOUYGUES","mvnoKey":"LEBARA","mvnoName":"Lebara"}}"#.utf8)
        )
        XCTAssertEqual(response.resolvedOperatorKey, "BOUYGUES")
        XCTAssertEqual(response.resolvedMvnoKey, "LEBARA")
        XCTAssertEqual(response.resolvedMvnoName, "Lebara")
    }

    func testGuestDeletionReceiptsPersistAndAreRemovedOnlyExplicitly() {
        let keychain = InMemoryTokenStore()
        let firstStore = GuestSpeedtestReceiptStore(store: keychain)
        let receipt = GuestSpeedtestDeletionReceipt(
            id: "speedtest-1",
            clientSubmissionId: "client-1",
            deleteToken: String(repeating: "b", count: 43),
            createdAt: Date(timeIntervalSince1970: 100)
        )

        firstStore.upsert(receipt)
        let relaunchedStore = GuestSpeedtestReceiptStore(store: keychain)
        XCTAssertEqual(relaunchedStore.all(), [receipt])

        relaunchedStore.remove(id: receipt.id)
        XCTAssertTrue(firstStore.all().isEmpty)
    }

    /// Les anciennes intentions privées conservent leur choix de précision.
    /// Vérifier la grille sans imposer son pas aux nouveaux tests publics exacts.
    func testSpeedtestPayloadPreservesExplicitLegacyCoordinateMinimization() throws {
        let payload = SpeedtestSubmission.iosPayload(
            from: makeResultForPrivacy(), streams: 4, deviceModel: "iPhone",
            isVisibleOnMap: false, shareExactLocation: false
        )
        let coords = try XCTUnwrap(payload.coordinates)
        XCTAssertEqual(coords.latitude, CoordinateGrid.snap(coords.latitude), accuracy: 1e-9)
        XCTAssertEqual(coords.longitude, CoordinateGrid.snap(coords.longitude), accuracy: 1e-9)
        XCTAssertNotEqual(coords.latitude, 48.8566, "La position exacte a fuité dans le payload")
    }

    func testMinimizedCoordinatesSnapToThePublicationGrid() throws {
        let raw = Coordinates(latitude: 45.76061634812504, longitude: 4.834277)
        let m = try XCTUnwrap(SpeedtestSubmission.minimizedCoordinates(raw))
        // Sur la grille…
        XCTAssertEqual(m.latitude, CoordinateGrid.snap(m.latitude), accuracy: 1e-9)
        XCTAssertEqual(m.longitude, CoordinateGrid.snap(m.longitude), accuracy: 1e-9)
        // …et à moins d'un demi-pas de la position réelle.
        XCTAssertLessThanOrEqual(abs(m.latitude - raw.latitude), CoordinateGrid.publicationStep / 2 + 1e-9)
        XCTAssertLessThanOrEqual(abs(m.longitude - raw.longitude), CoordinateGrid.publicationStep / 2 + 1e-9)
        XCTAssertNil(SpeedtestSubmission.minimizedCoordinates(nil))
    }

    func testSpeedtestPayloadSeparatesMeasurementAndDownloadServer() {
        let payload = SpeedtestSubmission.iosPayload(from: makeResultForPrivacy(), streams: 4, deviceModel: "iPhone")
        XCTAssertEqual(payload.server, "VPS OVH Gravelines", "Le serveur soumis doit être le serveur de mesure")
        XCTAssertEqual(payload.downloadServerName, "AWS CloudFront", "L'origine du download reste distincte")
    }

    private func makeSpeedtestResult(
        downloadSeries: [Double]?,
        uploadSeries: [Double]?,
        connectionType: NetworkConnectionKind = .wifi,
        cellularTechnology: CellularRadioTechnology? = nil,
        networkOperatorName: String? = nil,
        wifiSSID: String? = nil,
        deviceModel: String? = nil,
        osVersion: String? = nil
    ) -> SpeedtestRunResult {
        SpeedtestRunResult(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000099")!,
            label: "iOS speedtest",
            downloadMbps: 742,
            downloadAverageMbps: 742,
            downloadMaxMbps: 880,
            downloadP90Mbps: nil,
            downloadP95Mbps: nil,
            uploadMbps: 96,
            uploadAverageMbps: 96,
            uploadMaxMbps: 121,
            uploadP90Mbps: nil,
            uploadP95Mbps: nil,
            pingMs: 19,
            pingMedianMs: nil,
            pingMinMs: 18,
            pingMaxMs: 24,
            jitterMs: 2.1,
            pingProtocol: "TCP",
            durationSeconds: 10,
            connectionType: connectionType,
            cellularTechnology: cellularTechnology,
            networkOperatorName: networkOperatorName,
            wifiSSID: wifiSSID,
            city: "Paris",
            coordinate: Coordinates(latitude: 48.8566, longitude: 2.3522),
            serverName: "Paris",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            downloadSeriesMbps: downloadSeries,
            uploadSeriesMbps: uploadSeries,
            uploadMeasurementSource: "server-confirmed",
            deviceModel: deviceModel,
            osVersion: osVersion
        )
    }

    // MARK: - iPerf3 OVH helpers

    func testIPerf3ExtractStreamBytesSumsExchangeResults() {
        let json: [String: Any] = [
            "streams": [
                ["id": 1, "bytes": 1_000_000],
                ["id": 3, "bytes": 2_500_000.0],
            ]
        ]
        XCTAssertEqual(iperf3ExtractStreamBytes(from: json), 3_500_000)

        let empty: [String: Any] = ["streams": []]
        XCTAssertNil(iperf3ExtractStreamBytes(from: empty))
        XCTAssertNil(iperf3ExtractStreamBytes(from: nil))

        // Repli éventuel sur le format end.sum_*
        let legacy: [String: Any] = [
            "end": ["sum_received": ["bytes": 42_000]]
        ]
        XCTAssertEqual(iperf3ExtractStreamBytes(from: legacy), 42_000)
    }

    func testClosestOVHServerPicksNearestPOP() {
        // Paris → POP Paris prioritaire (Bouygues BBR, pas +90 ms / IPv6-only)
        let paris = Coordinates(latitude: 48.8566, longitude: 2.3522)
        let closest = findClosestIPerfServer(to: paris)
        XCTAssertTrue(
            closest.hostname == "paris.bbr.iperf.bytel.fr"
                || closest.hostname == "paris.cubic.iperf.bytel.fr"
                || closest.hostname == "ping.online.net"
                || closest.hostname == "iperf3.moji.fr",
            "Unexpected Paris POP: \(closest.hostname)"
        )
        XCTAssertFalse(closest.hostname.contains("90ms"))

        // Lyon → Bouygues Lyon
        let lyon = Coordinates(latitude: 45.7640, longitude: 4.8357)
        let lyo = findClosestIPerfServer(to: lyon)
        XCTAssertTrue(lyo.hostname.contains("lyo") && lyo.hostname.contains("bytel.fr"))

        // Montréal → Leaseweb Montréal, un POP dans la ville même. Deux POPs OVH
        // nord-américains ont été retirés pour la MÊME raison — TCP ouvert, daemon
        // iPerf3 muet ou injoignable : ping parfait, puis download mort sur timeout.
        let montreal = Coordinates(latitude: 45.5017, longitude: -73.5673)
        let closestToMontreal = findClosestIPerfServer(to: montreal)
        XCTAssertEqual(closestToMontreal.hostname, "speedtest.mtl2.ca.leaseweb.net")
        XCTAssertFalse(
            iperfPublicServers.contains { $0.hostname == "bhs.proof.ovh.ca" },
            "Beauharnois accepte le TCP sans parler iPerf3 — ne pas le réintroduire"
        )
        XCTAssertFalse(
            iperfPublicServers.contains { $0.hostname == "proof.ovh.us" },
            "Ashburn OVH timeout sur toute sa plage (vérifié 2026-08-10) — ne pas le réintroduire"
        )

        // New York → Leaseweb New York, un POP dans la ville même.
        let nyc = Coordinates(latitude: 40.7128, longitude: -74.0060)
        let us = findClosestIPerfServer(to: nyc)
        XCTAssertEqual(us.hostname, "speedtest.nyc1.us.leaseweb.net")

        // Mumbai : YNM reste au catalogue pour l'historique, mais le serveur l'a
        // retiré des choix ; un ancien choix `.bom` retombe sur le POP le plus proche.
        let mumbai = Coordinates(latitude: 19.0760, longitude: 72.8777)
        let ynm = findClosestIPerfServer(to: mumbai)
        XCTAssertNotEqual(ynm.hostname, "bom.proof.ovh.net")
        XCTAssertNotEqual(selectIPerfServer(for: .bom, location: mumbai).hostname, "bom.proof.ovh.net")
    }

    func testAutoShortlistUsesEligibilityWhileManualChoiceRemainsExact() {
        let roubaix = Coordinates(latitude: 50.6942, longitude: 3.1746)
        let shortlist = iperfAutoCandidateShortlist(from: roubaix)
        XCTAssertEqual(shortlist.count, 4)
        XCTAssertTrue(shortlist.allSatisfy(\.autoEligible))
        XCTAssertFalse(shortlist.contains { $0.syntheticLatencyMs > 0 })
        XCTAssertFalse(shortlist.contains { $0.ipVersion == .ipv6 })
        // Un choix MANUEL d'un serveur OVH reste honoré tel quel.
        XCTAssertEqual(selectIPerfServer(for: .rbx, location: roubaix).hostname, "rbx.proof.ovh.net")
    }

    func testPublicEuropeIPerf3ServersCatalogAndSelection() {
        let paris = Coordinates(latitude: 48.8566, longitude: 2.3522)
        // Sélection manuelle mappée sur le bon hôte.
        XCTAssertEqual(selectIPerfServer(for: .mojiParis, location: paris).hostname, "iperf3.moji.fr")
        XCTAssertEqual(selectIPerfServer(for: .clouviderFra, location: paris).hostname, "fra.speedtest.clouvider.net")
        XCTAssertEqual(selectIPerfServer(for: .clouviderAms, location: paris).hostname, "ams.speedtest.clouvider.net")
        XCTAssertEqual(selectIPerfServer(for: .leasewebFra, location: paris).hostname, "speedtest.fra1.de.leaseweb.net")
        XCTAssertEqual(selectableIPerfServer(for: .init7, location: paris)?.hostname, "speedtest.init7.net")
        // Moji : gros pool de ports (mono-slot → anti-collision) + provider dédié.
        let moji = iperfPublicServers.first { $0.hostname == "iperf3.moji.fr" }
        XCTAssertEqual(moji?.portMin, 5_200)
        XCTAssertEqual(moji?.portMax, 5_240)
        XCTAssertEqual(moji?.provider, .moji)
        // Tous les nouveaux POP présents au catalogue.
        for host in [
            "iperf3.moji.fr", "fra.speedtest.clouvider.net", "ams.speedtest.clouvider.net",
            "speedtest.fra1.de.leaseweb.net", "speedtest.init7.net",
        ] {
            XCTAssertNotNil(iperfPublicServers.first { $0.hostname == host }, "catalogue: manque \(host)")
        }
        // Ces POP ne sont PAS pénalisés OVH → candidats Auto normaux par distance.
        XCTAssertEqual(findClosestIPerfServer(to: paris).provider != .ovh, true)
    }

    /// Init7, muet sur 5201–5204 le 26/08, répond de nouveau : le catalogue servi
    /// l'a remis en service, sur 5202 (audit réel du 19/10).
    func testInit7ServerIsBackOnItsVerifiedPort() throws {
        let init7 = try XCTUnwrap(iperfPublicServers.first { $0.id == "init7_ch" })
        XCTAssertTrue(init7.selectable)
        XCTAssertTrue(init7.autoEligible)
        XCTAssertEqual(init7.portPreferred, 5_202)
        XCTAssertTrue(iperfServersSortedByDistance(from: nil).contains { $0.id == init7.id })
    }

    func testLibreSpeedCatalogNearestAndURLs() {
        XCTAssertFalse(libreSpeedServers.isEmpty)
        // Sélection par distance : Paris → POP EU/FR ; NYC → POP US.
        let paris = Coordinates(latitude: 48.8566, longitude: 2.3522)
        XCTAssertTrue(["FR", "DE", "NL", "GB"].contains(nearestLibreSpeedServer(to: paris).countryCode),
                      "POP LibreSpeed lointain pour Paris: \(nearestLibreSpeedServer(to: paris).hostname)")
        let nyc = Coordinates(latitude: 40.7128, longitude: -74.0060)
        XCTAssertEqual(nearestLibreSpeedServer(to: nyc).countryCode, "US")
        // Sans GPS : repli déterministe sur le 1er du catalogue.
        XCTAssertEqual(nearestLibreSpeedServer(to: nil).hostname, libreSpeedServers[0].hostname)
        // Construction d'URL selon le schéma de chemin.
        let backend = libreSpeedServers.first { $0.hostname == "fra.speedtest.clouvider.net" }
        XCTAssertEqual(backend?.downloadURL(ckSizeMiB: 100).absoluteString,
                       "https://fra.speedtest.clouvider.net/backend/garbage.php?ckSize=100")
        XCTAssertEqual(backend?.uploadURL.absoluteString,
                       "https://fra.speedtest.clouvider.net/backend/empty.php")
        let go = LibreSpeedServer(hostname: "go.example", name: "Go", latitude: 0, longitude: 0, countryCode: "XX", pathScheme: .go)
        XCTAssertEqual(go.downloadURL(ckSizeMiB: 5).absoluteString, "https://go.example/garbage?ckSize=5")
        XCTAssertEqual(go.uploadURL.absoluteString, "https://go.example/empty")
        let root = LibreSpeedServer(hostname: "root.example", name: "Root", latitude: 0, longitude: 0, countryCode: "XX", pathScheme: .rootPHP)
        XCTAssertEqual(root.downloadURL(ckSizeMiB: 5).absoluteString, "https://root.example/garbage.php?ckSize=5")
        // Schéma RACINE réel (de3 LibreSpeed officiel) → /garbage.php à la racine.
        let de3 = libreSpeedServers.first { $0.hostname == "de3.backend.librespeed.org" }
        XCTAssertEqual(de3?.pathScheme, .rootPHP)
        XCTAssertEqual(de3?.downloadURL(ckSizeMiB: 200).absoluteString,
                       "https://de3.backend.librespeed.org/garbage.php?ckSize=200")
        // Couverture mondiale (recherche juil. 2026) : EU + US + Amérique du Sud + Asie.
        // (Pas de serveur FR : HostKey retiré car TLS refusé par l'ATS — le plus
        // proche d'un utilisateur FR est Clouvider Londres/Amsterdam.)
        let countries = Set(libreSpeedServers.map(\.countryCode))
        XCTAssertTrue(countries.isSuperset(of: ["GB", "DE", "US", "BR", "JP"]),
                      "couverture LibreSpeed incomplète: \(countries.sorted())")
        // Groupes du sélecteur : Europe en tête, tous les serveurs présents.
        let groups = libreSpeedPickerGroups()
        XCTAssertEqual(groups.first?.region, "Europe")
        XCTAssertEqual(groups.flatMap { $0.servers }.count, libreSpeedServers.count)
        // Ordre porté par le continent, pas par son libellé traduit (TRX-06) :
        // l'app anglaise rangeait l'Amérique du Nord après l'Asie.
        let kinds = groups.compactMap { $0.servers.first?.continentKind }
        XCTAssertEqual(kinds.map(\.rawValue), kinds.map(\.rawValue).sorted())
        XCTAssertEqual(Set(kinds).count, kinds.count)
        XCTAssertEqual(libreSpeedServers.first { $0.countryCode == "US" }?.continentKind, .northAmerica)
        // Choix manuel : le hostname persisté encode/décode (rétro-compat).
        let manual = SpeedtestRunSettings(downloadTarget: .libreSpeed, durationSeconds: 14,
                                          streams: 6, reliabilityMode: true,
                                          libreSpeedHost: "fra.speedtest.clouvider.net")
        let round = try! JSONDecoder().decode(SpeedtestRunSettings.self,
                                              from: try! JSONEncoder().encode(manual))
        XCTAssertEqual(round.libreSpeedHost, "fra.speedtest.clouvider.net")
        // Anciens réglages persistés (sans le champ) décodent avec host nil.
        let legacy = Data("{\"downloadTarget\":\"hybrid_auto\",\"durationSeconds\":10,\"streams\":16,\"reliabilityMode\":true}".utf8)
        XCTAssertNil(try! JSONDecoder().decode(SpeedtestRunSettings.self, from: legacy).libreSpeedHost)
        // LibreSpeed est une cible sélectionnable (ligne dédiée du picker).
        XCTAssertTrue(SpeedtestDownloadTarget.ungroupedCases.contains(.libreSpeed))
        XCTAssertEqual(SpeedtestDownloadTarget.libreSpeed.regionLabel, "Mondial")
    }

    func testSelectOVHServerManualAndAuto() {
        let paris = Coordinates(latitude: 48.8566, longitude: 2.3522)
        XCTAssertEqual(selectIPerfServer(for: .sbg, location: paris).hostname, "sbg.proof.ovh.net")
        // `.us` pointe sur un POP RETIRÉ du catalogue (proof.ovh.us, timeout sur
        // toute sa plage). Une préférence devenue orpheline ne doit ni planter ni
        // renvoyer un serveur mort : elle retombe sur le POP le plus proche. C'est ce
        // repli qui permet de retirer un POP sans migrer les réglages utilisateur.
        let orphaned = selectIPerfServer(for: .us, location: paris)
        XCTAssertNotEqual(orphaned.hostname, "proof.ovh.us")
        XCTAssertEqual(orphaned.countryCode, "FR", "Repli attendu sur un POP proche de Paris")
        XCTAssertEqual(selectIPerfServer(for: .bytelLyoBbr, location: paris).hostname, "lyo.bbr.iperf.bytel.fr")
        XCTAssertEqual(selectIPerfServer(for: .bytelParisCubic, location: paris).portMin, 9_200)
        XCTAssertEqual(selectIPerfServer(for: .bytelParisCubic, location: paris).portMax, 9_240)
        // Auto / legacy → POP Paris proche (bytel ou Scaleway, pas 90 ms)
        let auto = selectIPerfServer(for: .hybridAuto, location: paris)
        XCTAssertTrue(
            auto.hostname.contains("bytel.fr") || auto.hostname == "ping.online.net"
                || auto.hostname == "iperf3.moji.fr",
            "Unexpected auto POP: \(auto.hostname)"
        )
        XCTAssertEqual(selectIPerfServer(for: .cloudflareR2, location: paris).hostname, auto.hostname)
        // Host bytel mort → migré Auto
        XCTAssertEqual(
            selectIPerfServer(for: .bytelPoiCubic, location: paris).hostname,
            auto.hostname
        )
    }

    func testIPerf3ResultAverageMbps() {
        let result = IPerf3Result(
            measuredBytes: 125_000_000, // 125 Mo
            clientBytes: 125_000_000,
            serverBytes: 124_000_000,
            measuredDuration: 10,
            wallDuration: 11
        )
        // 125e6 * 8 / 1e6 / 10 = 100 Mbps
        XCTAssertEqual(result.averageMbps, 100, accuracy: 0.01)
        XCTAssertEqual(result.duration, 10, accuracy: 0.001)
    }

    func testDownloadTargetPickerMetadata() {
        XCTAssertEqual(SpeedtestDownloadTarget.hybridAuto.displayName, "Auto")
        XCTAssertFalse(SpeedtestDownloadTarget.rbx.subtitle.isEmpty)
        // Auto + 4 OVH sains (Beauharnois ET Ashburn retirés) + 13 Bouygues sains
        // + 2 Scaleway + 1 MilkyWan + 7 POP iPerf3 FR/EU + 2 Amérique du Nord
        // + 1 Cloudflare + 1 LibreSpeed. Les 2 cibles Scaleway « +90 ms » (latence
        // artificielle, debug) ne sont pas proposées : 32 entrées.
        XCTAssertEqual(SpeedtestDownloadTarget.selectableCases.count, 32)
        XCTAssertEqual(SpeedtestDownloadTarget.ovhCases.count, 4)
        XCTAssertFalse(SpeedtestDownloadTarget.ovhCases.contains(.bhs))
        XCTAssertEqual(SpeedtestDownloadTarget.bhs.migrated, .hybridAuto)
        // `proof.ovh.us` ne répond plus sur AUCUN port de sa plage (handshake
        // vérifié le 2026-08-10). Il restait pourtant proposé, et son case pointait
        // toujours vers l'hôte mort : un utilisateur iOS pouvait le choisir et
        // attendre indéfiniment. Android le migrait déjà.
        XCTAssertFalse(SpeedtestDownloadTarget.ovhCases.contains(.us))
        XCTAssertEqual(SpeedtestDownloadTarget.us.migrated, .hybridAuto)
        // Ces deux POPs comblent le trou nord-américain. Ils n'existaient que dans
        // l'enum Android : iOS les reléguait dans « Catalogue » au lieu de leur
        // groupe, alors que les deux apps servent le même catalogue.
        XCTAssertEqual(SpeedtestDownloadTarget.publicAmericaCases.count, 2)
        XCTAssertEqual(SpeedtestDownloadTarget.clouviderAsh.regionLabel, "iPerf3 · Amérique du Nord")
        XCTAssertEqual(SpeedtestDownloadTarget.leasewebMtl.regionLabel, "iPerf3 · Amérique du Nord")
        XCTAssertEqual(SpeedtestDownloadTarget.bouyguesCases.count, 13)
        XCTAssertEqual(SpeedtestDownloadTarget.scalewayCases.count, 2)
        XCTAssertEqual(SpeedtestDownloadTarget.onlineNet90ms.migrated, .hybridAuto)
        XCTAssertEqual(SpeedtestDownloadTarget.onlineNet6_90ms.migrated, .hybridAuto)
        XCTAssertEqual(SpeedtestDownloadTarget.milkywanCases.count, 1)
        XCTAssertEqual(SpeedtestDownloadTarget.publicEuropeCases.count, 7)
        XCTAssertEqual(SpeedtestDownloadTarget.cloudflareCases.count, 1)
        XCTAssertFalse(SpeedtestDownloadTarget.bouyguesCases.contains(.bytelPoiCubic))
        XCTAssertEqual(SpeedtestDownloadTarget.bom.regionLabel, "OVH")
        XCTAssertEqual(SpeedtestDownloadTarget.bytelMrsBbr.regionLabel, "Bouygues Telecom")
        XCTAssertEqual(SpeedtestDownloadTarget.bytelRenCubic.displayName, "Rennes · CUBIC")
        XCTAssertEqual(SpeedtestDownloadTarget.onlineNet.regionLabel, "Scaleway")
        XCTAssertEqual(SpeedtestDownloadTarget.onlineNet.displayName, "Paris · Scaleway")
        XCTAssertEqual(SpeedtestDownloadTarget.milkywan.regionLabel, "MilkyWan")
        XCTAssertEqual(SpeedtestDownloadTarget.milkywan.displayName, "Croissy-Beaubourg")
        XCTAssertEqual(SpeedtestDownloadTarget.cloudflare.regionLabel, "Mondial")
        XCTAssertEqual(SpeedtestDownloadTarget.cloudflare.displayName, "Cloudflare")
        XCTAssertEqual(SpeedtestDownloadTarget.bytelPoiCubic.migrated, .hybridAuto)
        // Le nouveau case ne se confond pas avec le legacy CDN (migré Auto).
        XCTAssertEqual(SpeedtestDownloadTarget.cloudflare.migrated, .cloudflare)
        XCTAssertEqual(SpeedtestDownloadTarget.cloudflareR2.migrated, .hybridAuto)
    }

    /// Garde-fou : tout serveur sélectionnable doit être ATTEIGNABLE dans le
    /// sélecteur (ligne toujours visible ou accordéon d'un fournisseur).
    /// Sans ce test, un serveur ajouté au catalogue reste invisible dans l'UI.
    func testEverySelectableTargetIsReachableInPicker() {
        let grouped = SpeedtestDownloadTarget.pickerGroups.flatMap { $0.targets }
        let reachable = Set(SpeedtestDownloadTarget.ungroupedCases + grouped)
        XCTAssertEqual(
            reachable,
            Set(SpeedtestDownloadTarget.selectableCases),
            "Serveurs sélectionnables absents du sélecteur"
        )
        // Chaque groupe porte le regionLabel de ses cibles (accordéon cohérent).
        for group in SpeedtestDownloadTarget.pickerGroups {
            for target in group.targets {
                XCTAssertEqual(target.regionLabel, group.region)
            }
        }
    }

    func testMilkywanServerIsInCatalogWithPortRange() {
        let servers = iperfPublicServers.filter { $0.provider == .milkywan }
        XCTAssertEqual(servers.count, 1)
        guard let milkywan = servers.first else { return }
        XCTAssertEqual(milkywan.hostname, "speedtest.milkywan.fr")
        XCTAssertEqual(milkywan.portMin, 9_200)
        XCTAssertEqual(milkywan.portMax, 9_240)
        XCTAssertEqual(milkywan.countryCode, "FR")
        XCTAssertEqual(selectIPerfServer(for: .milkywan, location: nil).hostname, "speedtest.milkywan.fr")
    }

    /// L'edge Cloudflare refuse `__down` avec un 403 dès `bytes >= 1e8`
    /// (limite vérifiée en ligne). Une taille au-delà fait échouer TOUTES les
    /// requêtes du download → « serveurs injoignables » trompeur.
    /// Un réseau qui bloque toutes les sondes TCP vers :443 garde son débit :
    /// la latence est absente, jamais 0 ms (même correction qu'Android).
    func testIdleLatencyWithoutAnyAnswerIsAbsentNotZero() {
        let none = IdleLatencySummary([])
        XCTAssertNil(none.averageMs)
        XCTAssertNil(none.medianMs)
        XCTAssertNil(none.minMs)
        XCTAssertNil(none.maxMs)
        XCTAssertNil(none.jitterMs)

        let one = IdleLatencySummary([24])
        XCTAssertEqual(one.averageMs, 24)
        XCTAssertNil(one.jitterMs)

        let some = IdleLatencySummary([20, 30, 22])
        XCTAssertEqual(some.averageMs ?? 0, 24, accuracy: 0.001)
        XCTAssertEqual(some.medianMs, 22)
        XCTAssertEqual(some.minMs, 20)
        XCTAssertEqual(some.maxMs, 30)
        XCTAssertEqual(some.jitterMs, 9)
    }

    func testCloudflareDownloadRequestStaysUnderEndpointCap() {
        XCTAssertLessThan(
            CloudflareSpeedtestConfig.downloadBytesPerRequest,
            CloudflareSpeedtestConfig.downloadMaxBytesPerRequest,
            "__down renvoie 403 au-delà du plafond de l'edge"
        )
        XCTAssertGreaterThan(CloudflareSpeedtestConfig.downloadBytesPerRequest, 10_000_000)
        // L'URL construite doit porter la taille exacte demandée.
        let url = CloudflareSpeedtestConfig.downURL(bytes: 90_000_000)
        XCTAssertEqual(url.absoluteString, "https://speed.cloudflare.com/__down?bytes=90000000")
        XCTAssertEqual(CloudflareSpeedtestConfig.downURL(bytes: 0).absoluteString, "https://speed.cloudflare.com/__down?bytes=0")
        // Pas de taille négative (bytes=-1 → 403).
        XCTAssertEqual(CloudflareSpeedtestConfig.downURL(bytes: -5).absoluteString, "https://speed.cloudflare.com/__down?bytes=0")
    }

    func testCloudflareTraceColoParsing() {
        let trace = """
        fl=123abc
        h=speed.cloudflare.com
        ip=2001:db8::1
        colo=cdg
        http=http/2
        """
        XCTAssertEqual(cloudflareParseColo(fromTrace: trace), "CDG")
        XCTAssertNil(cloudflareParseColo(fromTrace: "h=speed.cloudflare.com\nip=1.2.3.4"))
        XCTAssertNil(cloudflareParseColo(fromTrace: "colo=\nip=1.2.3.4"))
    }

    func testCloudflareServerNameMapsKnownColos() {
        XCTAssertEqual(cloudflareServerName(colo: "CDG"), "Cloudflare · Paris (CDG)")
        XCTAssertEqual(cloudflareServerName(colo: "yul"), "Cloudflare · Montréal (YUL)")
        XCTAssertEqual(cloudflareServerName(colo: "XXX"), "Cloudflare · XXX")
        XCTAssertEqual(cloudflareServerName(colo: nil), "Cloudflare · edge anycast")
    }

    func testBouyguesServersAreInCatalogWithPortRange() {
        let servers = iperfPublicServers.filter { $0.provider == .bouygues }
        XCTAssertEqual(servers.count, 13)
        for server in servers {
            XCTAssertEqual(server.portMin, 9_200)
            XCTAssertEqual(server.portMax, 9_240)
            XCTAssertTrue(server.hostname.hasSuffix("iperf.bytel.fr"))
        }
        XCTAssertNotNil(iperfPublicServers.first(where: { $0.hostname == "paris.bbr.iperf.bytel.fr" }))
        XCTAssertNotNil(iperfPublicServers.first(where: { $0.hostname == "ren.cubic.iperf.bytel.fr" }))
        XCTAssertNil(iperfPublicServers.first(where: { $0.hostname == "poi.cubic.iperf.bytel.fr" }))
    }

    func testScalewayServersAreInCatalogWithPortRange() {
        let servers = iperfPublicServers.filter { $0.provider == .scaleway }
        XCTAssertEqual(servers.count, 6)
        for server in servers {
            XCTAssertTrue((5_200...5_201).contains(server.portMin), server.hostname)
            XCTAssertEqual(server.portMax, 5_209)
        }
        XCTAssertEqual(selectIPerfServer(for: .onlineNet, location: nil).hostname, "ping.online.net")
        XCTAssertEqual(selectIPerfServer(for: .onlineNet6, location: nil).hostname, "ping6.online.net")
        let diagnostics = servers.filter { $0.syntheticLatencyMs > 0 }
        XCTAssertEqual(diagnostics.count, 2)
        XCTAssertTrue(diagnostics.allSatisfy { !$0.selectable && !$0.autoEligible })
        XCTAssertNil(selectableIPerfServer(for: .onlineNet90ms, location: nil))
        XCTAssertNil(selectableIPerfServer(for: .onlineNet6_90ms, location: nil))
    }

    func testIperfSiblingPortWrapsWithinRange() {
        XCTAssertEqual(iperfSiblingPort(preferred: 5_200, min: 5_200, max: 5_209), 5_201)
        XCTAssertEqual(iperfSiblingPort(preferred: 5_209, min: 5_200, max: 5_209), 5_200)
        XCTAssertEqual(iperfSiblingPort(preferred: 5_201, min: 5_201, max: 5_201), 5_201)
    }

    func testWidePortDiscoveryPrioritizesRealBouyguesNeighbors() {
        let discovered = iperfDiscoveryPorts(min: 9_200, max: 9_240, preferred: 9_201)
        XCTAssertLessThanOrEqual(discovered.count, 18)
        XCTAssertEqual(discovered.first, 9_200)
        XCTAssertEqual(discovered.last, 9_240)
        XCTAssertTrue(discovered.contains(9_202), "9202 était sauté par l'ancien stride")
        XCTAssertTrue(discovered.contains(9_204), "9204 était sauté par l'ancien stride")

        let siblings = iperfSiblingCandidatePorts(
            preferred: 9_201,
            min: 9_200,
            max: 9_240
        )
        XCTAssertFalse(siblings.contains(9_201))
        XCTAssertLessThanOrEqual(siblings.count, 17)
        XCTAssertTrue(siblings.contains(9_202))
        XCTAssertTrue(siblings.contains(9_204))
    }

    func testFirstIPerfControlStateTimeoutIsShorterThanTransferTimeout() {
        XCTAssertGreaterThan(iperfFirstControlStateTimeoutSeconds, 0)
        XCTAssertLessThanOrEqual(iperfFirstControlStateTimeoutSeconds, 3)
        XCTAssertGreaterThan(
            iperfSubsequentControlStateTimeoutSeconds,
            iperfFirstControlStateTimeoutSeconds
        )
    }

    /// Aucune connexion avant le vrai test : `portPreferred` d'abord, puis le dernier
    /// port qui a mesuré ; un POP dont aucun port n'a mesuré est écarté.
    func testIPerfEndpointNeedsNoConnectionAndRemembersTheLastGoodPort() async {
        let server = IPerfPublicServer(
            id: "endpoint_memory", hostname: "endpoint-memory.example.invalid", name: "Mémoire",
            latitude: 0, longitude: 0, code: "MEM", countryCode: "FR", provider: .community,
            portMin: 9_200, portMax: 9_240, portPreferred: 9_201
        )
        await IPerfEndpointCache.shared.invalidate(server.hostname)
        let fresh = await resolveIPerfEndpoint(for: server)
        XCTAssertEqual(fresh?.port, 9_201)
        XCTAssertEqual(fresh?.openPorts, [])

        await IPerfEndpointCache.shared.store(IPerfEndpoint(port: 9_210), for: server)
        let remembered = await resolveIPerfEndpoint(for: server)
        XCTAssertEqual(remembered?.port, 9_201, "le port annoncé reste essayé en premier")
        XCTAssertEqual(remembered?.openPorts, [9_210])

        await IPerfEndpointCache.shared.store(nil, for: server)
        let failed = await resolveIPerfEndpoint(for: server)
        XCTAssertNil(failed)
        await IPerfEndpointCache.shared.invalidate(server.hostname)
    }

    /// Après l'échec du port préféré : le dernier bon port, puis les voisins, chacun
    /// une seule fois et jamais le port préféré.
    func testFallbackPortOrderTriesTheLastGoodPortBeforeSiblings() {
        let siblings = iperfSiblingCandidatePorts(preferred: 9_201, min: 9_200, max: 9_240)
        let order = iperfFallbackPortOrder(preferred: 9_201, known: [9_210], siblings: siblings)
        XCTAssertEqual(order.first, 9_210)
        XCTAssertFalse(order.contains(9_201))
        XCTAssertEqual(order.count, Set(order).count)
        XCTAssertEqual(Set(order), Set(siblings).union([9_210]))
        XCTAssertEqual(iperfFallbackPortOrder(preferred: 5_201, known: [5_201], siblings: []), [])
    }

    /// Auto : la distance d'abord, l'ICMP départage les POPs qui y répondent. Un POP
    /// qui filtre l'ICMP (Bouygues) garde sa place au lieu de reculer derrière un POP
    /// plus lointain.
    func testAutoRankingKeepsDistanceForICMPSilentPopsAndOrdersMeasuredOnes() throws {
        let servers = try XCTUnwrap(IPerfCatalogValidator.validate(catalogPayload(servers: [
            catalogServer(id: "near_silent", host: "a.example.net"),
            catalogServer(id: "mid_slow", host: "b.example.net"),
            catalogServer(id: "far_silent", host: "c.example.net"),
            catalogServer(id: "farthest_fast", host: "d.example.net"),
        ])))
        let ranked = rankIPerfAutoCandidates([
            IPerfLatencyCandidate(server: servers[3], latencyMs: 8, sourceOrder: 3),
            IPerfLatencyCandidate(server: servers[0], latencyMs: nil, sourceOrder: 0),
            IPerfLatencyCandidate(server: servers[2], latencyMs: nil, sourceOrder: 2),
            IPerfLatencyCandidate(server: servers[1], latencyMs: 30, sourceOrder: 1),
        ])
        XCTAssertEqual(ranked.map { $0.server.id }, ["near_silent", "farthest_fast", "far_silent", "mid_slow"])
    }

    /// Un ancien choix devient indisponible : l'endpoint d'un autre POP n'en souffre pas.
    func testAFailedPopDoesNotHideAnotherPopOnTheSameRun() async {
        let failed = IPerfPublicServer(
            id: "failed_pop", hostname: "failed-pop.example.invalid", name: "KO",
            latitude: 0, longitude: 0, code: "KO", countryCode: "FR", provider: .community,
            portMin: 5_200, portMax: 5_209, portPreferred: 5_209
        )
        let next = IPerfPublicServer(
            id: "next_pop", hostname: "next-pop.example.invalid", name: "Suivant",
            latitude: 0, longitude: 0, code: "NX", countryCode: "FR", provider: .community,
            portMin: 5_200, portMax: 5_209, portPreferred: 5_201
        )
        await IPerfEndpointCache.shared.store(nil, for: failed)
        let failedEndpoint = await resolveIPerfEndpoint(for: failed)
        let nextEndpoint = await resolveIPerfEndpoint(for: next)
        XCTAssertNil(failedEndpoint)
        XCTAssertEqual(nextEndpoint?.port, 5_201)
        await IPerfEndpointCache.shared.invalidate(failed.hostname)
    }

    // MARK: Catalogue iPerf3 servi par l'API

    private func catalogServer(
        id: String = "pop_test",
        host: String = "iperf.example.net",
        provider: String = "clouvider",
        portMin: Int = 5_200,
        portMax: Int = 5_209,
        portPreferred: Int = 5_207,
        selectable: Bool? = true,
        autoEligible: Bool? = true,
        autoPenaltyKm: Double? = 0,
        ipVersion: String? = "ipv4",
        linkGbps: Double? = 10,
        syntheticLatencyMs: Int? = 0
    ) -> IPerfCatalogPayload.ServerDTO {
        IPerfCatalogPayload.ServerDTO(
            id: id, host: host, name: "POP de test", code: "TST",
            provider: provider, city: "Test", countryCode: "FR",
            lat: 48.8566, lon: 2.3522,
            portMin: portMin, portMax: portMax, portPreferred: portPreferred,
            selectable: selectable, autoEligible: autoEligible,
            autoPenaltyKm: autoPenaltyKm, ipVersion: ipVersion,
            linkGbps: linkGbps, syntheticLatencyMs: syntheticLatencyMs
        )
    }

    private func catalogPayload(
        schemaVersion: Int = 1,
        servers: [IPerfCatalogPayload.ServerDTO]
    ) -> IPerfCatalogPayload {
        IPerfCatalogPayload(
            schemaVersion: schemaVersion, revision: "abc123", ttlSeconds: 21_600,
            providers: [], servers: servers
        )
    }

    func testCatalogTTLRespectsShorterRefreshAndBoundsInvalidServerValues() {
        XCTAssertEqual(IPerfCatalogService.refreshTTL(300), 300)
        XCTAssertEqual(IPerfCatalogService.refreshTTL(1), 60)
        XCTAssertEqual(IPerfCatalogService.refreshTTL(0), 60)
        XCTAssertEqual(IPerfCatalogService.refreshTTL(nil), 21_600)
        XCTAssertEqual(IPerfCatalogService.refreshTTL(Int.max), 21_600)
    }

    func testCatalogValidatorAcceptsWellFormedPayload() {
        let servers = IPerfCatalogValidator.validate(
            catalogPayload(servers: [catalogServer()])
        )
        XCTAssertEqual(servers?.count, 1)
        // Le port vérifié par handshake doit survivre au transport : c'est lui qui
        // évite de démarrer chaque test sur un port muet.
        XCTAssertEqual(servers?.first?.portPreferred, 5_207)
        XCTAssertEqual(servers?.first?.id, "pop_test")
        XCTAssertEqual(servers?.first?.selectable, true)
        XCTAssertEqual(servers?.first?.autoEligible, true)
        XCTAssertEqual(servers?.first?.ipVersion, .ipv4)
        XCTAssertEqual(servers?.first?.linkGbps, 10)
    }

    /// Un fournisseur que ce binaire ne connaît pas ne doit PAS faire disparaître le
    /// POP : pouvoir en introduire un côté serveur sans release est tout l'intérêt
    /// du catalogue distant.
    func testCatalogValidatorKeepsServersFromUnknownProvider() {
        let servers = IPerfCatalogValidator.validate(
            catalogPayload(servers: [catalogServer(provider: "un-hebergeur-inedit")])
        )
        XCTAssertEqual(servers?.count, 1)
        XCTAssertEqual(servers?.first?.provider, .community)
    }

    /// Une version de schéma plus récente est refusée en bloc plutôt que décodée au
    /// mieux : mieux vaut l'embarqué qu'une lecture approximative d'un format inconnu.
    func testCatalogValidatorRejectsFutureSchemaVersion() {
        XCTAssertNil(
            IPerfCatalogValidator.validate(
                catalogPayload(schemaVersion: 2, servers: [catalogServer()])
            )
        )
    }

    /// Le payload décrit des hôtes vers lesquels on ouvrira des sockets. Une plage de
    /// ports démesurée transformerait le port-walk en balayage de ports — ce qui
    /// ressemble à du scan vu du réseau de l'opérateur. Le rejet est EN BLOC : un
    /// catalogue à moitié appliqué serait indébogable.
    func testCatalogValidatorRejectsWholePayloadOnAbsurdPortRange() {
        let servers = IPerfCatalogValidator.validate(
            catalogPayload(servers: [
                catalogServer(id: "sain"),
                catalogServer(id: "aberrant", portMin: 1, portMax: 65_535, portPreferred: 1),
            ])
        )
        XCTAssertNil(servers, "un seul POP douteux doit invalider tout le catalogue")
    }

    func testCatalogValidatorRejectsMalformedHosts() {
        for host in ["iperf.example.net:5201", "http://iperf.example.net", "iperf example.net", ""] {
            XCTAssertNil(
                IPerfCatalogValidator.validate(catalogPayload(servers: [catalogServer(host: host)])),
                "hôte accepté à tort : \(host)"
            )
        }
    }

    func testCatalogValidatorRejectsInconsistentPreferredPort() {
        // Hors de [portMin, portMax] : le port-walk partirait hors plage.
        XCTAssertNil(
            IPerfCatalogValidator.validate(
                catalogPayload(servers: [catalogServer(portMin: 5_200, portMax: 5_209, portPreferred: 5_300)])
            )
        )
    }

    func testCatalogValidatorRejectsDuplicateIdsAndEmptyCatalog() {
        // Deux POPs de même id rendraient la préférence utilisateur ambiguë.
        XCTAssertNil(
            IPerfCatalogValidator.validate(
                catalogPayload(servers: [catalogServer(id: "doublon"), catalogServer(id: "doublon")])
            )
        )
        XCTAssertNil(IPerfCatalogValidator.validate(catalogPayload(servers: [])))
    }

    /// Le catalogue actif retombe sur l'embarqué quand rien n'a été chargé, et un
    /// catalogue vide ne doit jamais l'écraser — sans quoi l'app se retrouverait
    /// sans aucun serveur.
    func testActiveCatalogFallsBackToBundledAndIgnoresEmpty() {
        setActiveIPerfServers(nil)
        XCTAssertEqual(activeIPerfServers.count, iperfPublicServers.count)

        setActiveIPerfServers([])
        XCTAssertEqual(activeIPerfServers.count, iperfPublicServers.count, "un catalogue vide ne doit pas s'appliquer")

        let remote = IPerfCatalogValidator.validate(catalogPayload(servers: [catalogServer()]))
        setActiveIPerfServers(remote)
        XCTAssertEqual(activeIPerfServers.count, 1)
        XCTAssertEqual(activeIPerfServers.first?.id, "pop_test")

        // Ne pas laisser fuir l'état sur les autres tests.
        setActiveIPerfServers(nil)
    }

    /// Contrat client/serveur : ce JSON est un extrait EXACT de la réponse de
    /// production de `GET /api/speedtest/servers` (2026-08-10). Il verrouille deux
    /// choses : que le modèle décode le format réel, et qu'il tolère les champs
    /// qu'il ne connaît pas encore (`markets`, `zones`, `linkGbps`…) — le serveur
    /// doit pouvoir enrichir le payload sans casser les binaires déjà déployés.
    func testCatalogDecodesRealProductionPayload() throws {
        let json = """
        {
          "schemaVersion": 1,
          "revision": "bfa6aac78835",
          "ttlSeconds": 21600,
          "providers": [{ "key": "bouygues", "label": "Bouygues Telecom", "order": 10 }],
          "servers": [{
            "markets": [], "zones": [], "selectable": true, "autoEligible": true,
            "autoPenaltyKm": 0, "ipVersion": "ipv4", "linkGbps": 10, "syntheticLatencyMs": 0,
            "id": "clouvider_lon", "host": "lon.speedtest.clouvider.net",
            "name": "Londres (Clouvider)", "code": "LON-CLV", "provider": "clouvider",
            "city": "Londres", "countryCode": "GB", "lat": 51.5074, "lon": -0.1278,
            "portMin": 5200, "portMax": 5209, "portPreferred": 5207
          }]
        }
        """
        let payload = try JSONDecoder.signalQuest.decode(
            IPerfCatalogPayload.self, from: Data(json.utf8)
        )
        let servers = try XCTUnwrap(IPerfCatalogValidator.validate(payload))
        XCTAssertEqual(servers.count, 1)
        let lon = try XCTUnwrap(servers.first)
        XCTAssertEqual(lon.id, "clouvider_lon")
        XCTAssertEqual(lon.provider, .clouvider)
        // Le POP qui motive tout le lot : 5200-5206 sont MUETS, seul 5207 répond.
        // Sans ce port transporté jusqu'ici, l'app repart sur 5200 et conclut à tort
        // que le serveur est mort, puis bascule sur Cloudflare.
        XCTAssertEqual(lon.portPreferred, 5_207)
        XCTAssertEqual(lon.defaultPort, 5_207)
        XCTAssertEqual(lon.portMin, 5_200)
        XCTAssertEqual(lon.portMax, 5_209)
        XCTAssertTrue(lon.selectable)
        XCTAssertTrue(lon.autoEligible)
        XCTAssertEqual(lon.ipVersion, .ipv4)
        XCTAssertEqual(lon.linkGbps, 10)
        XCTAssertEqual(lon.syntheticLatencyMs, 0)
    }

    func testCatalogFlagsHideDiagnosticsAndExcludeManualOnlyServersFromAuto() throws {
        let servers = try XCTUnwrap(IPerfCatalogValidator.validate(catalogPayload(servers: [
            catalogServer(id: "automatic", host: "auto.example.net"),
            catalogServer(
                id: "manual_only", host: "manual.example.net",
                selectable: true, autoEligible: false
            ),
            catalogServer(
                id: "diag_90ms", host: "diag-90ms.example.net",
                selectable: false, autoEligible: false, syntheticLatencyMs: 90
            ),
        ])))

        XCTAssertEqual(servers.first { $0.id == "manual_only" }?.selectable, true)
        XCTAssertEqual(servers.first { $0.id == "manual_only" }?.autoEligible, false)
        XCTAssertEqual(servers.first { $0.id == "diag_90ms" }?.syntheticLatencyMs, 90)
        XCTAssertEqual(
            iperfServersSortedByDistance(from: nil, servers: servers).map(\.id),
            ["automatic"]
        )
        XCTAssertNil(selectableIPerfServer(
            for: .iperfCatalog,
            location: nil,
            catalogId: "diag_90ms",
            servers: servers
        ))
        XCTAssertEqual(selectableIPerfServer(
            for: .iperfCatalog,
            location: nil,
            catalogId: "manual_only",
            servers: servers
        )?.id, "manual_only")
    }

    func testLegacyCatalogInfersSyntheticAndIPv6Guards() throws {
        let json = """
        {
          "schemaVersion": 1, "revision": "legacy", "providers": [],
          "servers": [{
            "id": "online_net6_90ms", "host": "ping6-90ms.online.net",
            "name": "Diagnostic", "code": "D90", "provider": "scaleway",
            "city": "Paris", "countryCode": "fr", "lat": 48.8566, "lon": 2.3522,
            "portMin": 5200, "portMax": 5209, "portPreferred": 5201
          }]
        }
        """
        let payload = try JSONDecoder.signalQuest.decode(IPerfCatalogPayload.self, from: Data(json.utf8))
        let server = try XCTUnwrap(IPerfCatalogValidator.validate(payload)?.first)
        XCTAssertFalse(server.selectable)
        XCTAssertFalse(server.autoEligible)
        XCTAssertEqual(server.ipVersion, .ipv6)
        XCTAssertEqual(server.syntheticLatencyMs, 90)
        XCTAssertEqual(server.countryCode, "FR")
    }

    func testCatalogRejectsContradictorySafetyFlags() {
        XCTAssertNil(IPerfCatalogValidator.validate(catalogPayload(servers: [
            catalogServer(selectable: false, autoEligible: true),
        ])))
        XCTAssertNil(IPerfCatalogValidator.validate(catalogPayload(servers: [
            catalogServer(
                id: "diag_90ms", host: "diag-90ms.example.net",
                selectable: true, autoEligible: false, syntheticLatencyMs: 90
            ),
        ])))
        XCTAssertNil(IPerfCatalogValidator.validate(catalogPayload(servers: [
            catalogServer(ipVersion: "satellite"),
        ])))
    }

    func testAutoCandidateRankingUsesMeasuredLatencyAndStableFallbackOrder() throws {
        let servers = try XCTUnwrap(IPerfCatalogValidator.validate(catalogPayload(servers: [
            catalogServer(id: "first", host: "first.example.net"),
            catalogServer(id: "second", host: "second.example.net"),
            catalogServer(id: "third", host: "third.example.net"),
        ])))
        let ranked = rankIPerfLatencyCandidates([
            IPerfLatencyCandidate(server: servers[0], latencyMs: nil, sourceOrder: 0),
            IPerfLatencyCandidate(server: servers[1], latencyMs: 42, sourceOrder: 1),
            IPerfLatencyCandidate(server: servers[2], latencyMs: 12, sourceOrder: 2),
        ])
        XCTAssertEqual(ranked.map { $0.server.id }, ["third", "second", "first"])

        let tied = rankIPerfLatencyCandidates([
            IPerfLatencyCandidate(server: servers[1], latencyMs: 20, sourceOrder: 1),
            IPerfLatencyCandidate(server: servers[0], latencyMs: 20, sourceOrder: 0),
        ])
        XCTAssertEqual(tied.map { $0.server.id }, ["first", "second"])
    }

    func testIPerfEndpointCacheIncludesCatalogPortConfiguration() async {
        let cache = IPerfEndpointCache()
        let original = IPerfPublicServer(
            id: "original",
            hostname: "same-host.example.net",
            name: "Original",
            latitude: 0,
            longitude: 0,
            code: "ORG",
            countryCode: "FR",
            provider: .community,
            portMin: 5_200,
            portMax: 5_209,
            portPreferred: 5_207
        )
        let revised = IPerfPublicServer(
            id: "revised",
            hostname: original.hostname,
            name: "Revised",
            latitude: 0,
            longitude: 0,
            code: "REV",
            countryCode: "FR",
            provider: .community,
            portMin: 9_200,
            portMax: 9_240,
            portPreferred: 9_201
        )

        await cache.store(IPerfEndpoint(port: 5_207), for: original)

        let originalHit = await cache.cached(original)
        let revisedHit = await cache.cached(revised)
        XCTAssertEqual(originalHit.flatMap { $0 }?.port, 5_207)
        guard case .none = revisedHit else {
            XCTFail("une nouvelle plage de ports ne doit jamais réutiliser l'endpoint de l'ancienne révision")
            return
        }
    }

    func testRunSettingsRoundTripPreservesRemoteCatalogServerId() throws {
        let settings = SpeedtestRunSettings(
            downloadTarget: .iperfCatalog,
            durationSeconds: 14,
            streams: 16,
            reliabilityMode: true,
            iperfServerId: "goco_mtl"
        )
        let data = try JSONEncoder.signalQuest.encode(settings)
        let restored = try JSONDecoder.signalQuest.decode(SpeedtestRunSettings.self, from: data)
        XCTAssertEqual(restored, settings)
        XCTAssertEqual(restored.iperfServerId, "goco_mtl")
    }

    /// La propriété qui justifie tout le catalogue distant : un POP servi par l'API
    /// et ABSENT de l'enum doit être sélectionnable et résolu. Sans elle, ajouter un
    /// serveur côté serveur n'aurait aucun effet tant que l'app n'est pas mise à jour.
    func testCatalogOnlyServerIsSelectableWithoutAnEnumCase() {
        let unknownId = "pop_inedit_2026"
        XCTAssertNil(
            SpeedtestDownloadTarget(rawValue: unknownId),
            "ce test n'a de sens que si l'id est bien INCONNU de l'enum"
        )

        let remote = IPerfCatalogValidator.validate(
            catalogPayload(servers: [
                catalogServer(id: unknownId, host: "pop-inedit.example.net", provider: "un-nouvel-hebergeur"),
            ])
        )
        setActiveIPerfServers(remote)
        defer { setActiveIPerfServers(nil) }

        let resolved = selectIPerfServer(for: .iperfCatalog, location: nil, catalogId: unknownId)
        XCTAssertEqual(resolved.id, unknownId)
        XCTAssertEqual(resolved.hostname, "pop-inedit.example.net")
        XCTAssertEqual(resolved.provider, .community)
        XCTAssertEqual(resolved.portPreferred, 5_207)
    }

    /// Un id qui ne correspond à rien — catalogue pas encore chargé, ou POP retiré
    /// depuis que l'utilisateur l'a choisi — ne doit ni planter ni renvoyer un
    /// serveur arbitraire : on retombe sur le plus proche.
    func testCatalogTargetWithStaleIdFallsBackToClosest() {
        setActiveIPerfServers(nil)
        let paris = Coordinates(latitude: 48.8566, longitude: 2.3522)
        let resolved = selectIPerfServer(for: .iperfCatalog, location: paris, catalogId: "pop_disparu")
        XCTAssertEqual(resolved.countryCode, "FR", "repli attendu sur un POP proche de Paris")
    }

    // MARK: Méthodologie commune aux deux plateformes

    /// ⚠️ VECTEUR PARTAGÉ AVEC LE WEB ET ANDROID (règle du 20/10) : moyenne des
    /// écarts absolus entre pings successifs, arrondie à 0,1 ms. Toute évolution
    /// de la formule doit toucher les trois côtés, sinon les agrégats mélangent des
    /// mesures qui ne veulent pas dire la même chose.
    func testJitterIsMeanOfSuccessiveDifferences() {
        // (10 + 10) / 2 = 10
        XCTAssertEqual(SpeedMetricCalculator.jitter([10, 20, 30]), 10)
        // (2,3 + 0,4 + 1,9) / 3 = 1,533… → 1,5
        XCTAssertEqual(SpeedMetricCalculator.jitter([12.1, 14.4, 14.0, 15.9]), 1.5)
        // Série constante : aucune variabilité.
        XCTAssertEqual(SpeedMetricCalculator.jitter([42, 42, 42, 42]), 0)
        // Un seul échantillon ne permet aucune variation.
        XCTAssertNil(SpeedMetricCalculator.jitter([12]))
        XCTAssertNil(SpeedMetricCalculator.jitter([]))
    }

    /// Sous charge, la latence monte régulièrement : chaque palier compte une fois,
    /// alors que l'écart-type comptait toute la montée comme de la gigue.
    func testRisingLatencyUnderLoadCountsEachStepOnce() {
        let rising: [Double] = [40, 50, 60, 70, 80]
        XCTAssertEqual(SpeedMetricCalculator.jitter(rising), 10)
        // L'écart-type de la même série vaudrait √200 ≈ 14,1.
        XCTAssertNotEqual(SpeedMetricCalculator.jitter(rising) ?? 0, 14.1, accuracy: 0.5)
    }

    func testConnectionResetIsRetryableIPerfError() {
        let reset = NWError.posix(.ECONNRESET)
        XCTAssertTrue(isRetryableIPerfTransportError(reset))
        XCTAssertTrue(isRetryableIPerfTransportError(IPerf3Error.accessDenied))
        XCTAssertFalse(isRetryableIPerfTransportError(IPerf3Error.invalidJSON))
    }

    /// Un refus laisse `NWConnection` en `.waiting` : seul ECONNREFUSED doit court-
    /// circuiter le délai. Une absence de réseau garde son délai, elle peut se lever.
    func testOnlyARefusedConnectionFailsWithoutWaitingForTheTimeout() {
        XCTAssertTrue(isImmediateConnectRefusal(.posix(.ECONNREFUSED)))
        XCTAssertFalse(isImmediateConnectRefusal(.posix(.ENETDOWN)))
        XCTAssertFalse(isImmediateConnectRefusal(.posix(.ETIMEDOUT)))
        // Le refus reste retentable : le repli de port passe au suivant.
        XCTAssertTrue(isRetryableIPerfTransportError(NWError.posix(.ECONNREFUSED)))
    }

    /// Les POP iPerf Bouygues filtrent l'ICMP : 2 échos perdus d'entrée suffisent à
    /// l'établir, au lieu des 8 de la série (≈ 12 s). Un écho reçu garde la série.
    func testAnICMPSeriesGivesUpAfterTwoLeadingLossesButNotAfterAReply() {
        XCTAssertFalse(icmpShouldGiveUp(samplesSoFar: 0, attempts: 1, giveUpAfterLeadingLosses: 2))
        XCTAssertTrue(icmpShouldGiveUp(samplesSoFar: 0, attempts: 2, giveUpAfterLeadingLosses: 2))
        XCTAssertFalse(icmpShouldGiveUp(samplesSoFar: 1, attempts: 5, giveUpAfterLeadingLosses: 2))
        XCTAssertFalse(icmpShouldGiveUp(samplesSoFar: 0, attempts: 8, giveUpAfterLeadingLosses: nil))
    }

    func testAnICMPSilentHostIsRememberedUntilTheNetworkChanges() async {
        let cache = IPerfEndpointCache()
        await cache.invalidateIfNetworkChanged("wifi|Free|208")
        let silentBefore = await cache.isICMPSilent("paris.bbr.iperf.bytel.fr")
        XCTAssertFalse(silentBefore)

        await cache.markICMPSilent("Paris.BBR.iperf.bytel.fr")
        let silent = await cache.isICMPSilent("paris.bbr.iperf.bytel.fr")
        let other = await cache.isICMPSilent("iperf3.moji.fr")
        XCTAssertTrue(silent)
        XCTAssertFalse(other)

        // Même réseau : la mémoire tient.
        await cache.invalidateIfNetworkChanged("wifi|Free|208")
        let sameNetwork = await cache.isICMPSilent("paris.bbr.iperf.bytel.fr")
        XCTAssertTrue(sameNetwork)

        // Passage en cellulaire : l'hôte peut répondre sur ce chemin-là.
        await cache.invalidateIfNetworkChanged("cellular|Bouygues|208")
        let afterSwitch = await cache.isICMPSilent("paris.bbr.iperf.bytel.fr")
        XCTAssertFalse(afterSwitch)
    }

    func testStreamConnectLatenciesAreCollectedFromConcurrentQueues() {
        let box = SpeedtestLatencyBox()
        DispatchQueue.concurrentPerform(iterations: 200) { index in
            box.append(Double(index), sentAt: Double(index) + 10)
        }
        XCTAssertEqual(box.values.count, 200)
        XCTAssertEqual(box.values.sorted().first, 0)
        let snapshot = box.append(5, sentAt: 15)
        XCTAssertEqual(snapshot.values.count, 201)
        XCTAssertEqual(snapshot.starts, snapshot.values.map { $0 + 10 })
        box.reset()
        XCTAssertEqual(box.append(4, sentAt: 320).starts, [320])
    }

    // MARK: - Tentatives iPerf3 (IPERF-2)

    func testAttemptClassificationFollowsTheSharedContract() {
        typealias A = IPerfAttempt
        func classify(_ error: Error?, _ reached: IPerfAttemptProgress.Reached, bytes: Bool = false, dl: Bool = true) -> String {
            let (stage, outcome, code) = A.classify(error, reached: reached, sawBytes: bytes, isDownload: dl)
            return [stage.rawValue, outcome.rawValue, code?.rawValue].compactMap { $0 }.joined(separator: "/")
        }
        XCTAssertEqual(classify(nil, .running, bytes: true), "download/ok")
        XCTAssertEqual(classify(nil, .running, bytes: true, dl: false), "upload/ok")
        XCTAssertEqual(classify(NWError.posix(.ECONNREFUSED), .none), "connect/fail/refused")
        XCTAssertEqual(classify(IPerf3Error.timeout, .none), "connect/fail/timeout")
        XCTAssertEqual(classify(NWError.dns(-65554), .none), "dns/fail/dns_error")
        XCTAssertEqual(classify(IPerf3Error.accessDenied, .connected), "handshake/fail/busy")
        XCTAssertEqual(classify(IPerf3Error.timeout, .connected), "handshake/fail/timeout")
        XCTAssertEqual(classify(IPerf3Error.connectionClosed(got: 0, expected: 1), .connected), "handshake/fail/reset")
        XCTAssertEqual(classify(IPerf3Error.timeout, .running), "download/fail/mute",
                       "Connecté sans un octet de mesure : muet")
        XCTAssertEqual(classify(NWError.posix(.ECONNRESET), .running, bytes: true, dl: false), "upload/fail/reset")
        XCTAssertEqual(classify(IPerf3Error.serverError, .running, bytes: true), "download/fail/other")
    }

    func testAttemptBatchKeepsTheLast64AndOmitsTheCodeOfASuccess() throws {
        let fail = IPerfAttempt(serverId: "bytel_lyo_bbr", port: 9207, stage: .connect, outcome: .fail,
                                code: .refused, durationMs: 31)
        let ok = IPerfAttempt(serverId: "bytel_lyo_bbr", port: 9210, stage: .download, outcome: .ok,
                              code: nil, durationMs: 10_840)
        XCTAssertNil(IPerfAttemptReporter.batch([], build: "175", networkType: "wifi"), "Pas de lot vide")

        let batch = try XCTUnwrap(IPerfAttemptReporter.batch(Array(repeating: fail, count: 70) + [ok],
                                                             build: "175", networkType: "cellular"))
        XCTAssertEqual(batch.attempts.count, 64)
        XCTAssertEqual(batch.attempts.last, ok, "Le succès final est toujours dans le lot")
        XCTAssertTrue(batch.truncated)

        let small = try XCTUnwrap(IPerfAttemptReporter.batch([fail, ok], build: "175", networkType: nil))
        XCTAssertFalse(small.truncated)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(small)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["platform", "build", "attempts", "truncated"], "networkType absent s'il est inconnu")
        XCTAssertEqual(json["platform"] as? String, "ios")
        let attempts = try XCTUnwrap(json["attempts"] as? [[String: Any]])
        XCTAssertEqual(attempts[0]["code"] as? String, "refused")
        XCTAssertNil(attempts[1]["code"], "Pas de code pour un succès")
        XCTAssertEqual(Set(attempts[1].keys), ["serverId", "port", "stage", "outcome", "durationMs"])
    }

    func testAttemptNetworkTypeNeverDescribesTheTunnel() {
        XCTAssertEqual(IPerfAttemptReporter.networkType(.wifi, viaVpn: false), "wifi")
        XCTAssertEqual(IPerfAttemptReporter.networkType(.cellular, viaVpn: false), "cellular")
        XCTAssertEqual(IPerfAttemptReporter.networkType(.wired, viaVpn: false), "ethernet")
        XCTAssertEqual(IPerfAttemptReporter.networkType(.cellular, viaVpn: true), "other")
    }

    /// Le runner signale l'étape atteinte, sur de vrais sockets en boucle locale :
    /// port fermé, serveur muet, serveur occupé.
    func testRunnerReportsTheStageItReachedOnLoopback() async throws {
        func run(port: UInt16) async -> (String, IPerfAttemptProgress.Reached, String) {
            let progress = IPerfAttemptProgress()
            let runner = IPerf3Runner(hostname: "127.0.0.1", port: port, streams: 1, durationSeconds: 1,
                                      omitSeconds: 0, isDownload: true, attemptProgress: progress)
            var thrown: Error?
            do { _ = try await runner.run() } catch { thrown = error }
            let state = progress.snapshot
            let (stage, _, code) = IPerfAttempt.classify(thrown, reached: state.reached, sawBytes: state.sawBytes,
                                                         isDownload: true)
            return ("\(stage.rawValue)/\(code?.rawValue ?? "ok")", state.reached, String(describing: thrown))
        }

        // Port fermé : refus au connect.
        let closed = try Self.loopbackListener()
        closed.newConnectionHandler = { $0.cancel() }
        let closedPort = try await Self.start(closed)
        closed.cancel()
        try await Task.sleep(nanoseconds: 200_000_000)
        let refused = await run(port: closedPort)
        XCTAssertEqual(refused.0, "connect/refused", "erreur reçue : \(refused.2)")

        // Serveur qui accepte sans jamais répondre : l'échange iPerf3 expire. Il garde ses
        // connexions : une connexion acceptée puis libérée se ferme, et le client, sous
        // charge, voyait une réinitialisation (« handshake/reset ») au lieu de l'expiration.
        nonisolated(unsafe) var held: [NWConnection] = []
        let heldLock = NSLock()
        let mute = try Self.loopbackListener()
        mute.newConnectionHandler = { connection in
            heldLock.withLock { held.append(connection) }
            connection.start(queue: .global())
        }
        defer { heldLock.withLock { held.forEach { $0.cancel() } } }
        let mutePort = try await Self.start(mute)
        defer { mute.cancel() }
        let silent = await run(port: mutePort)
        XCTAssertEqual(silent.0, "handshake/timeout", "erreur reçue : \(silent.2)")
        XCTAssertEqual(silent.1, .connected)

        // Serveur occupé : ACCESS_DENIED (-1) en premier état. Lui aussi garde ses
        // connexions : relâchée après l'envoi, la connexion pouvait se fermer avant que
        // le client ait lu l'état.
        let busy = try Self.loopbackListener()
        busy.newConnectionHandler = { connection in
            heldLock.withLock { held.append(connection) }
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 37, maximumLength: 37) { _, _, _, _ in
                connection.send(content: Data([0xFF]), completion: .contentProcessed { _ in })
            }
        }
        let busyPort = try await Self.start(busy)
        defer { busy.cancel() }
        let occupied = await run(port: busyPort)
        XCTAssertEqual(occupied.0, "handshake/busy", "erreur reçue : \(occupied.2)")
    }

    func testEndpointCacheSeparatesAddressFamilies() async {
        let cache = IPerfEndpointCache()
        func server(_ family: IPerfIPVersion) -> IPerfPublicServer {
            .init(id: "test", hostname: "example.invalid", name: "A", latitude: 0, longitude: 0,
                  code: "A", countryCode: "FR", provider: .ovh, portMin: 5201, portMax: 5202, ipVersion: family)
        }
        await cache.store(nil, for: server(.ipv4))
        let v6Hit = await cache.cached(server(.ipv6))
        XCTAssertTrue(v6Hit == nil)
        await cache.markICMPSilent("example.invalid")
        await cache.invalidateIfNetworkChanged("cellular")
        let silent = await cache.isICMPSilent("example.invalid")
        XCTAssertFalse(silent)
    }

    func testIPerfStreamPacingLeavesSlowConnectionsAndSmallRunsAlone() throws {
        XCTAssertNil(IPerfStreamPacing(streams: 1, elapsed: 0))
        XCTAssertNil(IPerfStreamPacing(streams: 16, elapsed: 3))
        let fast = try XCTUnwrap(IPerfStreamPacing(streams: 16, elapsed: 0))
        XCTAssertEqual(fast.delay(before: 0, elapsed: 0), 0)
        XCTAssertEqual(fast.delay(before: 15, elapsed: 0), 2.8125)
        for index in 0..<16 {
            XCTAssertEqual(fast.delay(before: index, elapsed: Double(index) * 0.25), 0)
        }
        let afterICMP = try XCTUnwrap(IPerfStreamPacing(streams: 16, elapsed: 1.2))
        XCTAssertEqual(afterICMP.delay(before: 15, elapsed: 0), 1.6875, accuracy: 0.0001)
        let short = try XCTUnwrap(IPerfStreamPacing(streams: 4, elapsed: 0))
        XCTAssertEqual(short.delay(before: 3, elapsed: 0), 0.5625)
        let one = SpeedtestLiveProgress.idlePing(values: [7], protocolName: "TCP", target: 1, serverName: "Local")
        XCTAssertEqual(one.pingFinalMs, 7)
        XCTAssertNil(one.jitterMs)
        XCTAssertTrue(one.showsStability)
    }

    func testIPerfSilentICMPDrawsEachRealTCPStreamBeforeDownload() async throws {
        let trace = try await silentICMPTrace(stop: .cookies(16))
        XCTAssertEqual(trace.connections, 17, "Un contrôle et seulement les seize flux configurés")
        XCTAssertEqual(trace.cookies, 16)
        let events = trace.events
        let replies = events.filter { $0.1.pingProtocol == "TCP" && $0.1.pingSampleCount > 0 }
        let first = try XCTUnwrap(replies.first)
        let last = try XCTUnwrap(replies.last)
        let graph = replies.filter { $0.1.showsStability && !$0.1.pingSamples.isEmpty }
        let span = last.0 - first.0
        XCTAssertEqual(graph.map { $0.1.pingSamples.count }, Array(1...16))
        XCTAssertTrue(graph.allSatisfy { $0.1.pingTimeouts.isEmpty })
        let series = try XCTUnwrap(graph.last?.1)
        XCTAssertEqual(series.pingSampleTarget, 16)
        XCTAssertEqual(series.pingSampleCount, 16)
        let starts = series.pingSamples.compactMap(\.sentAt)
        XCTAssertEqual(starts.count, 16)
        XCTAssertEqual(starts, starts.sorted())
        let firstStart = try XCTUnwrap(starts.first)
        let lastStart = try XCTUnwrap(starts.last)
        XCTAssertGreaterThan(lastStart - firstStart, 2.2)
        let values = series.pingSamples.map(\.pingMs)
        XCTAssertTrue(values.allSatisfy { $0.isFinite && $0 > 0 })
        XCTAssertEqual(series.pingFinalMs, values.min())
        XCTAssertEqual(series.jitterMs, SpeedMetricCalculator.jitter(values))
        XCTAssertNil(graph.first?.1.pingSamples.first?.jitterMs)
        XCTAssertGreaterThan(span, 2.2, "Les ouvertures doivent être réparties dans le temps")
        let handoff = try XCTUnwrap(events.last?.1)
        XCTAssertEqual(handoff.phase, .download)
        XCTAssertEqual(handoff.stage, "preparation")
        let visible = series.merging(handoff)
        XCTAssertTrue(visible.showsStability)
        XCTAssertEqual(visible.pingSamples, series.pingSamples)
        let warmed = visible.merging(.init(phase: .download, currentMbps: 15, stage: "warmup"))
        XCTAssertFalse(warmed.showsStability)
        XCTAssertEqual(warmed.pingFinalMs, series.pingFinalMs)
        XCTAssertEqual(warmed.jitterMs, series.jitterMs)
    }

    func testIPerfStopDuringTCPPacingCancelsRemainingStreams() async throws {
        let trace = try await silentICMPTrace(stop: .cookies(2))
        XCTAssertGreaterThanOrEqual(trace.cookies, 2)
        XCTAssertLessThan(trace.connections, 17, "L'annulation doit interrompre la série")
        XCTAssertFalse(trace.events.contains { $0.1.phase == .download })
        let last = try XCTUnwrap(trace.events.last?.1)
        XCTAssertEqual(last.pingProtocol, "TCP")
        XCTAssertGreaterThanOrEqual(last.pingSamples.count, 2)
        XCTAssertLessThan(last.pingSamples.count, 16)
    }

    func testIPerfDownloadClockStartsWithoutKeepingTheWarmupRate() async throws {
        let trace = try await silentICMPTrace(stop: .firstUsefulInterval)
        XCTAssertEqual(trace.connections, 2)
        let download = trace.events.map { $0.1 }.filter { $0.phase == .download }
        let warmup = try XCTUnwrap(download.last { $0.stage == "warmup" })
        XCTAssertGreaterThan(try XCTUnwrap(warmup.gaugeValue), 0)
        let measuring = download.filter { $0.stage == "measurement" }
        let start = try XCTUnwrap(measuring.first)
        XCTAssertEqual(start.usefulElapsedSeconds, 0)
        XCTAssertEqual(start.usefulDurationSeconds, 5)
        XCTAssertEqual(start.fraction, 0)
        let last = try XCTUnwrap(measuring.last)
        XCTAssertGreaterThan(try XCTUnwrap(last.usefulElapsedSeconds), 0)
        XCTAssertGreaterThan(last.fraction, 0)
        var visible = warmup
        for update in measuring {
            visible = visible.merging(update)
            XCTAssertNil(visible.downloadLiveMbps)
            XCTAssertNil(visible.downloadAverageMbps)
            XCTAssertNil(visible.gaugeValue)
        }
    }

    func testUploadClockKeepsDownloadUntilTheFirstUsefulWrite() {
        let ready = SpeedtestLiveProgress(phase: .upload, downloadAverageMbps: 80, serverName: "Local",
                                           stage: "preparation")
        let warming = ready.merging(.init(phase: .upload, uploadLiveMbps: 0, stage: "warmup"))
        let waiting = warming.merging(.measurement(phase: .upload, serverName: "Local", elapsed: 2,
                                                  duration: 10, bytes: 0, liveMbps: 0))
        XCTAssertEqual(waiting.downloadAverageMbps, 80)
        XCTAssertEqual(waiting.fraction, 0.2)
        XCTAssertNil(waiting.uploadLiveMbps)
        XCTAssertNil(waiting.uploadAverageMbps)
        XCTAssertNil(waiting.gaugeValue)
        let partial = waiting.merging(.init(phase: .upload, stage: "measurement", usefulElapsedSeconds: 2.1))
        XCTAssertEqual(partial.usefulDurationSeconds, 10)
        let active = partial.merging(.measurement(phase: .upload, serverName: "Local", elapsed: 2.5,
                                                 duration: 10, bytes: 5_000_000, liveMbps: 20))
        XCTAssertEqual(active.gaugeValue, 20)
        XCTAssertEqual(active.uploadAverageMbps, 16)
        XCTAssertEqual(active.downloadAverageMbps, 80)
        let retry = active.merging(.init(phase: .upload, stage: "portChange"))
        XCTAssertNil(retry.usefulDurationSeconds)
        XCTAssertNil(retry.gaugeValue)
        XCTAssertEqual(retry.downloadAverageMbps, 80)
    }

    private enum TraceStop: Sendable {
        case cookies(Int)
        case firstUsefulInterval
    }

    /// Sur la boucle locale, le serveur s’arrête aux cookies, ou fournit un seul
    /// bloc pendant la chauffe, puis laisse la fenêtre utile commencer à vide.
    private func silentICMPTrace(stop: TraceStop) async throws -> (
        events: [(TimeInterval, SpeedtestLiveProgress)], connections: Int, cookies: Int
    ) {
        let listener = try Self.loopbackListener()
        let held = IPerf3ConnectionBag()
        let accepted = OSAllocatedUnfairLock(initialState: 0)
        let cookies = OSAllocatedUnfairLock(initialState: 0)
        let warmupOnly: Bool
        switch stop {
        case .cookies: warmupOnly = false
        case .firstUsefulInterval: warmupOnly = true
        }
        let updates = OSAllocatedUnfairLock(initialState: [(TimeInterval, SpeedtestLiveProgress)]())
        defer {
            listener.cancel()
            held.cancelAll()
            setActiveIPerfServers(nil)
        }
        listener.newConnectionHandler = { connection in
            held.register(connection)
            let control = accepted.withLock { n in n += 1; return n == 1 }
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 37, maximumLength: 37) { data, _, _, _ in
                guard data?.count == 37 else { return }
                guard control else {
                    cookies.withLock { $0 += 1 }
                    if warmupOnly {
                        connection.send(content: Data(repeating: 1, count: 16_384), completion: .contentProcessed { _ in })
                    }
                    return
                }
                connection.send(content: Data([9]), completion: .contentProcessed { _ in })
                connection.receive(minimumIncompleteLength: 5, maximumLength: 4096) { data, _, _, _ in
                    guard data != nil else { return }
                    let states: [UInt8] = warmupOnly ? [10, 1, 2] : [10]
                    connection.send(content: Data(states), completion: .contentProcessed { _ in })
                }
            }
        }
        let port = try await Self.start(listener)
        let server = IPerfPublicServer(id: "local", hostname: "127.0.0.1", name: "Local",
            latitude: 0, longitude: 0, code: "L", countryCode: "FR", provider: .ovh,
            portMin: port, portMax: port)
        setActiveIPerfServers([server])
        let loopback = try XCTUnwrap(URL(string: "http://127.0.0.1:9"))
        let config = AppConfig(appBaseURL: loopback, apiBaseURL: loopback, debugLogsEnabled: false)
        let service = SpeedtestService(api: APIClient(config: config,
            credentials: CredentialStore(tokenStore: InMemoryTokenStore())), vpnIsActive: { false })
        let settings = SpeedtestRunSettings(downloadTarget: .iperfCatalog, durationSeconds: 5,
            streams: warmupOnly ? 1 : 16, reliabilityMode: false, iperfServerId: server.id)
        let cache = IPerfEndpointCache.shared
        await cache.invalidateIfNetworkChanged("OTHER|?|0|0|false")
        await cache.markICMPSilent(server.hostname)
        let start = ProcessInfo.processInfo.systemUptime
        let run = Task {
            try await service.run(pathStatus: .unknown, location: nil, settings: settings) { event in
                let t = ProcessInfo.processInfo.systemUptime - start
                updates.withLock { $0.append((t, event)) }
                // Ne jamais suivre un repli vers une cible extérieure.
                if event.stage == "serverChange" { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        while ProcessInfo.processInfo.systemUptime - start < 4.7, !Task.isCancelled {
            let done: Bool
            switch stop {
            case .cookies(let count):
                done = cookies.withLock { $0 >= count }
            case .firstUsefulInterval:
                done = updates.withLock { ($0.last?.1.usefulElapsedSeconds ?? 0) > 0 }
            }
            if done { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        run.cancel()
        let result = await run.result
        await cache.invalidateAll()
        guard case .failure(let error) = result, error is CancellationError else {
            XCTFail("Le contrôle doit s'arrêter sans transférer ni produire de résultat")
            return ([], 0, 0)
        }
        XCTAssertFalse(service.isRunning)
        return (updates.withLock { $0 }, accepted.withLock { $0 }, cookies.withLock { $0 })
    }

    /// Teste le vrai chemin service → contrôle TCP. On annule à la première latence
    /// visible, avant tout flux. Les deux ports sont liés à la boucle locale.
    func testBusyBeforePingReusesReadyPortAndCancels() async throws {
        let busy = try Self.loopbackListener(), ready = try Self.loopbackListener()
        let held = IPerf3ConnectionBag()
        let connectionCount = OSAllocatedUnfairLock(initialState: 0)
        let events = OSAllocatedUnfairLock(initialState: [String]())
        defer {
            busy.cancel()
            ready.cancel()
            held.cancelAll()
            setActiveIPerfServers(nil)
        }
        for (listener, denied) in [(busy, true), (ready, false)] {
            listener.newConnectionHandler = { connection in
                held.register(connection)
                connectionCount.withLock { $0 += 1 }
                connection.start(queue: .global())
                connection.receive(minimumIncompleteLength: 37, maximumLength: 37) { data, _, _, _ in
                    guard data?.count == 37 else { return }
                    events.withLock { $0.append(denied ? "busy" : "parameters") }
                    connection.send(content: Data([denied ? 255 : 9]), completion: .contentProcessed { _ in })
                    if !denied {
                        connection.receive(minimumIncompleteLength: 5, maximumLength: 4096) { data, _, _, _ in
                            guard data != nil else { return }
                            events.withLock { $0.append("ready") }
                            connection.send(content: Data([10]), completion: .contentProcessed { _ in })
                        }
                    }
                }
            }
        }
        let a = try await Self.start(busy), b = try await Self.start(ready)
        let server = IPerfPublicServer(id: "local", hostname: "127.0.0.1", name: "Local",
            latitude: 0, longitude: 0, code: "L", countryCode: "FR", provider: .ovh,
            portMin: min(a,b), portMax: max(a,b), portPreferred: a)
        setActiveIPerfServers([server])
        let cache = IPerfEndpointCache.shared
        await cache.invalidateIfNetworkChanged("OTHER|?|0|0|false")
        await cache.store(IPerfEndpoint(port: b), for: server)
        let service = SpeedtestService(api: APIClient(config: .test,
            credentials: CredentialStore(tokenStore: InMemoryTokenStore())), vpnIsActive: { false })
        let settings = SpeedtestRunSettings(downloadTarget: .iperfCatalog, durationSeconds: 5,
            streams: 4, reliabilityMode: false, iperfServerId: server.id)
        let task = Task {
            try await service.run(pathStatus: .unknown, location: nil, settings: settings) { update in
                if update.phase == .ping, update.stage == "preparation" {
                    events.withLock { $0.append("preparation") }
                } else {
                    events.withLock { $0.append(update.serverName ?? "missing") }
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        do {
            _ = try await task.value
            XCTFail("Une sélection annulée ne produit pas de résultat")
        } catch is CancellationError {}
        await cache.invalidate(server.hostname)
        XCTAssertEqual(events.withLock { $0 }, ["preparation", "busy", "parameters", "ready", "Local"])
        XCTAssertEqual(connectionCount.withLock { $0 }, 2)
        XCTAssertFalse(service.isRunning)
    }

    func testSetupBudgetIsSharedAcrossPortsAndHosts() throws {
        var timed = IPerfSetupBudget()
        XCTAssertEqual(try timed.beginAttempt(), 1.5)
        timed.charge(5.75)
        XCTAssertEqual(try timed.beginAttempt(), 0.25)
        timed.charge(0.25)
        XCTAssertThrowsError(try timed.beginAttempt())
        var fast = IPerfSetupBudget()
        for _ in 0..<6 { _ = try fast.beginAttempt() }
        XCTAssertThrowsError(try fast.beginAttempt())
        XCTAssertEqual(iperfSessionPorts(preferred: 5201, known: [], min: 5201, max: 5201), [5201])
        XCTAssertEqual(iperfSessionPorts(preferred: 9205, known: [9204, 9204, 9400],
                                          min: 9200, max: 9240).prefix(3), [9205, 9204, 9206])
        XCTAssertEqual(iperfSessionPorts(preferred: 5202, known: [], min: 5201, max: 5203), [5202, 5203, 5201])
    }

    func testBatchedUploadSmoothingLeavesFirstRateAndRawWindowIntact() {
        let sampler = SpeedtestLiveSampler(smoothBatchedWrites: true)
        XCTAssertEqual(sampler.observe(totalBytes: 375_000, elapsedMs: 150), 20, accuracy: 0.001)
        XCTAssertEqual(sampler.observe(totalBytes: 375_000, elapsedMs: 300), 18, accuracy: 0.001)
        XCTAssertEqual(sampler.lastInstantMbps, 10, accuracy: 0.001)
        sampler.reset()
        XCTAssertEqual(sampler.observe(totalBytes: 375_000, elapsedMs: 150), 20, accuracy: 0.001)
        XCTAssertEqual(sampler.observe(totalBytes: 1_500_000, elapsedMs: 300), 27, accuracy: 0.001)
    }

    func testLoadedWindowRequiresBytesAndNeverRestartsAfterStop() async {
        let window = SpeedtestLoadedWindow()
        window.startIfNeeded(bytes: 0) { [999] }
        window.startIfNeeded(bytes: 1) { [12, 12] }
        window.startIfNeeded(bytes: 2) { [20] }
        let samples = await window.finish()
        XCTAssertEqual(samples, [12, 12])
        XCTAssertEqual(SpeedMetricCalculator.jitter(samples), 0)
        let failed = SpeedtestLoadedWindow()
        failed.cancel()
        failed.startIfNeeded(bytes: 100) { [99] }
        let absent = await failed.finish()
        XCTAssertTrue(absent.isEmpty)
        XCTAssertNil(SpeedMetricCalculator.jitter(absent))
    }

    func testMonoportBusyChangesHostBeforeLatency() async throws {
        let updates = try await fallbackRun(firstState: 255, withSecondHost: true)
        XCTAssertTrue(updates.filter { !$0.isSelectingServer }.isEmpty)
        XCTAssertEqual(updates.last?.serverName, "B")
        XCTAssertEqual(updates.last?.stage, "serverChange")
        XCTAssertNotNil(updates.last?.notice)
    }

    func testInvalidHandshakeNeverEmitsPingOrLoadedMetrics() async throws {
        let updates = try await fallbackRun(firstState: 10, withSecondHost: false)
        XCTAssertTrue(updates.allSatisfy { $0.isSelectingServer && $0.pingLiveMs == nil && $0.gaugeValue == nil })
        XCTAssertEqual(updates.last?.serverName, "Cloudflare")
    }

    func testLossOfTargetAfterPingStartsFreshOnNextHost() async throws {
        let updates = try await fallbackRun(firstState: 9, withSecondHost: true)
        XCTAssertEqual(updates.first(where: { !$0.isSelectingServer })?.serverName, "A")
        XCTAssertTrue(updates.contains { $0.phase == .download && $0.serverName == "A" })
        let reset = try XCTUnwrap(updates.last)
        XCTAssertEqual(reset.stage, "serverChange")
        XCTAssertEqual(reset.serverName, "B")
        XCTAssertNil(reset.pingFinalMs)
        XCTAssertNil(reset.downloadAverageMbps)
        XCTAssertNil(reset.jitterMs)
    }

    /// A est monoport. Après l'état 9, il accepte les paramètres puis ferme le
    /// contrôle avant les flux. B est le seul candidat Auto et utilise IPv6.
    /// Arrêt synchrone à l'annonce du repli, avant tout appel HTTPS.
    private func fallbackRun(firstState: UInt8, withSecondHost: Bool) async throws -> [SpeedtestLiveProgress] {
        let a = try Self.loopbackListener()
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "::1", port: .any)
        let b = try NWListener(using: params)
        let held = IPerf3ConnectionBag()
        let updates = OSAllocatedUnfairLock(initialState: [SpeedtestLiveProgress]())
        defer {
            a.cancel()
            b.cancel()
            held.cancelAll()
            setActiveIPerfServers(nil)
        }
        for (listener, first) in [(a, true), (b, false)] {
            listener.newConnectionHandler = { connection in
                held.register(connection)
                connection.start(queue: .global())
                connection.receive(minimumIncompleteLength: 37, maximumLength: 37) { data, _, _, _ in
                    guard data?.count == 37 else { return }
                    let state: UInt8 = first ? firstState : 9
                    connection.send(content: Data([state]), completion: .contentProcessed { _ in })
                    if state == 9 {
                        connection.receive(minimumIncompleteLength: 5, maximumLength: 4096) { data, _, _, _ in
                            guard data != nil else { return }
                            connection.send(content: Data(first ? [10, 11] : [10]), completion: .contentProcessed { _ in })
                        }
                    }
                }
            }
        }
        let portA = try await Self.start(a), portB = try await Self.start(b)
        let manual = IPerfPublicServer(id: "a", hostname: "127.0.0.1", name: "A", latitude: 0, longitude: 0,
            code: "A", countryCode: "FR", provider: .ovh, portMin: portA, portMax: portA)
        let other = IPerfPublicServer(id: "b", hostname: "::1", name: "B", latitude: 0, longitude: 0,
            code: "B", countryCode: "FR", provider: .ovh, portMin: portB, portMax: portB, ipVersion: .ipv6)
        setActiveIPerfServers(withSecondHost ? [manual, other] : [manual])
        let service = SpeedtestService(api: APIClient(config: .test,
            credentials: CredentialStore(tokenStore: InMemoryTokenStore())), vpnIsActive: { false })
        let settings = SpeedtestRunSettings(downloadTarget: .iperfCatalog, durationSeconds: 5,
            streams: 4, reliabilityMode: false, iperfServerId: manual.id)
        let task = Task {
            try await service.run(pathStatus: .unknown, location: nil, settings: settings) { update in
                updates.withLock { $0.append(update) }
                if update.stage == "serverChange" { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await task.value
            XCTFail("Un repli annulé ne doit pas mesurer")
        } catch is CancellationError {}
        XCTAssertFalse(service.isRunning)
        return updates.withLock { $0 }
    }

    /// Écouteur lié à 127.0.0.1, l'adresse que vise le runner. Ouvert sur toutes les
    /// adresses, il pouvait recevoir un port déjà tenu sur 127.0.0.1 par un autre
    /// processus du Mac : le client lisait alors la réponse d'un serveur HTTP
    /// (`unexpectedState(72)`, « H ») au lieu de celle du test.
    private static func loopbackListener() throws -> NWListener {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        return try NWListener(using: parameters)
    }

    private static func start(_ listener: NWListener) async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.withLock({ let was = $0; $0 = true; return !was }) {
                        continuation.resume(returning: listener.port?.rawValue ?? 0)
                    }
                case .failed(let error):
                    if resumed.withLock({ let was = $0; $0 = true; return !was }) {
                        continuation.resume(throwing: error)
                    }
                default:
                    break
                }
            }
            listener.start(queue: .global())
        }
    }
}

/// IOS-063 : la génération radio du résultat décrit le lien PENDANT la mesure, pas la lecture
/// d'avant le test (téléphone au repos), et un changement 4G ↔ 5G part au serveur.
final class SpeedtestRadioTechnologyDuringTestTests: XCTestCase {
    /// Lectures successives de CoreTelephony et horloge qui avance d'une seconde par appel.
    private final class Script: @unchecked Sendable {
        private let readings = OSAllocatedUnfairLock<[CellularRadioTechnology?]>(initialState: [])
        private let clock = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)
        let step: TimeInterval
        init(_ values: [CellularRadioTechnology?], step: TimeInterval = 1) {
            self.step = step
            readings.withLock { $0 = values }
        }
        func read() -> CellularRadioTechnology? {
            readings.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        }
        func now() -> TimeInterval {
            clock.withLock { value in value += step; return value }
        }
        var remaining: Int { readings.withLock { $0.count } }
    }

    private func log(_ script: Script) -> SpeedtestRadioTechnologyLog {
        SpeedtestRadioTechnologyLog(read: { script.read() }, now: { script.now() })
    }

    private func result(_ connection: NetworkConnectionKind, start: CellularRadioTechnology?) -> SpeedtestRunResult {
        var result = SpeedtestRunResult(
            id: UUID(),
            label: "iOS speedtest",
            downloadMbps: 471,
            downloadAverageMbps: 471,
            downloadMaxMbps: 513,
            downloadP90Mbps: 500,
            downloadP95Mbps: 505,
            uploadMbps: 21,
            uploadAverageMbps: 21,
            uploadMaxMbps: 27,
            uploadP90Mbps: 25,
            uploadP95Mbps: 26,
            pingMs: 28,
            pingMedianMs: 28,
            pingMinMs: 28,
            pingMaxMs: 40,
            jitterMs: 2,
            pingProtocol: "TCP",
            durationSeconds: 20,
            connectionType: connection,
            cellularTechnology: start,
            networkOperatorName: "Orange",
            wifiSSID: nil,
            city: "Paris",
            coordinate: Coordinates(latitude: 48.8566, longitude: 2.3522),
            serverName: "Paris",
            createdAt: Date(),
            downloadSeriesMbps: nil,
            uploadSeriesMbps: nil,
            uploadMeasurementSource: nil,
            deviceModel: nil,
            osVersion: nil
        )
        result.radioEvidence = SpeedtestRadioEvidence.technologySnapshot(technology: start, observedAt: Date(), location: nil)
        return result
    }

    private func payloadJSON(_ result: SpeedtestRunResult) throws -> [String: Any] {
        let payload = SpeedtestSubmission.iosPayload(from: result, streams: 4, deviceModel: "iPhone")
        let data = try JSONEncoder.signalQuest.encode(payload)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Le cas du 24/11 : « 5G NSA » lu au repos, le téléchargement servi en 4G puis la 5G
    /// à l'envoi. L'étiquette suit le téléchargement et le changement est signalé.
    func testLabelFollowsTheDownloadAndTheChangeIsSent() throws {
        let script = Script([.fourG, .fourG, .fiveGNSA])
        let log = log(script)
        log.observe(.ping)
        log.observe(.download)
        log.observe(.download)
        log.observe(.upload)
        XCTAssertEqual(script.remaining, 0, "le ping ne lit pas la radio ; téléchargement et envoi oui")

        let applied = log.applied(to: result(.cellular, start: .fiveGNSA))

        XCTAssertEqual(applied.cellularTechnology, .fourG)
        XCTAssertEqual(applied.speedtestConnectionType, CellularRadioTechnology.fourG.displayName)
        XCTAssertEqual(applied.networkChangedDuringTest, true)
        XCTAssertEqual(applied.radioEvidence?.rat, "LTE")
        XCTAssertEqual(applied.radioEvidence?.is5gNsa, false)
        let json = try payloadJSON(applied)
        XCTAssertEqual(json["connectionType"] as? String, CellularRadioTechnology.fourG.displayName)
        XCTAssertEqual(json["radioTechChangedDuringTest"] as? Bool, true)
    }

    /// Sans changement, l'information part aussi : « vu, et stable », pas « inconnu ».
    func testStableGenerationIsSentAsNoChange() throws {
        let log = log(Script([.fiveGNSA, .fiveGNSA]))
        log.observe(.download)
        log.observe(.upload)

        let applied = log.applied(to: result(.cellular, start: .fiveGNSA))

        XCTAssertEqual(applied.cellularTechnology, .fiveGNSA)
        XCTAssertEqual(applied.networkChangedDuringTest, false)
        XCTAssertEqual(try payloadJSON(applied)["radioTechChangedDuringTest"] as? Bool, false)
    }

    /// Une lecture au changement d'étape, puis au plus deux par seconde : la progression
    /// arrive bien plus souvent, CoreTelephony n'est pas relu à chaque tick.
    func testReadingsAreThrottledButEachPhaseIsRead() {
        let script = Script([.fourG, .fiveGNSA, .fiveGNSA], step: 0.1)
        let log = log(script)
        for _ in 0..<4 { log.observe(.download) }
        XCTAssertEqual(script.remaining, 2, "quatre ticks en 0,4 s : une seule lecture")
        log.observe(.upload)
        XCTAssertEqual(script.remaining, 1, "le passage à l'envoi est lu tout de suite")
    }

    /// À égalité pendant le téléchargement, la génération la plus récente l'emporte.
    func testTieGoesToTheMostRecentGeneration() {
        let log = log(Script([.fourG, .fiveGNSA]))
        log.observe(.download)
        log.observe(.download)
        XCTAssertEqual(log.downloadTechnology, .fiveGNSA)
    }

    /// Wi-Fi, ou aucune lecture (simulateur, pas de SIM) : le résultat reste tel quel et le
    /// champ n'est pas envoyé.
    func testWifiOrNoReadingLeavesTheResultAsIs() throws {
        let wifi = log(Script([.fourG]))
        wifi.observe(.download)
        let wifiResult = wifi.applied(to: result(.wifi, start: nil))
        XCTAssertNil(wifiResult.networkChangedDuringTest)
        XCTAssertNil(try payloadJSON(wifiResult)["radioTechChangedDuringTest"])

        let silent = log(Script([nil, nil]))
        silent.observe(.download)
        silent.observe(.upload)
        let kept = silent.applied(to: result(.cellular, start: .fiveGNSA))
        XCTAssertEqual(kept.cellularTechnology, .fiveGNSA)
        XCTAssertNil(kept.networkChangedDuringTest)
        XCTAssertNil(try payloadJSON(kept)["radioTechChangedDuringTest"])
    }
}
