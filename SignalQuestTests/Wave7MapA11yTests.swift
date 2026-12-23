import XCTest
import CoreLocation
@testable import SignalQuest

/// Vague 7 : carte, fiches d'antenne et statistiques ANFR/ISED lisibles par VoiceOver et dans la langue de l'app.
final class Wave7MapA11yTests: XCTestCase {

    private func payload(kind: MapDisplayItem.Kind, title: String = "Site 1", subtitle: String = "BOUYGUES") -> MapAnnotationPayload {
        MapAnnotationPayload(
            id: "1", kind: kind, title: title, subtitle: subtitle,
            coordinate: CLLocationCoordinate2D(latitude: 45.7, longitude: 4.8),
            metric: nil, backendId: nil, details: nil, antennaId: nil,
            clusterCount: nil, azimuths: [], showsAzimuths: false
        )
    }

    // UI-10 : le nom complet remplace la clé de l'opérateur dans la valeur lue.
    func testSpokenSubtitleReplacesRawOperatorKey() throws {
        var item = payload(kind: .antenna)
        item.spokenSubtitle = "Bouygues Telecom · 4G"
        let value = try XCTUnwrap(MapAccessibility.describe(item).value)
        XCTAssertEqual(value, "Bouygues Telecom · 4G")
        XCTAssertFalse(value.contains("BOUYGUES"))
        XCTAssertEqual(MapAccessibility.describe(payload(kind: .antenna)).value, "BOUYGUES")
    }

    // UI-17 : un incident se lit « Panne, opérateur, commune », sans identifiant ni code.
    func testIncidentSpokenLabelHasNoIdentifierNorCode() {
        let down = MapExplorerView.incidentSpokenLabel(issueType: "int", operatorName: "Free Mobile", city: "Lyon")
        XCTAssertTrue(down.hasSuffix(", Free Mobile, Lyon"), down)
        XCTAssertFalse(down.contains("INT"))
        let maintenance = MapExplorerView.incidentSpokenLabel(issueType: "maintenance", operatorName: "Free Mobile", city: "Lyon")
        let degraded = MapExplorerView.incidentSpokenLabel(issueType: "degraded", operatorName: "Free Mobile", city: "Lyon")
        XCTAssertEqual(Set([down, maintenance, degraded]).count, 3)
        let noCity = MapExplorerView.incidentSpokenLabel(issueType: "down", operatorName: "Orange", city: nil)
        XCTAssertTrue(noCity.hasSuffix(", Orange"), noCity)
    }

    func testSpokenLabelOverridesNatureAndTitle() {
        var item = payload(kind: .outage, title: "69386_001")
        item.spokenLabel = "Panne, Free Mobile, Lyon"
        let description = MapAccessibility.describe(item)
        XCTAssertEqual(description.label, "Panne, Free Mobile, Lyon")
        XCTAssertNil(description.value)
        XCTAssertNotNil(description.hint)
    }

    // FIC-9 : l'adresse quand elle est connue, sinon le numéro.
    func testAntennaPinTitleUsesAddress() {
        XCTAssertEqual(MapExplorerView.antennaPinTitle(address: " 12 rue Victor Hugo 69003 Lyon 3e ", siteId: "609748"), "12 rue Victor Hugo")
        XCTAssertEqual(MapExplorerView.antennaPinTitle(address: "10 b  r girié 69003 Lyon 3e", siteId: "609748"), "10 B rue Girié")
        XCTAssertTrue(MapExplorerView.antennaPinTitle(address: "  ", siteId: "609748").contains("609748"))
        XCTAssertTrue(MapExplorerView.antennaPinTitle(address: nil, siteId: "609748").contains("609748"))
    }

    // AN2-2 : le nom vient du code, pas du libellé français du serveur.
    func testTerritoryNameIsReadFromTheCode() {
        let province = ANFRTerritoryMetric(key: "BC", label: "libellé serveur", operatorKey: "ROGERS", band: "all", technology: "4G", operational: 1, total: 2)
        XCTAssertEqual(province.displayName(in: .ca), ISEDProvince.name("BC"))
        XCTAssertNotEqual(province.displayName(in: .ca), "libellé serveur")
        let department = ANFRTerritoryMetric(key: "973", label: "libellé serveur", operatorKey: "ORANGE", band: "all", technology: "4G", operational: 1, total: 2)
        XCTAssertEqual(department.displayName(in: .drom), DromRegion.guyane.displayName)
        XCTAssertEqual(province.displayName(in: .fr), "libellé serveur")
        let unknown = ANFRTerritoryMetric(key: "ZZ", label: "Autre", operatorKey: "X", band: "all", technology: "4G", operational: 1, total: 2)
        XCTAssertEqual(unknown.displayName(in: .ca), "Autre")
    }

    // MPB-5 : pas de décimale inutile, un seul chiffre au plus.
    func testCarrierNumbersHaveNoUselessDecimal() {
        XCTAssertEqual(AntennaRadioCarrier.number(1800.0), "1800")
        XCTAssertEqual(AntennaRadioCarrier.number(43.0), "43")
        XCTAssertFalse(AntennaRadioCarrier.number(17.5).hasSuffix("0"))
        XCTAssertEqual(AntennaRadioCarrier.number(17.54).count, AntennaRadioCarrier.number(17.5).count)
    }

    // Note neuve : le réseau d'une mesure n'est jamais le mot brut du serveur.
    func testSpeedtestNetworkNameIsNotTheRawServerWord() {
        XCTAssertEqual(MapItemSheet.speedtestNetworkName(connectionKind: "CELLULAR_4G", connectionType: "CELLULAR", networkType: "CELLULAR", marketCode: "CA"), "LTE")
        XCTAssertEqual(MapItemSheet.speedtestNetworkName(connectionKind: "CELLULAR_4G", connectionType: "CELLULAR", networkType: "CELLULAR", marketCode: "FR"), "4G")
        XCTAssertEqual(MapItemSheet.speedtestNetworkName(connectionKind: "WIFI", connectionType: "wifi", networkType: nil, marketCode: "FR"), "Wi‑Fi")
        // Le serveur a corrigé un « 4G » mal lu : il ne revient pas.
        XCTAssertEqual(MapItemSheet.speedtestNetworkName(connectionKind: "CELLULAR_5G", connectionType: "4G", networkType: "CELLULAR", marketCode: "FR"), "5G")
        XCTAssertEqual(MapItemSheet.speedtestNetworkName(connectionKind: "CELLULAR_5G_SA", connectionType: "4G", networkType: "CELLULAR", marketCode: "FR"),
                       CellularRadioTechnology.fiveGSA.displayName(in: NetworkVocabulary(marketCode: "FR")))
        let generic = MapItemSheet.speedtestNetworkName(connectionKind: nil, connectionType: "cellular", networkType: "CELLULAR", marketCode: "FR")
        XCTAssertNotNil(generic)
        XCTAssertNotEqual(generic, "CELLULAR", "Le mot brut du serveur, tout en capitales")
        XCTAssertNil(MapItemSheet.speedtestNetworkName(connectionKind: "UNKNOWN", connectionType: nil, networkType: nil, marketCode: nil))
    }
}
