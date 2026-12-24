import XCTest

extension XCUIApplication {
    /// Lance l'app avec la locale figée en français.
    ///
    /// Toute la suite UI matche des libellés français en dur (`tabs`,
    /// `"Passer"`, `"Les reçus sont chiffrés"`…). Sans ce verrou, les tests
    /// dépendent de la langue du simulateur hôte et casseront le jour où
    /// l'anglais sera ajouté au bundle. Passer par cette méthode plutôt que
    /// `launch()` directement.
    ///
    /// `SQ_UI_TEST_LOCALE` permet de forcer une autre locale — prévu pour le
    /// parcours smoke en anglais une fois la localisation livrée. Non défini =
    /// français.
    /// Lance l'app dans une langue FORCÉE.
    ///
    /// `TEST_RUNNER_SQ_UI_TEST_LOCALE=…` passé à `xcodebuild` n'atteint PAS ce
    /// processus (vérifié : le parcours « anglais » démarrait en français), d'où
    /// le paramètre explicite. La variable d'environnement reste acceptée en
    /// second recours pour les lancements depuis Xcode.
    ///
    /// ⚠️ Ne jamais ajouter `-AppleLanguages` aux `launchArguments` de l'appelant :
    /// un doublon casse l'analyse du domaine d'arguments et l'app démarre dans la
    /// langue système.
    func sqLaunch(locale: String? = nil) {
        let resolved = locale ?? ProcessInfo.processInfo.environment["SQ_UI_TEST_LOCALE"] ?? "fr"
        launchArguments += ["-AppleLanguages", "(\(resolved))", "-AppleLocale", resolved]
        launch()
    }
}

@MainActor
enum SignalQuestUITestSupport {
    static let tabs = ["Accueil", "Carte", "Tester", "Communauté", "Messages"]

    /// iPad ou iPhone : les tests écrits pour un seul des deux s'ignorent sur l'autre (`XCTSkip`).
    static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// Piste A de la carte : la recherche tient dans une loupe (`map.search.open`) ; son champ
    /// n'apparaît qu'au toucher. Rend le champ, ouvert et prêt à la saisie.
    @MainActor
    static func openMapSearch(in app: XCUIApplication) -> XCUIElement {
        let input = app.descendants(matching: .any)["map.search.input"].firstMatch
        if !input.exists {
            let open = app.buttons["map.search.open"].firstMatch
            if open.waitForExistence(timeout: 15) { open.tap() }
        }
        _ = input.waitForExistence(timeout: 10)
        return input
    }

    static func launch(
        _ app: XCUIApplication,
        arguments: [String],
        environment: [String: String] = [:],
        locale: String? = nil
    ) {
        app.launchArguments = arguments
        environment.forEach { app.launchEnvironment[$0.key] = $0.value }
        // Un test qui tourne l'iPad ne doit pas laisser les suivants en paysage : l'orientation lue
        // avant sa rotation est souvent « inconnue », et la remettre ne fait rien.
        if isPad { XCUIDevice.shared.orientation = .portrait }
        app.sqLaunch(locale: locale)
        completeOnboardingIfNeeded(in: app)
    }

    static func completeOnboardingIfNeeded(in app: XCUIApplication) {
        // « Passer » mène au dernier écran ; « J’ai déjà un compte » termine
        // l'onboarding vers la connexion, comme l'ancien « Passer » (TRX-19).
        // Identifiants stables : le test ne dépend pas de la langue.
        let skip = app.buttons["onboarding.skip"]
        let signIn = app.buttons["onboarding.signIn"]
        guard skip.waitForExistence(timeout: 2) || signIn.exists else { return }
        for _ in 0..<3 where !signIn.exists {
            if skip.exists { skip.tap() }
            _ = signIn.waitForExistence(timeout: 2)
        }
        for _ in 0..<6 where signIn.exists && !signIn.isHittable { app.swipeUp() }
        for _ in 0..<3 {
            guard signIn.exists else { return }
            signIn.tap()
            if signIn.waitForNonExistence(timeout: 2) { return }
        }
    }

    static func enterGuestApplication(_ app: XCUIApplication, tab: String, locale: String = "fr") {
        let entry = app.buttons["login.continueGuest"]
        XCTAssertTrue(entry.waitForExistence(timeout: 20))
        XCTAssertTrue(scrollToHittable(entry, in: app))
        entry.tap()
        let title: String
        switch tab {
        case "map": title = locale == "fr" ? "Carte" : "Map"
        case "speed": title = locale == "fr" ? "Tester" : "Test"
        default: title = locale == "fr" ? "Accueil" : "Home"
        }
        let destination = Self.tab(named: title, in: app)
        XCTAssertTrue(destination.waitForExistence(timeout: 20))
        destination.tap()
    }

    /// Sur iPad, le style SwiftUI `sidebarAdaptable` peut exposer une barre
    /// latérale plutôt qu'un `XCUIElementTypeTabBar`. Le fallback conserve le
    /// même test fonctionnel dans les deux présentations.
    static func tab(named name: String, in app: XCUIApplication) -> XCUIElement {
        // Le Profil n'est plus un onglet (refonte de la navigation du 16/12) : l'avatar des
        // en-têtes ouvre « ton espace », qui le montre.
        if name == "Profil" || name == "Profile" {
            let account = app.buttons["header.account"].firstMatch
            if account.waitForExistence(timeout: 2) { return account }
            // Carte et Tester n'ont pas encore l'avatar (lots 1b, 1c) : on passe par l'Accueil.
            let homeName = name == "Profil" ? "Accueil" : "Home"
            let home = app.tabBars.buttons[homeName].exists
                ? app.tabBars.buttons[homeName] : app.buttons[homeName].firstMatch
            if home.exists {
                home.tap()
                if account.waitForExistence(timeout: 5) { return account }
            }
        } else {
            // « Ton espace » ouvert pousse la page, et la barre avec elle : on le referme
            // d'abord, comme on toucherait le bord de la page.
            let close = app.descendants(matching: .any)["account.close"].firstMatch
            if close.exists {
                close.tap()
                _ = app.descendants(matching: .any)["account.drawer"].firstMatch.waitForNonExistence(timeout: 3)
            }
        }
        let tabBarButton = app.tabBars.buttons[name]
        if tabBarButton.exists { return tabBarButton }
        let sidebarCell = app.cells
            .matching(NSPredicate(format: "label == %@", name))
            .firstMatch
        if sidebarCell.exists { return sidebarCell }
        return app.buttons[name].firstMatch
    }

