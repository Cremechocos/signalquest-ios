import XCTest

/// Vérifie que les marqueurs de carte sont réellement exposés au lecteur
/// d'écran dans l'app qui tourne. Les tests unitaires valident le TEXTE des
/// descriptions ; seul un parcours réel prouve que les vues d'annotation sont
/// devenues des éléments d'accessibilité.
@MainActor
final class MapAccessibilityQATests: XCTestCase {

    func testMapMarkersAreExposedToAssistiveTechnologies() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--reset-map", "--qa-demo-friends", "--qa-demo-photos"])
        SignalQuestUITestSupport.tab(named: "Carte", in: app).tap()
        XCTAssertTrue(app.buttons["map.filters"].waitForExistence(timeout: 20))

        // Ancré sur l'identifiant du marqueur, pas sur son libellé : « Photos »
        // et « Antennes » existent aussi comme puces de filtre, donc matcher le
        // texte passerait même sans aucune annotation exposée.
        let marker = app.descendants(matching: .any)["map.marker"].firstMatch
        var found = false
        for _ in 0..<12 {
            if marker.exists { found = true; break }
            Thread.sleep(forTimeInterval: 1)
        }
        XCTAssertTrue(found, "Aucun marqueur de carte n'est exposé au lecteur d'écran")
        XCTAssertFalse(marker.label.isEmpty, "Un marqueur exposé doit porter un libellé")

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Carte — marqueurs accessibles"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Feuille Carte : les opérateurs tiennent sur une ligne à la taille par défaut, le
    /// choix est annoncé « sélectionné », et la tuile Couverture n'est proposée qu'avec
    /// un opérateur (audit de la carte du 21/11).
    func testOperatorPickerKeepsOneRowAndOffersCoverageOnlyWithAnOperator() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--reset-map"], locale: "fr")
        defer { app.terminate() }
        SignalQuestUITestSupport.tab(named: "Carte", in: app).tap()
        let pill = app.buttons["map.operator"]
        XCTAssertTrue(pill.waitForExistence(timeout: 20))
        pill.tap()
        let all = app.buttons["map.operator.option.ALL"]
        XCTAssertTrue(all.waitForExistence(timeout: 10), "Feuille Carte absente")
        all.tap()
        XCTAssertTrue(all.isSelected)

        let options = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "map.operator.option."))
            .allElementsBoundByIndex
        XCTAssertGreaterThanOrEqual(options.count, 5)
        let rows = Set(options.map { Int($0.frame.minY.rounded()) })
        XCTAssertEqual(rows.count, 1, "Opérateurs sur plusieurs lignes : \(rows.sorted())")
        XCTAssertFalse(app.buttons["map.layer.coverage"].exists, "Couverture proposée en « Tous »")

        let orange = app.buttons["map.operator.option.ORANGE"]
        orange.tap()
        XCTAssertTrue(orange.isSelected)
        XCTAssertFalse(all.isSelected)
        XCTAssertTrue(app.buttons["map.layer.coverage"].waitForExistence(timeout: 5), "Couverture absente avec un opérateur")
    }

    /// Une seule rangée au-dessus du dock (choix d'Alexandre du 29/11) : la pastille d'état,
    /// l'échelle et le recentrage côte à côte, sans bouton Carte, qui ouvrait la même feuille
    /// que la pastille ; l'échelle ouverte se pose au-dessus de la rangée.
    func testBottomControlsShareOneRowWithTheColorScale() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--reset-map"], locale: "fr")
        defer { app.terminate() }
        SignalQuestUITestSupport.tab(named: "Carte", in: app).tap()
        let pill = app.buttons["map.operator"]
        XCTAssertTrue(pill.waitForExistence(timeout: 20))
        pill.tap()
        let orange = app.buttons["map.operator.option.ORANGE"]
        XCTAssertTrue(orange.waitForExistence(timeout: 10), "Feuille Carte absente")
        orange.tap()
        let coverage = app.buttons["map.layer.coverage"]
        XCTAssertTrue(coverage.waitForExistence(timeout: 5))
        if !coverage.isSelected { coverage.tap() }
        app.buttons["map.layers.close"].tap()

        let scale = app.buttons["map.colorScale"]
        let locate = app.buttons["Recentrer sur ma position"]
        XCTAssertTrue(scale.waitForExistence(timeout: 10), "Pastille d'échelle absente avec la couverture d'Orange")
        XCTAssertTrue(locate.exists)
        XCTAssertFalse(app.buttons["map.layers"].exists, "Le bouton Carte doublait la pastille d'état")
        let rows = Set([pill, scale, locate].map { Int($0.frame.midY.rounded()) })
        XCTAssertEqual(rows.count, 1, "Contrôles du bas sur plusieurs rangées : \(rows.sorted())")

        scale.tap()
        let card = app.descendants(matching: .any)["map.colorScale.scale"]
        XCTAssertTrue(card.waitForExistence(timeout: 5), "Échelle ouverte absente")
        XCTAssertLessThanOrEqual(card.frame.maxY, pill.frame.minY, "L'échelle ouverte doit se poser au-dessus de la rangée")
        // La mention légale de Plans reste lisible : sur iPhone, elle court juste au-dessus de la rangée.
        let legal = app.links["Mentions légales"].firstMatch
        XCTAssertTrue(legal.exists, "Mention légale de Plans absente")
        XCTAssertFalse(card.frame.intersects(legal.frame), "L'échelle ouverte couvre la mention légale : \(card.frame) / \(legal.frame)")

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Carte — une rangée, échelle ouverte"
        shot.lifetime = .keepAlways
        add(shot)

        // Débits, « Débit descendant » choisi dans le menu de l'échelle : la mesure au nom le
        // plus long tient aussi sur la rangée (la pastille repliée dit « Débit ↓ »).
        pill.tap()
        XCTAssertTrue(coverage.waitForExistence(timeout: 10))
        if coverage.isSelected { coverage.tap() }
        let speedtests = app.buttons["map.layer.speedtest"]
        if !speedtests.isSelected { speedtests.tap() }
        app.buttons["map.layers.close"].tap()
        XCTAssertTrue(scale.waitForExistence(timeout: 10), "Pastille d'échelle absente avec les débits")
        if !card.exists { scale.tap() }
        let measure = app.buttons["map.colorScale.measure"]
        XCTAssertTrue(measure.waitForExistence(timeout: 5))
        measure.tap()
        // Un choix du menu porte aussi ce qu'il mesure sous son nom.
        let download = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Débit descendant")).firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 5), "Menu des mesures absent")
        download.tap()
        scale.tap()
        XCTAssertTrue(scale.label.hasSuffix("Débit descendant"), scale.label)
        let speedRows = Set([pill, scale, locate].map { Int($0.frame.midY.rounded()) })
        XCTAssertEqual(speedRows.count, 1, "« Débit descendant » fait passer la rangée sur deux lignes : \(speedRows.sorted())")

        // Les couches sont gardées d'un lancement à l'autre (--reset-map n'oublie que la
        // région et le marché) : couches remises au défaut pour les tests suivants.
        pill.tap()
        XCTAssertTrue(speedtests.waitForExistence(timeout: 10))
        if speedtests.isSelected { speedtests.tap() }
        app.buttons["map.layers.close"].tap()
    }
}
