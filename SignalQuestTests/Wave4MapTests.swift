import XCTest
@testable import SignalQuest

/// Vague 4, lot Carte : bandes lues par numéro, « Plusieurs réseaux » sur les groupes et les flux,
/// sélection de départ, photos « amis seulement », cartes ouvertes de la position partagée.
@MainActor
final class Wave4MapTests: XCTestCase {
    // MARK: NC4-3 : bandes par numéro

    func testFrequencyIsReadAsAWholeNumber() {
        XCTAssertFalse(MapBandText.matches("1800 MHz", band: 20), "800 n'est pas dans 1800")
        XCTAssertTrue(MapBandText.matches("800 MHz", band: 20))
        XCTAssertTrue(MapBandText.matches("1800 MHz", band: 3))
        XCTAssertFalse(MapBandText.matches("3500", band: 3))
        XCTAssertTrue(MapBandText.matches("3,5 GHz", band: 78))
        XCTAssertTrue(MapBandText.matches("3.5 GHz", band: 78))
    }

    func testBandLabelsAreComparedByNumber() {
        XCTAssertFalse(MapBandText.matches("n78", band: 7), "n7 et n78 sont deux bandes")
        XCTAssertTrue(MapBandText.matches("n78", band: 78))
        XCTAssertFalse(MapBandText.matches("B38", band: 3))
        XCTAssertTrue(MapBandText.matches("B3", band: 3))
        XCTAssertTrue(MapBandText.matches("5G B20 · 800 MHz", band: 20))
        XCTAssertFalse(MapBandText.matches("5G", band: 20), "Le « 5 » de 5G n'est pas une fréquence")
        XCTAssertFalse(MapBandText.matches("LTE", band: 3))
    }

    func testAKnownBandAloneDecides() {
        XCTAssertFalse(MapBandText.matches(band: 3, texts: ["800 MHz", "B20"], selected: [20]),
                       "Bande connue : le texte ne la contredit pas")
        XCTAssertTrue(MapBandText.matches(band: 20, texts: ["1800 MHz"], selected: [20]))
        XCTAssertTrue(MapBandText.matches(band: nil, texts: ["800 MHz"], selected: [20]))
        XCTAssertFalse(MapBandText.matches(band: nil, texts: ["1800 MHz"], selected: [20]))
        XCTAssertFalse(MapBandText.matches(band: nil, texts: [], selected: [20]))
        XCTAssertTrue(MapBandText.matches(band: nil, texts: [], selected: []), "Sans filtre, tout passe")
    }

    // MARK: MPA-1 : plusieurs réseaux

    func testClusterKeepsOnlyTheChosenNetworks() throws {
        let chosen: Set<String> = ["ORANGE", "SFR"]
        let counts = ["ORANGE": 10, "SFR": 5, "FREE": 100, "BOUYGUES": 40]
        let share = try XCTUnwrap(MapExplorerViewModel.clusterShare(counts: counts, total: 155, chosen: chosen))
        XCTAssertEqual(share.count, 15)
        XCTAssertEqual(Set(share.operatorKeys), ["ORANGE", "SFR"])
        XCTAssertNil(MapExplorerViewModel.clusterShare(counts: ["FREE": 3], total: 3, chosen: chosen),
                     "Un groupe sans aucun des réseaux choisis disparaît")
    }

    func testClusterCountNeverExceedsTheGroupAndFallsBackWithoutDetail() throws {
        let chosen: Set<String> = ["ORANGE", "SFR"]
        let shared = try XCTUnwrap(MapExplorerViewModel.clusterShare(counts: ["ORANGE": 80, "SFR": 70], total: 100, chosen: chosen))
        XCTAssertEqual(shared.count, 100, "Un site partagé est compté chez chacun, jamais plus que le groupe")
        let unknown = try XCTUnwrap(MapExplorerViewModel.clusterShare(counts: nil, total: 12, chosen: chosen))
        XCTAssertEqual(unknown.count, 12)
        let single = try XCTUnwrap(MapExplorerViewModel.clusterShare(counts: ["FREE": 4], total: 4, chosen: []))
        XCTAssertEqual(single.count, 4, "Hors choix multiple, le groupe reste tel que servi")
    }

    func testNamedFeedsAreFilteredByTheChosenNetworks() {
        let chosen = Set(["ORANGE", "SFR"].map(MapExplorerViewModel.comparableOperatorName))
        XCTAssertTrue(MapExplorerViewModel.matches(names: ["Orange"], chosen: chosen))
        XCTAssertTrue(MapExplorerViewModel.matches(names: ["sfr"], chosen: chosen))
        XCTAssertTrue(MapExplorerViewModel.matches(names: [nil, "SFR"], chosen: chosen))
        XCTAssertFalse(MapExplorerViewModel.matches(names: ["Bouygues Telecom"], chosen: chosen))
        XCTAssertFalse(MapExplorerViewModel.matches(names: ["FREE"], chosen: chosen))
        XCTAssertFalse(MapExplorerViewModel.matches(names: [nil, ""], chosen: chosen), "Sans opérateur : écarté")
    }

