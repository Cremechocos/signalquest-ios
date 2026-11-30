import SwiftUI
import XCTest
@testable import SignalQuest

/// Statistiques d'identification (contrat r1, servi le 30/11) : décodage, règles de la page web
/// /stats (apps/web/lib/identification-stats-view.ts) et modèle de l'écran.
@MainActor
final class IdentificationStatsTests: XCTestCase {

    // Forme réelle de la réponse FR du 30/11 (chiffres réduits), avec une clé additive inconnue.
    private static let franceJSON = """
    {"market":"FR","generatedAt":"2026-11-30T00:51:50.657Z","reference":{"label":"ANFR","date":"2026-11-12"},
     "history":[{"date":"2026-11-29"}],
     "operators":[
      {"operator":"BOUYGUES","label":"Bouygues Telecom","nodes":{"enb":730,"gnb":28},"outsideReference":5,
       "technologies":[{"tech":"4G","declared":32407,"identified":719,"toIdentify":31688,"percent":2.2,"identifiedWithoutBand":278,
                        "bands":[{"system":"LTE 700","declared":24736,"identified":123,"toIdentify":24613,"percent":0.5}]},
                       {"tech":"5G","declared":21000,"identified":40,"toIdentify":20960,"percent":0.2,"identifiedWithoutBand":3,"bands":[]}]},
      {"operator":"ORANGE","label":"Orange","nodes":{"enb":1439,"gnb":131},"outsideReference":13,
       "technologies":[{"tech":"4G","declared":33081,"identified":1298,"toIdentify":31783,"percent":3.9,"identifiedWithoutBand":410,
                        "bands":[{"system":"LTE 800","declared":32322,"identified":399,"toIdentify":31923,"percent":1.2}]},
                       {"tech":"5G","declared":19350,"identified":126,"toIdentify":19224,"percent":0.7,"identifiedWithoutBand":97,"bands":[]}]},
      {"operator":"SFR","label":"SFR","nodes":{"enb":0,"gnb":0},"outsideReference":0,
       "technologies":[{"tech":"4G","declared":0,"identified":0,"toIdentify":0,"percent":null,"identifiedWithoutBand":0,"bands":[]}]}
     ],
     "regions":[
      {"code":"84","label":"Auvergne-Rhône-Alpes","operators":[{"operator":"ORANGE","tech":"4G","declared":4200,"identified":126,"percent":3.0}]},
      {"code":"11","label":"Île-de-France","operators":[{"operator":"BOUYGUES","tech":"4G","declared":4039,"identified":32,"percent":0.8},
                                                        {"operator":"ORANGE","tech":"5G","declared":2600,"identified":17,"percent":0.7}]}
     ]}
    """

    // Sans référentiel (Luxembourg) : declared, toIdentify et percent valent null.
    private static let luxembourgJSON = """
    {"market":"LU","generatedAt":"2026-11-30T00:51:50Z","reference":null,"regions":[],
     "operators":[{"operator":"POST_LU","label":"POST Luxembourg","nodes":{"enb":138,"gnb":0},"outsideReference":0,
                   "technologies":[{"tech":"4G","declared":null,"identified":138,"toIdentify":null,"percent":null,"identifiedWithoutBand":12,
                                    "bands":[{"system":"LTE 800","declared":null,"identified":40,"toIdentify":null,"percent":null}]},
                                   {"tech":"5G","declared":null,"identified":0,"toIdentify":null,"percent":null,"identifiedWithoutBand":0,"bands":[]}]},
                  {"operator":"LUXEMBOURG_ONLINE_LU","label":"Luxembourg Online","nodes":{"enb":2,"gnb":0},"outsideReference":0,
                   "technologies":[{"tech":"4G","declared":null,"identified":2,"toIdentify":null,"percent":null,"identifiedWithoutBand":0,"bands":[]}]}]}
    """

    // La Belgique : une seule « technologie » ALL ; la Suisse sans aucune identification.
    private static let belgiumJSON = """
    {"market":"BE","generatedAt":"2026-11-30T00:51:50Z","reference":{"label":"Vlaanderen / Bruxelles Environnement","date":"2026-11-30"},
     "operators":[{"operator":"PROXIMUS_BE","label":"Proximus","nodes":{"enb":0,"gnb":0},"outsideReference":0,
                   "technologies":[{"tech":"ALL","declared":3975,"identified":0,"toIdentify":3975,"percent":0,"identifiedWithoutBand":0,"bands":[]}]}],
     "regions":[{"code":"BRU","label":"Bruxelles","operators":[]}]}
    """

