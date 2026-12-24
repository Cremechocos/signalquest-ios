import XCTest

/// TRX-11 (restes du plan 2) : pastilles de filtre faites main remplacées par
/// `SQChip` — filtres de l'écran ANFR, portée « Amis » des Classements,
/// coloration de « Mes mesures ». Même rendu, cible de 44 pt, état
/// sélectionné annoncé, liseré OLED, libellés traduits.
@MainActor
final class FilterChipsQATests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testFilterChipsFrench() { run(locale: "fr") }

    func testFilterChipsEnglish() { run(locale: "en") }

    private func run(locale: String) {
        let fr = locale == "fr"

        // Écran ANFR, par la feuille Carte : le chemin de l'utilisateur.
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--reset-map"], locale: locale)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Refuser", "Ne pas autoriser", "Don't Allow", "Autoriser", "Allow"] {
            let button = springboard.buttons[label]
            if button.waitForExistence(timeout: 3) { button.tap(); break }
        }
        let map = SignalQuestUITestSupport.tab(named: fr ? "Carte" : "Map", in: app)
        XCTAssertTrue(map.waitForExistence(timeout: 25), "Onglet Carte absent en \(locale)")
        map.tap()
        XCTAssertTrue(SignalQuestUITestSupport.openMapANFRMenu(in: app), "Registre ANFR absent de la feuille Carte")
        let anfrStats = app.buttons["map.filters.anfr.stats"].firstMatch
        XCTAssertTrue(anfrStats.waitForExistence(timeout: 10), "Entrée des statistiques ANFR absente")
        anfrStats.tap()
        // Les bandes sont rangées dans la feuille « Filtres » de l'écran.
        let anfrFilters = app.buttons["anfr.stats.filters"].firstMatch
        XCTAssertTrue(anfrFilters.waitForExistence(timeout: 25), "Bouton Filtres des statistiques absent en \(locale)")
        anfrFilters.tap()
        let band = app.buttons[fr ? "5G 3,5 GHz" : "5G 3.5 GHz"]
        XCTAssertTrue(band.waitForExistence(timeout: 10), "Filtre 5G 3,5 GHz absent en \(locale)")
        assertChip(band)
        band.tap()
        XCTAssertTrue(band.isSelected, "Le filtre choisi est annoncé comme sélectionné")
        capture(app, "\(locale)-anfr-filtres")
        app.buttons["anfr.stats.filters.close"].firstMatch.tap()
        back(app, fr: fr)

        // Classements : portée « Mes amis », dans la feuille « Afficher ».
        let profile = SignalQuestUITestSupport.tab(named: fr ? "Profil" : "Profile", in: app)
        XCTAssertTrue(profile.waitForExistence(timeout: 25), "Onglet Profil absent en \(locale)")
        profile.tap()
        let tile = app.buttons["profile.progression.tile.Classements"]
        XCTAssertTrue(tile.waitForExistence(timeout: 15), "Tuile Classements absente")
        tile.tap()
        let filters = app.buttons["leaderboards.filters"]
        XCTAssertTrue(filters.waitForExistence(timeout: 15), "Bouton des réglages absent en \(locale)")
        assertChip(filters)
        filters.tap()
        let friends = app.buttons["leaderboards.filters.scope.friends"]
        XCTAssertTrue(friends.waitForExistence(timeout: 10), "Choix Mes amis absent en \(locale)")
        XCTAssertEqual(friends.label, fr ? "Mes amis" : "My friends")
        assertChip(friends)
        friends.tap()
        XCTAssertTrue(friends.isSelected, "Le choix Mes amis est annoncé comme sélectionné")
        capture(app, "\(locale)-classements")
        app.buttons["leaderboards.filters.close"].tap()
        back(app, fr: fr)

        // Mes mesures : coloration, affichée seulement s'il y a des points.
        let row = app.staticTexts[fr ? "Mes mesures" : "My measurements"].firstMatch
        if row.waitForExistence(timeout: 10), SignalQuestUITestSupport.scrollToHittable(row, in: app) {
            row.tap()
            // Refonte Halo : la coloration se règle dans la feuille « Afficher ».
            let display = app.buttons["measurements.display"]
            if display.waitForExistence(timeout: 12) {
                display.tap()
                let signal = app.buttons["Signal"]
                XCTAssertTrue(signal.waitForExistence(timeout: 5))
                assertChip(signal)
                assertChip(app.buttons[fr ? "Génération" : "Generation"])
                app.buttons["measurements.display.close"].tap()
            } else {
                print("SQ_CHIPS Mes mesures : pas de points en démo, réglage non affiché")
            }
            capture(app, "\(locale)-mes-mesures")
        }
    }

    /// Les Classements ont leur propre bouton « Retour » ; ailleurs, la barre
    /// de navigation système.
    private func back(_ app: XCUIApplication, fr: Bool) {
        let custom = app.buttons[fr ? "Retour" : "Back"].firstMatch
        if custom.exists { custom.tap(); return }
        let system = app.navigationBars.buttons.element(boundBy: 0)
        if system.exists { system.tap() } else { app.swipeRight() }
    }

    private func assertChip(_ chip: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(chip.exists, "Pastille absente", file: file, line: line)
        XCTAssertTrue(chip.isHittable, "Pastille « \(chip.label) » non touchable", file: file, line: line)
        XCTAssertGreaterThanOrEqual(chip.frame.height, 44, "Cible de 44 pt pour « \(chip.label) »", file: file, line: line)
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