    /// Un site ajouté appartient aussi aux réseaux qu'il héberge, pas seulement à son propriétaire.
    func testAnAddedSiteKeepsTheNetworksItHosts() throws {
        let marker = try JSONDecoder.signalQuest.decode(AndroidCustomSiteMarker.self, from: Data("""
        {"id":"c1","lat":45.7,"lng":4.8,"infraOwnerOperator":null,"operators":["ORANGE"]}
        """.utf8))
        XCTAssertEqual(marker.operators, ["ORANGE"])
        let names = [marker.operatorKey, marker.radio?.operatorName] + marker.operators
        XCTAssertTrue(MapExplorerViewModel.matches(names: names, chosen: Set(["ORANGE", "SFR"].map(MapExplorerViewModel.comparableOperatorName))))
        XCTAssertFalse(MapExplorerViewModel.matches(names: names, chosen: Set(["FREE", "SFR"].map(MapExplorerViewModel.comparableOperatorName))))
    }

    // MARK: MPA-5 : double toucher

    func testASecondTapInTheWindowIsADoubleTap() {
        let first = Date(timeIntervalSinceReferenceDate: 1_000)
        let window = MapKitMapView.Coordinator.doubleTapWindow
        XCTAssertFalse(MapKitMapView.Coordinator.isDoubleTap(previous: nil, now: first))
        XCTAssertTrue(MapKitMapView.Coordinator.isDoubleTap(previous: first, now: first.addingTimeInterval(window - 0.1)))
        XCTAssertFalse(MapKitMapView.Coordinator.isDoubleTap(previous: first, now: first.addingTimeInterval(window)))
        XCTAssertFalse(MapKitMapView.Coordinator.isDoubleTap(previous: first, now: first.addingTimeInterval(-1)), "Horloge reculée")
    }

    // MARK: AG4-3 : sélection de départ

    func testStartupSelectionIsNotAwaitedWhenNothingChanges() throws {
        XCTAssertNil(MapExplorerViewModel.selectionToObserve(code: "FR", operatorName: "ALL",
                                                             currentMarket: "FR", currentOperator: "ALL"))
        let changed = try XCTUnwrap(MapExplorerViewModel.selectionToObserve(code: "CA", operatorName: "BELL",
                                                                            currentMarket: "FR", currentOperator: "ALL"))
        XCTAssertEqual(changed.market, "CA")
        XCTAssertEqual(changed.operatorName, "BELL")
        XCTAssertNotNil(MapExplorerViewModel.selectionToObserve(code: "FR", operatorName: "SFR",
                                                                currentMarket: "FR", currentOperator: "ALL"))
    }

    // MARK: MAP-5 : photos « amis seulement »

    func testPhotosAreDroppedWhenFriendsOnlyChanges() {
        XCTAssertTrue(MapExplorerViewModel.keepsPublicPhotos(sameMarket: true, samePhotoLayer: true, sameFriendLayer: true,
                                                             previousFriendsOnly: false, nextFriendsOnly: false))
        XCTAssertFalse(MapExplorerViewModel.keepsPublicPhotos(sameMarket: true, samePhotoLayer: true, sameFriendLayer: true,
                                                              previousFriendsOnly: false, nextFriendsOnly: true))
        XCTAssertFalse(MapExplorerViewModel.keepsPublicPhotos(sameMarket: true, samePhotoLayer: true, sameFriendLayer: true,
                                                              previousFriendsOnly: nil, nextFriendsOnly: false))
    }

    // MARK: AG5-2 : une carte par fenêtre

    func testClosingOneMapKeepsTheOtherOpen() {
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        let api = APIClient(config: .test, credentials: credentials, session: URLSession(configuration: .ephemeral))
        let service = LivePresenceService(api: api, location: LocationService(), networkPath: NetworkPathMonitor(),
                                          privacy: PrivacyService(api: api))
        service.mapDidAppear(id: "A")
        service.mapDidAppear(id: "B")
        service.mapDidDisappear(id: "B")
        XCTAssertTrue(service.mapVisible, "La carte de la fenêtre A est encore à l'écran")
        service.mapDidAppear(id: "A")
        service.mapDidDisappear(id: "A")
        XCTAssertFalse(service.mapVisible)
    }
}
