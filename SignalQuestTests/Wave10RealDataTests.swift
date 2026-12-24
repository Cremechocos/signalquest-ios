import CoreLocation
import XCTest
@testable import SignalQuest

/// Défauts vus le 24/12 en regardant l'app avec les vraies données, à Lyon puis à Montréal.
@MainActor
final class Wave10RealDataTests: XCTestCase {
    private let montreal = CLLocationCoordinate2D(latitude: 45.5017, longitude: -73.5673)
    private let lyon = CLLocationCoordinate2D(latitude: 45.7544, longitude: 4.8339)
    private let atlantic = CLLocationCoordinate2D(latitude: 40, longitude: -35)
    private let keys = [MapMarketStore.marketKey, MapMarketStore.operatorKey, MapMarketStore.manualMarketKey, MapMarketStore.deducedMarketKey]
    private var saved: [String: Any] = [:]

    override func setUp() {
        super.setUp()
        for key in keys {
            saved[key] = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    override func tearDown() {
        for key in keys { UserDefaults.standard.set(saved[key], forKey: key) }
        saved = [:]
        super.tearDown()
    }

    /// Les vraies aires de pays de l'app, sans réseau.
    private func makeModel(market: String) async throws -> MapExplorerViewModel {
        let api = APIClient(config: .test, credentials: CredentialStore(tokenStore: InMemoryTokenStore()),
                            session: URLSession(configuration: .ephemeral))
        let url = try XCTUnwrap(Bundle.main.url(forResource: "market_registry_fallback", withExtension: "json"))
        let payload = try JSONDecoder.signalQuest.decode(MarketRegistryPayload.self, from: Data(contentsOf: url))
        let model = MapExplorerViewModel(map: MapSnapshotService(api: api), antennas: AntennasService(api: api),
                                         markets: BundledAreas(payload: payload, areas: MarketRegistryService(api: api)),
                                         communityOutages: CommunityOutageService(api: api))
        model.registryMarkets = payload.markets.filter(\.publicSelectable)
        model.marketFilter = market
        return model
    }

    private func otherCountry(_ model: MapExplorerViewModel, at point: CLLocationCoordinate2D) async -> String? {
        model.recordViewportCenter(point)
        model.refreshOtherCountryHere()
        await model.countryHereLookup?.value
        return model.otherCountryHere?.marketCode
    }

    // MARK: MAP-7 : une carte vide à l'étranger dit pourquoi

    func testTheMapNamesTheCountryItIsOverWhenItShowsAnother() async throws {
        let model = try await makeModel(market: "FR")
        let lyonResult = await otherCountry(model, at: lyon)
        XCTAssertNil(lyonResult)
        let montrealResult = await otherCountry(model, at: montreal)
        XCTAssertEqual(montrealResult, "CA")
        XCTAssertEqual(model.marketFilter, "FR", "Le pays choisi ne change jamais seul")
        let sea = await otherCountry(model, at: atlantic)
        XCTAssertNil(sea, "En mer, aucun pays à proposer")
        // Après « Afficher » : on est dans le pays montré.
        model.marketFilter = "CA"
        let shown = await otherCountry(model, at: montreal)
        XCTAssertNil(shown)
    }

    // MARK: MAP-8 : choisir le pays où l'on est ne déplace pas la carte

    func testChoosingTheCountryOnScreenKeepsTheCamera() async throws {
        let model = try await makeModel(market: "FR")
        model.recordViewportCenter(montreal)
        XCTAssertTrue(model.isShowingCountry("CA", zoom: 13))
        XCTAssertFalse(model.isShowingCountry("CA", zoom: 2), "Vue du monde : la carte va au pays")
        XCTAssertFalse(model.isShowingCountry("FR", zoom: 13))
        XCTAssertFalse(model.isShowingCountry("BE", zoom: 13))
        model.recordViewportCenter(CLLocationCoordinate2D(latitude: -21.1, longitude: 55.5))
        XCTAssertTrue(model.isShowingCountry("DROM", zoom: 10), "À La Réunion, l'outre-mer ne renvoie pas en Guadeloupe")
    }

    // MARK: REC-6 : les technologies, de la plus récente à la plus ancienne

    func testSearchListsTheNewestTechnologyFirst() {
        func site(_ technologies: [String]) -> AntennaSite {
            AntennaSite(id: "s", siteId: "1", latitude: 45.5, longitude: -73.5, operators: ["TELUS"], technologies: technologies,
                        bands: [], azimuths: [], sharingType: nil, crozonLeader: nil, address: nil, height: nil, owner: nil)
        }
        // Le modèle range « LTE » en « 4G » ; l'écran réécrit « LTE » au Canada.
        XCTAssertEqual(site(["HSPA", "LTE", "5G", "lte"]).technologiesNewestFirst, ["5G", "4G", "HSPA"])
        XCTAssertEqual(site(["2G", "3G", "4G", "5G"]).technologiesNewestFirst, ["5G", "4G", "3G", "2G"])
    }

    // MARK: Texte d'une panne d'opérateur

    func testAnIncidentReadsAsAnOutageUnderRepair() {
        XCTAssertEqual(OutageSiteLive.reasonLabel(code: "INT", issueType: "down"), String(localized: "Panne, intervention en cours"))
        XCTAssertEqual(OutageSiteLive.reasonLabel(code: "int", issueType: nil), String(localized: "Panne, intervention en cours"))
        XCTAssertEqual(OutageSiteLive.reasonLabel(code: "INT", issueType: "degraded"),
                       String(localized: "Service dégradé, intervention en cours"))
        XCTAssertEqual(OutageSiteLive.reasonLabel(code: "MAINT", issueType: "maintenance"), String(localized: "Maintenance programmée"))
        XCTAssertNil(OutageSiteLive.reasonLabel(code: "XYZ", issueType: "down"))
    }

    func testNewTextsExistInEnglish() throws {
        let english = try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:)))
        for key in ["Cette zone est dans un autre pays : %@.", "Panne, intervention en cours", "Service dégradé, intervention en cours"] {
            XCTAssertNotEqual(english.localizedString(forKey: key, value: nil, table: nil), key)
        }
    }
}

/// Registre embarqué et vraies aires ; `marketForLocation` ne passe pas par le réseau.
private struct BundledAreas: MarketRegistryServicing {
    let payload: MarketRegistryPayload
    let areas: MarketRegistryService

    func registry() async -> MarketRegistryPayload { payload }
    func market(forCode code: String?) async -> MarketRegistryEntry? { payload.markets.first { $0.marketCode == code } }
    func marketForLocation(latitude: Double, longitude: Double) async -> MarketRegistryEntry? {
        payload.markets.first { areas.marketAreaContainsLocation(marketCode: $0.marketCode, latitude: latitude, longitude: longitude) }
    }
    func marketAreaContainsLocation(marketCode: String?, latitude: Double, longitude: Double) -> Bool {
        areas.marketAreaContainsLocation(marketCode: marketCode, latitude: latitude, longitude: longitude)
    }
    func franceHysteresisContains(latitude: Double, longitude: Double) -> Bool {
        areas.franceHysteresisContains(latitude: latitude, longitude: longitude)
    }
}
