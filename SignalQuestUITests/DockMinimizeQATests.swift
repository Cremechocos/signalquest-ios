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
        // Recette écrite pour la barre de l'iPhone : sur iPad, le fil de démonstration tient dans
        // la page et ne défile pas (la barre ne se replie donc pas).
        try XCTSkipIf(SignalQuestUITestSupport.isPad, "Repli de la barre au défilement : recette iPhone")
        let app = XCUIApplication()
        let token = ProcessInfo.processInfo.environment["SQ_AUTH_TOKEN"] ?? ""
        if token.isEmpty {
            app.launchArguments += ["--mock-auth"]
        } else {
            app.launchEnvironment["SQ_AUTH_TOKEN"] = token
        }
        app.launchArguments += ["--qa-legacy-dock", "-sq_liquidGlass_enabled", "NO"]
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

    func testGlassDockFoldsLeftAndReopensByTapAndReverseScroll() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Liquid Glass requiert iOS 26") }
        let app = XCUIApplication()
        var arguments = [
            "--mock-auth", "--qa-tab-community", "-sq_liquidGlass_enabled", "YES",
            "-sq_fieldMode_enabled", "NO"
        ]
        // Sans photo vide de 200 pt, les deux publications de démo peuvent
        // tenir sans défilement. Utiliser le fil illustré si disponible, sinon
        // faire grandir le texte comme sur iPad pour exercer un vrai défilement.
        let env = ProcessInfo.processInfo.environment
        var environment = ["SQ_COMMUNITY_QA_SCOPE": UUID().uuidString]
        var firstID = "feed.item.demo-post-1"
        #if DEBUG && targetEnvironment(simulator)
        if let raw = env["SQ_COMMUNITY_QA_PORT"] ?? env["TEST_RUNNER_SQ_COMMUNITY_QA_PORT"],
           let port = UInt16(raw), port > 1023 {
            environment["SQ_COMMUNITY_QA"] = "1"
            environment["SQ_COMMUNITY_QA_PORT"] = raw
            environment["SQ_COMMUNITY_QA_SCENARIO"] = "matrix"
            firstID = "feed.item.halo-photo-1"
        }
        #endif
        let shortDemo = environment["SQ_COMMUNITY_QA"] == nil
        if shortDemo {
            arguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraLarge.rawValue]
        }
        SignalQuestUITestSupport.launch(app, arguments: arguments, environment: environment, locale: "fr")
        defer { app.terminate() }
        let dock = app.descendants(matching: .any)["main.navigation"].firstMatch
        let community = dock.buttons["Communauté"].firstMatch
        let home = dock.buttons["Accueil"].firstMatch
        let collapsed = app.buttons["dock.collapsed"].firstMatch
        XCTAssertTrue(community.waitForExistence(timeout: 20))
        XCTAssertTrue(community.isSelected)
        XCTAssertTrue(SignalQuestUITestSupport.selectFeed("forYou", in: app))
        XCTAssertTrue(app.descendants(matching: .any)[firstID].firstMatch
            .waitForExistence(timeout: 15))

        // Les deux cartes courtes peuvent encore tenir en entier sur iPad.
        // Le paysage donne une hauteur de lecture réellement défilable.
        let rotate = shortDemo && min(app.frame.width, app.frame.height) >= 600
        let previousOrientation = XCUIDevice.shared.orientation
        defer { if rotate { XCUIDevice.shared.orientation = previousOrientation } }
        if rotate {
            XCUIDevice.shared.orientation = .landscapeLeft
            XCTAssertTrue(SignalQuestUITestSupport.waitForLandscape(app))
        }

        // Après la rotation, le cadre animé de la barre peut encore être à la
        // position du portrait. La colonne de 560 pt est centrée dans la fenêtre.
        let bounds = rotate ? app.frame : dock.frame
        let columnLeft = bounds.midX - min(bounds.width, 560) / 2
        // Le milieu du fil évite le geste horizontal qui change d'onglet sur la barre.
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.64))
        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.31))
        lower.press(forDuration: 0.05, thenDragTo: upper)
        XCTAssertTrue(collapsed.waitForExistence(timeout: 5))
        XCTAssertTrue(home.waitForNonExistence(timeout: 5))
        XCTAssertEqual(dock.buttons.count, 1, "Seul le bouton de réouverture doit rester accessible")
        XCTAssertTrue(collapsed.isHittable)
        XCTAssertEqual(collapsed.label, "Communauté")
        XCTAssertEqual(collapsed.frame.minX, columnLeft + 23, accuracy: 1)
        XCTAssertEqual(collapsed.frame.width, collapsed.frame.height, accuracy: 1)
        XCTAssertGreaterThanOrEqual(collapsed.frame.width, 44)
        snap(app, "glass-gauche")

        // Revenir en arrière libère assez de course même sur un fil court.
        upper.press(forDuration: 0.05, thenDragTo: lower)
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        XCTAssertTrue(community.isSelected)
        lower.press(forDuration: 0.05, thenDragTo: upper)
        XCTAssertTrue(collapsed.waitForExistence(timeout: 5))
        collapsed.tap()
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        XCTAssertEqual(dock.buttons.count, 5)
        XCTAssertTrue(community.isSelected)
        home.tap()
        XCTAssertTrue(waitForSelected(home))
    }

    /// Barre A (22/12) : la commande Publier est un rond de 56 pt flottant au-dessus de la barre,
    /// à droite ; la barre garde ses cinq icônes à leurs places, sans rien lui retirer.
    func testCommunityComposeButtonFloatsAboveTheDock() throws {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--qa-legacy-dock", "--qa-tab-community"],
                                        locale: "fr")
        defer { app.terminate() }

        let compose = app.buttons["community.header.action.publish"].firstMatch
        let dock = app.descendants(matching: .any)["main.navigation"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 20), "Crayon absent du fil")
        XCTAssertTrue(dock.exists, "Dock absent")
        snap(app, "dock-crayon")
        let mode = app.buttons["feed.mode"].firstMatch
        XCTAssertGreaterThanOrEqual(mode.frame.height, 43.99)
        let icons = dock.buttons.allElementsBoundByIndex.map(\.frame).filter { !$0.isEmpty }
        XCTAssertEqual(icons.count, 5)
        for icon in icons {
            XCTAssertFalse(compose.frame.intersects(icon), "Le crayon empiète sur le dock")
            XCTAssertGreaterThanOrEqual(icon.width, 43.9)
            XCTAssertLessThanOrEqual(compose.frame.maxY, icon.minY, "Le crayon n'est pas au-dessus de la barre")
        }
        XCTAssertEqual(compose.frame.width, 56, accuracy: 1)
        XCTAssertEqual(compose.frame.height, 56, accuracy: 1)
        XCTAssertGreaterThan(compose.frame.midX, app.frame.midX, "Le crayon doit être à droite")
        XCTAssertTrue(compose.isHittable, "Crayon hors d'atteinte")
        compose.tap()
        let close = app.buttons["composer.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 10), "Le crayon n'ouvre pas le compositeur")
        close.tap()
    }

    /// Les messages passagers de Mes identifications et de Logs antennes se posent au-dessus
    /// du dock et de son fondu (relevé du 16/12) : accrochés après le fond de page, comme
    /// l'était le crayon, ils se calaient derrière le dock. `--qa-bottom-notices` les affiche
    /// sans retirer ni identifier quoi que ce soit.
    /// Mes identifications et Logs antennes s'ouvrent dans « ton espace », où aucun dock ne se pose
    /// sous l'écran (relecture du 17/12) : leur message passager se pose en bas de l'écran, au-dessus
    /// de l'indicateur d'accueil, sans garder la place d'un dock absent (il flottait ~100 pt plus haut).
    /// Refermer le tiroir en glissant vers la gauche sur une rangée n'ouvre pas la rangée (bug
    /// d'Alexandre du 17/12) : le relâché validait aussi la rangée, le tiroir se refermait sur un écran
    /// poussé et se rouvrait ensuite en pleine largeur, ou sur une page au hasard.
    func testLeftSwipeOnADrawerRowClosesWithoutOpeningIt() throws {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--qa-legacy-dock", "--qa-tab-profile"], locale: "fr")
        defer { app.terminate() }
        let row = app.buttons["profile.menu.measurements"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "Rangée « Mes mesures » absente")
        Thread.sleep(forTimeInterval: 0.6)
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)))
        let drawer = app.descendants(matching: .any)["account.drawer"].firstMatch
        XCTAssertTrue(drawer.waitForNonExistence(timeout: 5), "Le tiroir ne s'est pas refermé")
        XCTAssertFalse(app.buttons["measurements.back"].firstMatch.exists, "La rangée s'est ouverte en refermant le tiroir")
        guard let account = app.buttons.matching(identifier: "header.account").allElementsBoundByIndex
            .first(where: { $0.isHittable }) else { return XCTFail("Avatar absent") }
        account.tap()
        XCTAssertTrue(drawer.waitForExistence(timeout: 5), "Le tiroir ne s'est pas rouvert")
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertLessThan(drawer.frame.width, app.frame.width - 1, "Le tiroir s'est rouvert en pleine largeur (\(drawer.frame))")
        XCTAssertFalse(app.buttons["measurements.back"].firstMatch.exists, "Une page s'est ouverte toute seule")
    }

    func testDrawerToastsSitAtTheScreenBottom() throws {
        for (entry, toastID) in [("Mes identifications", "identifications.toast"), ("Logs antennes", "radioLogs.toast")] {
            let app = XCUIApplication()
            SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--qa-legacy-dock", "--qa-tab-profile",
                                                             "--qa-bottom-notices"], locale: "fr")
            let dock = app.descendants(matching: .any)["main.navigation"].firstMatch
            XCTAssertTrue(dock.waitForExistence(timeout: 20), "Dock absent")
            let row = app.staticTexts[entry].firstMatch
            XCTAssertTrue(dragUntilHittable(row, in: app), "Entrée « \(entry) » introuvable dans ton espace")
            row.tap()
            let toast = app.descendants(matching: .any)[toastID].firstMatch
            XCTAssertTrue(toast.waitForExistence(timeout: 15), "Message passager absent : \(toastID)")
            Thread.sleep(forTimeInterval: 1)
            snap(app, "drawer-\(toastID)")
            let screenBottom = app.frame.maxY
            XCTAssertLessThanOrEqual(toast.frame.maxY, screenBottom - 34,
                                     "\(toastID) sur l'indicateur d'accueil : \(toast.frame) / bas \(screenBottom)")
            XCTAssertGreaterThanOrEqual(toast.frame.maxY, screenBottom - 110,
                                        "\(toastID) flotte à la place d'un dock absent : \(toast.frame) / bas \(screenBottom)")
            app.terminate()
        }
    }

    /// La barre d'erreur d'action (Appels, Rappels, Messages enregistrés et programmés) se
    /// pose au-dessus du dock et de son fondu. Vérifiée sur Appels, ouverte depuis l'onglet Messages.
    func testActionErrorBarSitsAboveTheDock() throws {
        let app = XCUIApplication()
        // Appels est dans l'onglet Messages depuis la refonte de la navigation (16/12).
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--qa-legacy-dock", "--qa-tab-messages",
                                                         "--qa-bottom-notices"], locale: "fr")
        defer { app.terminate() }
        let dock = app.descendants(matching: .any)["main.navigation"].firstMatch
        XCTAssertTrue(dock.waitForExistence(timeout: 20), "Dock absent")
        let dockTop = dock.frame.minY
        // Appels est dans la feuille « Toutes ⌄ » depuis la page Messages allégée (16/12).
        let mode = app.buttons["messages.mode"].firstMatch
        XCTAssertTrue(mode.waitForExistence(timeout: 20), "« Toutes ⌄ » absent de l'onglet Messages")
        mode.tap()
        let calls = app.buttons["messages.calls"].firstMatch
        XCTAssertTrue(calls.waitForExistence(timeout: 10), "« Appels » absent de la feuille de Messages")
        calls.tap()
        let bar = app.staticTexts["Le retrait n’a pas abouti. Réessaie."].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 15), "Barre d'erreur absente de la page Appels")
        Thread.sleep(forTimeInterval: 1)
        snap(app, "dock-action-error-bar")
        XCTAssertLessThanOrEqual(bar.frame.maxY, dockTop + 1,
                                 "Barre d'erreur sous le dock : \(bar.frame) / haut du dock \(dockTop)")
    }

    /// Défile par coordonnées, au milieu de l'écran : un `swipeUp` peut partir du dock, qui
    /// suit le doigt, et changer d'onglet.
    private func dragUntilHittable(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        for _ in 0..<8 {
            if element.exists && element.isHittable { return true }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)))
        }
        return element.exists && element.isHittable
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

    /// La loupe suit le glissé sur le verre. Relâcher sur une autre icône ne doit
    /// ni activer le menu d’appui long ni déclencher le tap de l’icône de départ.
    func testGlassDockScrubsFromHomeToTestAndBack() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Liquid Glass requiert iOS 26") }
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: [
            "--mock-auth", "--demo-data", "-sq_liquidGlass_enabled", "YES", "-sq_fieldMode_enabled", "NO",
            "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.large.rawValue,
        ], locale: "fr")
        defer { app.terminate() }

        let dock = app.descendants(matching: .any)["main.navigation"].firstMatch
        let home = dock.buttons["Accueil"].firstMatch
        let test = dock.buttons["Tester"].firstMatch
        let menu = app.descendants(matching: .any)["dock.quick.menu"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 20))
        XCTAssertTrue(home.isSelected)
        XCTAssertTrue(test.exists)

        func scrub(from origin: XCUIElement, to destination: XCUIElement, pageControl: String) {
            let center = CGVector(dx: 0.5, dy: 0.5)
            let start = origin.coordinate(withNormalizedOffset: center)
            let end = destination.coordinate(withNormalizedOffset: center)
            // Environ 1,4 s de mouvement indépendamment de la largeur du dock.
            // Les 10 premiers points doivent être franchis avant les 380 ms de l’appui long.
            let distance = abs(destination.frame.midX - origin.frame.midX)
            let velocity = XCUIGestureVelocity(rawValue: max(80, distance / 1.4))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: velocity, thenHoldForDuration: 0.1)
            XCTAssertTrue(waitForSelected(destination), "La sélection doit rester sur l’onglet du relâché")
            XCTAssertFalse(origin.isSelected)
            XCTAssertFalse(menu.exists, "Un glissé ne doit pas ouvrir les actions rapides")
            let buttons = dock.buttons.allElementsBoundByIndex
            XCTAssertEqual(buttons.count, 5)
            XCTAssertEqual(buttons.filter(\.isSelected).count, 1)
            XCTAssertTrue(buttons.allSatisfy { $0.isEnabled && !$0.label.isEmpty })
            // Le voile est caché à VoiceOver. Vérifier la commande de la page qui doit redevenir accessible.
            let control = app.buttons[pageControl].firstMatch
            XCTAssertTrue(control.waitForExistence(timeout: 5), pageControl)
            // Le retour de la pile et son fondu peuvent finir après la mise à jour
            // du trait isSelected. Attendre la cible réelle, puis exercer l’action.
            let reachable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: control)
            XCTAssertEqual(XCTWaiter.wait(for: [reachable], timeout: 4), .completed, "La page reste masquée après le glissé")
        }

        scrub(from: home, to: test, pageControl: "speedtest.mode")
        snap(app, "glass-glisse-tester")
        scrub(from: test, to: home, pageControl: "home.customize")
        snap(app, "glass-glisse-accueil")
        app.buttons["home.customize"].firstMatch.tap()
        let options = app.buttons["home.editor.options"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        let cancel = app.buttons["home.editor.cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(home.waitForExistence(timeout: 5))

        // Après l’aller-retour, un appui immobile doit encore ouvrir les actions sans changer de page.
        home.press(forDuration: 0.8)
        let action = app.buttons["dock.quick.runTest"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        XCTAssertTrue(home.isSelected)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(action.waitForNonExistence(timeout: 5))
        XCTAssertTrue(home.isSelected)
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

    /// Lot 2 de la refonte (16/12) : un appui long sur Messages dans la barre ouvre ses actions
    /// rapides, les conversations récentes puis « Nouveau message », qui ouvre l'onglet.
    func testLongPressOnMessagesOpensItsQuickActions() throws {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"], locale: "fr")
        defer { app.terminate() }
        let dock = app.descendants(matching: .any)["main.navigation"].firstMatch
        XCTAssertTrue(dock.waitForExistence(timeout: 20), "Barre absente")
        // Les récents viennent de la lecture du badge de Messages, faite au lancement.
        Thread.sleep(forTimeInterval: 3)
        let messages = dock.buttons["Messages"].firstMatch
        XCTAssertTrue(messages.exists, "Messages absent de la barre")
        messages.press(forDuration: 0.8)
        let newMessage = app.buttons["dock.quick.newMessage"].firstMatch
        XCTAssertTrue(newMessage.waitForExistence(timeout: 5), "« Nouveau message » absent des actions rapides")
        let recents = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dock.quick.conversation.'")).count
        print("SQ_DOCK actions rapides de Messages : \(recents) conversation(s) récente(s)")
        snap(app, "dock-quick-actions-messages")
        XCTAssertTrue(app.descendants(matching: .any)["home.greeting"].firstMatch.exists,
                      "l'appui long ne change pas d'onglet")
        newMessage.tap()
        XCTAssertTrue(newMessage.waitForNonExistence(timeout: 5), "La feuille ne se ferme pas")
        XCTAssertTrue(app.descendants(matching: .any)["messages.title"].firstMatch.waitForExistence(timeout: 10)
                      || app.navigationBars.firstMatch.waitForExistence(timeout: 2),
                      "« Nouveau message » n'ouvre pas Messages")
    }

    /// Comme dans l'app Claude : appui long sur Messages, puis, sans lever le doigt, glissé
    /// jusqu'à Communauté ; la carte passe à « Publier » et reste ouverte au relâché ; un toucher
    /// sur la page effacée la referme sans changer d'onglet.
    func testLongPressThenSlideMovesTheQuickActionsToTheHoveredTab() throws {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"], locale: "fr")
        defer { app.terminate() }
        let dock = app.descendants(matching: .any)["main.navigation"].firstMatch
        XCTAssertTrue(dock.waitForExistence(timeout: 20), "Barre absente")
        let messages = dock.buttons["Messages"].firstMatch
        let community = dock.buttons["Communauté"].firstMatch
        XCTAssertTrue(messages.exists && community.exists, "Icônes absentes de la barre")
        messages.press(forDuration: 0.8, thenDragTo: community)
        let publish = app.buttons["dock.quick.newPost"].firstMatch
        XCTAssertTrue(publish.waitForExistence(timeout: 5), "La carte n'est pas passée à Communauté")
        XCTAssertFalse(app.buttons["dock.quick.newMessage"].exists, "La carte de Messages est restée")
        snap(app, "dock-quick-menu-community")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(publish.waitForNonExistence(timeout: 5), "Un toucher hors de la carte ne la referme pas")
        XCTAssertTrue(app.descendants(matching: .any)["home.greeting"].firstMatch.exists,
                      "Refermer la carte ne change pas d'onglet")
    }

    /// Retour d'Alexandre du 17/12 : le papier monte sous l'heure et descend sous la barre (plus de
    /// bandes blanches), et glisser vers la droite depuis le bord gauche ouvre « ton espace ».
    func testPaperReachesTheScreenEdgesAndAnEdgeSwipeOpensTheDrawer() throws {
        // Les mesures des bords (bandes, pied du tiroir) valent pour l'iPhone ; le glissé, pour les deux.
        let isPhone = !SignalQuestUITestSupport.isPad
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"], locale: "fr")
        defer { app.terminate() }
        let greeting = app.descendants(matching: .any)["home.greeting"].firstMatch
        XCTAssertTrue(greeting.waitForExistence(timeout: 20), "Accueil absent")
        Thread.sleep(forTimeInterval: 2)
        let shot = app.screenshot()
        snap(app, "paper-edges-home")
        let image = try XCTUnwrap(shot.image.cgImage)
        func isWhite(_ x: Int, _ y: Int) -> Bool {
            guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return false }
            let offset = y * image.bytesPerRow + x * (image.bitsPerPixel / 8)
            let channels = [bytes[offset], bytes[offset + 1], bytes[offset + 2]]
            return channels.allSatisfy { $0 >= 252 }
        }
        // Bord gauche, sous l'heure et sous la barre : jamais le blanc de la fenêtre.
        if isPhone {
            XCTAssertFalse(isWhite(4, 6), "Bande blanche sous l'heure")
            XCTAssertFalse(isWhite(4, image.height - 6), "Bande blanche sous la barre")
        }

        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end)
        let drawer = app.descendants(matching: .any)["account.drawer"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 5), "Le glissé depuis le bord n'ouvre pas ton espace")
        snap(app, "edge-swipe-drawer")
        // Le pied du tiroir (Réglages) touche le bas de l'écran : aucune rangée de la liste dessous.
        let settings = app.buttons["profile.settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "Réglages absent du pied du tiroir")
        let drawerShot = try XCTUnwrap(app.screenshot().image.cgImage)
        let scale = CGFloat(drawerShot.width) / app.frame.width
        let data = try XCTUnwrap(drawerShot.dataProvider?.data)
        let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
        var inked = 0
        // À gauche de l'indicateur d'accueil, sous la rangée Réglages : que du papier.
        let bottom = drawerShot.height - 2
        let first = min(bottom, max(0, Int((settings.frame.maxY + 8) * scale)))
        if isPhone { XCTAssertGreaterThan(settings.frame.maxY, app.frame.maxY - app.frame.height * 0.12) }
        for y in first..<bottom {
            for x in Int(16 * scale)..<Int(110 * scale) {
                let offset = y * drawerShot.bytesPerRow + x * (drawerShot.bitsPerPixel / 8)
                if Int(bytes[offset]) + Int(bytes[offset + 1]) + Int(bytes[offset + 2]) < 3 * 150 { inked += 1 }
            }
        }
        XCTAssertEqual(inked, 0, "Une rangée du tiroir passe sous Réglages, jusqu'au bas de l'écran")
        app.buttons["account.close"].firstMatch.tap()
        XCTAssertTrue(drawer.waitForNonExistence(timeout: 5), "Le tiroir ne se referme pas")
    }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
