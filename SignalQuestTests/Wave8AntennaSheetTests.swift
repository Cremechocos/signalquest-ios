import XCTest
@testable import SignalQuest

/// Fiche antenne (vague 8) : adresse lisible, azimuts sans « 360° », photo en tête, commune d'un
/// site prévu, ligne « Discussion ». Règles pures, sans écran ni réseau.
final class Wave8AntennaSheetTests: XCTestCase {

    // MARK: Adresse lisible

    func testAnfrAddressBecomesReadable() {
        let parts = AntennaAddress.parse("10 b  r girié 69003 Lyon 3e")
        XCTAssertEqual(parts?.street, "10 B rue Girié")
        XCTAssertEqual(parts?.locality, "69003 Lyon 3e")
        XCTAssertEqual(parts?.title, "10 B rue Girié")
    }

    func testAbbreviationsAreExpandedAtTheStartOfTheStreetOnly() {
        let cases: [(String, String)] = [
            ("12 av du général de gaulle", "12 avenue du Général de Gaulle"),
            ("4 bd voltaire", "4 boulevard Voltaire"),
            ("2 imp des lilas", "2 impasse des Lilas"),
            ("7 pl de la mairie", "7 place de la Mairie"),
            ("1 rte de lyon", "1 route de Lyon"),
            ("3 chem des vignes", "3 chemin des Vignes"),
            ("3 bis all des tilleuls", "3 bis allée des Tilleuls"),
            ("r girié", "Rue Girié"),
            ("10 r. de la république", "10 rue de la République"),
        ]
        for (raw, expected) in cases {
            XCTAssertEqual(ANFRText.street(raw), expected, raw)
        }
        // Un « r » ou un « all » qui n'est pas en tête de voie reste tel quel.
        XCTAssertEqual(ANFRText.street("lieu dit r"), "Lieu Dit R")
    }

    func testUppercaseServedTextIsRecased() {
        XCTAssertEqual(ANFRText.street("10 B R GIRIE"), "10 B rue Girie")
        XCTAssertEqual(ANFRText.street("ZI DES PLANTES"), "ZI des Plantes")
        XCTAssertEqual(ANFRText.street("RUE D'ESTIENNE D'ORVES"), "Rue d’Estienne d’Orves")
        let place = AntennaAddress.make(street: "5 R DES FLEURS", postalCode: "13100", commune: "AIX-EN-PROVENCE")
        XCTAssertEqual(place?.locality, "13100 Aix-en-Provence")
    }

    func testMixedCaseTextIsLeftAsServedWithSingleSpaces() {
        XCTAssertEqual(ANFRText.street("Rue  Pierre   Baizet"), "Rue Pierre Baizet")
        XCTAssertEqual(ANFRText.street("Chemin du Vieux Crepieux"), "Chemin du Vieux Crepieux")
    }

    /// Formes relevées sur la carte de Lyon le 23/12.
    func testServedFormsSeenOnTheMap() {
        let cases: [(String, String)] = [
            ("190 Av St Exupery, 69500", "190 avenue St Exupery, 69500"),
            ("16 Che de St Gobain, 69190", "16 chemin de St Gobain, 69190"),
            ("9 r Pierre Bourgeois, 69300", "9 rue Pierre Bourgeois, 69300"),
            ("10 R. Girié", "10 rue Girié"),
            ("30-32 rue Sylvain SIMONDAN, 69009", "30-32 rue Sylvain Simondan, 69009"),
            ("10 r montée nicolas de lange, 69005, Lyon 5e", "10 montée Nicolas de Lange, 69005 Lyon 5e"),
            ("45, rue de Gerland, 69007 Lyon", "45 rue de Gerland, 69007 Lyon"),
            ("Site SNCF Perrache, 69002", "Site SNCF Perrache, 69002"),
        ]
        for (raw, expected) in cases { XCTAssertEqual(AntennaAddress.readable(raw), expected, raw) }
        XCTAssertNil(AntennaAddress.readable("  "))
        XCTAssertEqual(AntennaAddress.readable("AV DIAGONAL 123, 08019 BARCELONA", market: "ES"), "AV DIAGONAL 123, 08019 BARCELONA")
    }

