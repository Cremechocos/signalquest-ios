import XCTest
@testable import SignalQuest

/// Support-correction lot 2 (décision Q3 du 25/11) : la fiche lit `corrections` pour écrire
/// « corrigé par SignalQuest » à côté des champs corrigés par l'équipe.
final class SupportCorrectionsTests: XCTestCase {

    private func core(_ corrections: String?) throws -> AntennaCoreDetails {
        let field = corrections.map { #", "corrections": \#($0)"# } ?? ""
        let json = """
        {
          "antenna": {
            "id": "24763", "supId": "24763", "anfrCode": "0092700031", "lat": 42.9158, "lng": 1.0139,
            "operators": ["ORANGE"], "technologies": ["4G"], "azimuts": [40, 300]\(field)
          }
        }
        """
        return try XCTUnwrap(try JSONDecoder.signalQuest.decode(AntennaDetails.self, from: Data(json.utf8)).core)
    }

    func testTheServedCorrectionsAreReadFieldByField() throws {
        let corrections = try XCTUnwrap(try core("""
        { "support": ["nature", "height", "owner"],
          "byOperator": { "ORANGE": ["bands", "antennaHeight", "antennaTypes", "status", "azimuths"] },
          "bandSystems": { "ORANGE": ["5G NR 3500"] },
          "futureKey": true }
        """).corrections)
        XCTAssertTrue(corrections.supportField("nature"))
        XCTAssertTrue(corrections.supportField("height"))
        XCTAssertTrue(corrections.supportField("owner"))
        XCTAssertFalse(corrections.supportField("address"), "jamais de mention pour l'adresse")
        for field in ["bands", "antennaHeight", "antennaTypes", "status", "azimuths"] {
            XCTAssertTrue(corrections.field(field, operator: "orange"), "clé de la fiche en minuscules : \(field)")
            XCTAssertFalse(corrections.field(field, operator: "SFR"), "un autre opérateur n'est pas corrigé")
        }
        XCTAssertEqual(corrections.addedBands(operator: "Orange"), ["5G NR 3500"])
        XCTAssertEqual(corrections.addedBands(operator: "FREE"), [])
        XCTAssertFalse(corrections.isEmpty)
    }

    func testOnlyTheServedFieldsAreMarked() throws {
        let corrections = try XCTUnwrap(try core(#"{ "byOperator": { "SFR": ["status"] } }"#).corrections)
        XCTAssertTrue(corrections.support.isEmpty)
        XCTAssertTrue(corrections.field("status", operator: "sfr"))
        XCTAssertFalse(corrections.field("bands", operator: "sfr"))
        XCTAssertEqual(corrections.addedBands(operator: "SFR"), [])
    }

    /// Deux clés d'opérateur qui ne diffèrent que par la casse se fusionnent au lieu de
    /// faire planter le décodage de la fiche (audit QA iOS, recette de 32ff2e67).
    func testOperatorKeysDifferingOnlyByCaseAreMerged() throws {
        let corrections = try XCTUnwrap(try core("""
        { "byOperator": { "sfr": ["bands"], "SFR": ["status"] },
          "bandSystems": { "sfr": ["LTE 700"], "SFR": ["LTE 800"] } }
        """).corrections)
        XCTAssertTrue(corrections.field("bands", operator: "SFR"))
        XCTAssertTrue(corrections.field("status", operator: "SFR"))
        XCTAssertEqual(Set(corrections.addedBands(operator: "SFR")), ["LTE 700", "LTE 800"])
    }

    func testNoCorrectionMeansNoMark() throws {
        XCTAssertNil(try core(nil).corrections, "fiche sans correction ou serveur antérieur")
        XCTAssertNil(try core("null").corrections)
        let unreadable = try XCTUnwrap(try core(#"{ "support": ["owner"], "byOperator": "?" }"#).corrections)
        XCTAssertTrue(unreadable.supportField("owner"), "une partie illisible ne fait pas perdre le reste")
        XCTAssertTrue(unreadable.byOperator.isEmpty)
    }
}
