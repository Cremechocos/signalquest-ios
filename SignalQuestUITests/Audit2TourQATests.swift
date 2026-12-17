import XCTest

/// Tour visuel de l'audit 2 : photographie les écrans accessibles en mode démo
/// (`--mock-auth --qa-demo-friends`), sans compte ni réseau réel.
///
/// L'apparence (clair/sombre) et la taille du texte se règlent sur le
/// simulateur (`simctl ui … appearance|content_size`) avant le lancement ; le
/// mode OLED passe par son argument. Les destinations obligatoires sont
/// contrôlées avant chaque capture de la matrice. Le tour exploratoire
/// journalise aussi les actions facultatives absentes.
///
/// Les captures sont nommées `<préfixe>-<nn>-<écran>` : `xcresulttool export
/// attachments` les restitue avec ce nom dans `manifest.json`.
///
/// Long (plusieurs minutes par langue) : ne tourne que sur demande, avec
/// `TEST_RUNNER_SQ_AUDIT2_TOUR=1`, comme les autres tours ; sinon il est
/// signalé « ignoré » dans la suite complète.
@MainActor
final class Audit2TourQATests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SQ_AUDIT2_TOUR"] == "1",
                          "Tour audit 2 : TEST_RUNNER_SQ_AUDIT2_TOUR=1 requis")
        continueAfterFailure = true
    }

    /// `SQ_AUDIT2_REAL=1` : la session déjà ouverte sur le simulateur (pile locale de
    /// recette, build pointé dessus) au lieu du mode démo, et le journal E2EE signé par
    /// les clés de test de cette pile. Sans le drapeau : `--mock-auth`, comme avant.
    private static func sessionArguments(_ base: [String]) -> [String] {
        if ProcessInfo.processInfo.environment["SQ_AUDIT2_REAL"] == "1" {
            return ["--qa-auto-log-vector-keys"] + base.filter { !$0.hasPrefix("--qa-demo") }
        }
        return ["--mock-auth"] + base
    }

    func testTourFrench() { runTour(locale: "fr", prefix: "fr") }

    func testTourEnglish() { runTour(locale: "en", prefix: "en") }

    func testTourFrenchOLED() { runTour(locale: "fr", prefix: "fr-oled", extra: ["-app_pure_black", "YES"]) }

    /// Écrans profonds ouverts directement par les crochets QA de lancement.
    func testDeepScreensFrench() { runDeepScreens(locale: "fr") }

    func testDeepScreensEnglish() { runDeepScreens(locale: "en") }

    /// Matrice déterministe de démonstration. La couleur effective est lue sur
    /// l’appareil pour distinguer les captures claires et sombres.
    func testAppearanceMatrix() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let language = env["SQ_UI_TEST_LOCALE"] ?? "fr"
        let dark = XCUIDevice.shared.appearance == .dark
        let device = env["SIMULATOR_MODEL_IDENTIFIER"] ?? UIDevice.current.model
        for glass in [false, true] {
            let app = XCUIApplication()
            defer { app.terminate() }
            let prefix = [env["SQ_AUDIT_REVISION"] ?? "local", device, language,
                          glass ? "glass" : "halo", dark ? "dark" : "light"].joined(separator: "-")
            SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--demo-data",
                "--qa-demo-friends", "--qa-demo-photos", "--reset-map",
                "-sq_liquidGlass_enabled", glass ? "YES" : "NO", "-sq_fieldMode_enabled", "NO",
                "-app_pure_black", "NO"], locale: language)
            let dock = identified("main.navigation", in: app)
            let home = dock.buttons[language == "fr" ? "Accueil" : "Home"].firstMatch
            XCTAssertTrue(home.waitForExistence(timeout: 20))
            home.tap()
            checkpoint(app, "home.greeting", prefix + "-home")
            for (index, marker) in ["map.search.open", "speedtest.mode", "feed.mode", "messages.mode"].enumerated() {
                let names = language == "fr" ? ["Carte", "Tester", "Communauté", "Messages"] : ["Map", "Test", "Community", "Messages"]
                let item = dock.buttons[names[index]].firstMatch
                XCTAssertTrue(item.waitForExistence(timeout: 12))
                item.tap()
                if marker == "feed.mode" {
                    XCTAssertTrue(SignalQuestUITestSupport.selectFeed("forYou", in: app))
                    pause(0.5)
                }
                if marker == "map.search.open" {
                    let pin = identified("map.marker", in: app)
                    XCTAssertTrue(pin.waitForExistence(timeout: 25), "La démo doit montrer les points sur la carte")
                    XCTAssertFalse(pin.label.isEmpty)
                    pause(0.6)
                }
                checkpoint(app, marker, prefix + "-" + marker)
                if marker == "feed.mode" {
                    XCTAssertGreaterThanOrEqual(identified(marker, in: app).frame.height, 43.99)
                }
            }
            auditInbox(app, prefix: prefix)
            auditDrawer(app, prefix: prefix)
        }
    }

    /// Rejouer le même premier post après une modification de la carte de débit.
    func testFirstSpeedtestCard() {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let mode = XCUIDevice.shared.appearance == .dark ? "dark" : "light"
        for glass in [false, true] {
            let app = XCUIApplication()
            defer { app.terminate() }
            SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--qa-tab-community",
                "-sq_liquidGlass_enabled", glass ? "YES" : "NO", "-sq_fieldMode_enabled", "NO",
                "-app_pure_black", "NO"], locale: "fr")
            XCTAssertTrue(SignalQuestUITestSupport.selectFeed("forYou", in: app))
            let scale = identified("feed.speed.scale", in: app)
            let publish = app.buttons["community.header.action.publish"].firstMatch
            XCTAssertTrue(scale.waitForExistence(timeout: 10))
            XCTAssertTrue(publish.waitForExistence(timeout: 10))
            let open = app.buttons["feed.open"].firstMatch
            XCTAssertTrue(open.waitForExistence(timeout: 10))
            pause(1)
            let prefix = [env["SQ_AUDIT_REVISION"] ?? "local", env["SIMULATOR_MODEL_IDENTIFIER"] ?? UIDevice.current.model,
                          "fr", glass ? "glass" : "halo", mode].joined(separator: "-")
            capture(app, prefix + "-feed-mode")
            XCTAssertLessThanOrEqual(scale.frame.maxY, publish.frame.minY)
            if app.frame.height >= 860 {
                XCTAssertLessThanOrEqual(open.frame.maxY, publish.frame.minY)
                XCTAssertTrue(open.isHittable)
            }
        }
    }

    func testLargestTextLayouts() {
        continueAfterFailure = false
        let examples = [
            ("--qa-tab-community", "fr", "feed.mode", "community.header.action.publish"),
            ("--qa-tab-messages", "en", "messages.e2eeUnlock.banner", "messages.new"),
            ("--qa-tab-profile", "fr", "profile.displayName", "profile.settings"),
            ("--qa-monthly-recap-error", "en", "recap.title", "recap.month.menu")
        ]
        for (hook, language, marker, action) in examples {
            let app = XCUIApplication()
            defer { app.terminate() }
            SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", hook, "-sq_liquidGlass_enabled", "YES",
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"], locale: language)
            checkpoint(app, marker, "ax5-\(language)-\(marker)")
            let button = identified(action, in: app)
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            XCTAssertGreaterThanOrEqual(button.frame.height, 43.99)
            XCTAssertGreaterThanOrEqual(button.frame.minX, -1)
            XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.maxX + 1)
            if marker == "profile.displayName" {
                XCTAssertTrue(app.buttons["account.close"].firstMatch.isHittable)
                XCTAssertFalse(button.frame.intersects(app.buttons["profile.subscription"].firstMatch.frame))
                app.buttons["account.close"].firstMatch.tap()
                XCTAssertTrue(button.waitForNonExistence(timeout: 5))
            }
        }
    }

    private func checkpoint(_ app: XCUIApplication, _ id: String, _ name: String) {
        guard identified(id, in: app).waitForExistence(timeout: 12) else {
            XCTFail("Destination absente — \(name) (\(id))")
            return
        }
        capture(app, name)
    }

    private func auditInbox(_ app: XCUIApplication, prefix: String) {
        let cancel = app.buttons["e2ee.key.cancel"].firstMatch
        if cancel.waitForExistence(timeout: 1) { cancel.tap() }
        checkpoint(app, "messages.mode", prefix + "-inbox")
        let row = app.staticTexts["messages.row.title"].firstMatch
        guard row.waitForExistence(timeout: 10) else { XCTFail("Conversation absente"); return }
        row.tap()
        if cancel.waitForExistence(timeout: 1) { cancel.tap(); row.tap() }
        checkpoint(app, "composer.field", prefix + "-conversation")
        let close = app.buttons["conversation.close"].firstMatch
        if close.exists { close.tap() } else { app.buttons["conversation.back"].firstMatch.tap() }
        let compose = app.buttons["messages.new"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 8))
        compose.tap()
        checkpoint(app, "newConversation.cancel", prefix + "-new-message")
        app.buttons["newConversation.cancel"].firstMatch.tap()
    }

    private func auditDrawer(_ app: XCUIApplication, prefix: String) {
        let account = app.buttons["header.account"].firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 8))
        account.tap()
        checkpoint(app, "profile.settings", prefix + "-drawer")

        let routes = [
            ("profile.menu.sessions", "sessions.back"), ("profile.menu.measurements", "measurements.back"),
            ("profile.menu.radioLogs", "radioLogs.back"), ("profile.menu.identifications", "identifications.back"),
            ("profile.menu.photos", "photos.back"), ("profile.menu.antennaReports", "antennaReports.back"),
            ("profile.menu.outages", "outages.back"), ("profile.menu.favorites", "favorites.back"),
            ("profile.menu.sentinelle", "sentinelle.back"), ("profile.menu.antennaStats", "anfr.stats.back"),
            ("profile.menu.antennaChanges", "anfr.map.back"),
            ("profile.progression.tile.Récompenses", "rewards.back"),
            ("profile.progression.tile.Classements", "leaderboards.back"),
            ("profile.menu.territories", "territories.back"),
            ("profile.subscription", "paywall.back"), ("profile.settings", "settings.back")
        ]
        for (source, destination) in routes {
            let row = app.buttons[source].firstMatch
            let footer = app.buttons["profile.settings"].firstMatch
            guard row.exists || row.waitForExistence(timeout: 3) else {
                XCTFail("Accès manquant — \(source)")
                continue
            }
            // XCTest signale parfois une rangée comme touchable alors que seul
            // son bord dépasse du pied fixe et que son centre est masqué.
            if source != "profile.settings" && source != "profile.subscription" {
                for _ in 0..<6 {
                    let frame = row.frame
                    if frame.maxY < footer.frame.minY - 4, frame.minY > 24, row.isHittable { break }
                    if frame.minY < 24 { app.swipeDown() } else { app.swipeUp() }
                }
            }
            guard row.isHittable else {
                XCTFail("Accès manquant — \(source)")
                continue
            }
            row.tap()
            let backButton = destination == "sentinelle.back"
                ? app.buttons.matching(NSPredicate(format: "identifier IN %@", ["sentinelle.back", "sentinelle.box.back"])).firstMatch
                : app.buttons[destination].firstMatch
            guard backButton.exists || backButton.waitForExistence(timeout: 10) else {
                XCTFail("Destination absente — \(source) (\(destination))")
                return
            }
            // L’identifiant est déjà présent pendant l’expansion du tiroir.
            // Attendre que le retour soit à sa position finale avant la capture.
            if app.frame.width <= 500 {
                let deadline = Date().addingTimeInterval(4)
                while backButton.frame.minX > 50 && Date() < deadline { pause(0.1) }
                XCTAssertLessThanOrEqual(backButton.frame.minX, 50)
            }
            pause(destination == "anfr.map.back" ? 2 : 0.5)
            capture(app, prefix + "-" + source)
            if source == "profile.settings", #available(iOS 26, *) {
                let choice = app.buttons["settings.liquidGlass"].firstMatch
                XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(choice, in: app))
                for _ in 0..<4 where choice.frame.maxY > app.frame.maxY - 44 {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.66))
                        .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.40)))
                }
                XCTAssertTrue(app.frame.contains(choice.frame))
                if prefix.contains("-glass-") || prefix.contains("-halo-") {
                    XCTAssertEqual(choice.isSelected, prefix.contains("-glass-"))
                }
                capture(app, prefix + "-appearance")
            }
            backButton.tap()
            XCTAssertTrue(footer.exists || footer.waitForExistence(timeout: 8))
        }
        let edit = app.buttons["profile.edit"].firstMatch
        for _ in 0..<8 where !edit.isHittable { app.swipeDown() }
        edit.tap()
        checkpoint(app, "profile.edit.close", prefix + "-edit")
        app.buttons["profile.edit.close"].firstMatch.tap()
    }

    // MARK: - Parcours principal

    private func runTour(locale: String, prefix: String, extra: [String] = []) {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(
            app,
            arguments: Self.sessionArguments(["--qa-demo-friends", "--qa-demo-photos", "--reset-map"]) + extra,
            locale: locale
        )
        dismissSystemAlerts()
        let fr = locale == "fr"
        func t(_ french: String, _ english: String) -> String { fr ? french : english }
        var step = 0
        func snap(_ name: String) {
            step += 1
            capture(app, String(format: "%@-%02d-%@", prefix, step, name))
        }

        // Accueil
        XCTAssertTrue(
            SignalQuestUITestSupport.tab(named: t("Accueil", "Home"), in: app).waitForExistence(timeout: 25),
            "Onglet Accueil introuvable en \(locale)"
        )
        goTab(t("Accueil", "Home"), in: app)
        pause(3)
        snap("accueil")
        app.swipeUp()
        pause(1)
        snap("accueil-bas")
        app.swipeDown(); app.swipeDown()
        if tapIfExists(app.buttons["Notifications"].firstMatch, in: app) {
            pause(3)
            snap("notifications")
            back(app)
        }

        // Carte
        goTab(t("Carte", "Map"), in: app)
        pause(6)
        snap("carte")
        if tapIfExists(identified("map.filters", in: app), in: app) {
            pause(2)
            snap("carte-filtres")
            app.swipeUp()
            pause(1)
            snap("carte-filtres-bas")
            dismissSheet(app)
        }
        // La case Calques ouvre la feuille Carte (opérateur, couches, fond).
        if tapIfExists(identified("map.layers", in: app), in: app) {
            pause(1.5)
            snap("carte-operateur")
            if tapIfExists(identified("map.legend", in: app), in: app) {
                pause(1.5)
                snap("carte-legende")
            }
            dismissSheet(app)
        }
        // La recherche ouvre le clavier, qui masque la barre d'onglets : on la
        // photographie en dernier sur cet écran et on referme le clavier.
        if tapIfExists(identified("map.search.open", in: app), in: app) {
            pause(1.5)
            snap("carte-recherche")
            dismissKeyboard(app)
        }

        // Tester
        goTab(t("Tester", "Test"), in: app)
        pause(3)
        snap("tester")
        app.swipeUp()
        pause(1)
        snap("tester-bas")
        app.swipeDown(); app.swipeDown()
        // Les réglages s'ouvrent par la ligne « 1 test · Serveur auto · 10 s par sens » (16/12).
        if tapIfExists(identified("speedtest.settings", in: app), in: app) {
            pause(2)
            snap("tester-reglages")
            app.swipeUp()
            pause(1)
            snap("tester-reglages-bas")
            dismissSheet(app)
        }
        // Drive Test est un mode de Tester (16/12) : « Débit ⌄ », puis la capsule de l'onglet.
        if SignalQuestUITestSupport.selectSpeedtestMode("driveTest", in: app),
           tapIfExists(identified("speedtest.driveTest", in: app), in: app) {
            pause(2)
            // L'invite de localisation peut s'ouvrir par-dessus la présentation (MES-10).
            dismissSystemAlerts()
            pause(2)
            snap("drivetest")
            // La présentation ne se ferme que par « J'ai compris » : en cherchant
            // « Fermer », le tour restait bloqué dessus jusqu'à la fin (iPad, 29/09).
            if tapIfExists(app.buttons[t("J'ai compris", "Got it")].firstMatch, in: app) {
                pause(1.5)
                snap("drivetest-apres-divulgation")
            }
            back(app)
        }

        // Communauté
        goTab(t("Communauté", "Community"), in: app)
        pause(4)
        snap("communaute")
        app.swipeUp()
        pause(1.5)
        snap("communaute-bas")
        app.swipeDown(); app.swipeDown()
        // Le fil se choisit dans la feuille de « Pour toi ⌄ », sous le titre (16/12).
        for tab in ["following", "nearby", "photos", "saved"] {
            if SignalQuestUITestSupport.selectFeed(tab, in: app) {
                pause(2.5)
                snap("fil-\(tab)")
            }
        }
        _ = SignalQuestUITestSupport.selectFeed("forYou", in: app)
        pause(2)
        let firstPost = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'feed.item.'"))
            .firstMatch
        if tapIfExists(firstPost, in: app) {
            // La feuille peut mettre plusieurs secondes à monter sur une machine
            // chargée : on attend son bouton de fermeture avant de la photographier.
            let closer = [app.buttons["Fermer"].firstMatch, app.buttons["Close"].firstMatch]
            _ = closer[0].waitForExistence(timeout: 10) || closer[1].waitForExistence(timeout: 1)
            pause(1.5)
            snap("publication-detail")
            // Le détail s'ouvre en feuille depuis le fil : un retour seul la laissait
            // ouverte et tout le reste du tour tombait dessus.
            dismissSheet(app)
            back(app)
        }
        let firstStory = identified("feed.story.name", in: app)
        if tapIfExists(firstStory, in: app) {
            pause(2.5)
            snap("story")
            dismissSheet(app)
        }
        if tapIfExists(identified("community.header.action.explore", in: app), in: app) {
            pause(3)
            snap("explorer")
            back(app)
        }
        if tapIfExists(identified("community.header.action.publish", in: app), in: app) {
            pause(2)
            snap("composer")
            dismissSheet(app)
        }
        let menuItems: [(String, String, String)] = [
            ("Ma semaine", "My week", "ma-semaine"),
            ("Préférences du fil", "Feed preferences", "preferences-fil")
        ]
        for (french, english, shot) in menuItems {
            goTab(t("Communauté", "Community"), in: app)
            // Les options du fil sont dans la feuille de « Pour toi ⌄ » (16/12).
            guard tapIfExists(app.buttons["feed.mode"].firstMatch, in: app) else {
                print("SQ_AUDIT2 MANQUANT feuille du fil")
                break
            }
            pause(1)
            if tapIfExists(app.buttons[t(french, english)].firstMatch, in: app) {
                pause(3)
                snap(shot)
                dismissSheet(app)
                back(app)
            } else {
                _ = tapIfExists(app.buttons["feed.choices.close"].firstMatch, in: app)
            }
        }

        goTab("Messages", in: app)
        auditInbox(app, prefix: prefix)
        auditDrawer(app, prefix: prefix)
        print("SQ_AUDIT2_DONE \(prefix) \(step) captures")
    }

    // MARK: - Écrans profonds (crochets QA)

    private func runDeepScreens(locale: String) {
        let hooks: [(String, [String])] = [
            ("fiche-antenne", ["--qa-open-antenna"]),
            ("anfr-carte", ["--qa-anfr-map"]),
            ("anfr-stats", ["--qa-anfr-stats"]),
            ("commentaires", ["--qa-comments"]),
            ("commentaires-reponses", ["--qa-comments-replies"]),
            ("photo", ["--qa-demo-photos", "--qa-open-photo"]),
            ("ami-carte", ["--qa-demo-friends", "--qa-open-friend"]),
            ("sentinelle-alertes", ["--qa-sentinelle-alerts"]),
            ("partage-speedtest", ["--qa-speedtest-share-preview"]),
            ("carte-couches", ["--qa-map-layers", "--start-map"])
        ]
        let markers = ["antenna.detail.close", "anfr.map.back", "anfr.stats.title", "comments.close",
                       "comments.close", "photoViewer.close", "friendLive.close", "sentinelle.alerts.close",
                       "speedtest.share.close", "map.layers"]
        for (index, hook) in hooks.enumerated() {
            let app = XCUIApplication()
            SignalQuestUITestSupport.launch(app, arguments: Self.sessionArguments(["--reset-map"]) + hook.1, locale: locale)
            dismissSystemAlerts()
            guard identified(markers[index], in: app).waitForExistence(timeout: 18) else {
                XCTFail("Destination absente — \(hook.0)")
                app.terminate()
                continue
            }
            capture(app, String(format: "%@-deep-%02d-%@", locale, index + 1, hook.0))
            app.swipeUp()
            pause(1.5)
            capture(app, String(format: "%@-deep-%02d-%@-bas", locale, index + 1, hook.0))
            app.terminate()
        }
        print("SQ_AUDIT2_DEEP_DONE \(locale)")
    }

    // MARK: - Outils

    private func identified(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func goTab(_ name: String, in app: XCUIApplication) {
        dismissKeyboard(app)
        let tab = SignalQuestUITestSupport.tab(named: name, in: app)
        if tab.waitForExistence(timeout: 6) { tab.tap() } else { XCTFail("Onglet introuvable — \(name)") }
        pause(1.5)
    }

    @discardableResult
    private func tapIfExists(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.waitForExistence(timeout: 4) else {
            print("SQ_AUDIT2 MANQUANT \(element.debugDescription.prefix(120))")
            return false
        }
        guard element.isHittable || SignalQuestUITestSupport.scrollToHittable(element, in: app) else { return false }
        element.tap()
        return true
    }

    /// Les onglets du fil défilent à l'horizontale : en grande taille de texte,
    /// les derniers sortent de l'écran et `isHittable` échoue en erreur au lieu de
    /// répondre non (XXL et AX5, 29/09). On fait glisser la rangée jusqu'à eux.
    private func revealInRow(_ element: XCUIElement, in app: XCUIApplication) {
        guard element.waitForExistence(timeout: 4) else { return }
        let window = app.windows.firstMatch.frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<5 {
            let frame = element.frame
            if window.contains(frame) { return }
            let towardsEnd = frame.maxX > window.maxX
            let start = CGVector(dx: window.width * (towardsEnd ? 0.8 : 0.2), dy: frame.midY)
            let end = CGVector(dx: window.width * (towardsEnd ? 0.3 : 0.7), dy: frame.midY)
            origin.withOffset(start).press(forDuration: 0.05, thenDragTo: origin.withOffset(end))
            pause(0.6)
        }
    }

    private func firstExisting(_ elements: [XCUIElement]) -> XCUIElement? {
        for element in elements where element.waitForExistence(timeout: 1.5) { return element }
        return nil
    }

    private func scrollFind(_ elements: [XCUIElement], in app: XCUIApplication) -> XCUIElement? {
        for _ in 0..<5 {
            if let hit = elements.first(where: { $0.exists }) { return hit }
            app.swipeUp()
        }
        return elements.first(where: { $0.exists })
    }

    /// Retour : bouton de navigation, sinon bouton « Retour/Back », sinon balayage.
    private func back(_ app: XCUIApplication) {
        let custom = [app.buttons["Retour"].firstMatch, app.buttons["Back"].firstMatch].first { $0.exists && $0.isHittable }
        if let custom {
            custom.tap()
        } else if app.navigationBars.buttons.firstMatch.exists, app.navigationBars.buttons.firstMatch.isHittable {
            app.navigationBars.buttons.firstMatch.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        }
        pause(1.2)
    }

    private func dismissSheet(_ app: XCUIApplication) {
        let closers = ["Fermer", "Close", "Annuler", "Cancel", "OK", "Terminé", "Done"]
            .map { app.buttons[$0].firstMatch }
        if let closer = closers.first(where: { $0.exists && $0.isHittable }) {
            closer.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        }
        pause(1.2)
    }

    private func dismissMenu(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06)).tap()
        pause(0.8)
    }

    /// Referme le clavier s'il est ouvert : touche d'action du clavier, sinon
    /// bouton Annuler, sinon retour chariot.
    private func dismissKeyboard(_ app: XCUIApplication) {
        guard app.keyboards.count > 0 else { return }
        let labels = ["Rechercher", "Search", "search", "Retour", "Return", "return", "OK", "Terminé", "Done"]
        let key = app.keyboards.buttons.matching(NSPredicate(format: "label IN %@", labels)).firstMatch
        let cancel = [app.buttons["Annuler"].firstMatch, app.buttons["Cancel"].firstMatch].first { $0.exists && $0.isHittable }
        if key.exists {
            key.tap()
        } else if let cancel {
            cancel.tap()
        } else {
            app.typeText("\n")
        }
        pause(1)
        if app.keyboards.count > 0 { app.swipeDown(); pause(0.5) }
    }

    private func dismissSystemAlerts() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<3 {
            var tapped = false
            for label in ["Autoriser une fois", "Allow Once", "Autoriser", "Allow", "Ne pas autoriser", "Don’t Allow", "Don't Allow", "Refuser"] {
                let button = springboard.buttons[label]
                if button.waitForExistence(timeout: 1.5) {
                    button.tap()
                    tapped = true
                    break
                }
            }
            if !tapped { return }
        }
    }

    private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        // Xcode traite le dernier suffixe après un point comme une extension.
        attachment.name = name.replacingOccurrences(of: ".", with: "-")
        attachment.lifetime = .keepAlways
        add(attachment)
        print("SQ_AUDIT2 \(name)")
    }
}