    func testMixedCaseAddressKeepsItsParts() {
        XCTAssertEqual(AntennaAddress.parse("Rue Pierre Baizet 69009 Lyon 9e")?.oneLine, "Rue Pierre Baizet, 69009 Lyon 9e")
    }

    func testAddressWithoutPostalCodeIsAllStreetAndNothingIsInvented() {
        XCTAssertNil(AntennaAddress.parse("   "))
        XCTAssertNil(AntennaAddress.parse(nil))
        XCTAssertNil(AntennaAddress.make(street: " ", postalCode: nil, commune: ""))
        let street = AntennaAddress.parse("5 imp")
        XCTAssertEqual(street?.street, "5 Imp")
        XCTAssertNil(street?.locality)
        let localityOnly = AntennaAddress.parse("69003 Lyon 3e")
        XCTAssertNil(localityOnly?.street)
        XCTAssertEqual(localityOnly?.title, "69003 Lyon 3e")
    }

    // MARK: Azimuts (FIC-6)

    func testAzimuthNeverReadsThreeHundredSixty() {
        XCTAssertEqual(AntennaAzimuth.degrees(359.6), 0)
        XCTAssertEqual(AntennaAzimuth.degrees(360), 0)
        XCTAssertEqual(AntennaAzimuth.degrees(359.4), 359)
        XCTAssertEqual(AntennaAzimuth.degrees(-0.6), 359)
        XCTAssertEqual(AntennaAzimuth.degrees(0.4), 0)
        XCTAssertEqual(AntennaAzimuth.degrees(90), 90)
        XCTAssertEqual(AntennaAzimuth.degrees(.nan), 0)
    }

    // MARK: Photo en tête

    private func photos(_ json: String) throws -> [AntennaPhotoSummary] {
        try JSONDecoder.signalQuest.decode([AntennaPhotoSummary].self, from: Data(json.utf8))
    }

    func testHeroPhotoIsTheFirstUsableOneAndPrefersTheFullImage() throws {
        let list = try photos("""
        [{"id":"a"},
         {"id":"b","thumbnailUrl":"https://img.example/b-thumb.jpg"},
         {"id":"c","imageUrl":"https://img.example/c.jpg","thumbnailUrl":"https://img.example/c-thumb.jpg"}]
        """)
        // La première sans adresse d'image est passée ; la vignette sert à défaut de l'image.
        XCTAssertEqual(AntennaHeroPhoto.url(in: list)?.absoluteString, "https://img.example/b-thumb.jpg")
        XCTAssertEqual(AntennaHeroPhoto.url(in: Array(list.suffix(1)))?.absoluteString, "https://img.example/c.jpg")
    }

