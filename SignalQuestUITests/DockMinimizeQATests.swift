import XCTest

/// Vérifie que le dock SignalQuest (piste E) suit le défilement : scroll vers le
/// bas → le dock descend hors de l'écran ; remontée → il revient. Captures
/// attachées à chaque étape. Le dock est le chemin par défaut sur toutes les
/// versions (`SQFeatures.signalQuestDockEverywhere`) ; `--qa-legacy-dock` le force
/// si le drapeau est refermé.
/// Auth : token réel via `SQ_AUTH_TOKEN` si fourni, sinon mode démo.
@MainActor
final class DockMinimizeQATests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testDockMinimizesOnScrollThenExpands() throws {
        let app = XCUIApplication()
        let token = ProcessInfo.processInfo.environment["SQ_AUTH_TOKEN"] ?? ""
        if token.isEmpty {
            app.launchArguments += ["--mock-auth"]
        } else {
            app.launchEnvironment["SQ_AUTH_TOKEN"] = token
        }
        app.launchArguments += ["--qa-legacy-dock"]
        app.sqLaunch()
        SignalQuestUITestSupport.completeOnboardingIfNeeded(in: app)

        // Ferme les dialogues système résiduels (notifications, « Open in
        // SignalQuest? » laissé par un simctl openurl) — SpringBoard.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Refuser", "Ne pas autoriser", "Don't Allow", "Autoriser", "Allow"] {
            let b = springboard.buttons[label]
            if b.waitForExistence(timeout: 3) { b.tap(); break }
        }
        for label in ["Annuler", "Cancel"] {
            let b = springboard.buttons[label]
            if b.waitForExistence(timeout: 2) { b.tap(); break }
        }

        // Onglet Communauté : le feed est assez long pour rester scrollé
        // (l'Accueil est trop court : le rebond ramène l'offset près du haut,
        // ce qui redéploie aussitôt le dock — comportement voulu).
        let communaute = SignalQuestUITestSupport.tab(named: "Communauté", in: app)
        XCTAssertTrue(communaute.waitForExistence(timeout: 25), "dock absent")
        communaute.tap()
        Thread.sleep(forTimeInterval: 5)
        snap(app, "dock-01-deploye")

        // Le dock descend avec le contenu : le signe observable est le haut de la
        // barre, qui passe sous le bas de l'écran une fois masquée.
        let dock = app.descendants(matching: .any)["main.navigation"]
        XCTAssertTrue(dock.waitForExistence(timeout: 5), "dock absent")
        let deployedTop = dock.frame.minY

        // Scroll vers le bas → dock masqué (calé au relâché).
        app.swipeUp()
        XCTAssertTrue(waitForTop(of: dock, { $0 > deployedTop + 60 }), "dock non masqué après un scroll vers le bas")
        snap(app, "dock-02-masque")

        // Remontée → le dock revient seul.
        app.swipeDown()
        XCTAssertTrue(waitForTop(of: dock, { $0 <= deployedTop + 1 }), "dock non revenu après remontée")
        snap(app, "dock-03-revenu")

        // Carte : dock verre au-dessus des tuiles (vérif matériau Liquid Glass).
        SignalQuestUITestSupport.tab(named: "Carte", in: app).tap()
        Thread.sleep(forTimeInterval: 9)
        snap(app, "dock-05-carte-verre")
    }

    /// Le crayon « Créer une publication » de Communauté se pose au-dessus du dock ET de son
    /// fondu (remarque d'Alexandre du 16/12) : il se calait à 12 pt du bas de l'écran, derrière
    /// le dock, dont la réserve n'atteint pas ce calque.
    func testCommunityComposeButtonSitsAboveTheDock() throws {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--qa-legacy-dock", "--qa-tab-community"],
                                        locale: "fr")
        defer { app.terminate() }

        let compose = app.buttons["community.header.action.publish"].firstMatch
        let dock = app.descendants(matching: .any)["main.navigation"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 20), "Crayon absent du fil")
        XCTAssertTrue(dock.exists, "Dock absent")
        snap(app, "dock-crayon")
        // Le cadre du dock commence en haut de son fondu : le crayon doit rester au-dessus.
        XCTAssertLessThanOrEqual(compose.frame.maxY, dock.frame.minY + 1,
                                 "Crayon sous le dock : \(compose.frame) / dock \(dock.frame)")
        XCTAssertTrue(compose.isHittable, "Crayon hors d'atteinte")
        compose.tap()
        let close = app.buttons["composer.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 10), "Le crayon n'ouvre pas le compositeur")
        close.tap()
    }

    /// Glissé d'un onglet à son VOISIN puis relâché (vidéo d'Alexandre du 15/12) :
    /// l'onglet sous le doigt est choisi. Le bouton du premier toucher validait
    /// aussi son tap, ce qui ramenait l'onglet de départ.
    func testScrubToTheNeighbourTabSelectsIt() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--mock-auth", "--qa-legacy-dock"]
        app.sqLaunch()
        SignalQuestUITestSupport.completeOnboardingIfNeeded(in: app)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Refuser", "Ne pas autoriser", "Don't Allow", "Autoriser", "Allow"] {
            let b = springboard.buttons[label]
            if b.waitForExistence(timeout: 3) { b.tap(); break }
        }
        let accueil = SignalQuestUITestSupport.tab(named: "Accueil", in: app)
        let carte = SignalQuestUITestSupport.tab(named: "Carte", in: app)
        let tester = SignalQuestUITestSupport.tab(named: "Tester", in: app)
        XCTAssertTrue(accueil.waitForExistence(timeout: 25), "dock absent")
        Thread.sleep(forTimeInterval: 2)

        accueil.press(forDuration: 0.15, thenDragTo: carte)
        XCTAssertTrue(waitForSelected(carte), "Glissé Accueil → Carte : Carte doit être choisie")
        XCTAssertFalse(accueil.isSelected)
        snap(app, "dock-glisse-01-carte")

        carte.press(forDuration: 0.15, thenDragTo: tester)
        XCTAssertTrue(waitForSelected(tester), "Glissé Carte → Tester : Tester doit être choisi")
        XCTAssertFalse(carte.isSelected)
        snap(app, "dock-glisse-02-tester")
    }

    /// Attend (3 s au plus) que l'onglet soit marqué choisi, puis vérifie qu'il le reste.
    private func waitForSelected(_ tab: XCUIElement) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, !tab.isSelected { Thread.sleep(forTimeInterval: 0.2) }
        Thread.sleep(forTimeInterval: 1)
        return tab.isSelected
    }

    /// Attend (4 s au plus) que le haut de l'élément vérifie la condition : le
    /// calage est animé.
    private func waitForTop(of element: XCUIElement, _ condition: (CGFloat) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(4)
        repeat {
            if condition(element.frame.minY) { return true }
            Thread.sleep(forTimeInterval: 0.2)
        } while Date() < deadline
        return condition(element.frame.minY)
    }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
