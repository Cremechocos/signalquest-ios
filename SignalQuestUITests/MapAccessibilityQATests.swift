import XCTest

/// Vérifie que les marqueurs de carte sont réellement exposés au lecteur
/// d'écran dans l'app qui tourne. Les tests unitaires valident le TEXTE des
/// descriptions ; seul un parcours réel prouve que les vues d'annotation sont
/// devenues des éléments d'accessibilité.
@MainActor
final class MapAccessibilityQATests: XCTestCase {

    private func openMap(in app: XCUIApplication) {
        let tab = SignalQuestUITestSupport.tab(named: "Carte", in: app)
        XCTAssertTrue(tab.waitForExistence(timeout: 15), "L’onglet Carte doit être visible avant le toucher")
        tab.tap()
    }

    func testMapMarkersAreExposedToAssistiveTechnologies() {
        let app = XCUIApplication()
        // La démo Amis injecte déjà les photos. Activer les deux scénarios
        // réécrit la sélection de couches pendant le cadrage de Grenoble.
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--reset-map", "--qa-demo-friends"])
        defer { app.terminate() }
        openMap(in: app)
        XCTAssertTrue(app.buttons["map.filters"].waitForExistence(timeout: 20))

        // Ancré sur l'identifiant du marqueur, pas sur son libellé : « Photos »
        // et « Antennes » existent aussi comme puces de filtre, donc matcher le
        // texte passerait même sans aucune annotation exposée.
        let marker = app.descendants(matching: .any)["map.marker"].firstMatch
        let ready = NSPredicate { _, _ in marker.exists && !marker.label.isEmpty }
        let exposed = XCTNSPredicateExpectation(predicate: ready, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [exposed], timeout: 12), .completed,
                       "Aucun marqueur doté d’un libellé n’est exposé au lecteur d’écran")

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Carte — marqueurs accessibles"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Feuille Carte (maquette v2 du 16/12) : le réseau se choisit sur sa page, le choix est
    /// annoncé « sélectionné », et la couverture n'est proposée qu'avec un opérateur (audit du 21/11).
    func testNetworkPageOffersCoverageOnlyWithAnOperator() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--reset-map"], locale: "fr")
        defer { app.terminate() }
        openMap(in: app)
        let layers = app.buttons["map.layers"]
        XCTAssertTrue(layers.waitForExistence(timeout: 20))
        layers.tap()
        guard SignalQuestUITestSupport.selectFranceInLayers(in: app) else {
            return XCTFail("Marché français indisponible")
        }
        let network = app.buttons["map.layers.network"]
        XCTAssertTrue(network.waitForExistence(timeout: 10), "Feuille Carte absente")
        network.tap()
        let all = app.buttons["map.operator.option.ALL"]
        XCTAssertTrue(all.waitForExistence(timeout: 10), "Page Réseau absente")
        all.tap()
        XCTAssertTrue(all.isSelected)
        let options = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "map.operator.option."))
        XCTAssertGreaterThanOrEqual(options.count, 5)
        app.buttons["map.layers.network.back"].tap()
        XCTAssertTrue(network.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["map.layer.coverage"].exists, "Couverture proposée en « Tous »")

        network.tap()
        let orange = app.buttons["map.operator.option.ORANGE"]
        XCTAssertTrue(orange.waitForExistence(timeout: 10))
        orange.tap()
        XCTAssertTrue(orange.isSelected)
        XCTAssertFalse(all.isSelected)
        app.buttons["map.layers.network.back"].tap()
        XCTAssertTrue(app.buttons["map.layer.coverage"].waitForExistence(timeout: 5), "Couverture absente avec un opérateur")
    }

    /// Piste A (validée par Alexandre le 30/11, comme Android c79ddcab3) : une capsule Réseau ·
    /// Échelle · Calques et Ma position sur une seule rangée ; le menu Réseau change l'opérateur ;
    /// l'échelle ouverte se pose au-dessus de la rangée sans couvrir la mention légale de Plans.
    func testBottomControlsShareOneRowWithTheColorScale() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--reset-map"], locale: "fr")
        defer { app.terminate() }
        openMap(in: app)
        let network = app.buttons["map.operator"]
        let layers = app.buttons["map.layers"]
        XCTAssertTrue(network.waitForExistence(timeout: 20))
        XCTAssertTrue(layers.exists, "Case Calques absente")

        layers.tap()
        guard SignalQuestUITestSupport.selectFranceInLayers(in: app) else {
            return XCTFail("Marché français indisponible")
        }
        app.buttons["map.layers.close"].tap()

        // Le menu Réseau : les opérateurs, celui choisi s'applique tout de suite. Les boutons d'un
        // Menu SwiftUI ne portent pas leur identifiant : on les trouve par leur libellé.
        network.tap()
        let orangeInMenu = app.buttons.matching(NSPredicate(format: "label == %@", "Orange")).firstMatch
        XCTAssertTrue(orangeInMenu.waitForExistence(timeout: 10), "Menu Réseau absent")
        orangeInMenu.tap()
        let named = NSPredicate { _, _ in (network.value as? String)?.hasPrefix("Orange") == true }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: named, object: nil)], timeout: 10), .completed,
                       "Réseau affiché : \(network.value as? String ?? "")")

        // Calques ouvre la feuille Carte : la couverture allume la case Échelle.
        layers.tap()
        let coverage = app.buttons["map.layer.coverage"]
        XCTAssertTrue(coverage.waitForExistence(timeout: 10), "Feuille Carte absente")
        if !coverage.isSelected { coverage.tap() }
        app.buttons["map.layers.close"].tap()

        let scale = app.buttons["map.colorScale"]
        let locate = app.buttons["Recentrer sur ma position"]
        XCTAssertTrue(scale.waitForExistence(timeout: 10), "Case Échelle absente avec la couverture d'Orange")
        XCTAssertTrue(locate.exists)
        let rows = Set([network, scale, layers, locate].map { Int($0.frame.midY.rounded()) })
        XCTAssertEqual(rows.count, 1, "Contrôles du bas sur plusieurs rangées : \(rows.sorted())")
        XCTAssertLessThan(network.frame.maxX, scale.frame.minX + 1)
        XCTAssertLessThan(scale.frame.maxX, layers.frame.minX + 1)
        XCTAssertLessThan(layers.frame.maxX, locate.frame.minX)

        scale.tap()
        let card = app.descendants(matching: .any)["map.colorScale.scale"]
        XCTAssertTrue(card.waitForExistence(timeout: 5), "Échelle ouverte absente")
        XCTAssertLessThanOrEqual(card.frame.maxY, scale.frame.minY, "L'échelle ouverte doit se poser au-dessus de la rangée")
        // La mention légale de Plans reste lisible : sur iPhone, elle court juste au-dessus de la rangée.
        let legal = app.links["Mentions légales"].firstMatch
        XCTAssertTrue(legal.exists, "Mention légale de Plans absente")
        XCTAssertFalse(card.frame.intersects(legal.frame), "L'échelle ouverte couvre la mention légale : \(card.frame) / \(legal.frame)")

        XCTAssertFalse(scale.frame.intersects(legal.frame), "La pastille de mesure recouvre les mentions de Plans")
        XCTAssertGreaterThanOrEqual(scale.frame.height, 44)
        XCTAssertGreaterThanOrEqual(scale.frame.width, 44)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Carte — piste A, échelle ouverte"
        shot.lifetime = .keepAlways
        add(shot)

        // Débits, « Débit descendant » choisi dans le menu de l'échelle : la case dit « DL » et la
        // rangée tient toujours sur une ligne.
        layers.tap()
        XCTAssertTrue(coverage.waitForExistence(timeout: 10))
        if coverage.isSelected { coverage.tap() }
        let speedtests = app.buttons["map.layer.speedtest"]
        if !speedtests.isSelected { speedtests.tap() }
        app.buttons["map.layers.close"].tap()
        XCTAssertTrue(scale.waitForExistence(timeout: 10), "Case Échelle absente avec les débits")
        if !card.exists { scale.tap() }
        let measure = app.buttons["map.colorScale.measure"]
        XCTAssertTrue(measure.waitForExistence(timeout: 5))
        measure.tap()
        let download = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Débit descendant")).firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 5), "Menu des mesures absent")
        download.tap()
        scale.tap()
        XCTAssertTrue(scale.label.hasSuffix("Débit descendant"), scale.label)
        let speedRows = Set([network, scale, layers, locate].map { Int($0.frame.midY.rounded()) })
        XCTAssertEqual(speedRows.count, 1, "Les débits font passer la rangée sur deux lignes : \(speedRows.sorted())")

        // Les couches sont gardées d'un lancement à l'autre (--reset-map n'oublie que la
        // région et le marché) : couches remises au défaut pour les tests suivants.
        layers.tap()
        XCTAssertTrue(speedtests.waitForExistence(timeout: 10))
        if speedtests.isSelected { speedtests.tap() }
        app.buttons["map.layers.close"].tap()
    }
}