    func testNoHeroPhotoWithoutAnyImageAddress() throws {
        XCTAssertNil(AntennaHeroPhoto.url(in: []))
        XCTAssertNil(AntennaHeroPhoto.url(in: try photos(#"[{"id":"a"},{"id":"b"}]"#)))
    }

    // MARK: Commune d'un site prévu (FIC-4)

    func testPlannedCommuneKeepsSmallWordsLowercase() {
        XCTAssertEqual(PlannedDetailSheet.communeName("AIX-EN-PROVENCE"), "Aix-en-Provence")
        XCTAssertEqual(PlannedDetailSheet.communeName("Aix-en-Provence"), "Aix-en-Provence")
        XCTAssertEqual(PlannedDetailSheet.communeName(" SAINT-ETIENNE-DU-ROUVRAY "), "Saint-Etienne-du-Rouvray")
        XCTAssertNil(PlannedDetailSheet.communeName(nil))
        XCTAssertNil(PlannedDetailSheet.communeName("  "))
    }

    // MARK: Ligne « Discussion »

    func testDiscussionRowNeverTurnsAFailedReadIntoZero() {
        // Compteur inconnu (lecture en échec ou pas encore faite) : aucun texte, donc pas de « 0 ».
        XCTAssertNil(AntennaLinksCard.countText(nil))
        let none = AntennaLinksCard.countText(0)
        let one = AntennaLinksCard.countText(1)
        let many = AntennaLinksCard.countText(12)
        XCTAssertNotNil(none)
        XCTAssertTrue(one?.contains("1") == true)
        XCTAssertTrue(many?.contains("12") == true)
        XCTAssertEqual(Set([none, one, many].compactMap { $0 }).count, 3)
    }

    // MARK: Règles de voie selon le marché

    func testStreetRulesAreFrenchOnlyForAnfrMarkets() {
        for market in ["FR", "fr", "GP", "RE", "YT", ""] {
            XCTAssertTrue(AntennaAddress.usesFrenchStreetRules(market: market), market)
        }
        for market in ["ES", "PT", "BE", "CH", "CA"] {
            XCTAssertFalse(AntennaAddress.usesFrenchStreetRules(market: market), market)
        }
    }

    func testForeignAddressIsNeverExpandedNorRecased() {
        XCTAssertEqual(ANFRText.street("AV  DIAGONAL 123", french: false), "AV DIAGONAL 123")
        XCTAssertEqual(ANFRText.street("AV DIAGONAL 123"), "Avenue Diagonal 123")
        let parts = AntennaAddress.parse("AV DIAGONAL 123 08019 BARCELONA", french: false)
        XCTAssertEqual(parts?.street, "AV DIAGONAL 123")
        XCTAssertEqual(parts?.locality, "08019 BARCELONA")
    }

    func testTrailingCommaBeforeThePostalCodeIsDropped() {
        let parts = AntennaAddress.parse("Calle Mayor 5, 28013 Madrid", french: false)
        XCTAssertEqual(parts?.street, "Calle Mayor 5")
        XCTAssertEqual(parts?.oneLine, "Calle Mayor 5, 28013 Madrid")
        XCTAssertEqual(AntennaAddress.parse("Rue Pierre Baizet, 69009 Lyon 9e")?.street, "Rue Pierre Baizet")
    }

    // MARK: Azimut sans « 360° »

    func testSectorTitleNeverReads360() {
        let sector = AntennaRadioIdentifiersView.RadioSector(id: 1, azimuth: 359.6, pcis: [], cells: [])
        XCTAssertFalse(sector.title.contains("360"))
        XCTAssertTrue(sector.title.contains("0°"))
        XCTAssertEqual(AntennaAzimuth.degrees(359.6), 0)
    }

    // MARK: Commune CarPlay

    @MainActor
    func testCarPlayCommuneKeepsSmallWordsLowercase() {
        XCTAssertEqual(CarPlayDetailTemplateBuilder.communeLabel("AIX-EN-PROVENCE"), "Aix-en-Provence")
    }

    /// La barre du haut ne se condense qu'après un vrai défilement : au repos, un titre d'une ligne
    /// finit plus haut qu'elle, et la fiche s'ouvrait avec son titre caché (retour du 25/12).
    @MainActor
    func testTheBarCondensesOnlyOnceTheTitleHasScrolledUnderIt() {
        let bar = SQPageBarState()
        bar.update(barBottom: 62)
        func title(top: CGFloat, height: CGFloat) -> CGFloat {
            AntennaDetailHeaderSpace.titleBottom(CGRect(x: 0, y: top, width: 200, height: height))
        }
        bar.update(titleBottom: title(top: 16, height: 40))
        XCTAssertFalse(bar.titleIsUnderBar, "Fiche ouverte, rien n'a défilé")
        bar.update(titleBottom: title(top: 0, height: 0))
        XCTAssertFalse(bar.titleIsUnderBar, "Première mesure, avant la mise en page")
        bar.update(titleBottom: title(top: -10, height: 90))
        XCTAssertFalse(bar.titleIsUnderBar, "Un titre de deux lignes dépasse encore de la barre")
        bar.update(titleBottom: title(top: -40, height: 90))
        XCTAssertTrue(bar.titleIsUnderBar)
        bar.update(titleBottom: title(top: 16, height: 40))
        XCTAssertFalse(bar.titleIsUnderBar, "Revenu en haut")
    }
}
