import XCTest

/// Vérifie la réorganisation du menu Profil : chaque destination déplacée est
/// bien ATTEIGNABLE là où elle vit désormais, et n'est plus dans le Profil.
///
/// Un test de captures ne suffisait pas ici : déplacer une entrée sans casser
/// son accès est précisément ce qui peut rater en silence.
@MainActor
final class ProfileReorgQATests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    func testDrawerPencilOpensBioEditor() {
        checkProfileHeader(largeText: false)
    }

    func testDrawerPencilOpensBioEditorWithAccessibilityText() {
        checkProfileHeader(largeText: true)
    }

    private func checkProfileHeader(largeText: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication()
        let size = largeText ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"] : []
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"] + size, locale: "fr")
        defer { app.terminate() }
        let profile = SignalQuestUITestSupport.tab(named: "Profil", in: app)
        XCTAssertTrue(profile.waitForExistence(timeout: 15))
        profile.tap()

        let edit = app.buttons["profile.edit"].firstMatch
        let name = app.descendants(matching: .any)["profile.displayName"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(edit, in: app))
        snap(app, largeText ? "profil-crayon-AX" : "profil-crayon-standard")
        XCTAssertFalse(edit.frame.intersects(name.frame))
        XCTAssertEqual(edit.label, "Modifier le profil")
        XCTAssertGreaterThanOrEqual(edit.frame.width, 43.99)
        XCTAssertGreaterThanOrEqual(edit.frame.height, 43.99)

        // La bio se modifie depuis le crayon du tiroir, sans second bouton dans la liste.
        edit.tap()
        let close = app.buttons["profile.edit.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        let bio = app.descendants(matching: .any)["profile.edit.bio"].firstMatch
        XCTAssertTrue(bio.waitForExistence(timeout: 5))
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(bio, in: app))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
    }

    func testReorganisedNavigation() throws {
        let app = XCUIApplication()
        let token = ProcessInfo.processInfo.environment["SQ_AUTH_TOKEN"] ?? ""
        if token.isEmpty {
            app.launchArguments += ["--mock-auth"]
        } else {
            app.launchEnvironment["SQ_AUTH_TOKEN"] = token
        }
        app.launchArguments += ["--reset-map"]
        app.sqLaunch()
        SignalQuestUITestSupport.completeOnboardingIfNeeded(in: app)

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Refuser", "Ne pas autoriser", "Don't Allow", "Autoriser", "Allow"] {
            let button = springboard.buttons[label]
            if button.waitForExistence(timeout: 3) { button.tap(); break }
        }
        XCTAssertTrue(
            SignalQuestUITestSupport.tab(named: "Accueil", in: app).waitForExistence(timeout: 25),
            "dock absent"
        )

        // ── Profil : allégé, et la progression remontée en tuiles ────────────
        SignalQuestUITestSupport.tab(named: "Profil", in: app).tap()
        Thread.sleep(forTimeInterval: 3)
        snap(app, "reorg-01-profil")

        // Territoires a quitté les tuiles pour « Mes contributions » (Lot 4g).
        // « Ton espace » (16/12) : la progression en rangées, dans sa section.
        for row in ["Récompenses", "Classements"] {
            XCTAssertTrue(
                app.staticTexts[row].firstMatch.waitForExistence(timeout: 5),
                "« \(row) » manque à la Progression"
            )
        }
        // Réglages au pied du tiroir ; « Compte » n'apparaît que pour une mise à jour ou l'admin.
        XCTAssertTrue(app.buttons["profile.settings"].firstMatch.exists, "Réglages manque au pied du tiroir")
        for section in ["Mes relevés", "Suivis", "Antennes", "Progression"] {
            // Intertitres en capitales : comparaison sans la casse.
            let header = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", section)).firstMatch
            XCTAssertTrue(header.exists, "L'intertitre « \(section) » manque")
        }
        // Ce qui est parti ne doit plus être là : une entrée laissée en double
        // serait pire que pas de refonte du tout.
        // Confidentialité et Aide et glossaire vivent dans Réglages depuis le 16/12.
        for moved in ["Carte ANFR", "Statistiques ANFR", "Amis", "Appels", "Préférences du fil",
                      "Confidentialité", "Aide et glossaire"] {
            XCTAssertFalse(
                app.staticTexts[moved].firstMatch.exists,
                "« \(moved) » est resté dans le menu Profil"
            )
        }

        // ── Carte : les deux écrans ANFR, dans la feuille Carte ──────────────
        // (plus de bouton permanent sur la carte).
        SignalQuestUITestSupport.tab(named: "Carte", in: app).tap()
        Thread.sleep(forTimeInterval: 6)
        XCTAssertTrue(SignalQuestUITestSupport.openMapANFRMenu(in: app), "Le Registre ANFR manque dans la feuille Carte")
        let anfrStats = app.buttons["map.filters.anfr.stats"].firstMatch
        XCTAssertTrue(anfrStats.waitForExistence(timeout: 10), "Le menu ANFR ne propose pas les statistiques")
        snap(app, "reorg-02-carte-filtres-anfr")
        XCTAssertTrue(app.buttons["map.filters.anfr.map"].firstMatch.exists)
        anfrStats.tap()
        // L'écran s'ouvre à la fermeture de la feuille Carte.
        // Par l'identifiant du titre : le titre est neutre depuis les marchés (« Statistiques des antennes »).
        XCTAssertTrue(app.descendants(matching: .any)["anfr.stats.title"].firstMatch.waitForExistence(timeout: 10),
                      "Les statistiques ANFR ne se sont pas ouvertes")
        Thread.sleep(forTimeInterval: 3)
        snap(app, "reorg-03-anfr-stats")
        back(app)

        // ── Communauté : les options du fil, au bout des onglets ─────────────
        // Refonte de la navigation (16/12) : Amis et Appels sont dans l'onglet Messages, les
        // notifications sous la cloche de l'en-tête ; le menu ne garde que ce qui vaut pour le fil.
        SignalQuestUITestSupport.tab(named: "Communauté", in: app).tap()
        Thread.sleep(forTimeInterval: 4)
        XCTAssertTrue(app.buttons["header.notifications"].firstMatch.waitForExistence(timeout: 10),
                      "La cloche manque à l'en-tête de Communauté")
        // Le fil et ses options sont dans la feuille de « Pour toi ⌄ », sous le titre (16/12).
        let feedMode = app.buttons["feed.mode"].firstMatch
        XCTAssertTrue(feedMode.waitForExistence(timeout: 10), "« Pour toi ⌄ » manque sous le titre de Communauté")
        feedMode.tap()
        Thread.sleep(forTimeInterval: 1)
        snap(app, "reorg-04-communaute-fil")
        for entry in ["feed.tab.following", "feed.tab.saved", "feed.options.preferences", "feed.options.recap"] {
            XCTAssertTrue(
                app.buttons[entry].firstMatch.waitForExistence(timeout: 4),
                "« \(entry) » manque à la feuille du fil"
            )
        }
        for moved in ["Amis", "Appels"] {
            XCTAssertFalse(app.buttons[moved].firstMatch.exists, "« \(moved) » est encore dans la feuille du fil")
        }
        app.buttons["feed.choices.close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["feed.options.recap"].firstMatch.waitForNonExistence(timeout: 5),
                      "La feuille du fil ne se ferme pas")

        // ── Messages : Amis et Appels ───────────────────────────────────────
        // Dans la feuille « Toutes ⌄ » depuis la page Messages allégée (16/12).
        SignalQuestUITestSupport.openMessages(in: app)
        let mode = app.buttons["messages.mode"].firstMatch
        XCTAssertTrue(mode.waitForExistence(timeout: 10), "« Toutes ⌄ » manque à l'onglet Messages")
        mode.tap()
        let friends = app.buttons["messages.friends"].firstMatch
        XCTAssertTrue(friends.waitForExistence(timeout: 10), "« Amis » manque à la feuille de Messages")
        XCTAssertTrue(app.buttons["messages.calls"].firstMatch.exists, "« Appels » manque à l'onglet Messages")
        friends.tap()
        Thread.sleep(forTimeInterval: 4)
        snap(app, "reorg-05-amis")
    }

    private func back(_ app: XCUIApplication) {
        let button = app.navigationBars.buttons.element(boundBy: 0)
        if button.exists { button.tap() } else { app.swipeRight() }
        Thread.sleep(forTimeInterval: 2)
    }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
