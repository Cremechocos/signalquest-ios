import XCTest

#if DEBUG && targetEnvironment(simulator)
@MainActor
final class HomeCustomizationTests: XCTestCase {
    /// Le même compte de démonstration garde ses modules après le passage du français à l’anglais.
    func testCustomLayoutSurvivesRelaunchAndCanBeReset() {
        continueAfterFailure = false
        let home = HomeScreen()
        defer { home.app.terminate() }

        home.launch("fr")
        home.tap("home.customize")
        home.tap("home.editor.remove.localMap")
        home.tap("home.editor.catalog")
        XCTAssertTrue(home.button("home.editor.add.localMap").waitForExistence(timeout: 5))
        home.tap("home.editor.catalog.close")
        home.finish("home.editor.cancel")

        home.tap("home.customize")
        home.expectSelected("home.editor.size.localMap.large")
        home.tap("home.editor.size.localMap.small")
        home.tap("home.editor.down.localMap")
        XCTAssertTrue(home.button("home.editor.up.localMap").isEnabled)
        home.tap("home.editor.preview")
        XCTAssertTrue(home.button("home.editor.preview.back").waitForExistence(timeout: 5))
        home.finish("home.editor.done")

        home.app.terminate()
        home.launch("en")
        home.tap("home.customize")
        // La sélection initiale porte sur les pannes, qui précèdent maintenant la carte.
        home.tap("home.editor.select.localMap")
        home.expectSelected("home.editor.size.localMap.small")
        XCTAssertTrue(home.button("home.editor.up.localMap").isEnabled, "La carte doit avoir quitté la première place")

        home.reset()
        home.expectSelected("home.editor.size.localMap.large")
        XCTAssertFalse(home.button("home.editor.up.localMap").isEnabled)
        home.tap("home.editor.undo")
        if !home.button("home.editor.size.localMap.small").exists {
            home.tap("home.editor.select.localMap")
        }
        home.expectSelected("home.editor.size.localMap.small")
        home.reset()
        home.finish("home.editor.done")
        home.tap("home.customize")
        home.expectSelected("home.editor.size.localMap.large")
        XCTAssertFalse(home.button("home.editor.up.localMap").isEnabled)
        home.finish("home.editor.cancel")
    }

    /// Sur le parcours à onze modules, les deux gestes partent des poignées du module réseau.
    func testElevenModulesSupportLongPressResizeDragAndCancel() {
        continueAfterFailure = false
        let home = HomeScreen()
        defer { home.app.terminate() }
        home.launch("fr", eleven: true)

        let title = home.element("home.network.title")
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        title.press(forDuration: 0.8)
        home.expectSelected("home.editor.size.network.large")
        XCTAssertFalse(home.button("home.editor.up.network").isEnabled)

        let resize = home.handle("home.editor.resize.network")
        resize.press(forDuration: 0.1, thenDragTo: resize.withOffset(CGVector(dx: -45, dy: -45)),
                     withVelocity: .slow, thenHoldForDuration: 0.1)
        home.expectSelected("home.editor.size.network.medium")

        let grip = home.handle("home.editor.drag.network")
        let outages = home.element("home.editor.select.outages")
        XCTAssertTrue(outages.waitForExistence(timeout: 5))
        let destination = outages.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        grip.press(forDuration: 0.15, thenDragTo: destination, withVelocity: .slow, thenHoldForDuration: 0.15)
        XCTAssertTrue(home.button("home.editor.up.network").isEnabled, "Le glisser doit déplacer le module réseau")

        home.tap("home.editor.catalog")
        home.tap("home.editor.add.localMap")
        XCTAssertTrue(home.button("home.editor.catalog.close").waitForNonExistence(timeout: 5))
        home.tap("home.editor.catalog")
        XCTAssertTrue(home.button("home.editor.catalog.close").waitForExistence(timeout: 5))
        XCTAssertFalse(home.button("home.editor.add.localMap").exists, "La carte ajoutée doit quitter les modules disponibles")
        home.tap("home.editor.catalog.close")
        home.finish("home.editor.cancel")

        home.tap("home.customize")
        home.expectSelected("home.editor.size.network.large")
        XCTAssertFalse(home.button("home.editor.up.network").isEnabled)
        home.tap("home.editor.catalog")
        XCTAssertTrue(home.button("home.editor.add.localMap").waitForExistence(timeout: 5))
        home.tap("home.editor.catalog.close")
        home.finish("home.editor.cancel")
    }
}

@MainActor
private struct HomeScreen {
    let app = XCUIApplication()
    private let scope = UUID().uuidString

    func launch(_ locale: String, eleven: Bool = false) {
        var environment = ["SQ_HOME_LAYOUT_QA_SCOPE": scope]
        if eleven { environment["SQ_HOME_LAYOUT_QA_ELEVEN"] = "1" }
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--demo-data"],
                                       environment: environment, locale: locale)
        XCTAssertTrue(button("home.customize").waitForExistence(timeout: 15))
    }

    func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }

    func handle(_ id: String) -> XCUICoordinate {
        let control = element(id)
        XCTAssertTrue(control.waitForExistence(timeout: 5), id)
        XCTAssertTrue(control.isHittable, id)
        return control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }

    func expectSelected(_ id: String) {
        let size = button(id)
        XCTAssertTrue(size.waitForExistence(timeout: 5), id)
        XCTAssertTrue(size.isSelected, id)
    }

    func tap(_ id: String) {
        let item = element(id)
        XCTAssertTrue(item.waitForExistence(timeout: 5), id)
        XCTAssertTrue(item.isEnabled, id)
        item.tap()
    }

    func reset() {
        tap("home.editor.options")
        tap("home.editor.reset")
    }

    func finish(_ id: String) {
        tap(id)
        XCTAssertTrue(button("home.editor.done").waitForNonExistence(timeout: 5))
    }
}
#endif
