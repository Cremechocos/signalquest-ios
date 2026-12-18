import XCTest
@testable import SignalQuest

/// Vérrouille la persistance locale des couches de la carte (Lot M2) : couches
/// par défaut, aller-retour exact, état « tout désactivé » respecté, et
/// réinjection unique de la couche « Sites ajoutés ».
final class MapFilterStoreTests: XCTestCase {

    override func setUp() { super.setUp(); MapFilterStore.reset() }
    override func tearDown() { MapFilterStore.reset(); super.tearDown() }

    /// « Antennes » montre aussi les sites ajoutés à la main, et la carte sociale affiche
    /// les amis dès son premier lancement.
    func testDefaultShowsAntennasAndFriends() {
        XCTAssertEqual(MapFilterStore.defaultFilters, [.antenna, .friend])
    }

    /// « Sites ajoutés » est fusionné dans « Antennes » (18/12) : une sélection ancienne qui
    /// garde la couche à part la perd, sinon ses sites resteraient affichés sans antennes et
    /// sans ligne pour les masquer ; elle n'est plus enregistrée non plus.
    func testLegacyCustomSiteLayerIsDropped() {
        UserDefaults.standard.set([MapDisplayItem.Kind.customSite.rawValue], forKey: MapFilterStore.key)
        XCTAssertEqual(MapFilterStore.lastFilters(), [])
        MapFilterStore.save([.antenna, .customSite])
        XCTAssertEqual(MapFilterStore.lastFilters(), [.antenna])
    }

    func testNilWhenNeverSaved() {
        XCTAssertNil(MapFilterStore.lastFilters())
    }

    func testRoundTrip() {
        let set: Set<MapDisplayItem.Kind> = [.antenna, .coverage, .speedtest]
        MapFilterStore.save(set)
        XCTAssertEqual(MapFilterStore.lastFilters(), set)
    }

    func testEmptySelectionIsHonored() {
        // Tout désactivé est un choix valide (≠ « jamais enregistré »).
        MapFilterStore.save([])
        XCTAssertEqual(MapFilterStore.lastFilters(), [])
    }

    func testUnknownRawValuesAreIgnored() {
        MapFilterStore.save([.antenna, .coverage])
        XCTAssertEqual(MapFilterStore.lastFilters(), [.antenna, .coverage])
    }
}

extension MapFilterStoreTests {
    /// Validations et sessions n'ont plus d'interrupteur : une sélection ancienne qui
    /// les contient est relue sans elles, le reste du décodage est intact.
    func testLegacyValidationAndSessionLayersAreDropped() {
        UserDefaults.standard.set(
            [MapDisplayItem.Kind.antenna, .validation, .session, .coverage].map(\.rawValue),
            forKey: MapFilterStore.key
        )
        let filters = MapFilterStore.lastFilters()
        XCTAssertEqual(filters?.contains(.antenna), true)
        XCTAssertEqual(filters?.contains(.coverage), true)
        XCTAssertEqual(filters?.contains(.validation), false)
        XCTAssertEqual(filters?.contains(.session), false)
    }
}