    /// Tester : « Débit ⌄ » sous le titre ouvre la feuille des modes (choix d'Alexandre du 16/12).
    /// `mode` : `throughput`, `experience` ou `driveTest`.
    @discardableResult
    static func selectSpeedtestMode(_ mode: String, in app: XCUIApplication) -> Bool {
        let button = app.buttons["speedtest.mode"].firstMatch
        guard button.waitForExistence(timeout: 10) else { return false }
        button.tap()
        let option = app.descendants(matching: .any)["speedtest.mode.\(mode)"].firstMatch
        let byLabel = app.buttons[mode == "driveTest" ? "Drive Test" : mode].firstMatch
        if option.waitForExistence(timeout: 5) {
            option.tap()
        } else if byLabel.exists {
            byLabel.tap()
        } else {
            return false
        }
        _ = app.buttons["speedtest.mode.close"].firstMatch.waitForNonExistence(timeout: 5)
        return true
    }

    /// Communauté : « Pour toi ⌄ » sous le titre ouvre la feuille du fil (choix du 16/12).
    /// `tab` : `forYou`, `following`, `nearby`, `photos` ou `saved`.
    @discardableResult
    static func selectFeed(_ tab: String, in app: XCUIApplication) -> Bool {
        let button = app.buttons["feed.mode"].firstMatch
        guard button.waitForExistence(timeout: 10) else { return false }
        button.tap()
        let option = app.buttons["feed.tab.\(tab)"].firstMatch
        guard option.waitForExistence(timeout: 5) else { return false }
        option.tap()
        _ = app.buttons["feed.choices.close"].firstMatch.waitForNonExistence(timeout: 5)
        return true
    }

    /// Messages est un onglet depuis la refonte de la navigation (16/12).
    static func openMessages(in app: XCUIApplication) {
        // Le bouton de la barre d'abord : un autre « Messages » (raccourci de l'Accueil, gardé
        // en vie derrière l'onglet affiché) peut venir avant lui dans l'arbre.
        let dock = app.descendants(matching: .any)["main.navigation"].firstMatch.buttons["Messages"].firstMatch
        let messages = dock.exists ? dock : tab(named: "Messages", in: app)
        XCTAssertTrue(messages.waitForExistence(timeout: 10), "Onglet Messages absent")
        messages.tap()
    }

    static func scrollToHittable(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        for _ in 0..<6 {
            if element.isHittable { return true }
            app.swipeUp()
        }
        return element.isHittable
    }

    /// Les tests ANFR et Orange exigent la France. La langue du test ne
    /// détermine pas le pays, notamment au premier démarrage sur appareil.
    static func selectFranceInLayers(in app: XCUIApplication) -> Bool {
        let country = app.buttons["map.filters.market"].firstMatch
        guard country.waitForExistence(timeout: 10) else { return false }
        if country.label.contains("France") { return true }
        guard scrollToHittable(country, in: app), country.isEnabled else { return false }
        country.tap()
        let france = app.buttons["map.filters.country.FR"].firstMatch
        guard france.waitForExistence(timeout: 5), scrollToHittable(france, in: app) else { return false }
        france.tap()
        let back = app.buttons["map.layers.country.back"].firstMatch
        guard back.waitForExistence(timeout: 5) else { return false }
        back.tap()
        return country.waitForExistence(timeout: 5) && country.label.contains("France")
    }

    /// Le Registre ANFR s'ouvre depuis la feuille Carte, par une page qui
    /// propose la carte et les statistiques.
    static func openMapANFRMenu(in app: XCUIApplication) -> Bool {
        let layers = app.buttons["map.layers"].firstMatch
        guard layers.waitForExistence(timeout: 15) else { return false }
        layers.tap()
        guard selectFranceInLayers(in: app) else { return false }
        let anfr = app.buttons["map.anfr"].firstMatch
        guard anfr.waitForExistence(timeout: 10), scrollToHittable(anfr, in: app) else { return false }
        anfr.tap()
        return true
    }

    static func waitForLandscape(_ app: XCUIApplication, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if app.frame.width > app.frame.height { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while Date() < deadline
        return false
    }
}

#if targetEnvironment(simulator)
/// Simulateur de recette isolé, sans compte ni photo personnelle.
/// Le sélecteur système contient uniquement deux clips synthétiques de 3 et 61 secondes.
@MainActor
final class BugReportVideoQATests: XCTestCase {
    func testChooseVideoSendAndPlayInDemo() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless((env["SQ_REPORT_VIDEO_QA"] ?? env["TEST_RUNNER_SQ_REPORT_VIDEO_QA"]) == "synthetic-3-61")
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--demo-data"], locale: "fr")
        defer { app.terminate() }
        func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
        func open(_ id: String) {
            let target = button(id)
            XCTAssertTrue(target.waitForExistence(timeout: 10), id)
            XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(target, in: app), id)
            target.tap()
        }
        let profile = SignalQuestUITestSupport.tab(named: "Profil", in: app)
        XCTAssertTrue(profile.waitForExistence(timeout: 15))
        profile.tap()
        open("profile.settings")
        let settings = button("settings.bugs")
        for _ in 0..<6 where !settings.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)))
        }
        open("settings.bugs")
        open("bugs.new")
        let fields = app.descendants(matching: .any)
        let send = button("bugs.composer.send")
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        // Le bouton fixe peut recouvrir un champ que XCTest estime encore
        // touchable. Faire défiler depuis la marge, au-dessus du clavier.
        func reveal(_ target: XCUIElement) {
            for _ in 0..<4 {
                if target.isHittable && target.frame.midY < send.frame.minY { return }
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.49))
                    .press(forDuration: 0.06, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.25)),
                           withVelocity: .slow, thenHoldForDuration: 0.1)
            }
            XCTAssertTrue(target.isHittable)
            XCTAssertLessThan(target.frame.midY, send.frame.minY)
        }
        for (id, value) in [("bugs.composer.title", "Recette locale"), ("bugs.composer.details", "Animation de test")] {
            let field = fields[id].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            reveal(field)
            field.tap()
            field.typeText(value)
        }
        XCTAssertTrue(send.isEnabled)
        reveal(button("bugs.composer.addVideo"))
        func chooseClip(_ duration: String) {
            open("bugs.composer.addVideo")
            let clip = app.images.matching(NSPredicate(
                format: "label CONTAINS[cd] 'video' AND label CONTAINS[cd] %@", duration
            )).firstMatch
            XCTAssertTrue(clip.waitForExistence(timeout: 8))
            clip.tap()
        }
        chooseClip("minute")
        let failure = app.staticTexts["bugs.attachments.error"].firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 20))
        XCTAssertTrue(failure.label.contains("60"))
        XCTAssertFalse(send.isEnabled)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        open("Retirer les éléments en erreur")
        XCTAssertTrue(failure.waitForNonExistence(timeout: 5))
        XCTAssertTrue(send.isEnabled)
        chooseClip("trois")
        XCTAssertTrue(button("bugs.attachments.removeVideo").waitForExistence(timeout: 30))
        XCTAssertFalse(button("bugs.composer.addVideo").exists)
        XCTAssertTrue(send.isEnabled)
        send.tap()
        open("bugs.composer.open")
        open("bugs.attachments.playVideo")
        XCTAssertTrue(button("bugs.attachments.closeVideo").waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Vidéo indisponible'")).firstMatch.exists)
    }
}
#endif