    // L'outre-mer : « Autres » et Maore Mobile sans support ni identification sont retirés.
    private static let overseasJSON = """
    {"market":"DROM","generatedAt":"2026-11-30T00:51:50Z","reference":{"label":"ANFR","date":"2026-11-12"},"regions":[],
     "operators":[{"operator":"ORANGE","label":"Orange","technologies":[{"tech":"4G","declared":1005,"identified":0,"toIdentify":1005,"percent":0,"identifiedWithoutBand":0,"bands":[]}]},
                  {"operator":"DIGICEL","label":"Digicel","nodes":{"enb":8,"gnb":0},"outsideReference":0,
                   "technologies":[{"tech":"4G","declared":422,"identified":5,"toIdentify":417,"percent":1.2,"identifiedWithoutBand":0,"bands":[]}]},
                  {"operator":"MAORE_MOBILE","label":"Maore Mobile","nodes":{"enb":0,"gnb":0},"outsideReference":0,
                   "technologies":[{"tech":"4G","declared":0,"identified":0,"toIdentify":0,"percent":null,"identifiedWithoutBand":0,"bands":[]}]},
                  {"operator":"DROM_OTHER","label":"Autres","nodes":{"enb":0,"gnb":0},"outsideReference":0,
                   "technologies":[{"tech":"4G","declared":0,"identified":0,"toIdentify":0,"percent":null,"identifiedWithoutBand":0,"bands":[]}]}]}
    """

    private func decode(_ json: String) throws -> IdentificationStats {
        try JSONDecoder().decode(IdentificationStats.self, from: Data(json.utf8))
    }

    func testDecodesTheServedShapeAndIgnoresUnknownKeys() throws {
        let france = try decode(Self.franceJSON)
        XCTAssertEqual(france.market, "FR")
        XCTAssertEqual(france.reference, IdentificationStats.Reference(label: "ANFR", date: "2026-11-12"))
        XCTAssertEqual(france.operators.map(\.key), ["BOUYGUES", "ORANGE", "SFR"])
        XCTAssertEqual(france.operators[1].nodes, IdentificationStats.Nodes(enb: 1439, gnb: 131))
        XCTAssertEqual(france.operators[1].technology("4G")?.identifiedWithoutBand, 410)
        XCTAssertNil(france.operators[2].technology("4G")?.percent, "percent vaut null quand declared vaut 0")
        XCTAssertEqual(france.regions.map(\.code), ["84", "11"])
        // Un nœud absent vaut 0, pas un échec de décodage.
        XCTAssertEqual(try decode(Self.overseasJSON).operators[0].nodes, IdentificationStats.Nodes(enb: 0, gnb: 0))

        let luxembourg = try decode(Self.luxembourgJSON)
        XCTAssertNil(luxembourg.reference)
        XCTAssertNil(luxembourg.operators[0].technology("4G")?.declared)
        XCTAssertEqual(luxembourg.operators[0].technology("4G")?.bands.first?.identified, 40)
    }

    func testOperatorsFollowTheOtherStatisticsAndHideEmptyOnes() throws {
        let france = try decode(Self.franceJSON)
        // SFR n'a ni support déclaré ni identification dans cet extrait : retiré ; Orange d'abord.
        XCTAssertEqual(IdentificationStatsPresentation.visibleOperators(france).map(\.key), ["ORANGE", "BOUYGUES"])
        XCTAssertEqual(IdentificationStatsPresentation.visibleOperators(try decode(Self.overseasJSON)).map(\.key), ["ORANGE", "DIGICEL"])
        // Sans référentiel, declared vaut nil : personne n'est retiré, dans l'ordre du registre.
        XCTAssertEqual(IdentificationStatsPresentation.visibleOperators(try decode(Self.luxembourgJSON)).map(\.key),
                       ["POST_LU", "LUXEMBOURG_ONLINE_LU"])
    }

    func testTechnologiesTotalsAndNodes() throws {
        let france = try decode(Self.franceJSON)
        let operators = IdentificationStatsPresentation.visibleOperators(france)
        XCTAssertEqual(IdentificationStatsPresentation.techs(france), ["4G", "5G"])
        XCTAssertEqual(IdentificationStatsPresentation.techs(try decode(Self.belgiumJSON)), ["ALL"])
        XCTAssertEqual(IdentificationStatsPresentation.totals(france, operators: operators, tech: "4G"),
                       .init(declared: 65488, identified: 2017, percent: 3.1))
        let luxembourg = try decode(Self.luxembourgJSON)
        XCTAssertEqual(IdentificationStatsPresentation.totals(luxembourg, operators: IdentificationStatsPresentation.visibleOperators(luxembourg), tech: "4G"),
                       .init(declared: nil, identified: 140, percent: nil))
        XCTAssertEqual(IdentificationStatsPresentation.nodeTotals(operators), .init(enb: 2169, gnb: 159, outside: 18))
        XCTAssertNil(IdentificationStatsPresentation.sharePercent(identified: 3, declared: 0))
        XCTAssertEqual(IdentificationStatsPresentation.sharePercent(identified: 1298, declared: 33081), 3.9)
    }

