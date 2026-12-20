import XCTest

#if DEBUG && targetEnvironment(simulator)
/// Le même compte de démonstration garde ses modules après le passage du français à l’anglais.
@MainActor
final class HomeCustomizationTests: XCTestCase {
    func testCustomLayoutSurvivesRelaunchAndCanBeReset() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let scope = UUID().uuidString
        defer { app.terminate() }

        func launch(_ locale: String) {
            SignalQuestUITestSupport.launch(
                app, arguments: ["--mock-auth", "--demo-data"],
                environment: ["SQ_HOME_LAYOUT_QA_SCOPE": scope], locale: locale
            )
            XCTAssertTrue(app.buttons["home.customize"].firstMatch.waitForExistence(timeout: 15))
        }

        func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }

        func tap(_ id: String) {
            let item = button(id)
            XCTAssertTrue(item.waitForExistence(timeout: 5), id)
            XCTAssertTrue(item.isEnabled, id)
            item.tap()
        }

        func finish(_ id: String) {
            tap(id)
            XCTAssertTrue(button("home.editor.done").waitForNonExistence(timeout: 5))
        }

        launch("fr")
        tap("home.customize")
        tap("home.editor.remove.localMap")
        tap("home.editor.catalog")
        XCTAssertTrue(button("home.editor.add.localMap").waitForExistence(timeout: 5))
        tap("home.editor.catalog.close")
        finish("home.editor.cancel")

        tap("home.customize")
        let large = button("home.editor.size.localMap.large")
        XCTAssertTrue(large.waitForExistence(timeout: 5))
        XCTAssertTrue(large.isSelected, "Annuler doit rétablir la carte en grand")
        tap("home.editor.size.localMap.small")
        tap("home.editor.down.localMap")
        tap("home.editor.preview")
        XCTAssertTrue(button("home.editor.preview.back").waitForExistence(timeout: 5))
        finish("home.editor.done")

        app.terminate()
        launch("en")
        tap("home.customize")
        let small = button("home.editor.size.localMap.small")
        XCTAssertTrue(small.waitForExistence(timeout: 5))
        XCTAssertTrue(small.isSelected)
        XCTAssertTrue(button("home.editor.up.localMap").isEnabled, "La carte doit avoir quitté la première place")

        tap("home.editor.reset")
        XCTAssertTrue(large.isSelected)
        XCTAssertFalse(button("home.editor.up.localMap").isEnabled)
        tap("home.editor.undo")
        XCTAssertTrue(small.isSelected)
        tap("home.editor.reset")
        finish("home.editor.done")
        tap("home.customize")
        XCTAssertTrue(large.waitForExistence(timeout: 5))
        XCTAssertTrue(large.isSelected)
        XCTAssertFalse(button("home.editor.up.localMap").isEnabled)
        finish("home.editor.cancel")
    }
}
#endif