@MainActor
final class SignalQuestUITests: XCTestCase {
    func testFrenchEnglishAndUnsupportedLanguageNavigation() {
        let englishTabs = ["Home", "Map", "Test", "Community", "Messages"]
        for legacyDock in [false, true] {
            for (locale, expectedTabs) in [("fr", SignalQuestUITestSupport.tabs), ("en", englishTabs), ("ja", englishTabs)] {
                let app = XCUIApplication()
                let arguments = legacyDock ? ["--mock-auth", "--qa-legacy-dock"] : ["--mock-auth"]
                SignalQuestUITestSupport.launch(app, arguments: arguments, locale: locale)
                for title in expectedTabs {
                    let tab = legacyDock
                        ? app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", title, title + ",")).firstMatch
                        : SignalQuestUITestSupport.tab(named: title, in: app)
                    XCTAssertTrue(tab.waitForExistence(timeout: 10), "Locale \(locale), legacy=\(legacyDock) : onglet \(title) absent")
                }
                XCTAssertTrue(app.descendants(matching: .any)["home.action.speedtest"].firstMatch.waitForExistence(timeout: 10))
                let screenshot = XCTAttachment(screenshot: app.screenshot())
                screenshot.name = "localization-\(locale)-\(legacyDock ? "legacy" : "native")"
                screenshot.lifetime = .keepAlways
                add(screenshot)
                app.terminate()
            }
        }
    }

    func testLaunchShowsLogin() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--reset-auth"])
        // Connexion Halo (13/10) : titre « Connexion », bouton d'envoi identifié.
        XCTAssertTrue(app.buttons["login.submit"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons["login.submit"].label, "Se connecter")
        XCTAssertTrue(app.buttons["login.continueGuest"].exists)
        XCTAssertFalse(app.buttons["Explorer la carte sans compte"].exists)
        XCTAssertFalse(app.buttons["Lancer un speedtest sans compte"].exists)
    }

    func testFiveTabsAndPrimaryStatesWithMockAuth() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"])

        for name in SignalQuestUITestSupport.tabs {
            XCTAssertTrue(
                SignalQuestUITestSupport.tab(named: name, in: app).waitForExistence(timeout: 10),
                "Onglet \(name) absent"
            )
        }

        // L'Accueil n'a plus de navigationTitle depuis la refonte (en-tête
        // custom) : on ancre sur la tuile d'action, dont l'identifiant est
        // stable quel que soit le libellé ou la langue.
        XCTAssertTrue(
            app.descendants(matching: .any)["home.action.speedtest"]
                .firstMatch.waitForExistence(timeout: 10)
        )

        SignalQuestUITestSupport.tab(named: "Carte", in: app).tap()
        XCTAssertTrue(app.buttons["map.filters"].waitForExistence(timeout: 10))

