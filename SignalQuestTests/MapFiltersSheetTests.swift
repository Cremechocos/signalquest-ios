import XCTest
@testable import SignalQuest

/// Feuille Filtres de la carte (audit et maquette v2 du 16/12) : un seul sens pour les coches,
/// le partage en clair, les bandes résumées sur leur ligne.
final class MapFiltersSheetTests: XCTestCase {
    func testTechnologiesFollowTheSameRuleAsBands() {
        // Rien de coché vaut « toutes » ; cocher restreint, décocher retire.
        XCTAssertEqual(MapAdvancedFilterSheet.toggled([], "5G"), ["5G"])
        XCTAssertEqual(MapAdvancedFilterSheet.toggled(["5G", "4G"], "5G"), ["4G"])
        XCTAssertEqual(MapAdvancedFilterSheet.toggled(["4G"], "4G"), [])
        let all: Set<String> = ["5G", "4G", "3G", "2G"]
        // Les quatre cochées ne restreignent rien : le filtre ne compte pas.
        XCTAssertEqual(MapAdvancedFilterSheet.normalizedTechnologies(all, all: all), [])
        XCTAssertEqual(MapAdvancedFilterSheet.normalizedTechnologies(["4G", "5G"], all: all), ["4G", "5G"])
        XCTAssertEqual(MapAdvancedFilterSheet.normalizedTechnologies(["4G"], all: []), ["4G"])
    }

    func testSharingSpeaksPlainly() {
        let options = MapFilterCatalog.sharing(forMarket: "FR")
        XCTAssertEqual(options.map(\.value), ["ZB", "CROZON_LEADER_SFR", "CROZON_LEADER_BOUYGUES", "ZTD"])
        XCTAssertFalse(options.contains { ["ZB", "ZTD", "Crozon Bytel"].contains($0.label) })
        XCTAssertEqual(options[2].label, "Crozon · Bouygues Telecom")
        XCTAssertTrue(options.allSatisfy { $0.detail?.isEmpty == false })
        XCTAssertEqual(MapFilterCatalog.sharing(forMarket: "DROM"), [])
    }

    func testBandsReadFromLowToHighWithTheUnitOnce() {
        let bands = MapFilterCatalog.bands(forMarket: "FR")
        let low = try? XCTUnwrap(bands.first { MapBandsPage.frequency(of: $0) == "700" })
        let high = try? XCTUnwrap(bands.first { MapBandsPage.frequency(of: $0) == "3500" })
        guard let low, let high else { return XCTFail("Bandes 700 et 3500 absentes du catalogue FR") }
        XCTAssertNil(MapAdvancedFilterSheet.bandsSummary([], options: bands))
        XCTAssertEqual(MapAdvancedFilterSheet.bandsSummary([high.band, low.band], options: bands), "700, 3500 MHz")
        XCTAssertEqual(MapBandsPage.designation(of: low), "B28 · n28")
    }
}
