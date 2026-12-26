import XCTest
import CoreLocation
@testable import SignalQuest

@MainActor
final class MapSearchTests: XCTestCase {
    private func place(_ i: Int) -> PlaceResult {
        PlaceResult(id: "p\(i)", name: "Ville \(i)", subtitle: nil, latitude: 45, longitude: 5)
    }

    private func antenna(_ i: Int) -> AntennaSite {
        AntennaSite(
            id: "a\(i)", siteId: "S\(i)", anfrCode: nil, latitude: 45, longitude: 5,
            operators: [], technologies: [], bands: [], azimuths: [],
            sharingType: nil, crozonLeader: nil, isZTD: false, address: nil, height: nil, owner: nil
        )
    }

    /// Audit perf, R1 : même seuil que la route quick-search, qui répond vide sous 2 caractères.
    func testSiteSearchStartsAtTwoCharactersLikeTheServer() {
        XCTAssertFalse(MapExplorerViewModel.searchesSites(""))
        XCTAssertFalse(MapExplorerViewModel.searchesSites(" L "))
        XCTAssertTrue(MapExplorerViewModel.searchesSites("Ly"))
        XCTAssertTrue(MapExplorerViewModel.searchesSites("38"))
    }

    /// Audit perf, R2 : un mot retapé dans les 30 s sert les mêmes résultats, sans
    /// déborder sur un autre marché, un autre territoire ou une autre zone de carte.
    func testRecentSearchesLastThirtySecondsPerMarketAndZone() {
        let lyon = CLLocationCoordinate2D(latitude: 45.764, longitude: 4.836)
        let start = Date(timeIntervalSince1970: 1_000)
        var memory = MapSearchMemory()
        let key = MapSearchMemory.key(query: " Gare ", market: "fr", department: nil, center: lyon)
        memory.store([.place(place(1))], for: key, now: start)

        XCTAssertEqual(memory.results(for: MapSearchMemory.key(query: "gare", market: "FR", department: nil,
                                                              center: CLLocationCoordinate2D(latitude: 45.77, longitude: 4.84)),
                                      now: start.addingTimeInterval(29))?.map(\.id), ["p1"])
        XCTAssertNil(memory.results(for: key, now: start.addingTimeInterval(31)), "Plus de 30 s : nouvelle recherche")
        XCTAssertNotEqual(key, MapSearchMemory.key(query: "gare", market: "BE", department: nil, center: lyon))
        XCTAssertNotEqual(key, MapSearchMemory.key(query: "gare", market: "FR", department: "971", center: lyon))
        XCTAssertNotEqual(key, MapSearchMemory.key(query: "gare", market: "FR", department: nil,
                                                    center: CLLocationCoordinate2D(latitude: 48.857, longitude: 2.352)))

        for index in 0..<MapSearchMemory.capacity {
            memory.store([], for: "k\(index)", now: start.addingTimeInterval(Double(index + 1)))
        }
        XCTAssertNil(memory.results(for: key, now: start.addingTimeInterval(21)), "La plus ancienne sort la première")
        XCTAssertNotNil(memory.results(for: "k19", now: start.addingTimeInterval(21)))
    }

    func testMergePlacesFirstCappedAt8() {
        let merged = MapExplorerViewModel.mergeSearchResults(
            places: (0..<6).map(place), antennas: (0..<6).map(antenna)
        )
        XCTAssertEqual(merged.count, 8, "plafonné à 8")
        // 4 lieux d'abord…
        XCTAssertEqual(Array(merged.prefix(4).map(\.id)), ["p0", "p1", "p2", "p3"])
        // …puis 4 antennes.
        XCTAssertEqual(Array(merged.suffix(4).map(\.id)), ["antenna-a0", "antenna-a1", "antenna-a2", "antenna-a3"])
    }

    func testMergeFewResultsKeepsAllPlacesFirst() {
        let merged = MapExplorerViewModel.mergeSearchResults(
            places: [place(0), place(1)], antennas: [antenna(0)]
        )
        XCTAssertEqual(merged.map(\.id), ["p0", "p1", "antenna-a0"])
    }

    func testMergeAntennasOnlyWhenNoPlaces() {
        let merged = MapExplorerViewModel.mergeSearchResults(
            places: [], antennas: (0..<5).map(antenna)
        )
        XCTAssertEqual(merged.count, 5)
        XCTAssertTrue(merged.allSatisfy { if case .antenna = $0 { return true } else { return false } })
    }