    func testIdentificationAndBandsPresence() throws {
        XCTAssertTrue(IdentificationStatsPresentation.hasIdentification(try decode(Self.franceJSON)))
        XCTAssertFalse(IdentificationStatsPresentation.hasIdentification(try decode(Self.belgiumJSON)))
        XCTAssertTrue(IdentificationStatsPresentation.hasBands(IdentificationStatsPresentation.visibleOperators(try decode(Self.franceJSON))))
        XCTAssertFalse(IdentificationStatsPresentation.hasBands(try decode(Self.belgiumJSON).operators))
    }

    /// Les mêmes cas que la page web : le plus petit pas rond qui contient la plus grande valeur.
    func testBarScaleMatchesTheWebPage() {
        XCTAssertEqual(IdentificationStatsPresentation.barScale([3.9, 2, 1.6]), 5)
        XCTAssertEqual(IdentificationStatsPresentation.barScale([6.2]), 10)
        XCTAssertEqual(IdentificationStatsPresentation.barScale([9.8]), 10)
        XCTAssertEqual(IdentificationStatsPresentation.barScale([10]), 10)
        XCTAssertEqual(IdentificationStatsPresentation.barScale([2.6]), 5)
        XCTAssertEqual(IdentificationStatsPresentation.barScale([1.5, 0.2]), 2)
        XCTAssertEqual(IdentificationStatsPresentation.barScale([0.7]), 1)
        XCTAssertEqual(IdentificationStatsPresentation.barScale([0.22]), 0.25)
        XCTAssertEqual(IdentificationStatsPresentation.barScale([236, 158]), 250)
        XCTAssertEqual(IdentificationStatsPresentation.barScale([0, 0]), 1)
        XCTAssertEqual(IdentificationStatsPresentation.barFraction(3.9, scale: 5), 0.78, accuracy: 0.0001)
        XCTAssertEqual(IdentificationStatsPresentation.barFraction(nil, scale: 5), 0)
        XCTAssertEqual(IdentificationStatsPresentation.barFraction(12, scale: 10), 1)
    }

    func testRegionsAreSortedByNameWithACellPerShownOperator() throws {
        let france = try decode(Self.franceJSON)
        let operators = IdentificationStatsPresentation.visibleOperators(france)
        let rows = IdentificationStatsPresentation.regionRows(france, operators: operators, tech: "4G", locale: Locale(identifier: "fr_FR"))
        XCTAssertEqual(rows.map(\.label), ["Auvergne-Rhône-Alpes", "Île-de-France"], "Île trié avec les I, pas après Z")
        XCTAssertEqual(rows[1].cells, [nil, IdentificationStatsPresentation.RegionCell(identified: 32, declared: 4039, percent: 0.8)])
        XCTAssertEqual(IdentificationStatsPresentation.regionRows(france, operators: operators, tech: "5G", locale: Locale(identifier: "fr_FR"))[1].cells[0],
                       IdentificationStatsPresentation.RegionCell(identified: 17, declared: 2600, percent: 0.7))
    }

    func testMarketFromMyCountry() {
        XCTAssertEqual(IdentificationStatsMarket.from(marketCode: "ca"), .fr, "Le Canada n'a pas de statistiques d'identification")
        XCTAssertEqual(IdentificationStatsMarket.from(marketCode: " DROM "), .drom)
        XCTAssertEqual(IdentificationStatsMarket.from(marketCode: "GB"), .fr)
        XCTAssertEqual(IdentificationStatsMarket.from(marketCode: nil), .fr)
        XCTAssertTrue(IdentificationStatsMarket.drom.countsSupports)
        XCTAssertFalse(IdentificationStatsMarket.be.countsSupports)
        XCTAssertEqual(IdentificationStatsMarket.allCases.map(\.rawValue), ["FR", "DROM", "BE", "CH", "PT", "ES", "BA", "LU"])
    }

