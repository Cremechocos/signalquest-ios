import XCTest

#if DEBUG && targetEnvironment(simulator)
/// Sur demande avec TEST_RUNNER_SQ_HOME_MODULE_MATRIX=1 et
/// TEST_RUNNER_SQ_UI_TEST_LOCALE=fr ou en. Les captures restent dans le xcresult.
@MainActor
final class HomeModuleMatrixTests: XCTestCase {
    private let modules = [
        "localMap", "outages", "evolutions", "network", "latestTest", "week",
        "operators", "nearbyMeasures", "followedSites", "community", "liveFriends", "shortcuts"
    ]

    func testCaptureHomeModuleMatrix() throws {
        let env = ProcessInfo.processInfo.environment
        let enabled = env["SQ_HOME_MODULE_MATRIX"] ?? env["TEST_RUNNER_SQ_HOME_MODULE_MATRIX"]
        try XCTSkipUnless(enabled == "1", "Captures des modules à la demande uniquement")
        let locale = env["SQ_UI_TEST_LOCALE"] ?? env["TEST_RUNNER_SQ_UI_TEST_LOCALE"]
            ?? (Locale.preferredLanguages.first?.hasPrefix("en") == true ? "en" : "fr")

        for size in ["small", "medium", "large"] {
            try capture(size: size, locale: locale)
        }
    }

    private func capture(size: String, locale: String) throws {
        let app = XCUIApplication()
        let environment = ["SQ_HOME_LAYOUT_QA_GRID": size, "SQ_HOME_LAYOUT_QA_SCOPE": UUID().uuidString]
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--demo-data"],
                                       environment: environment, locale: locale)
        defer { app.terminate() }
        let prefix = "home-grid-\(locale)-\(size)"
        let all = app.descendants(matching: .any)
        guard all["home.grid.localMap.\(size)"].firstMatch.waitForExistence(timeout: 15) else {
            attach(app, name: "\(prefix)-absent")
            XCTFail("\(prefix) : carte locale de la taille demandée introuvable")
            return
        }

        let end = all["home.editLayout"].firstMatch
        var seen = Set<String>()
        var reachedEnd = false
        // Limite de sécurité sur petit écran si la vue ne défile plus.
        for page in 1...20 {
            let tree = try app.snapshot()
            // Le centre d'un module doit passer dans la zone lisible, loin de
            // la barre d'état et du dock, même quand ce dernier se replie.
            var viewport = tree.frame
            viewport.origin.y += 64
            viewport.size.height -= 64 + 106
            let visible = visibleModules(in: tree, size: size, viewport: viewport)
            seen.formUnion(visible)
            attach(app, name: "\(prefix)-\(String(format: "%02d", page))-\(visible.joined(separator: "-"))")
            if end.exists, end.isHittable, tree.frame.contains(end.frame) {
                reachedEnd = true
                break
            }

            // Départ au-dessus du dock. Un déplacement de 42 % et une pause
            // avant de relâcher conservent le recouvrement entre deux captures.
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
            let stop = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30))
            start.press(forDuration: 0.05, thenDragTo: stop, withVelocity: .default, thenHoldForDuration: 0.18)
        }
        XCTAssertTrue(reachedEnd, "\(prefix) : le bouton de personnalisation de fin de page reste inaccessible")
        let missing = modules.filter { !seen.contains($0) }
        XCTAssertTrue(missing.isEmpty, "\(prefix) : modules non observés dans la zone lisible : \(missing)")
    }

    /// Une seule lecture de l'arbre par capture. L'existence seule d'un élément
    /// n'indique pas qu'il est passé à l'écran dans un ScrollView.
    private func visibleModules(in tree: XCUIElementSnapshot, size: String, viewport: CGRect) -> [String] {
        var visible = Set<String>()
        func visit(_ node: XCUIElementSnapshot) {
            if node.identifier.hasPrefix("home.grid."),
               let module = modules.first(where: { node.identifier == "home.grid.\($0).\(size)" }) {
                let frame = node.frame
                if !frame.isEmpty, viewport.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                    visible.insert(module)
                }
                return
            }
            for child in node.children { visit(child) }
        }
        visit(tree)
        return modules.filter { visible.contains($0) }
    }

    private func attach(_ app: XCUIApplication, name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
#endif