    /// « Saint-Denis » depuis Lyon : la ville passait sous sept antennes (26/12).
    func testAPlaceWithTheExactNameLeads() {
        let town = MapSearchResult.place(PlaceResult(id: "t", name: "Saint-Étienne", subtitle: nil, latitude: 45.4, longitude: 4.4))
        let results = [town, .antenna(antenna(0))]
        for query in ["Saint-Étienne", " saint etienne ", "SAINT-ETIENNE"] {
            XCTAssertTrue(MapExplorerViewModel.namesAPlace(results, query: query), query)
        }
        for query in ["Saint", "Saint-Étienne gare", "", "42000"] {
            XCTAssertFalse(MapExplorerViewModel.namesAPlace(results, query: query), query)
        }
        XCTAssertFalse(MapExplorerViewModel.namesAPlace([.antenna(antenna(0))], query: "a0"), "Un site n'est pas un lieu")
    }

    /// « LM110-01 » (11/11) : Apple devinait une adresse en Côte-d'Or pour un code de site.
    func testExactSiteCodeHidesPlaces() {
        let site = AntennaSite(
            id: "3f2a9c1e4b5d6f708192a3b4c5d6e7f801234567", siteId: "LM110-01", anfrCode: "LM110-01",
            latitude: 45.49, longitude: -73.56, operators: ["VIDEOTRON_FREEDOM"], technologies: [],
            bands: [], azimuths: [], sharingType: nil, crozonLeader: nil, isZTD: false,
            address: nil, height: nil, owner: nil
        )
        let exact = MapExplorerViewModel.mergeSearchResults(places: [place(0)], antennas: [site], query: " lm110-01 ")
        XCTAssertEqual(exact.map(\.id), ["antenna-\(site.id)"])
        let partial = MapExplorerViewModel.mergeSearchResults(places: [place(0)], antennas: [site], query: "LM110")
        XCTAssertEqual(partial.map(\.id), ["p0", "antenna-\(site.id)"], "Texte partiel : les lieux restent")
    }

    func testFiveDigitsKeepPlacesAsAPostalCode() {
        let site = AntennaSite(
            id: "a1", siteId: "38510", anfrCode: nil, latitude: 45, longitude: 5,
            operators: [], technologies: [], bands: [], azimuths: [],
            sharingType: nil, crozonLeader: nil, isZTD: false, address: nil, height: nil, owner: nil
        )
        let merged = MapExplorerViewModel.mergeSearchResults(places: [place(0)], antennas: [site], query: "38510")
        XCTAssertEqual(merged.map(\.id), ["p0", "antenna-a1"])
    }

    func testQuickSearchSendsExactWorldwideMarket() throws {
        let items = try AntennasService.quickSearchQueryItems(
            query: "Bamako",
            market: " ml ",
            department: nil
        )
        let query = Dictionary(uniqueKeysWithValues: items.compactMap { item in
            item.value.map { (item.name, $0) }
        })

        XCTAssertEqual(query["q"], "Bamako")
        XCTAssertEqual(query["market"], "ML")

        let crossBorder = try AntennasService.quickSearchQueryItems(
            query: "Genève",
            market: "ch",
            department: nil
        )
        XCTAssertEqual(crossBorder.first(where: { $0.name == "market" })?.value, "CH")

        let reunion = try AntennasService.quickSearchQueryItems(
            query: "Saint-Denis",
            market: "DROM",
            department: "974"
        )
        XCTAssertEqual(reunion.first(where: { $0.name == "department" })?.value, "974")
    }

    func testQuickSearchRefusesUnknownMarketBeforeNetwork() {
        XCTAssertThrowsError(
            try AntennasService.quickSearchQueryItems(
                query: "Bamako",
                market: "UNKNOWN",
                department: nil
            )
        ) { error in
            guard case AntennasServiceError.marketRequired = error else {
                return XCTFail("Erreur inattendue: \(error)")
            }
        }
    }

    func testSelectedPlaceBuildsASeparateSearchPin() throws {
        let pin = try XCTUnwrap(
            MapAnnotationPayload.searchPin(
                latitudeText: "50.62925",
                longitudeText: "3.057256",
                title: "Lille",
                subtitle: "Nord"
            )
        )

        XCTAssertEqual(pin.id, "searched-place-pin")
        XCTAssertEqual(pin.coordinate.latitude, 50.62925, accuracy: 0.0000001)
        XCTAssertEqual(pin.coordinate.longitude, 3.057256, accuracy: 0.0000001)
        XCTAssertEqual(pin.title, "Lille")
        XCTAssertEqual(pin.subtitle, "Nord")
        XCTAssertEqual(pin.glyphOverride, "mappin.circle.fill")
        XCTAssertEqual(pin.tint, SQColor.searchPin)
        XCTAssertTrue(pin.isSearchPin)
    }

    func testClearedOrInvalidCoordinatesDoNotBuildASearchPin() {
        XCTAssertNil(
            MapAnnotationPayload.searchPin(
                latitudeText: "",
                longitudeText: "",
                title: "",
                subtitle: ""
            )
        )
        XCTAssertNil(
            MapAnnotationPayload.searchPin(
                latitudeText: "95",
                longitudeText: "3",
                title: "Invalide",
                subtitle: ""
            )
        )
    }
}
