import XCTest

/// Parcourt les écrans livrés récemment et dépose une capture de chacun.
///
/// Le panneau natif du simulateur est indisponible sur cette installation
/// (`SimulatorKit.framework` vit dans `SharedFrameworks/` au lieu de
/// `Developer/Library/PrivateFrameworks/`), et `simctl` ne sait pas taper.
/// XCUITest, lui, navigue ET capture : c'est le seul moyen de VOIR ces écrans
/// sans modifier l'installation Xcode.
///
/// Le parcours tourne dans les DEUX langues. La version anglaise n'est pas
/// décorative : elle est le seul contrôle qui prouve qu'une chaîne est
/// réellement traduite. Un littéral français en position de donnée (tuple,
/// `return "…"`) compile, s'affiche et reste français — rien d'autre ne le voit.
@MainActor
final class NewScreensTourQATests: XCTestCase {

    /// Libellés du parcours, par langue. Regroupés ici pour que l'ajout d'une
    /// langue soit une ligne et non une seconde copie du parcours.
    private struct Labels {
        let locale: String
        let community: String
        let profile: String
        let recap: String
        let territories: String
        let feedPreferences: String

        static let french = Labels(
            locale: "fr", community: "Communauté", profile: "Profil",
            recap: "Ma semaine",
            territories: "Carte de conquête", feedPreferences: "Préférences du fil"
        )
        static let english = Labels(
            locale: "en", community: "Community", profile: "Profile",
            recap: "My week",
            territories: "Conquest map", feedPreferences: "Feed preferences"
        )
    }

    private func capture(_ app: XCUIApplication, named name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        print("SQ_TOUR \(name)")
    }

    func testTourNewScreensInFrench() { runTour(Labels.french) }

    func testTourNewScreensInEnglish() { runTour(Labels.english) }

    private func runTour(_ labels: Labels) {
        continueAfterFailure = false
        let app = XCUIApplication()
        defer { app.terminate() }
        // La langue passe par `locale:` et NON par les `launchArguments` :
        // `sqLaunch` ajoute déjà `-AppleLanguages`, et un doublon casse
        // l'analyse du domaine d'arguments (l'app démarrait alors en anglais
        // quelle que soit la demande).
        SignalQuestUITestSupport.launch(
            app,
            arguments: ["--mock-auth", "--qa-demo-friends"],
            locale: labels.locale
        )

        let prefix = labels.locale
        _ = app.staticTexts.firstMatch.waitForExistence(timeout: 10)
        capture(app, named: "\(prefix)-00-lancement")

        // Communauté : onglets de fil et bilan hebdomadaire.
        let community = SignalQuestUITestSupport.tab(named: labels.community, in: app)
        XCTAssertTrue(
            community.waitForExistence(timeout: 20),
            "Onglet « \(labels.community) » introuvable en \(labels.locale)"
        )
        community.tap()
        _ = app.staticTexts.firstMatch.waitForExistence(timeout: 6)
        capture(app, named: "\(prefix)-communaute-onglets")

        // Bilan et préférences sont dans la feuille du fil, sous le titre.
        func openFeedOption(_ identifier: String, title: String) {
            let mode = app.buttons["feed.mode"].firstMatch
            XCTAssertTrue(mode.waitForExistence(timeout: 6))
            mode.tap()
            let option = app.buttons[identifier].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 6))
            XCTAssertTrue(option.label.contains(title), option.label)
            XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(option, in: app))
            option.tap()
        }

        openFeedOption("feed.options.recap", title: labels.recap)
        let close = app.buttons["weeklyRecap.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        capture(app, named: "\(prefix)-bilan-hebdo")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))

        // La carte de conquête se trouve dans la section Progression du tiroir.
        let profile = SignalQuestUITestSupport.tab(named: labels.profile, in: app)
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        profile.tap()
        let territories = app.buttons["profile.menu.territories"].firstMatch
        let footer = app.buttons["profile.settings"].firstMatch
        XCTAssertTrue(footer.waitForExistence(timeout: 6))
        XCTAssertTrue(territories.waitForExistence(timeout: 6))
        XCTAssertTrue(territories.label.contains(labels.territories), territories.label)
        // Sur petit écran, le pied fixe peut masquer le centre d’une ligne.
        for _ in 0..<6 {
            if territories.isHittable && territories.frame.maxY < footer.frame.minY { break }
            let point = footer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            point.withOffset(CGVector(dx: 0, dy: -60)).press(
                forDuration: 0.05, thenDragTo: point.withOffset(CGVector(dx: 0, dy: -350))
            )
        }
        XCTAssertTrue(territories.isHittable)
        territories.tap()
        let back = app.buttons["territories.back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        capture(app, named: "\(prefix)-territoires")
        back.tap()
        XCTAssertTrue(footer.waitForExistence(timeout: 6))

        let communityTab = SignalQuestUITestSupport.tab(named: labels.community, in: app)
        XCTAssertTrue(communityTab.waitForExistence(timeout: 10))
        communityTab.tap()
        openFeedOption("feed.options.preferences", title: labels.feedPreferences)
        XCTAssertTrue(app.buttons["feedPrefs.back"].firstMatch.waitForExistence(timeout: 8))
        capture(app, named: "\(prefix)-preferences-fil")
    }
}
