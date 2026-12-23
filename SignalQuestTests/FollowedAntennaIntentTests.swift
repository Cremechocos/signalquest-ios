import XCTest
@testable import SignalQuest

/// Antennes suivies dans Raccourcis et Siri (plan 3, vague 1).
@MainActor
final class FollowedAntennaIntentTests: XCTestCase {
    func testEntityShowsTheSamePresentationAsTheList() throws {
        let registryURL = try XCTUnwrap(Bundle.main.url(forResource: "market_registry_fallback", withExtension: "json"))
        let registry = try JSONDecoder.signalQuest.decode(MarketRegistryPayload.self, from: Data(contentsOf: registryURL))
        let named = FollowedAntennaEntity(FavoriteAntenna(
            siteId: "37199", market: "FR", operator: "ORANGE", name: "Lyon Part-Dieu", address: "40 avenue Leclerc"
        ), registry: registry)
        XCTAssertEqual(named.id, "FR:37199")
        XCTAssertEqual(named.siteId, "37199")
        XCTAssertEqual(named.title, "Lyon Part-Dieu")
        // Nom lisible de l'opérateur et pays en toutes lettres, jamais « ORANGE · FR ».
        let france = Locale.current.localizedString(forRegionCode: "FR") ?? "FR"
        XCTAssertEqual(named.subtitle, "Orange · \(france)")

        let bare = FavoriteAntenna(siteId: "123", market: "CA", operator: nil)
        XCTAssertEqual(FollowedAntennaEntity(bare).title, bare.displayName)
        XCTAssertEqual(FollowedAntennaEntity(bare).subtitle, Locale.current.localizedString(forRegionCode: "CA") ?? "CA")
    }

    /// Un même site peut être suivi dans deux marchés : deux entrées distinctes.
    func testSameSiteInTwoMarketsStaysTwoEntities() {
        let france = FollowedAntennaEntity(FavoriteAntenna(siteId: "1", market: "FR", operator: nil))
        let canada = FollowedAntennaEntity(FavoriteAntenna(siteId: "1", market: "CA", operator: nil))
        XCTAssertNotEqual(france.id, canada.id)
    }

    func testOpeningAnAntennaShowsItsSheetOnTheMap() {
        let router = AppRouter()
        let antenna = FollowedAntennaEntity(FavoriteAntenna(siteId: "37199", market: "FR", operator: nil))
        OpenFollowedAntennaIntent.open(antenna, with: router)
        XCTAssertEqual(router.selectedTab, .map)
        XCTAssertEqual(router.openSiteId, "37199")
    }
}