        SignalQuestUITestSupport.tab(named: "Tester", in: app).tap()
        XCTAssertTrue(app.buttons["speedtest.start"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["speedtest.openHistory"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["speedtest.history.sheet"].firstMatch.exists)

        SignalQuestUITestSupport.tab(named: "Communauté", in: app).tap()
        XCTAssertTrue(app.descendants(matching: .any)["feed.header"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Messages"].exists)

        SignalQuestUITestSupport.tab(named: "Profil", in: app).tap()
        XCTAssertTrue(app.descendants(matching: .any)["profile.displayName"].firstMatch.waitForExistence(timeout: 10))
    }

    func testCommunityRendersMockedPost() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"])
        SignalQuestUITestSupport.tab(named: "Communauté", in: app).tap()
        XCTAssertTrue(app.descendants(matching: .any)["feed.header"].firstMatch.waitForExistence(timeout: 10))
        let caption = app.buttons["feed.post.text"].firstMatch
        XCTAssertTrue(caption.waitForExistence(timeout: 5))
        XCTAssertEqual(caption.label, "412 Mb/s en 5G à Lyon ce midi, pas mal du tout.")
    }

    func testCommunityPostCardAndDetailRemainReadable() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"])
        SignalQuestUITestSupport.tab(named: "Communauté", in: app).tap()

        let header = app.descendants(matching: .any)["feed.header"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        XCTAssertEqual(header.label, "Communauté")

        let postText = app.buttons["feed.post.text"].firstMatch
        XCTAssertTrue(postText.waitForExistence(timeout: 8))
        XCTAssertEqual(postText.label, "412 Mb/s en 5G à Lyon ce midi, pas mal du tout.")
        XCTAssertTrue(postText.isHittable)

        let cardScreenshot = XCTAttachment(screenshot: app.screenshot())
        cardScreenshot.name = "community-post-card-readable"
        cardScreenshot.lifetime = .keepAlways
        add(cardScreenshot)

        postText.tap()

        // Feuille Halo : fermeture ronde, bloc de mesure, détails clé-valeur et
        // lien vers les commentaires.
        XCTAssertTrue(app.buttons["signal.detail.close"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["signal.detail.more"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["signal.detail.facts"].firstMatch.exists)
        XCTAssertTrue(app.buttons["signal.detail.comments"].exists)

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "community-post-detail-readable"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testUpdatedHomeSpeedtestAndCommunityVisualStates() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"])

        XCTAssertTrue(app.descendants(matching: .any)["home.action.speedtest"].firstMatch.waitForExistence(timeout: 10))
        attachScreenshot(app, name: "updated-home")

        SignalQuestUITestSupport.tab(named: "Tester", in: app).tap()
        XCTAssertTrue(app.buttons["speedtest.start"].waitForExistence(timeout: 10))
        attachScreenshot(app, name: "updated-speedtest-idle")

        SignalQuestUITestSupport.tab(named: "Communauté", in: app).tap()
        XCTAssertTrue(app.descendants(matching: .any)["feed.header"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Messages"].exists)
        XCTAssertTrue(app.buttons["Rechercher"].exists)
        let publish = app.buttons["community.header.action.publish"].firstMatch
        XCTAssertTrue(publish.waitForExistence(timeout: 8))
        XCTAssertEqual(publish.label, "Publier")
        XCTAssertTrue(publish.isHittable)
        attachScreenshot(app, name: "updated-community")
    }

    private func attachScreenshot(_ app: XCUIApplication, name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testMapRendersMockedAnnotations() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--reset-map", "--qa-demo-friends"], locale: "fr")
        defer { app.terminate() }
        let tab = SignalQuestUITestSupport.tab(named: "Carte", in: app)
        XCTAssertTrue(tab.waitForExistence(timeout: 15))
        tab.tap()
        XCTAssertTrue(app.buttons["map.filters"].waitForExistence(timeout: 5))
        let marker = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND label == %@", "map.marker", "Ami Camille")
        ).firstMatch
        guard marker.waitForExistence(timeout: 12) else { return XCTFail("Marqueur de Camille absent") }
        let value = marker.value as? String
        XCTAssertTrue(value?.contains("5G") == true)
        XCTAssertTrue(value?.contains("Orange") == true)
        marker.tap()
        XCTAssertTrue(app.staticTexts["Camille"].firstMatch.waitForExistence(timeout: 5))
        attachScreenshot(app, name: "Carte — fiche ouverte depuis le marqueur")
    }

    func testSpeedtestIdleState() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"])
        SignalQuestUITestSupport.tab(named: "Tester", in: app).tap()
        XCTAssertTrue(app.buttons["speedtest.start"].waitForExistence(timeout: 5))
        let all = app.descendants(matching: .any)
        let access = all["speedtest.history"].firstMatch
        let sheet = all["speedtest.history.sheet"].firstMatch
        let open = app.buttons["speedtest.openHistory"].firstMatch
        XCTAssertTrue(access.waitForExistence(timeout: 5))
        let last = app.buttons["speedtest.lastTest"].firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons.matching(identifier: "speedtest.lastTest").count, 1)
        XCTAssertFalse(sheet.exists)
        attachScreenshot(app, name: "Tester - dernier test")
        let rows = all.matching(NSPredicate(
            format: "identifier BEGINSWITH 'speedtest.history.row.' OR identifier BEGINSWITH 'speedtest.account.row.' OR identifier BEGINSWITH 'history.row.'"
        ))
        XCTAssertFalse(rows.firstMatch.exists, "La liste ne doit pas doubler le dernier test sous GO")
        guard open.waitForExistence(timeout: 5), SignalQuestUITestSupport.scrollToHittable(open, in: app)
        else { return XCTFail("Historique inaccessible depuis Tester") }
        open.tap()
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        let first = rows.firstMatch
        guard first.waitForExistence(timeout: 6) else { return XCTFail("Historique vide malgré le dernier test") }
        attachScreenshot(app, name: "Tester - historique")
        let detail = app.buttons["speedtest.accountDetail.close"].firstMatch
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(first, in: app))
        first.tap()
        guard detail.waitForExistence(timeout: 6) else { return XCTFail("La fiche doit s’ouvrir par-dessus la liste") }
        detail.tap()
        XCTAssertTrue(detail.waitForNonExistence(timeout: 5))
        XCTAssertTrue(sheet.exists)
        let close = app.buttons["speedtest.history.close"].firstMatch
        guard close.waitForExistence(timeout: 5) else { return XCTFail("Fermeture de l’historique absente") }
        close.tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertFalse(rows.firstMatch.exists)
    }

    func testGuestCanExploreMapWithoutAccount() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--reset-auth"])
        SignalQuestUITestSupport.enterGuestApplication(app, tab: "map")
        XCTAssertTrue(app.buttons["map.filters"].waitForExistence(timeout: 10))
        SignalQuestUITestSupport.tab(named: "Profil", in: app).tap()
        XCTAssertTrue(app.buttons["Se connecter"].waitForExistence(timeout: 10))
    }

    func testGuestCanOpenSpeedtestAndReceiptsWithoutAccount() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--reset-auth"])
        SignalQuestUITestSupport.enterGuestApplication(app, tab: "speed")
        XCTAssertTrue(app.buttons["speedtest.start"].waitForExistence(timeout: 10))
        // Lot UI : plus de barre système ni de bouton en verre au-dessus de l'en-tête
        // invité ; « Mes tests partagés » est une ligne en tête de l'historique.
        XCTAssertFalse(app.navigationBars.firstMatch.exists)
        let receipts = app.buttons["speedtest.guestReceipts"]
        XCTAssertTrue(receipts.waitForExistence(timeout: 10))
        XCTAssertTrue(receipts.label.hasPrefix("Mes tests partagés"), receipts.label)
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(receipts, in: app))
        receipts.tap()
        // En-tête Halo de la feuille (lot UI 1d) : le titre n'est plus dans une barre système.
        XCTAssertTrue(app.staticTexts["Tests partagés"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["guestReceipts.close"].exists)
        XCTAssertTrue(
            app.staticTexts.containing(
                NSPredicate(format: "label CONTAINS %@", "le droit de supprimer ces tests")
            ).firstMatch.waitForExistence(timeout: 10)
        )
    }

    func testIPadLandscapeKeepsPrimaryNavigationUsable() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"])
        try XCTSkipUnless(min(app.frame.width, app.frame.height) >= 600, "Gate réservé à une destination iPad")
        defer { XCUIDevice.shared.orientation = .portrait }

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(SignalQuestUITestSupport.waitForLandscape(app), "L'app ne passe pas en paysage sur iPad")

