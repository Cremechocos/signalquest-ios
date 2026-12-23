import Accessibility
import XCTest
@testable import SignalQuest

/// Vague 7 : bilan du trajet sous VPN et graphique audio de la Sentinelle.
@MainActor
final class Wave7RadioDriveSentinelleTests: XCTestCase {
    private func recap(vpnTests: Int?, vpn: Bool, dataCap: Bool = false) -> DriveTestViewModel.SessionRecap {
        DriveTestViewModel.SessionRecap(
            endedAt: Date(timeIntervalSince1970: 1_790_000_000), distanceMeters: 5_000, testCount: 6,
            bytes: 10, stoppedByDataCap: dataCap, vpnActive: vpn, vpnTestCount: vpnTests
        )
    }

    /// Un VPN allumé seulement à la fin : aucun test n'a été retiré de la carte, rien à dire.
    func testVPNAtTheEndWithoutAffectedTestsSaysNothing() {
        XCTAssertNil(recap(vpnTests: 0, vpn: true).caveat)
    }

    /// Le compte de tests sous VPN est écrit, et reste à côté du plafond.
    func testVPNCountIsWrittenAlongsideTheDataCap() {
        let text = recap(vpnTests: 3, vpn: true, dataCap: true).caveat ?? ""
        XCTAssertTrue(text.contains(String(localized: "VPN actif pendant \(3) tests : non publiés sur la carte.")), text)
        XCTAssertTrue(text.contains(String(localized: "Arrêt automatique : plafond de données atteint.")), text)
    }

    func testRecapWithoutCounterStillDecodes() throws {
        let json = #"{"endedAt":800000000,"distanceMeters":2140,"testCount":3,"bytes":1,"stoppedByDataCap":false,"vpnActive":true}"#
        let decoded = try JSONDecoder().decode(DriveTestViewModel.SessionRecap.self, from: Data(json.utf8))
        XCTAssertNil(decoded.vpnTestCount)
    }

    private func samples(_ count: Int) -> [SentinelleLatencySample] {
        (0..<count).map {
            SentinelleLatencySample(id: "s\($0)", at: Date(timeIntervalSince1970: 1_790_000_000 + Double($0) * 60),
                                    rttMs: 10 + Double($0 % 7), segment: 0, family: nil)
        }
    }

    /// Des centaines de mesures donnent UN graphique audio, pas une liste d'éléments.
    func testAudioGraphCarriesEveryPointInOneSeries() throws {
        let descriptor = try XCTUnwrap(SentinelleAudioGraph.descriptor(summary: "résumé", series: [("a", samples(400))]))
        XCTAssertEqual(descriptor.summary, "résumé")
        XCTAssertEqual(descriptor.series.count, 1)
        XCTAssertEqual(descriptor.series[0].dataPoints.count, 400)
    }

    func testAudioGraphIsAbsentWithoutMeasures() {
        XCTAssertNil(SentinelleAudioGraph.descriptor(summary: "x", series: [("a", [])]))
    }
}
