import XCTest

/// Mesures de FLUIDITÉ objectives. La commande d'exécution doit imposer Release ;
/// un simulateur fournit une baseline reproductible, tandis qu'un appareil physique
/// reste nécessaire pour généraliser aux performances réelles. UN SEUL bloc `measure()`
/// par méthode (contrainte XCTest) → une méthode par scénario. Les résultats
/// « measured […] » s'impriment dans la sortie de test + le .xcresult.
@MainActor
final class FluidityQATests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    private func configuredApp() -> XCUIApplication {
        let app = XCUIApplication()
        let env = ProcessInfo.processInfo.environment
        let token = env["SQ_AUTH_TOKEN"] ?? ""
        if env["SQ_EXISTING_SESSION"] == "1" {
            // Rien : on garde la session déjà présente dans le Keychain (compte RÉEL
            // de l'utilisateur, déjà connecté). Aucune injection, aucun reset.
        } else if token.isEmpty {
            app.launchEnvironment["SQ_PERFORMANCE_QA"] = "1"
            app.launchArguments += ["--mock-auth", "--reset-map"]
        } else {
            app.launchEnvironment["SQ_AUTH_TOKEN"] = token
            app.launchArguments += ["--reset-map"]
        }
        if let style = env["SQ_PERF_STYLE"], ["halo", "glass"].contains(style) {
            app.launchArguments += ["-sq_liquidGlass_enabled", style == "glass" ? "YES" : "NO",
                                    "-sq_fieldMode_enabled", "NO", "-app_pure_black", "NO"]
        }
        return app
    }

    private func dismissSystemAlert() {
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for l in ["Refuser", "Ne pas autoriser", "Don't Allow", "Autoriser", "Allow"] {
            let b = sb.buttons[l]
            if b.waitForExistence(timeout: 3) { b.tap(); break }
        }
    }

    private func measureOptions() -> XCTMeasureOptions {
        let opts = XCTMeasureOptions()
        opts.invocationOptions = [.manuallyStart, .manuallyStop]
        return opts
    }

    private func interactionMetrics(
        for app: XCUIApplication,
        includeMemory: Bool
    ) -> [any XCTMetric] {
        var metrics: [any XCTMetric] = [
            XCTOSSignpostMetric.scrollDecelerationMetric,
            XCTCPUMetric(application: app),
        ]
        if includeMemory {
            metrics.append(XCTMemoryMetric(application: app))
        }
        if #available(iOS 26.0, *) {
            metrics.append(XCTHitchMetric(application: app))
        }
        return metrics
    }

    /// Temps de lancement à froid (Release).
    func testLaunchPerformance() {
        let app = configuredApp()
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            app.sqLaunch()
            SignalQuestUITestSupport.completeOnboardingIfNeeded(in: app)
            _ = SignalQuestUITestSupport.tab(named: "Accueil", in: app).waitForExistence(timeout: 25)
            app.terminate()
        }
    }

    /// Fluidité du scroll du Feed (écran d'accueil, anneaux de stories + cartes).
    func testFeedScrollHitches() {
        let app = configuredApp()
        app.sqLaunch()
        SignalQuestUITestSupport.completeOnboardingIfNeeded(in: app)
        dismissSystemAlert()
        let community = SignalQuestUITestSupport.tab(named: "Communauté", in: app)
        XCTAssertTrue(community.waitForExistence(timeout: 25))
        community.tap()
        XCTAssertTrue(app.descendants(matching: .any)["feed.header"].firstMatch.waitForExistence(timeout: 10))
        measure(metrics: interactionMetrics(for: app, includeMemory: true), options: measureOptions()) {
            startMeasuring()
            for _ in 0..<6 { app.swipeUp(velocity: .fast) }
            for _ in 0..<4 { app.swipeDown(velocity: .fast) }
            stopMeasuring()
        }
    }

    func testInboxScrollHitches() throws {
        try measureList(tab: "Messages", marker: "messages.mode")
    }

    func testSpeedtestHistoryScrollHitches() throws {
        try measureList(tab: "Tester", marker: "speedtest.history.sheet", openButton: "speedtest.openHistory")
    }

    private func measureList(tab: String, marker: String, openButton: String? = nil) throws {
        let app = configuredApp()
        app.sqLaunch()
        defer { app.terminate() }
        SignalQuestUITestSupport.completeOnboardingIfNeeded(in: app)
        let button = SignalQuestUITestSupport.tab(named: tab, in: app)
        XCTAssertTrue(button.waitForExistence(timeout: 25))
        button.tap()
        if let openButton {
            let open = app.buttons[openButton].firstMatch
            guard open.waitForExistence(timeout: 15), SignalQuestUITestSupport.scrollToHittable(open, in: app)
            else { return XCTFail("Accès à la liste indisponible") }
            open.tap()
        }
        let content = app.descendants(matching: .any)[marker].firstMatch
        guard content.waitForExistence(timeout: 15) else { return XCTFail("Liste \(marker) absente") }
        let cancel = app.buttons["e2ee.key.cancel"].firstMatch
        if cancel.exists { cancel.tap() }
        // Sur iPad, les gestes doivent rester dans la feuille, même si elle est étroite.
        let surface: XCUIElement = openButton == nil ? app : content
        let start = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.65))
        let end = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.25))
        measure(metrics: interactionMetrics(for: app, includeMemory: true), options: measureOptions()) {
            startMeasuring()
            for _ in 0..<3 {
                start.press(forDuration: 0.05, thenDragTo: end)
                end.press(forDuration: 0.05, thenDragTo: start)
            }
            stopMeasuring()
        }
        if openButton != nil { XCTAssertTrue(content.exists, "La feuille a été fermée pendant la mesure") }
    }

    /// Pilote : ouvre la Carte et pan en boucle ~50 s (sans mesure). Sert de « driver »
    /// pour une capture externe `xctrace` (Animation Hitches) attachée à l'app pendant
    /// que MKMapView s'anime. Imprime TRACE_MAP_PANNING quand le pan démarre.
    func testMapDriveLong() {
        let app = configuredApp()
        app.sqLaunch()
        SignalQuestUITestSupport.completeOnboardingIfNeeded(in: app)
        dismissSystemAlert()
        let map = SignalQuestUITestSupport.tab(named: "Carte", in: app)
        XCTAssertTrue(map.waitForExistence(timeout: 25))
        map.tap()
        Thread.sleep(forTimeInterval: 6)
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        let left   = app.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.45))
        let right  = app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.45))
        let up     = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30))
        NSLog("TRACE_MAP_PANNING")
        print("TRACE_MAP_PANNING")
        let deadline = Date().addingTimeInterval(50)
        while Date() < deadline {
            center.press(forDuration: 0.02, thenDragTo: left)
            center.press(forDuration: 0.02, thenDragTo: up)
            center.press(forDuration: 0.02, thenDragTo: right)
        }
    }

    /// Fluidité du pan/zoom de la Carte (écran le plus lourd : MapKit + overlays).
    func testMapPanHitches() {
        let app = configuredApp()
        app.sqLaunch()
        SignalQuestUITestSupport.completeOnboardingIfNeeded(in: app)
        dismissSystemAlert()
        let map = SignalQuestUITestSupport.tab(named: "Carte", in: app)
        XCTAssertTrue(map.waitForExistence(timeout: 25))
        map.tap()
        Thread.sleep(forTimeInterval: 5)   // laisse la carte + antennes charger
        // Drags UNIQUEMENT dans la zone centrale (dy 0.30–0.55) : loin de la barre de
        // recherche (haut), de la barre d'onglets et des boutons (bas) → aucun tap
        // destructeur (déconnexion, filtres…). PERF-MAP fluidité.
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        let left   = app.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.45))
        let right  = app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.45))
        let up     = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30))
        measure(metrics: interactionMetrics(for: app, includeMemory: true), options: measureOptions()) {
            startMeasuring()
            for _ in 0..<6 {
                center.press(forDuration: 0.02, thenDragTo: left)
                center.press(forDuration: 0.02, thenDragTo: up)
                center.press(forDuration: 0.02, thenDragTo: right)
            }
            stopMeasuring()
        }
    }
}