        for name in SignalQuestUITestSupport.tabs {
            let tab = SignalQuestUITestSupport.tab(named: name, in: app)
            XCTAssertTrue(tab.waitForExistence(timeout: 10), "Navigation \(name) absente en paysage")
            tab.tap()
            // Bandeau « Pays déduit » de la carte : 520 pt au plus, comme les bandeaux de l'app
            // (IOS-089, 29/11 ; il s'étirait sur toute la carte en paysage).
            if name == "Carte" {
                let banner = app.descendants(matching: .any)["map.deducedCountry"].firstMatch
                if banner.waitForExistence(timeout: 5) {
                    print("SQ_IPAD map.deducedCountry largeur \(banner.frame.width)")
                    XCTAssertLessThanOrEqual(banner.frame.width, 521, "Le bandeau « Pays déduit » s'étire sur la carte")
                } else {
                    print("SQ_IPAD map.deducedCountry absent")
                }
            }
        }
        SignalQuestUITestSupport.tab(named: "Profil", in: app).tap()
        XCTAssertTrue(app.descendants(matching: .any)["profile.displayName"].firstMatch.waitForExistence(timeout: 10))
    }

    func testRealSpeedtestRunWithInjectedAuthToken() throws {
        let token = ProcessInfo.processInfo.environment["SQ_AUTH_TOKEN"] ?? ""
        try XCTSkipUnless(!token.isEmpty, "Real speedtest QA requires SQ_AUTH_TOKEN")

        let app = XCUIApplication()
        app.launchEnvironment["SQ_AUTH_TOKEN"] = token
        app.sqLaunch()
        SignalQuestUITestSupport.completeOnboardingIfNeeded(in: app)

        let tester = SignalQuestUITestSupport.tab(named: "Tester", in: app)
        XCTAssertTrue(tester.waitForExistence(timeout: 20))
        tester.tap()

        let startButton = app.buttons["speedtest.start"]
        XCTAssertTrue(startButton.waitForExistence(timeout: 10))
        startButton.tap()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allowOnce = springboard.buttons["Autoriser une fois"]
        if allowOnce.waitForExistence(timeout: 3) {
            allowOnce.tap()
        }

        XCTAssertTrue(app.descendants(matching: .any)["speedtest.result"].firstMatch.waitForExistence(timeout: 120))
        let labels = app.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " | ")
        print("REAL_SPEEDTEST_LABELS: \(labels)")

        // Deux grands chiffres, puis la fiche du test (la même que depuis
        // l'historique) : la tuile « Données » l'ouvre.
        XCTAssertTrue(app.descendants(matching: .any)["speedtest.result.saved"].firstMatch.exists)
        let data = app.descendants(matching: .any)["speedtest.result.data"].firstMatch
        for _ in 0..<4 where data.exists && !data.isHittable { app.swipeUp() }
        if data.exists { data.tap() }
        XCTAssertTrue(app.descendants(matching: .any)["speedtest.detail.close"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["speedtest.detail.method"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["P90"].exists)
        XCTAssertFalse(app.staticTexts["P95"].exists)
        XCTAssertFalse(app.staticTexts["Ping médian"].exists)

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "SignalQuest real speedtest result"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testMessagesListAndDetailRender() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"])
        SignalQuestUITestSupport.openMessages(in: app)
        let inboxUnlockCancel = app.buttons["Annuler"].firstMatch
        if inboxUnlockCancel.waitForExistence(timeout: 3) { inboxUnlockCancel.tap() }
        let conversation = app.staticTexts["SignalQuest iOS"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 5))
        // The row text lives inside a hittable List button, so it isn't independently
        // hittable; tap its coordinate to forward the tap to the row.
        conversation.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        // Une bulle de texte est lue d'un bloc (« expéditeur : texte, heure »,
        // SOC-31) : on la cherche par son contenu, pas par un libellé exact.
        let bubble = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@",
            "Tu peux partager un post, une photo ou un speedtest vers cette conversation."
        )).firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 5))
    }

    /// Décision du 30/09 (E2E-02) : l'appel est permis dans une conversation
    /// chiffrée, mais jamais en silence — une confirmation dit qu'il n'est pas
    /// encore chiffré de bout en bout.
    func testEncryptedConversationAsksBeforeUnencryptedCall() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"], locale: "fr")
        defer { app.terminate() }
        SignalQuestUITestSupport.openMessages(in: app)
        let inboxUnlockCancel = app.buttons["Annuler"].firstMatch
        if inboxUnlockCancel.waitForExistence(timeout: 3) { inboxUnlockCancel.tap() }
        let conversation = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Conversation chiffrée")
        ).firstMatch
        XCTAssertTrue(conversation.waitForExistence(timeout: 5))
        conversation.tap()

        let callMenu = app.buttons["Appeler"]
        XCTAssertTrue(callMenu.waitForExistence(timeout: 5))
        callMenu.tap()
        let audio = app.buttons["Appel audio"]
        XCTAssertTrue(audio.waitForExistence(timeout: 5))
        audio.tap()
        let confirmation = app.alerts["Appel non chiffré de bout en bout"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        // Plus de 128 caractères : XCUIElementQuery refuse l'indice direct.
        XCTAssertTrue(confirmation.staticTexts.matching(NSPredicate(
            format: "label == %@",
            "Les messages de cette conversation restent chiffrés de bout en bout. L’appel, lui, ne l’est pas encore : il est protégé pendant le transport et passe par nos serveurs."
        )).firstMatch.exists)
        XCTAssertTrue(confirmation.buttons["Appeler quand même"].exists)
        confirmation.buttons["Annuler"].tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
    }

    func testEnglishEncryptedCallAsksBeforeUnencryptedCall() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"], locale: "en")
        defer { app.terminate() }
        SignalQuestUITestSupport.tab(named: "Community", in: app).tap()
        let messages = app.buttons["Messages"]
        XCTAssertTrue(messages.waitForExistence(timeout: 10))
        messages.tap()
        let inboxUnlockCancel = app.buttons["Cancel"].firstMatch
        if inboxUnlockCancel.waitForExistence(timeout: 3) { inboxUnlockCancel.tap() }

        let encrypted = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Conversation chiffrée")
        ).firstMatch
        XCTAssertTrue(encrypted.waitForExistence(timeout: 5))
        encrypted.tap()
        let callMenu = app.buttons["Call"]
        XCTAssertTrue(callMenu.waitForExistence(timeout: 5))
        callMenu.tap()
        let audio = app.buttons["Audio call"]
        XCTAssertTrue(audio.waitForExistence(timeout: 5))
        audio.tap()
        let confirmation = app.alerts["Call not end-to-end encrypted"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        XCTAssertTrue(confirmation.staticTexts.matching(NSPredicate(
            format: "label == %@",
            "Messages in this conversation stay end-to-end encrypted. The call isn’t yet: it is protected in transit and goes through our servers."
        )).firstMatch.exists)
        XCTAssertTrue(confirmation.buttons["Call anyway"].exists)
        confirmation.buttons["Cancel"].tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
    }

    func testPlainConversationCallMenuKeepsAudioAndVideo() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"], locale: "en")
        defer { app.terminate() }
        SignalQuestUITestSupport.tab(named: "Community", in: app).tap()
        let messages = app.buttons["Messages"]
        XCTAssertTrue(messages.waitForExistence(timeout: 10))
        messages.tap()
        let inboxUnlockCancel = app.buttons["Cancel"].firstMatch
        if inboxUnlockCancel.waitForExistence(timeout: 3) { inboxUnlockCancel.tap() }
        let plain = app.staticTexts["SignalQuest iOS"].firstMatch
        XCTAssertTrue(plain.waitForExistence(timeout: 5))
        plain.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let callMenu = app.buttons["Call"]
        XCTAssertTrue(callMenu.waitForExistence(timeout: 5))
        callMenu.tap()
        XCTAssertTrue(app.buttons["Audio call"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Video call"].exists)
    }

    /// Depuis la bascule, la réponse part chiffrée dans le tête-à-tête : plus de
    /// dialogue « sans chiffrement ». Un échec (données de démo) garde le brouillon.
    func testStoryReplyIsEncryptedAndKeepsDraftOnFailure() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"], locale: "fr")
        defer { app.terminate() }
        SignalQuestUITestSupport.tab(named: "Communauté", in: app).tap()
        let story = app.buttons["Story de Camille"]
        XCTAssertTrue(story.waitForExistence(timeout: 10))
        story.tap()

        let channel = app.staticTexts["story.reply.channel"]
        XCTAssertTrue(channel.waitForExistence(timeout: 5))
        XCTAssertEqual(channel.label, "Réponse privée, chiffrée de bout en bout")
        let input = app.textFields["story.reply.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("Bonjour")
        app.buttons["story.reply.send"].tap()

        XCTAssertTrue(app.descendants(matching: .any)["story.reply.error"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists, "Aucun dialogue de canal non chiffré")
        XCTAssertEqual(input.value as? String, "Bonjour")
        XCTAssertFalse(app.staticTexts["Envoyé"].exists)
    }

    func testEnglishStoryReplyIsEncryptedAndKeepsDraftOnFailure() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"], locale: "en")
        defer { app.terminate() }
        SignalQuestUITestSupport.tab(named: "Community", in: app).tap()
        let story = app.buttons["Camille's story"]
        XCTAssertTrue(story.waitForExistence(timeout: 10))
        story.tap()

        let channel = app.staticTexts["story.reply.channel"]
        XCTAssertTrue(channel.waitForExistence(timeout: 5))
        XCTAssertEqual(channel.label, "Private reply, end-to-end encrypted")
        let input = app.textFields["story.reply.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("Hello")
        app.buttons["story.reply.send"].tap()

        XCTAssertTrue(app.descendants(matching: .any)["story.reply.error"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertEqual(input.value as? String, "Hello")
        XCTAssertFalse(app.staticTexts["Sent"].exists)
    }

    /// Un 400 est un refus définitif : la valeur est abandonnée, le champ revient à la valeur
    /// enregistrée, l'écran le dit, et il n'y a plus rien à réessayer.
    func testSentinelleRefusedWebhookIsDroppedAndTheScreenSaysSo() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(
            app, arguments: ["--qa-sentinelle-alerts"],
            environment: ["SQ_QA_SENTINELLE_PATCH_STATUS": "400"], locale: "fr"
        )
        defer { app.terminate() }
        let input = app.textFields["sentinelle.webhook.input"]
        if !input.waitForExistence(timeout: 5) { app.buttons["sentinelle.qa.open"].tap() }
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("https://example.invalid/new-hook")
        app.buttons["sentinelle.webhook.save"].tap()
        XCTAssertTrue(app.staticTexts["sentinelle.save.error"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["sentinelle.save.retry"].waitForNonExistence(timeout: 3))
        XCTAssertNotEqual(input.value as? String, "https://example.invalid/new-hook")
        XCTAssertFalse(app.buttons["sentinelle.webhook.test"].exists, "aucun webhook n'a été enregistré")

        // Croix ronde de l'en-tête Halo (lot UI 1) : plus de bouton « Terminé » dans une capsule de verre.
        let close = app.buttons["sentinelle.alerts.close"]
        XCTAssertTrue(close.isHittable)
        close.tap()
        app.buttons["sentinelle.qa.open"].tap()
        XCTAssertNotEqual(app.textFields["sentinelle.webhook.input"].value as? String, "https://example.invalid/new-hook")
    }

    func testSentinelleRapidSwitchesSurvive503AndRetry() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(
            app, arguments: ["--qa-sentinelle-alerts"],
            environment: ["SQ_QA_SENTINELLE_PATCH_STATUS": "503"], locale: "fr"
        )
        defer { app.terminate() }
        let down = app.switches["sentinelle.notifyDown"]
        if !down.waitForExistence(timeout: 5) { app.buttons["sentinelle.qa.open"].tap() }
        XCTAssertTrue(down.waitForExistence(timeout: 5))
        down.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let up = app.switches["sentinelle.notifyUp"]
        XCTAssertTrue(up.waitForExistence(timeout: 5))
        up.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["sentinelle.save.error"].waitForExistence(timeout: 8))
        XCTAssertEqual(down.value as? String, "0")
        XCTAssertEqual(up.value as? String, "1")
        app.buttons["sentinelle.save.retry"].tap()
        XCTAssertTrue(app.buttons["sentinelle.save.retry"].waitForNonExistence(timeout: 8))
        // Croix ronde de l'en-tête Halo (lot UI 1) : plus de bouton « Terminé » dans une capsule de verre.
        let close = app.buttons["sentinelle.alerts.close"]
        XCTAssertTrue(close.isHittable)
        close.tap()
        app.buttons["sentinelle.qa.open"].tap()
        XCTAssertEqual(app.switches["sentinelle.notifyDown"].value as? String, "0")
        XCTAssertEqual(app.switches["sentinelle.notifyUp"].value as? String, "1")
    }

    func testSentinelleSaveErrorAndRetryRenderInEnglish() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(
            app, arguments: ["--qa-sentinelle-alerts"],
            // Panne passagère, une seule fois : un refus net (400) revient à la valeur enregistrée, sans
            // « Réessayer », et le banc refuse deux fois de suite en 503.
            environment: ["SQ_QA_SENTINELLE_PATCH_STATUS": "500"], locale: "en"
        )
        defer { app.terminate() }
        let input = app.textFields["sentinelle.webhook.input"]
        if !input.waitForExistence(timeout: 5) { app.buttons["sentinelle.qa.open"].tap() }
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("https://example.invalid/new-hook")
        app.buttons["sentinelle.webhook.save"].tap()
        let error = app.staticTexts["sentinelle.save.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 8))
        XCTAssertEqual(error.label, "Could not confirm the save. Check the values and try again.")
        app.buttons["sentinelle.save.retry"].tap()
        XCTAssertTrue(app.buttons["sentinelle.webhook.test"].waitForExistence(timeout: 8))
        // Croix ronde de l'en-tête Halo (lot UI 1), la même en anglais.
        let close = app.buttons["sentinelle.alerts.close"]
        XCTAssertTrue(close.isHittable)
        close.tap()
        app.buttons["sentinelle.qa.open"].tap()
        XCTAssertEqual(app.textFields["sentinelle.webhook.input"].value as? String, "https://example.invalid/new-hook")
    }

    func testCommentsFiftyFirstParentAndAuthorReturnKeepReadingPosition() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--qa-comments"], locale: "fr")
        defer { app.terminate() }
        let first = app.staticTexts["parent-0"]
        if !first.waitForExistence(timeout: 5) { app.buttons["comments.qa.open"].tap() }
        XCTAssertTrue(first.waitForExistence(timeout: 5))

        let loadMore = app.buttons["comments.loadMore"]
        for _ in 0..<24 {
            if loadMore.exists && loadMore.isHittable { break }
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(loadMore.isHittable, "La page 51 doit rester accessible dans la feuille")
        loadMore.tap()
        XCTAssertTrue(app.staticTexts["Impossible de charger les commentaires."].waitForExistence(timeout: 5))
        loadMore.tap()
        let last = app.staticTexts["parent-50"]
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "parent-49")).count, 1)

        let author = app.buttons["comment.author.parent-50"].firstMatch
        XCTAssertTrue(author.waitForExistence(timeout: 5))
        author.tap()
        // Profil Halo (13/10) : barre de navigation masquée, retour par le bouton rond.
        let name = app.staticTexts["profile.member.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.label, "Camille")
        app.buttons["profile.member.back"].tap()
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        let visibleAgain = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"), object: last
        )
        XCTAssertEqual(XCTWaiter.wait(for: [visibleAgain], timeout: 5), .completed,
                       "Le retour du profil doit conserver la lecture près du commentaire 51")
    }

    func testCommentsTwentyFirstReplyCanBeLoadedWithoutDuplicates() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--qa-comments-replies"], locale: "fr")
        defer { app.terminate() }
        let first = app.staticTexts["parent-0"]
        if !first.waitForExistence(timeout: 5) { app.buttons["comments.qa.open"].tap() }
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        app.buttons["comments.replies.parent-0"].tap()
        XCTAssertTrue(app.staticTexts["reply-0"].waitForExistence(timeout: 5))
        let loadMore = app.buttons["comments.replies.loadMore.parent-0"]
        for _ in 0..<8 {
            if loadMore.exists && loadMore.isHittable { break }
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(loadMore.isHittable)
        loadMore.tap()
        XCTAssertTrue(app.staticTexts["reply-20"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "reply-19")).count, 1)
    }

    func testProfilePhotosAndLeaderboardsRender() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"])
        SignalQuestUITestSupport.tab(named: "Profil", in: app).tap()
        XCTAssertTrue(app.descendants(matching: .any)["profile.displayName"].firstMatch.waitForExistence(timeout: 5))

        app.staticTexts["Photos"].tap()
        XCTAssertTrue(app.staticTexts["Photos"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Paris centre"].waitForExistence(timeout: 5))
        app.buttons["photos.back"].tap()

        app.staticTexts["Classements"].tap()
        // La carte « Ma progression » (en tête depuis le 25/11) et les cartes du
        // podium regroupent leurs enfants : on matche leurs labels combinés.
        let progress = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Ma progression'"))
            .firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        let camille = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Camille'"))
            .firstMatch
        XCTAssertTrue(camille.waitForExistence(timeout: 5))
        let speedShot = XCTAttachment(screenshot: app.screenshot())
        speedShot.name = "Leaderboards — onglet Vitesse"
        speedShot.lifetime = .keepAlways
        add(speedShot)

        // Onglet Points : les sessions de la période font partie de la ligne accessible
        // combinée (route commune depuis le 25/11). Les rangées sous le podium sont
        // matérialisées après défilement.
        app.buttons["Points"].tap()
        let fourthRow = app.descendants(matching: .any)["leaderboard.row.4"].firstMatch
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(fourthRow, in: app))
        XCTAssertTrue(fourthRow.label.contains("sessions"))
        let pointsShot = XCTAttachment(screenshot: app.screenshot())
        pointsShot.name = "Leaderboards — onglet Points"
        pointsShot.lifetime = .keepAlways
        add(pointsShot)
    }

    /// P0-03-03 — vrai parcours authentifié, sans mock d'auth dans l'app.
    ///
    /// Le même test est lancé en deux phases sur le même simulateur :
    /// 1. `switch` avec le backend local actif : A → brouillon → logout → B ;
    /// 2. `offline-relaunch` après arrêt du backend : B doit repartir de sa session
    ///    locale et ne toujours pas voir le brouillon de A.
    ///
    /// Le chemin du fichier 0600 et les identifiants restent exclusivement dans
    /// l'environnement du runner XCUITest. Ils ne sont jamais copiés dans
    /// `XCUIApplication.launchEnvironment` ni dans les arguments de l'app.
    func testAuthenticatedAccountSwitchKeepsDraftPrivate() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let fixturePath = environment["SQ_ACCOUNT_SWITCH_FIXTURE_PATH"] else {
            throw XCTSkip("Fixture P0-03-03 absente")
        }
        let phase = try XCTUnwrap(
            AccountSwitchPhase(rawValue: environment["SQ_ACCOUNT_SWITCH_PHASE"] ?? ""),
            "SQ_ACCOUNT_SWITCH_PHASE doit valoir switch ou offline-relaunch"
        )
        let fixture = try AccountSwitchFixture.loadSecurely(from: fixturePath)
        let draftSentinel = "P0-03-03-\(fixture.runId)-A-PRIVATE"
        let app = XCUIApplication()
        app.launchEnvironment = [:]
        XCTAssertNil(app.launchEnvironment["SQ_ACCOUNT_SWITCH_FIXTURE_PATH"])
        addTeardownBlock { app.terminate() }

        switch phase {
        case .switchAccounts:
            SignalQuestUITestSupport.launch(app, arguments: ["--reset-auth", "--qa-tab-profile"])
            login(fixture.users.a, in: app)
            assertAuthenticatedUser(fixture.users.a, in: app)

            relaunch(app, arguments: ["--qa-tab-community"])
            openComposer(in: app)
            let draft = composerTextField(in: app)
            if !composerText(in: draft).isEmpty {
                let clear = app.buttons["Supprimer le brouillon"]
                XCTAssertTrue(clear.waitForExistence(timeout: 5), "Ancien brouillon synthétique impossible à réinitialiser")
                clear.tap()
                let confirm = app.buttons["Supprimer"].firstMatch
                XCTAssertTrue(confirm.waitForExistence(timeout: 5), "La suppression du brouillon demande confirmation")
                confirm.tap()
            }
            XCTAssertEqual(composerText(in: composerTextField(in: app)), "", "Le compte A de fixture doit commencer sans ancien brouillon")
            draft.tap()
            draft.typeText(draftSentinel)
            XCTAssertEqual(composerText(in: composerTextField(in: app)), draftSentinel)
            app.buttons["composer.close"].tap()

            relaunch(app, arguments: ["--qa-tab-profile"])
            assertAuthenticatedUser(fixture.users.a, in: app)
            logoutFromProfile(in: app)
            login(fixture.users.b, in: app)
            assertAuthenticatedUser(fixture.users.b, in: app)
            relaunch(app, arguments: ["--qa-tab-community"])
            assertComposerDoesNotContain(draftSentinel, in: app)

        case .offlineRelaunch:
            // Aucun `--reset-auth` : on valide le cold start optimiste du compte B
            // avec les credentials et le cache utilisateur laissés par la phase 1.
            SignalQuestUITestSupport.launch(app, arguments: ["--qa-tab-profile"])
            assertAuthenticatedUser(fixture.users.b, in: app)
            relaunch(app, arguments: ["--qa-tab-community"])
            assertComposerDoesNotContain(draftSentinel, in: app)
        }
    }

    private func login(_ user: AccountSwitchFixture.User, in app: XCUIApplication) {
        let email = app.textFields["login.identifier"]
        let password = app.secureTextFields["Mot de passe"]
        XCTAssertTrue(email.waitForExistence(timeout: 15), "Champ e-mail absent")
        XCTAssertTrue(password.waitForExistence(timeout: 5), "Champ mot de passe absent")
        email.tap()
        email.typeText(user.email)
        password.tap()
        password.typeText(user.password)

        let submit = app.buttons["Se connecter"]
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(submit, in: app), "Bouton de connexion inaccessible")
        submit.tap()
        dismissNotificationPermissionIfPresent(in: app)
        XCTAssertTrue(
            SignalQuestUITestSupport.tab(named: "Profil", in: app).waitForExistence(timeout: 20),
            "La connexion locale n'a pas ouvert l'application"
        )
    }

    private func dismissNotificationPermissionIfPresent(in app: XCUIApplication) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let denyFrench = springboard.buttons["Ne pas autoriser"]
        let denyEnglish = springboard.buttons["Don’t Allow"]
        let deny = denyFrench.exists ? denyFrench : denyEnglish
        if deny.waitForExistence(timeout: 3) {
            deny.tap()
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5), "L'app ne revient pas au premier plan après la permission")
        }
    }

    private func assertAuthenticatedUser(_ user: AccountSwitchFixture.User, in app: XCUIApplication) {
        let displayName = app.descendants(matching: .any)["profile.displayName"].firstMatch
        XCTAssertTrue(displayName.waitForExistence(timeout: 15), "Profil authentifié absent")
        XCTAssertEqual(displayName.label, user.name, "Le profil visible n'est pas celui attendu")
    }

    private func logoutFromProfile(in app: XCUIApplication) {
        let logout = app.buttons["profile.logout"]
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(logout, in: app), "Déconnexion inaccessible")
        logout.tap()
        // La déconnexion se confirme (TRX-31).
        // La rangée du profil porte le même libellé : on vise le bouton du dialogue.
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@",
                                                       "Se déconnecter", "profile.logout")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Confirmation de déconnexion absente")
        confirm.tap()
        XCTAssertTrue(app.buttons["Se connecter"].waitForExistence(timeout: 20), "Le logout n'a pas rouvert la connexion")
    }

    private func openComposer(in app: XCUIApplication) {
        let create = app.buttons["Créer une publication"]
        XCTAssertTrue(create.waitForExistence(timeout: 15), "Action de création absente")
        create.tap()
        XCTAssertTrue(composerTextField(in: app).waitForExistence(timeout: 10), "Champ du brouillon absent")
    }

    private func assertComposerDoesNotContain(_ sentinel: String, in app: XCUIApplication) {
        openComposer(in: app)
        let draft = composerTextField(in: app)
        XCTAssertEqual(composerText(in: draft), "", "Le compte B voit un brouillon privé qui ne lui appartient pas")
        XCTAssertNotEqual(composerText(in: draft), sentinel)
        app.buttons["composer.close"].tap()
    }

    private func composerTextField(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["feed.composer.text"].firstMatch
    }

    private func composerText(in element: XCUIElement) -> String {
        let placeholder = "Quoi de neuf sur le réseau ?"
        guard let value = element.value as? String, value != placeholder else { return "" }
        return value
    }

    private func relaunch(_ app: XCUIApplication, arguments: [String]) {
        app.terminate()
        SignalQuestUITestSupport.launch(app, arguments: arguments)
    }
}