    func testErrorsSayWhatHappened() {
        let french = Bundle.main.preferredLocalizations.first == "fr"
        let source = APIError.http(status: 503, code: "OFFICIAL_ANTENNA_SOURCE_UNAVAILABLE", message: "", requestId: nil, retryAfter: 60)
        XCTAssertEqual(IdentificationStatsError.message(for: source),
                       french ? "Le référentiel officiel de ce marché est momentanément indisponible. Nouvel essai possible dans une minute."
                              : "This market’s official reference is temporarily unavailable. Try again in a minute.")
        let offline = APIError.transport(from: URLError(.notConnectedToInternet))
        XCTAssertEqual(IdentificationStatsError.message(for: offline), SQOfflineText.message)
        let other = APIError.http(status: 500, code: nil, message: "boom", requestId: nil, retryAfter: nil)
        XCTAssertEqual(IdentificationStatsError.message(for: other),
                       french ? "Les statistiques d’identification sont momentanément indisponibles."
                              : "Identification statistics are temporarily unavailable.")
    }

    // MARK: Modèle de l'écran

    private final class StubService: IdentificationStatsServicing, @unchecked Sendable {
        var responses: [IdentificationStatsMarket: String] = [:]
        var served: [IdentificationStatsMarket: String] = [:]
        var calls: [IdentificationStatsMarket] = []
        var delay: Duration = .zero

        func stats(market: IdentificationStatsMarket) async throws -> IdentificationStats {
            calls.append(market)
            if delay > .zero { try await Task.sleep(for: delay) }
            guard let json = served[market] ?? responses[market] else { throw APIError.http(status: 500, code: nil, message: "", requestId: nil, retryAfter: nil) }
            return try JSONDecoder().decode(IdentificationStats.self, from: Data(json.utf8))
        }
    }

    func testEachMarketIsLoadedOnceAndChoicesFollowTheMarket() async {
        let service = StubService()
        service.responses = [.fr: Self.franceJSON, .be: Self.belgiumJSON]
        let model = IdentificationStatsViewModel(service: service, markets: nil, market: .fr)
        await model.load()
        XCTAssertEqual(model.stats?.market, "FR")
        XCTAssertEqual(model.bandOperatorKey, "ORANGE")
        model.tech = "5G"
        await model.select(.be)
        XCTAssertEqual(model.stats?.market, "BE")
        XCTAssertEqual(model.tech, "ALL", "La Belgique ne sert que ALL : le choix 5G revient au premier")
        await model.select(.fr)
        XCTAssertEqual(model.stats?.market, "FR")
        XCTAssertEqual(service.calls, [.fr, .be], "Une réponse par marché, gardée pour y revenir sans recharger")
    }

    func testAnAnswerForAnotherMarketIsNeverShown() async {
        let service = StubService()
        service.served = [.lu: Self.franceJSON]
        let model = IdentificationStatsViewModel(service: service, markets: nil, market: .lu)
        await model.load()
        XCTAssertNil(model.stats)
        XCTAssertNotNil(model.errorMessage)
    }

    /// SwiftUI annule la tâche de « tirer pour actualiser » pendant le geste : la réponse doit
    /// quand même arriver à l'écran (IOS-090).
    func testRefreshKeepsTheAnswerWhenTheGestureIsCancelled() async {
        let service = StubService()
        service.responses = [.fr: Self.franceJSON]
        service.delay = .milliseconds(80)
        let model = IdentificationStatsViewModel(service: service, markets: nil, market: .fr)
        let gesture = Task { await model.refresh() }
        gesture.cancel()
        await gesture.value
        XCTAssertEqual(model.stats?.market, "FR")
        XCTAssertNil(model.errorMessage)
    }

    /// Le titre de la carte des opérateurs restait en français dans l'app anglaise : choisi par
    /// un ternaire entre deux chaînes, il n'était pas dans le catalogue (audit QA iOS, IOS-097).
    func testOperatorCardTitlesAreTranslatedInEnglish() throws {
        let english = try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:)))
        XCTAssertEqual(english.localizedString(forKey: "Part identifiée par opérateur", value: nil, table: nil),
                       "Identified share by operator")
        XCTAssertEqual(english.localizedString(forKey: "Sites identifiés par opérateur", value: nil, table: nil),
                       "Identified sites by operator")
    }

    /// En AX5, deux tuiles par rangée et les colonnes des tableaux coupaient les mots et réduisaient
    /// les opérateurs à une lettre (audit QA iOS, IOS-094) : une tuile par rangée, tableaux empilés.
    func testAccessibilitySizesStackTheFiguresAndTables() {
        XCTAssertEqual(IdentificationStatsPresentation.layout(accessibilitySize: false),
                       .init(figuresPerRow: 2, stackedTables: false))
        XCTAssertEqual(IdentificationStatsPresentation.layout(accessibilitySize: true),
                       .init(figuresPerRow: 1, stackedTables: true))
        XCTAssertTrue(DynamicTypeSize.accessibility1.isAccessibilitySize)
        XCTAssertFalse(DynamicTypeSize.xxxLarge.isAccessibilitySize)
    }
}
