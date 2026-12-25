import XCTest

/// Settings-only checks. Simulator cases require the verified loopback:9 app;
/// physical cases require the separate Beta QA app with isolated origins.
/// No case starts a throughput measurement or an active Drive Test.
@MainActor
final class SpeedtestPublicationSettingsQATests: XCTestCase {
    func testPhysicalFrenchSettingsAndIdleBackgroundReturn() throws {
        try checkPhysicalSettings(locale: "fr")
    }

    func testPhysicalEnglishSettingsAndIdleBackgroundReturn() throws {
        try checkPhysicalSettings(locale: "en")
    }

    private func checkPhysicalSettings(locale: String) throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires the separate physical Beta recipe")
        #else
        let qaRecipe = ProcessInfo.processInfo.environment["SQ_PHYSICAL_SETTINGS_QA"]
            ?? ProcessInfo.processInfo.environment["TEST_RUNNER_SQ_PHYSICAL_SETTINGS_QA"]
        guard qaRecipe == "beta-isolated-verified" else {
            throw XCTSkip("First verify the Beta QA signature and isolated API origins")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launchGuest(locale: locale)
        defer { app.terminate() }
        try openAndInspectSettings(app, locale: locale)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.activate()
        let start = app.buttons[locale == "fr" ? "Démarrer le Drive Test" : "Start Drive Test"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        for (identifier, value) in [("drivetest.interval", "1 km"),
                                    ("drivetest.dataCap", locale == "fr" ? "2 Go" : "2 GB")] {
            XCTAssertTrue(app.descendants(matching: .any)[identifier].firstMatch.label.contains(value))
        }
        XCTAssertFalse(app.buttons["Arrêter le drive test"].exists)
        capture(app, name: "physical-\(locale)-idle-background-return")
        #endif
    }

    func testFrenchGuestPublicationNoticeOnSmallIPhoneWithLegacyOptOuts() throws {
        try checkRecipeOptIn()
        let app = launchGuest(locale: "fr")
        defer { app.terminate() }
        XCTAssertLessThanOrEqual(min(app.frame.width, app.frame.height), 390,
                                 "Use the dedicated small iPhone QA destination")
        try openAndInspectSettings(app, locale: "fr")
    }

    func testEnglishGuestPublicationNoticeOnIPadWithLegacyOptOuts() throws {
        try checkRecipeOptIn()
        let app = launchGuest(locale: "en")
        defer { app.terminate() }
        XCTAssertGreaterThanOrEqual(min(app.frame.width, app.frame.height), 600,
                                    "Use the dedicated iPad QA destination")
        try openAndInspectSettings(app, locale: "en")
    }

    private func checkRecipeOptIn() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("This settings recipe is restricted to QA simulators")
        #endif
        let environment = ProcessInfo.processInfo.environment
        let optIn = environment["SQ_SPEEDTEST_SETTINGS_QA"]
            ?? environment["TEST_RUNNER_SQ_SPEEDTEST_SETTINGS_QA"]
        guard optIn == "loopback-9-verified" else {
            throw XCTSkip("First verify the built app API/app Info.plist URLs equal http://127.0.0.1:9")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func launchGuest(locale: String) -> XCUIApplication {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: [
            "--reset-auth", "--reset-onboarding",
            "-speedtest_publish_to_map", "NO",
            "-privacy_share_exact_measurements", "NO",
            "-drivetest_mode", "coverage"
        ], environment: [
            "SQ_QA_SPEEDTEST_AUTORUN": "0",
            "SQ_QA_SPEEDTEST_EXIT": "0"
        ], locale: locale)
        capture(app, name: "publication-\(locale)-login")
        SignalQuestUITestSupport.enterGuestApplication(app, tab: "speed", locale: locale)
        XCTAssertTrue(app.buttons["speedtest.settings"].waitForExistence(timeout: 15))
        capture(app, name: "publication-\(locale)-guest-idle")
        return app
    }

    private func openAndInspectSettings(_ app: XCUIApplication, locale: String) throws {
        // Les réglages s'ouvrent par la ligne « 1 test · Serveur auto · 10 s par sens » sous le
        // GO (refonte de la navigation du 16/12 : plus de menu ⋯ dans l'en-tête).
        let settings = app.buttons["speedtest.settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertTrue(settings.isHittable)
        settings.tap()
        XCTAssertTrue(app.staticTexts[locale == "fr" ? "Réglages du test" : "Test settings"]
            .waitForExistence(timeout: 10), "Settings sheet not presented in expected language")
        // Initialiser par le vrai contrôle : un argument UserDefaults imposé
        // au lancement empêcherait ensuite AppStorage de changer de valeur.
        app.buttons["speedtest.settings.burst.1"].firstMatch.tap()
        capture(app, name: "publication-\(locale)-settings-top")

        XCTAssertFalse(app.staticTexts["speedtest.publication.info"].exists)
        assertNoPublicationSwitches(app)

        // Plus d'option « Trajet » ni de plafond ici : mesurer en roulant,
        // c'est le Drive Test, qui a ses propres réglages.
        XCTAssertFalse(app.buttons[locale == "fr" ? "Trajet" : "Route"].exists)
        XCTAssertFalse(app.staticTexts[locale == "fr" ? "Plafond de données" : "Data cap"].exists)
        // Le serveur s'ouvre sur sa propre page « Serveur de test ».
        let advanced = app.buttons["speedtest.settings.advanced"].firstMatch
        XCTAssertTrue(advanced.isHittable)
        advanced.tap()
        XCTAssertTrue(app.buttons["Cloudflare"].waitForExistence(timeout: 5))
        capture(app, name: "measurement-\(locale)-advanced-settings")
        app.buttons["speedtest.server.back"].firstMatch.tap()

        // Confirm normal dismissal without touching any measurement action.
        let done = app.buttons["speedtest.settings.close"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertTrue(done.isHittable)
        done.tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        capture(app, name: "publication-\(locale)-guest-still-idle")
        // Drive Test est un mode de Tester (16/12) : « Débit ⌄ », puis la capsule de l'onglet.
        XCTAssertTrue(SignalQuestUITestSupport.selectSpeedtestMode("driveTest", in: app))
        let openDrive = app.descendants(matching: .any)["speedtest.driveTest"].firstMatch
        XCTAssertTrue(openDrive.waitForExistence(timeout: 5))
        openDrive.tap() // Opens the dedicated controller; never starts a measurement.
        let acknowledge = app.buttons[locale == "fr" ? "J'ai compris" : "Got it"]
        if acknowledge.waitForExistence(timeout: 3) {
            XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(acknowledge, in: app))
            acknowledge.tap() // Information only; never starts a drive test.
            XCTAssertTrue(acknowledge.waitForNonExistence(timeout: 5))
        }
        let purpose = locale == "fr" ? "Pendant ton trajet" : "During your trip"
        XCTAssertTrue(app.staticTexts[purpose].waitForExistence(timeout: 10))
        capture(app, name: "measurement-\(locale)-drive-controls")
        for (identifier, choice) in [("drivetest.interval", "1 km"),
                                      ("drivetest.dataCap", locale == "fr" ? "2 Go" : "2 GB")] {
            let control = app.descendants(matching: .any)[identifier].firstMatch
            XCTAssertTrue(control.waitForExistence(timeout: 5))
            XCTAssertTrue(app.frame.contains(control.frame))
            // SwiftUI menu pickers can report isHittable=false on iOS27;
            // prove the actual touch, menu and selected value instead.
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let option = app.buttons[choice].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 5))
            option.tap()
            XCTAssertTrue(control.label.contains(choice))
        }
        XCTAssertFalse(app.buttons["Les deux"].exists)
        XCTAssertFalse(app.buttons["Couverture"].exists)
        XCTAssertTrue(app.buttons[locale == "fr" ? "Démarrer le Drive Test" : "Start Drive Test"].exists)
        capture(app, name: "measurement-\(locale)-drive-test-no-coverage")
    }

