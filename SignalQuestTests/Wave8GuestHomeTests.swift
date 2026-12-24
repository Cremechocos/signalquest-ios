import XCTest
import CoreLocation
@testable import SignalQuest

/// Vague 8, Accueil sans compte « Aperçu utile », voile du Liquid Glass et alignements iPad.
final class Wave8GuestHomeTests: XCTestCase {
    func testNetworkDetailOnlyKeepsWhatIsKnown() {
        XCTAssertEqual(HomeGuestNetwork.detail(connection: .wifi, generation: "5G", operatorLabel: "Orange"), "Wi-Fi")
        XCTAssertEqual(HomeGuestNetwork.detail(connection: .wired, generation: nil, operatorLabel: nil), "Ethernet")
        XCTAssertEqual(HomeGuestNetwork.detail(connection: .cellular, generation: "5G", operatorLabel: "Orange"), "5G Orange")
        XCTAssertEqual(HomeGuestNetwork.detail(connection: .cellular, generation: "4G", operatorLabel: nil), "4G")
        XCTAssertEqual(HomeGuestNetwork.detail(connection: .cellular, generation: nil, operatorLabel: " Free "), "Free")
        XCTAssertNil(HomeGuestNetwork.detail(connection: .cellular, generation: nil, operatorLabel: nil))
        XCTAssertNil(HomeGuestNetwork.detail(connection: .cellular, generation: " ", operatorLabel: ""))
        XCTAssertNil(HomeGuestNetwork.detail(connection: .other, generation: "5G", operatorLabel: "Orange"))
    }

    func testOfflineHeaderNeverNamesANetwork() {
        let offline = HomeGuestNetwork.header(isOnline: false, connection: .cellular, generation: "5G", operatorLabel: "Orange")
        XCTAssertFalse(offline.contains("5G"))
        XCTAssertFalse(offline.contains("Orange"))
        let online = HomeGuestNetwork.header(isOnline: true, connection: .cellular, generation: "5G", operatorLabel: "Orange")
        XCTAssertTrue(online.contains("5G Orange"))
        XCTAssertNotEqual(online, offline)
    }

    func testAntennaMergeDropsDuplicatesAndBadPoints() {
        let merged = HomeGuestAntennas.merge([
            (id: "a", latitude: 45.76, longitude: 4.83, count: 1),
            (id: "a", latitude: 45.77, longitude: 4.84, count: 9),
            (id: "b", latitude: 0, longitude: 0, count: 5),
            (id: "c", latitude: .nan, longitude: 4.8, count: 5),
            (id: "d", latitude: 95, longitude: 4.8, count: 5),
            (id: "e", latitude: 45.75, longitude: 4.82, count: 12)
        ])
        XCTAssertEqual(merged.map(\.id), ["e", "a"], "Le plus gros groupe d'abord ; une seule occurrence par identifiant")
        XCTAssertEqual(merged.last?.count, 1)
    }

    func testAntennaMergeIsBoundedAndKeepsTheBiggestGroups() {
        let raw = (0..<200).map { (id: "p\($0)", latitude: 45.0 + Double($0) / 1_000, longitude: 4.8, count: $0 == 150 ? 40 : 1) }
        let merged = HomeGuestAntennas.merge(raw)
        XCTAssertEqual(merged.count, HomeGuestAntennas.limit)
        XCTAssertEqual(merged.first?.id, "p150")
    }

    func testBoundsSurroundThePosition() {
        let center = CLLocationCoordinate2D(latitude: 45.764, longitude: 4.8357)
        let bounds = HomeGuestAntennas.bounds(around: center)
        XCTAssertTrue(bounds.isFinite)
        XCTAssertEqual((bounds.north + bounds.south) / 2, center.latitude, accuracy: 1e-9)
        XCTAssertEqual((bounds.east + bounds.west) / 2, center.longitude, accuracy: 1e-9)
        let heightMeters = (bounds.north - bounds.south) * 111_320
        XCTAssertEqual(heightMeters, HomeGuestAntennas.halfSpanMeters * 2, accuracy: 1)
        let pole = HomeGuestAntennas.bounds(around: .init(latitude: 89.9, longitude: 0))
        XCTAssertTrue(pole.isFinite)
        XCTAssertLessThanOrEqual(pole.north, 85)
    }

    func testGlassVeilIsOpaqueAndFollowsTheBar() {
        XCTAssertEqual(SQDock.glassVeilOpacity(fades: true), 1, "Le texte de la page ne se lit plus à travers la barre")
        XCTAssertEqual(SQDock.glassVeilOpacity(fades: false), 0, "Rien sur la Carte ni pendant un glissé")
        let open = SQDock.glassVeilFade(progress: 0)
        XCTAssertEqual(open, SQDock.reservedHeight(usesGlass: true, screenBottomInset: 34) - SQDock.clearance,
                       "Le voile déployé est le fondu que la page se réserve")
        XCTAssertLessThan(SQDock.glassVeilFade(progress: 1), open)
        XCTAssertGreaterThan(SQDock.glassVeilFade(progress: 1), 0)
        XCTAssertEqual(SQDock.glassVeilFade(progress: 7), SQDock.glassVeilFade(progress: 1))
        XCTAssertEqual(SQDock.glassVeilFade(progress: -1), open)
    }

    func testComposeButtonFollowsTheReadingColumnOnIPad() {
        XCTAssertEqual(SQCommunityComposeButton.maxWidth(regular: true), 700)
        XCTAssertEqual(SQCommunityComposeButton.trailing(regular: true), SQSpace.lg,
                       "Le rond s'aligne sur le bord droit de la colonne du fil (700 pt, 16 pt de marge)")
        XCTAssertEqual(SQCommunityComposeButton.maxWidth(regular: false), 560)
        XCTAssertEqual(SQCommunityComposeButton.trailing(regular: false), SQSpace.xl)
    }
}