private enum AccountSwitchPhase: String {
    case switchAccounts = "switch"
    case offlineRelaunch = "offline-relaunch"
}

private struct AccountSwitchFixture: Decodable {
    struct User: Decodable {
        let id: String
        let email: String
        let password: String
        let name: String

        fileprivate var isValid: Bool {
            !id.isEmpty && !email.isEmpty && email.contains("@") && !password.isEmpty && !name.isEmpty
        }
    }

    struct Users: Decodable {
        let a: User
        let b: User

        enum CodingKeys: String, CodingKey {
            case a = "A"
            case b = "B"
        }
    }

    let version: Int
    let runId: String
    let baseUrl: String
    let users: Users

    static func loadSecurely(from path: String) throws -> Self {
        let fileURL = URL(fileURLWithPath: path)
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
        guard permissions & 0o777 == 0o600,
              attributes[.type] as? FileAttributeType == .typeRegular else {
            throw AccountSwitchFixtureError.insecureFile
        }
        let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        guard data.count <= 64 * 1024 else { throw AccountSwitchFixtureError.invalidFixture }
        let fixture = try JSONDecoder().decode(Self.self, from: data)
        guard fixture.version == 1,
              !fixture.runId.isEmpty,
              fixture.users.a.isValid,
              fixture.users.b.isValid,
              fixture.users.a.id != fixture.users.b.id,
              fixture.users.a.email != fixture.users.b.email,
              let url = URLComponents(string: fixture.baseUrl),
              url.scheme == "http",
              url.host == "127.0.0.1",
              url.port == 4182,
              url.path.isEmpty || url.path == "/" else {
            throw AccountSwitchFixtureError.invalidFixture
        }
        return fixture
    }
}

private enum AccountSwitchFixtureError: Error {
    case insecureFile
    case invalidFixture
}