    private func assertNoPublicationSwitches(_ app: XCUIApplication) {
        for label in ["Publier sur la carte communautaire", "Publish to the community map",
                      "Partager ma position exacte pour ce test", "Share my exact location for this test"] {
            XCTAssertFalse(app.switches.matching(NSPredicate(format: "label CONTAINS %@", label))
                .firstMatch.exists, "Obsolete publication opt-out remains: \(label)")
        }
    }

    private func capture(_ app: XCUIApplication, name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let accessibility = XCTAttachment(string: app.debugDescription)
        accessibility.name = name + "-AX"
        accessibility.lifetime = .keepAlways
        add(accessibility)
    }
}

#if targetEnvironment(simulator)
/// Mesures synthétiques sur l’app de QA compilée avec les deux origines neutralisées.
@MainActor
final class SpeedtestPreparationQATests: XCTestCase {
    private func checkRecipeOptIn() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless((environment["SQ_SPEEDTEST_SETTINGS_QA"]
            ?? environment["TEST_RUNNER_SQ_SPEEDTEST_SETTINGS_QA"]) == "loopback-9-verified")
        continueAfterFailure = false
    }

    private func launchOffline(_ app: XCUIApplication, adaptiveScale: Bool = false, arguments: [String] = ["-speedtest_burst_count", "1"]) throws -> XCUIElement {
        try checkRecipeOptIn()
        SignalQuestUITestSupport.launch(app, arguments: [
            "--mock-auth", "--qa-speedtest-offline"
        ] + arguments, environment: [
            "SQ_QA_SPEEDTEST_ADAPTIVE_SCALE": adaptiveScale ? "1" : "0"
        ], locale: "fr")
        let marker = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == 'speedtest.networkLine' AND label CONTAINS 'QA hors ligne'"
        )).firstMatch
        return try XCTUnwrap(marker.waitForExistence(timeout: 15) ? marker : nil, "Mode hors ligne absent")
    }

    func testMobileDataNoticeDoesNotBlockGOOrRepeat() throws {
        let app = XCUIApplication()
        let marker = try launchOffline(app)
        defer { app.terminate() }
        let notice = app.staticTexts["speedtest.dataNotice"].firstMatch
        let start = app.buttons["speedtest.start"].firstMatch
        let stop = app.buttons["speedtest.stop"].firstMatch
        for _ in 0..<2 {
            XCTAssertTrue(notice.waitForExistence(timeout: 5))
            XCTAssertTrue(notice.label.contains("centaines de Mo"))
            XCTAssertTrue(start.isHittable)
            start.tap()
            XCTAssertTrue(stop.waitForExistence(timeout: 5))
            XCTAssertFalse(app.alerts.firstMatch.exists)
            stop.tap()
            XCTAssertTrue(marker.waitForExistence(timeout: 5))
        }
    }

    func testIndependentStreamSettingsPersistAfterRelaunch() throws {
        let app = XCUIApplication()
        _ = try launchOffline(app)
        defer { app.terminate() }
        var download: XCUIElement { app.buttons["speedtest.downloadStreams"].firstMatch }
        var upload: XCUIElement { app.buttons["speedtest.uploadStreams"].firstMatch }

        func openSettings() {
            app.buttons["speedtest.settings"].firstMatch.tap()
            let scroll = app.descendants(matching: .any)["speedtest.settings.scroll"].firstMatch
            XCTAssertTrue(scroll.waitForExistence(timeout: 5))
            // Déployer la feuille depuis la marge pour ne pas déplacer le curseur.
            for _ in 0..<3 {
                if upload.isHittable && download.isHittable { break }
                let bottom = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.85))
                let top = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.20))
                bottom.press(forDuration: 0.08, thenDragTo: top)
            }
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "Réglages des flux"
            shot.lifetime = .keepAlways
            add(shot)
            XCTAssertTrue(download.waitForExistence(timeout: 5))
            XCTAssertTrue(upload.waitForExistence(timeout: 5))
        }

        func check(_ control: XCUIElement, _ expected: String) {
            let tokens = control.label.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            XCTAssertTrue((control.value as? String) == expected || tokens.contains(expected),
                          "\(control.identifier) attendu \(expected), lu \(control.label) / \(control.value ?? "—")")
        }

        func select(_ control: XCUIElement, _ choice: String) {
            control.tap()
            let item = app.buttons[choice].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            item.tap()
            check(control, choice)
        }

        openSettings()
        check(download, "Auto")
        check(upload, "Auto")
        select(download, "1")
        check(upload, "Auto")
        select(upload, "4")
        check(download, "1")
        app.buttons["speedtest.settings.close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["speedtest.settings"].waitForExistence(timeout: 5))
        app.terminate()

        _ = try launchOffline(app)
        openSettings()
        check(download, "1")
        check(upload, "4")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Flux après relance"
        shot.lifetime = .keepAlways
        add(shot)
        select(download, "Auto")
        check(upload, "4")
        select(upload, "Auto")
        check(download, "Auto")
    }

    func testAdaptiveScaleTracksRateAndResetsForUpload() throws {
        let app = XCUIApplication()
        _ = try launchOffline(app, adaptiveScale: true)
        defer { app.terminate() }
        let start = app.buttons["speedtest.start"].firstMatch
        let elements = app.descendants(matching: .any)
        let stop = app.buttons["speedtest.stop"].firstMatch

        func check(_ phase: String, rate: Int, ceiling: Int, timeout: TimeInterval = 10) {
            // Accepter les espaces de groupement français (dont l'insécable fine).
            // Contrôler le chiffre rendu et la graduation stabilisée ensemble.
            let digits = String(rate)
            let amount = rate < 1_000 ? digits : "\(digits.dropLast(3))\\s?\(digits.suffix(3))"
            let pattern = "\(phase),\\s*\(amount)\\s+Mb(?:it)?/s"
            let reading = elements.matching(NSPredicate(
                format: "identifier == 'speedtest.phase' AND label MATCHES %@", pattern
            )).firstMatch
            let maximum = elements["speedtest.scale.\(ceiling)"].firstMatch
            let name = "\(phase) \(rate) Mbit/s — plafond \(ceiling) Mbit/s"
            XCTAssertTrue(reading.waitForExistence(timeout: timeout), name)
            XCTAssertTrue(maximum.waitForExistence(timeout: 5), name)
            XCTAssertTrue(reading.exists, "Valeur déjà remplacée à la stabilisation — \(name)")
            XCTAssertTrue(stop.isHittable, "Arrêt hors de portée — \(name)")
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }

        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        check("Réception", rate: 842, ceiling: 1_000)
        check("Réception", rate: 1_800, ceiling: 2_500)
        check("Réception", rate: 4_200, ceiling: 5_000)
        check("Réception", rate: 8_640, ceiling: 10_000)
        check("Réception", rate: 842, ceiling: 1_000, timeout: 14)
        // L'envoi a sa propre échelle (20/12) : 100 Mbit/s à 272°, puis 500 et jusqu'à 10 G (25/12).
        check("Envoi", rate: 120, ceiling: 500, timeout: 14)
        check("Envoi", rate: 1_334, ceiling: 2_500, timeout: 14)
        XCTAssertTrue(stop.waitForExistence(timeout: 2))
        stop.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
    }

    func testPreparationCancellationThenFallbackAndTransfers() throws {
        let app = XCUIApplication()
        let marker = try launchOffline(app)
        defer { app.terminate() }
        let start = app.buttons["speedtest.start"].firstMatch
        let stop = app.buttons["speedtest.stop"].firstMatch
        let elements = app.descendants(matching: .any)

        func checkPhase(_ title: String, value: String? = nil) {
            // Les étapes d'attente ne doivent afficher ni zéro ni mesure précédente.
            let predicate = value.map {
                NSPredicate(format: "identifier == 'speedtest.phase' AND label BEGINSWITH %@", title + ", " + $0)
            } ?? NSPredicate(format: "identifier == 'speedtest.phase' AND label == %@", title)
            let phase = elements.matching(predicate).firstMatch
            XCTAssertTrue(phase.waitForExistence(timeout: 9), title)
            let capture = XCTAttachment(screenshot: app.screenshot())
            capture.name = title
            capture.lifetime = .keepAlways
            add(capture)
        }

        start.tap()
        checkPhase("Préparation")
        stop.tap()
        guard marker.waitForExistence(timeout: 5) else { return XCTFail("Arrêt incomplet") }

        start.tap()
        checkPhase("Préparation")
        checkPhase("Changement de serveur")
        XCTAssertTrue(elements["speedtest.notice"].firstMatch.label.contains("occupé"))
        checkPhase("Latence", value: "12 ms")
        XCTAssertEqual(elements["speedtest.server"].firstMatch.label, "Laboratoire B")
        checkPhase("Changement de port")
        let timer = elements["speedtest.elapsed"].firstMatch
        checkPhase("Chauffe", value: "120")
        XCTAssertFalse(timer.exists)
        let initialY = stop.frame.midY
        checkPhase("Réception", value: "120")
        XCTAssertTrue(timer.waitForExistence(timeout: 1))
        XCTAssertTrue((timer.value as? String)?.hasPrefix("3") == true)
        checkPhase("Réception", value: "40")
        XCTAssertTrue((timer.value as? String)?.hasPrefix("6") == true)
        checkPhase("Chauffe")
        XCTAssertFalse(timer.exists)
        XCTAssertTrue(stop.isHittable)
        XCTAssertEqual(stop.frame.midY, initialY, accuracy: 3)
        XCTAssertTrue(timer.waitForExistence(timeout: 5))
        XCTAssertTrue((timer.value as? String)?.hasPrefix("2") == true)
        XCTAssertTrue((timer.value as? String)?.contains("10 s") == true)
        // Le chrono a démarré, mais aucune écriture utile ne justifie encore un chiffre.
        let waiting = elements.matching(NSPredicate(
            format: "identifier == 'speedtest.phase' AND label == 'Envoi'"
        )).firstMatch
        XCTAssertTrue(waiting.exists)
        checkPhase("Envoi", value: "20")
        XCTAssertEqual(stop.frame.midY, initialY, accuracy: 3)
        XCTAssertTrue((timer.value as? String)?.hasPrefix("5") == true)
        XCTAssertEqual(elements["speedtest.server"].firstMatch.label, "Laboratoire B")
        stop.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertFalse(elements["speedtest.notice"].firstMatch.exists)
    }

    func testStabilityShowsLastReplyJitterAndSeparateMinimum() throws {
        let app = XCUIApplication()
        let marker = try launchOffline(app, arguments: ["--qa-speedtest-stability", "-speedtest_burst_count", "1"])
        defer { app.terminate() }
        let all = app.descendants(matching: .any)
        let stop = app.buttons["speedtest.stop"].firstMatch
        let jitter = all["speedtest.stability.jitter"].firstMatch
        let summary = all["speedtest.stability.summary"].firstMatch
        func checkPing(_ milliseconds: Int, jitterValue: String, shot: String) {
            let ping = all.matching(NSPredicate(format: "identifier == 'speedtest.phase' AND label == %@",
                                                "Latence, \(milliseconds) ms")).firstMatch
            let expected = all.matching(NSPredicate(format: "identifier == 'speedtest.stability.jitter' AND label == %@",
                                                    "Gigue, \(jitterValue)")).firstMatch
            XCTAssertTrue(expected.waitForExistence(timeout: 12))
            XCTAssertTrue(ping.waitForExistence(timeout: 12))
            XCTAssertEqual(jitter.label, "Gigue, \(jitterValue)")
            XCTAssertTrue(stop.isHittable)
            let capture = XCTAttachment(screenshot: app.screenshot())
            capture.name = shot
            capture.lifetime = .keepAlways
            add(capture)
        }
        app.buttons["speedtest.start"].firstMatch.tap()
        checkPing(19, jitterValue: "—", shot: "Stabilité - première réponse")
        let initialY = stop.frame.midY
        checkPing(14, jitterValue: "2,8 ms", shot: "Stabilité - série complète")
        XCTAssertTrue(summary.label.contains("12 ms"), summary.label)
        XCTAssertTrue(summary.label.contains("7 réponses"), summary.label)
        XCTAssertTrue(jitter.waitForNonExistence(timeout: 6))
        XCTAssertFalse(summary.exists)
        XCTAssertTrue(all["speedtest.scale.1000"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertEqual(stop.frame.midY, initialY, accuracy: 3, "Arrêter doit rester fixe entre ping et débit")
        stop.tap()
        XCTAssertTrue(marker.waitForExistence(timeout: 5))
    }

    func testRankStaysInlineUntilTapped() throws {
        try verifyInlineReceipt(locale: "fr", largeText: false)
    }

    func testRankInEnglishWithLargeText() throws {
        try verifyInlineReceipt(locale: "en", largeText: true)
    }

    private func verifyInlineReceipt(locale: String, largeText: Bool) throws {
        try checkRecipeOptIn()
        let app = XCUIApplication()
        var arguments = ["--mock-auth", "--qa-leaderboard-receipt"]
        if largeText { arguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"] }
        SignalQuestUITestSupport.launch(app, arguments: arguments, locale: locale)
        defer { app.terminate() }
        let tab = SignalQuestUITestSupport.tab(named: locale == "fr" ? "Tester" : "Test", in: app)
        XCTAssertTrue(tab.waitForExistence(timeout: 15))
        tab.tap()
        let all = app.descendants(matching: .any)
        let row = app.buttons["speedtest.result.receipt"].firstMatch
        let close = app.buttons["speedtest.receipt.close"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertFalse(close.exists)
        let download = all["speedtest.result.download"].firstMatch
        let metrics = app.buttons["speedtest.result.latency"].firstMatch
        XCTAssertTrue((download.value as? String)?.contains("291") == true)
        XCTAssertTrue((metrics.value as? String)?.contains("90") == true)
        XCTAssertTrue((all["speedtest.result.duration"].firstMatch.value as? String)?.contains("8") == true)
        XCTAssertTrue((row.value as? String)?.contains("7") == true)
        XCTAssertGreaterThanOrEqual(row.frame.height, 44)
        if !largeText {
            let saved = all["speedtest.result.saved"].firstMatch
            XCTAssertEqual(row.frame.midY, saved.frame.midY, accuracy: 3)
            XCTAssertTrue(row.isHittable)
            XCTAssertTrue(app.buttons["speedtest.start"].firstMatch.isHittable)
            XCTAssertTrue(app.buttons["speedtest.share"].firstMatch.isHittable)
        }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Bilan et classement intégré - " + locale
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(row, in: app))
        row.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(close, in: app))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(row.waitForExistence(timeout: 5))
    }

    func testResultKeepsSettingsAvailable() throws {
        let app = XCUIApplication()
        try checkRecipeOptIn()
        SignalQuestUITestSupport.launch(app, arguments: [
            "--mock-auth", "--qa-speedtest-share-preview", "--qa-speedtest-gigabit"
        ], environment: ["SQ_QA_SPEEDTEST_AUTORUN": "0", "SQ_QA_SPEEDTEST_EXIT": "0"], locale: "fr")
        defer { app.terminate() }
        // La fixture de partage expose un résultat local. Ne jamais le relancer ici.
        let close = app.buttons["speedtest.share.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        close.tap()
        let details = app.buttons["speedtest.result.details"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["speedtest.share"].firstMatch.exists)
        XCTAssertTrue(app.buttons["speedtest.result.latency"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["speedtest.result.saved"].firstMatch.exists)
        XCTAssertFalse(app.buttons["speedtest.result.receipt"].exists)
        XCTAssertFalse(app.buttons["speedtest.receipt.close"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Essentiel - résultat"
        shot.lifetime = .keepAlways
        add(shot)
        let settings = app.buttons["speedtest.settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(settings, in: app))
        settings.tap()
        let count = app.buttons["speedtest.settings.burst.3"].firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        count.tap()
        XCTAssertTrue(count.isSelected)
        app.buttons["speedtest.settings.close"].firstMatch.tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertTrue(settings.label.contains("3 tests"), settings.label)
        XCTAssertTrue(details.exists)
        XCTAssertFalse(app.buttons["speedtest.stop"].exists)
        // Revenir au réglage par défaut pour les autres scénarios.
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(settings, in: app))
        settings.tap()
        app.buttons["speedtest.settings.burst.1"].firstMatch.tap()
        app.buttons["speedtest.settings.close"].firstMatch.tap()
    }

    func testFailedBurstDoesNotShowEmptySummary() throws {
        let app = XCUIApplication()
        let marker = try launchOffline(app, arguments: ["--qa-speedtest-fail", "-speedtest_burst_count", "3"])
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["speedtest.settings"].firstMatch.label.contains("3 tests"))
        app.buttons["speedtest.start"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Speedtest impossible"].firstMatch.waitForExistence(timeout: 12))
        XCTAssertTrue(marker.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["speedtest.stop"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["speedtest.burst.summary"].firstMatch.exists)
        XCTAssertTrue(app.buttons["speedtest.start"].firstMatch.isHittable)
    }

    func testExternalStartFromDriveModeShowsStop() throws {
        let app = XCUIApplication()
        let marker = try launchOffline(app, arguments: ["-speedtest_burst_count", "1"])
        defer { app.terminate() }
        XCTAssertTrue(SignalQuestUITestSupport.selectSpeedtestMode("driveTest", in: app))
        let drive = app.descendants(matching: .any)["speedtest.driveTest"].firstMatch
        XCTAssertTrue(drive.waitForExistence(timeout: 5))
        // Ouvrir le lien du contrôle iOS sans relancer le processus ni démarrer de trajet.
        let url = try XCTUnwrap(URL(string: "signalquest://speedtest"))
        XCUIDevice.shared.system.open(url)
        let confirm = app.buttons["Lancer le test"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        let cancel = app.buttons["Annuler"].firstMatch
        if cancel.exists {
            cancel.tap()
        } else {
            // Le popover sur iOS 27 se ferme en touchant hors de la bulle.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.25)).tap()
        }
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        XCTAssertTrue(drive.waitForExistence(timeout: 5))
        let stop = app.buttons["speedtest.stop"].firstMatch
        XCTAssertFalse(stop.exists)
        XCUIDevice.shared.system.open(url)
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        XCTAssertTrue(stop.isHittable)
        stop.tap()
        XCTAssertTrue(marker.waitForExistence(timeout: 5))
        XCTAssertFalse(drive.exists)
    }

    func testUnansweredProbeIsAnnouncedAndClearedOnStop() throws {
        let app = XCUIApplication()
        let marker = try launchOffline(app, arguments: [
            "--qa-speedtest-stability-live", "--qa-speedtest-stability-loss", "-speedtest_burst_count", "1"
        ])
        defer { app.terminate() }
        let missing = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == 'speedtest.stability.summary' AND label CONTAINS '1 sans réponse'"
        )).firstMatch
        app.buttons["speedtest.start"].firstMatch.tap()
        XCTAssertTrue(missing.waitForExistence(timeout: 5))
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Stabilité - une sonde sans réponse"
        capture.lifetime = .keepAlways
        add(capture)
        app.buttons["speedtest.stop"].firstMatch.tap()
        XCTAssertTrue(marker.waitForExistence(timeout: 5))
        XCTAssertFalse(missing.exists)
    }

    func testLiveLatencySwitchesToThroughputWithoutWaitingForAnimation() throws {
        let app = XCUIApplication()
        let marker = try launchOffline(app, arguments: ["--qa-speedtest-stability-live", "-speedtest_burst_count", "1"])
        defer { app.terminate() }
        let all = app.descendants(matching: .any)
        let summary = all["speedtest.stability.summary"].firstMatch
        app.buttons["speedtest.start"].firstMatch.tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 4))
        let jitter = all.matching(NSPredicate(
            format: "identifier == 'speedtest.stability.jitter' AND label != 'Gigue, —'"
        )).firstMatch
        XCTAssertTrue(jitter.waitForExistence(timeout: 3))
        XCTAssertTrue(all["speedtest.scale.2500"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(summary.exists)
        let stop = app.buttons["speedtest.stop"].firstMatch
        XCTAssertTrue(stop.isHittable)
        stop.tap()
        XCTAssertTrue(marker.waitForExistence(timeout: 5))
    }
}
#endif
