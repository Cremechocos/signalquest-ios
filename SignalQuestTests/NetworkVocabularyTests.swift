import XCTest
@testable import SignalQuest

/// Les mots du pays du RÉSEAU (décision d'Alexandre du 04/12, commune au site et à Android) :
/// « LTE » au Canada, aux États-Unis et en Corée, « 5G+ » sur une 5G canadienne n77/n78 ;
/// ailleurs, ou pays inconnu, « 4G ». Seul l'affichage change.
final class NetworkVocabularyTests: XCTestCase {
    func testTheNetworkCountryNamesTheFourthGeneration() {
        for market in ["CA", "us", " KR "] {
            let vocabulary = NetworkVocabulary(marketCode: market)
            XCTAssertEqual(vocabulary.label("4G"), "LTE", market)
            XCTAssertEqual(vocabulary.label("4G+"), "LTE+", market)
            XCTAssertEqual(vocabulary.label("3G"), "3G", "la 3G reste « 3G » (\(market))")
            XCTAssertEqual(vocabulary.label("5G"), "5G", "sans bande n77/n78, la 5G reste « 5G » (\(market))")
            XCTAssertEqual(vocabulary.label("5G NSA"), "5G NSA")
        }
        for market in ["FR", "DROM", "BE", "CH", "UNKNOWN", ""] {
            XCTAssertEqual(NetworkVocabulary(marketCode: market).label("4G"), "4G", market)
        }
        XCTAssertEqual(NetworkVocabulary(marketCode: nil).label("4G"), "4G",
                       "pays inconnu : jamais deviné d'après la langue du lecteur")
        XCTAssertEqual(NetworkVocabulary.standard.label("4G"), "4G")
    }

    func testTheCapturedMCCWinsOverTheMarket() {
        for mcc in [302, 310, 313, 316, 450] {
            XCTAssertEqual(NetworkVocabulary(marketCode: nil, mcc: mcc).label("4G"), "LTE", "\(mcc)")
        }
        for mcc in [208, 222, 317, 330, 440] {
            XCTAssertEqual(NetworkVocabulary(marketCode: nil, mcc: mcc).label("4G"), "4G", "\(mcc)")
        }
        XCTAssertEqual(NetworkVocabulary(marketCode: "CA", mcc: 208).label("4G"), "4G",
                       "un réseau français capté depuis le marché canadien parle de 4G")
        XCTAssertEqual(NetworkVocabulary(marketCode: "FR", mcc: 302).label("4G"), "LTE")
        XCTAssertEqual(NetworkVocabulary(marketCode: "FR", mcc: "302720").label("4G"), "LTE", "un PLMN entier se lit par son MCC")
        XCTAssertEqual(NetworkVocabulary(marketCode: "CA", mcc: "").label("4G"), "LTE", "MCC vide : le marché décide")
    }

    func testCanadianFiveGOnThreePointFiveGigahertzReadsFiveGPlus() {
        for evidence in [["n78"], ["N77"], ["5G NR 3500"], ["5G NR 3800"], ["NR band 78"], ["LTE AWS", "5G NR 3500"]] {
            XCTAssertEqual(NetworkVocabulary(marketCode: "CA", nrEvidence: evidence).label("5G"), "5G+", "\(evidence)")
        }
        for evidence in [["LTE 3500"], ["5G NR 700"], ["5G NR AWS"], ["n71"], ["B78"], ["5G NR 35000"], []] {
            XCTAssertEqual(NetworkVocabulary(marketCode: "CA", nrEvidence: evidence).label("5G"), "5G", "\(evidence)")
        }
        XCTAssertEqual(NetworkVocabulary(marketCode: nil, mcc: 302, nrEvidence: ["n78"]).label("5G"), "5G+")
        XCTAssertEqual(NetworkVocabulary(marketCode: "US", nrEvidence: ["n78"]).label("5G"), "5G",
                       "la règle « 5G+ » est canadienne")
        XCTAssertEqual(NetworkVocabulary(marketCode: "FR", nrEvidence: ["5G NR 3500"]).label("5G"), "5G",
                       "la 5G 3,5 GHz française reste « 5G »")
        XCTAssertEqual(NetworkVocabulary(marketCode: "CA", nrEvidence: ["n78"]).labels(["5G", "4G", "4G", "3G"]),
                       ["5G+", "LTE", "3G"])
    }

    @MainActor
    func testMapAndStatisticsUseTheCountryOfTheirSites() throws {
        XCTAssertEqual(MapFilterCatalog.technologies(forMarket: "KR").map(\.label), ["2G", "3G", "LTE", "5G"])
        XCTAssertEqual(MapFilterCatalog.technologies(forMarket: "KR").map(\.value), ["2G", "3G", "4G", "5G"],
                       "la valeur du filtre ne change pas")
        XCTAssertEqual(MapFilterCatalog.technologies(forMarket: "FR").map(\.label), ["2G", "3G", "4G", "5G"])
        XCTAssertEqual(CoverageGenerationBand.g4.title(forMarket: "KR"), "LTE")

        let canadian4G = try XCTUnwrap(ANFRFilterType.canada.first { $0.key == "4g" })
        XCTAssertEqual(canadian4G.label, "LTE")
        XCTAssertEqual(ANFRFilterType.france.first { $0.key == "4g" }?.label, String(localized: "4G"))

        let carrier = try JSONDecoder().decode(AntennaRadioCarrier.self, from: Data("""
        {"id":"a","technology":"LTE","technologyDetail":"LTE","bandId":"B66","txFrequencyMhz":2145,"cellIds":[],"physicalIds":[]}
        """.utf8))
        XCTAssertEqual(ISEDCarrierSheet.identity(carrier).title, "LTE", "et non « 4G LTE »")
        XCTAssertEqual(ISEDCarrierSheet.identity(carrier).generation, "4G", "la clé de couleur reste « 4G »")
        XCTAssertEqual(ISEDChangeItem(type: .new, technology: "4G", band: "850", operatorKey: "BELL").title, "LTE 850 MHz")
        XCTAssertEqual(ISEDChangeItem(type: .new, technology: "5G", band: "3500", operatorKey: "BELL").title, "5G 3500 MHz",
                       "la bande est écrite : pas de « 5G+ » devant")
    }
}
