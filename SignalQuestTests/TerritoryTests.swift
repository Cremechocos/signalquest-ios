import XCTest
import MapKit
@testable import SignalQuest

/// Les territoires ont deux modes d'échec silencieux : un statut mal décodé
/// vide la carte sans erreur, et une géométrie fausse décale la grille sans que
/// rien ne le signale.
final class TerritoryTests: XCTestCase {

    private func cell(_ status: String, north: Double = 45.82, south: Double = 45.80,
                      east: Double = 4.86, west: Double = 4.84) -> TerritoryCell {
        let json = """
        {"cellKey":"grid:2290:242","status":"\(status)",
         "bounds":{"north":\(north),"south":\(south),"east":\(east),"west":\(west)},
         "pointsCount":12,"userCount":3,"trustScore":0.81,
         "lastObservedAt":"2026-07-20T10:00:00Z","mine":false}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try! decoder.decode(TerritoryCell.self, from: Data(json.utf8))
    }

    /// La zone blanche est l'état le plus intéressant du jeu — et celui qui
    /// était inatteignable avant le refactor SQL du backend.
    func testVirginIsARealStatus() {
        XCTAssertEqual(cell("virgin").status, .virgin)
        // « Zone blanche » veut dire « sans réseau » en France (SOC-39) : « Vierge », comme Android.
        XCTAssertEqual(cell("virgin").statusLabel, "Vierge")
    }

    /// Un statut inconnu ne doit PAS faire échouer le décodage : la carte
    /// entière se viderait pour un mot ajouté côté serveur.
    func testAnUnknownStatusFallsBackInsteadOfFailing() {
        XCTAssertEqual(cell("conquered_by_aliens").status, .observed)
    }

    /// Chaque statut doit se distinguer visuellement, sinon la légende ment.
    func testEveryStatusHasItsOwnFill() {
        let statuses: [TerritoryCell.Status] = [.virgin, .observed, .reliable, .complete, .stale]
        let colors = statuses.map { s -> String in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            cell(s.rawValue).fillColor.getRed(&r, green: &g, blue: &b, alpha: &a)
            return String(format: "%.3f-%.3f-%.3f-%.3f", r, g, b, a)
        }
        XCTAssertEqual(Set(colors).count, statuses.count, "Deux statuts indiscernables : \(colors)")
    }

    /// La zone blanche doit rester DISCRÈTE : elle est l'état par défaut de la
    /// carte, la peindre vivement ferait un damier illisible.
    func testVirginIsTheFaintestFill() {
        var alphas: [TerritoryCell.Status: CGFloat] = [:]
        for s in [TerritoryCell.Status.virgin, .observed, .reliable, .complete] {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            cell(s.rawValue).fillColor.getRed(&r, green: &g, blue: &b, alpha: &a)
            alphas[s] = a
        }
        XCTAssertEqual(alphas.min(by: { $0.value < $1.value })?.key, .virgin)
    }

    /// Le rectangle projeté doit couvrir la cellule, sans inversion ni
    /// dimension nulle — une grille décalée d'une cellule est invisible en
    /// relecture de code.
    func testMapRectMatchesTheBounds() {
        let rect = cell("observed").mapRect
        XCTAssertGreaterThan(rect.size.width, 0)
        XCTAssertGreaterThan(rect.size.height, 0)
        let backNW = MKMapPoint(x: rect.minX, y: rect.minY).coordinate
        let backSE = MKMapPoint(x: rect.maxX, y: rect.maxY).coordinate
        XCTAssertEqual(backNW.latitude, 45.82, accuracy: 0.0001)
        XCTAssertEqual(backNW.longitude, 4.84, accuracy: 0.0001)
        XCTAssertEqual(backSE.latitude, 45.80, accuracy: 0.0001)
        XCTAssertEqual(backSE.longitude, 4.86, accuracy: 0.0001)
    }

    /// `truncated` absent doit valoir `false` : le supposer vrai afficherait un
    /// avertissement permanent.
    func testGridDefaultsAreSafe() throws {
        let grid = try JSONDecoder().decode(TerritoryGrid.self, from: Data(#"{"cells":[]}"#.utf8))
        XCTAssertFalse(grid.truncated)
        XCTAssertEqual(grid.cellSize, 0.02)
        XCTAssertTrue(grid.cells.isEmpty)
    }

    /// Le seuil de zoom protège le serveur : au-delà, les cellules font moins
    /// d'un pixel et l'agrégation SQL travaillerait pour rien.
    @MainActor
    func testZoomThresholdIsCoarserThanACityButFinerThanACountry() {
        // ~1,2° ≈ 130 km : une agglomération tient dedans, une région non.
        let threshold = TerritoriesViewModel.maxSpanDegrees
        XCTAssertGreaterThan(threshold, 0.5)
        XCTAssertLessThan(threshold, 3.0)
    }

    /// Choix d'Alexandre du 09/12 (C-266) : la carte des carrés s'appelle « Conquête »
    /// sur les trois clients, comme le calque d'Android ; l'entrée du Profil dit
    /// « Carte de conquête », comme la Progression du Web. Plus aucun « territoire ».
    /// Un carré qui porte ta mesure est « À toi », comme sur Android (choix du même jour).
    func testTheSquaresMapIsCalledConquest() throws {
        func compiled(_ language: String) throws -> [String: String] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: "Localizable", withExtension: "strings",
                subdirectory: "\(language).lproj"))
            return try XCTUnwrap(PropertyListSerialization.propertyList(
                from: Data(contentsOf: url), options: [], format: nil) as? [String: String])
        }
        let french = try compiled("fr")
        let english = try compiled("en")
        let expected: [(String, String)] = [
            ("Conquête", "Conquest"),
            ("Carte de conquête", "Conquest map"),
            ("Carte de conquête non chargée", "Conquest map not loaded"),
            ("Impossible de charger la carte de conquête. Réessaie.", "Couldn't load the conquest map. Try again."),
            ("Zoome pour voir les carrés", "Zoom in to see the squares"),
            ("Zone trop large : certains carrés ne sont pas affichés", "Area too wide: some squares aren't shown"),
            ("Aucun carré dans cette zone", "No squares in this area"),
            ("À toi", "Yours"),
            ("Seulement les carrés à toi", "Only yours")
        ]
        for (key, value) in expected {
            XCTAssertEqual(french[key], key)
            XCTAssertEqual(english[key], value)
        }
        XCTAssertEqual(french["SQFormal|Zoome pour voir les carrés"], "Zoomez pour voir les carrés")
        XCTAssertEqual(french["SQFormal|Impossible de charger la carte de conquête. Réessaie."],
            "Impossible de charger la carte de conquête. Réessayez.")
        XCTAssertEqual(french["SQFormal|À toi"], "À vous")
        XCTAssertEqual(french["SQFormal|Seulement les carrés à toi"], "Seulement les carrés à vous")
        XCTAssertEqual(SQTerm.territories.entry.title, String(localized: "Conquête"))
        for old in ["Territoires", "Ma zone", "Mes zones", "Mes zones seulement"] {
            XCTAssertNil(french[old], old)
        }
        // « Territoire » seul reste celui des DROM (statistiques ANFR, marché affiché).
        XCTAssertEqual(french["Territoire"], "Territoire")
    }

    /// Choix d'Alexandre du 09/12 : les états d'un carré prennent les mots d'Android,
    /// accordés à « carré », au singulier sur un carré et au pluriel dans la légende ;
    /// l'anglais reprend values-en d'Android.
    func testStatesUseTheAndroidWordsAgreedWithSquare() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Localizable", withExtension: "strings",
            subdirectory: "fr.lproj"))
        let french = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: url), options: [], format: nil) as? [String: String])
        let englishURL = try XCTUnwrap(Bundle.main.url(forResource: "Localizable", withExtension: "strings",
            subdirectory: "en.lproj"))
        let english = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: englishURL), options: [], format: nil) as? [String: String])
        let states: [(String, TerritoryCell.Status, String, String, String)] = [
            ("virgin", .virgin, "Vierge", "Vierges", "Untouched"),
            ("observed", .observed, "Observé", "Observés", "Observed"),
            ("reliable", .reliable, "Fiable", "Fiables", "Reliable"),
            ("complete", .complete, "Complet", "Complets", "Complete"),
            ("stale", .stale, "Ancien", "Anciens", "Outdated")
        ]
        for (raw, status, one, many, englishWord) in states {
            let sample = cell(raw)
            XCTAssertEqual(sample.status, status)
            XCTAssertEqual(sample.statusLabel, String(localized: String.LocalizationValue(one)))
            XCTAssertEqual(sample.legendLabel, String(localized: String.LocalizationValue(many)))
            XCTAssertEqual(french[one], one)
            XCTAssertEqual(french[many], many)
            XCTAssertEqual(english[one], englishWord)
            XCTAssertEqual(english[many], englishWord)
        }
        for old in ["Zone inexplorée", "Observée", "Complète", "À rafraîchir"] {
            XCTAssertNil(french[old], old)
        }
    }
}
