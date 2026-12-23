import XCTest

#if DEBUG && targetEnvironment(simulator)
@MainActor
final class HomeCustomizationTests: XCTestCase {
    func testQuickChangeCanBeUndoneAndSettingsSurviveRelaunch() {
        continueAfterFailure = false
        let home = HomeScreen()
        defer { home.app.terminate() }
        home.launch("fr", eleven: true)
        home.require("home.network.title").press(forDuration: 0.8)
        home.tap("home.context.size.medium")
        home.tap("home.context.undo")
        // Sur iPad, le titre existe aussi dans la demi-colonne qui disparaît.
        // Vérifier le retour du contenu grand format avant de viser le titre.
        home.expectDismissed("home.context.undo")
        home.require("home.network.verdict")
        home.require("home.network.title").press(forDuration: 0.8)
        home.expectSelected("home.context.size.large")
        home.tap("home.context.settings")
        let detail = home.require("home.settings.detail")
        detail.coordinate(withNormalizedOffset: CGVector(dx: 0.87, dy: 0.5)).tap()
        home.tap("home.context.size.medium")
        home.tap("home.settings.done")
        home.expectDismissed("home.settings.done")
        home.require("home.context.undo")
        home.app.terminate()

        home.launch("en", eleven: true)
        XCTAssertFalse(home.element("home.action.speedtest").exists)
        home.require("home.network.title").press(forDuration: 0.8)
        home.expectSelected("home.context.size.medium")
        home.tap("home.context.remove")
        home.expectDismissed("home.network.title")
        home.tap("home.context.undo")
        home.require("home.network.title")
    }


    /// Le même compte garde son choix en changeant de langue. Le retour aux
    /// valeurs par défaut reste réversible tant qu'on n'a pas validé.
    func testCustomLayoutSurvivesRelaunchAndCanBeReset() {
        continueAfterFailure = false
        let home = HomeScreen()
        defer { home.app.terminate() }
        home.launch("fr")
        home.tap("home.customize")
        home.checkSize("localMap", "medium", choosing: "small")
        home.tap("home.editor.remove.outages")
        home.finish()

        home.app.terminate()
        home.launch("en")
        home.tap("home.customize")
        home.checkSize("localMap", "small")
        XCTAssertFalse(home.tile("outages").exists)

        home.option("reset")
        home.checkSize("localMap", "medium")
        XCTAssertTrue(home.tile("outages").exists)
        home.option("undo")
        home.checkSize("localMap", "small")
        XCTAssertFalse(home.tile("outages").exists)

        home.option("reset")
        home.finish()
        home.tap("home.customize")
        home.checkSize("localMap", "medium")
        XCTAssertTrue(home.tile("outages").exists)
        home.finish(discard: true)
    }

    /// En lecture l'appui long ouvre le menu. En édition, le coin sert à
    /// redimensionner et le corps du module à le déplacer.
    func testElevenModulesSupportLongPressResizeDragAndCancel() {
        continueAfterFailure = false
        let home = HomeScreen()
        defer { home.app.terminate() }
        home.launch("fr", eleven: true)
        home.require("home.network.title").press(forDuration: 0.8)
        home.expectSelected("home.context.size.large")
        XCTAssertTrue(home.element("home.context.settings").exists)
        XCTAssertTrue(home.element("home.context.remove").exists)
        XCTAssertFalse(home.element("home.editor.done").exists)
        home.tap("home.context.edit")
        home.expectBefore("network", "outages")

        let corner = home.center("home.editor.resize.network")
        corner.press(forDuration: 0.1, thenDragTo: corner.withOffset(CGVector(dx: -60, dy: -60)),
                     withVelocity: .slow, thenHoldForDuration: 0.1)
        home.checkSize("network", "medium")

        let source = home.center("home.editor.select.network")
        let destination = home.center("home.editor.select.outages")
        source.press(forDuration: 0.35, thenDragTo: destination, withVelocity: .slow, thenHoldForDuration: 0.15)
        home.expectBefore("outages", "network")

        home.tap("home.editor.catalog")
        home.tap("home.editor.add.localMap")
        home.expectDismissed("home.editor.catalog.close")
        XCTAssertTrue(home.tile("localMap").waitForExistence(timeout: 5))
        home.tap("home.editor.catalog")
        home.require("home.editor.catalog.close")
        XCTAssertFalse(home.element("home.editor.add.localMap").exists)
        home.tap("home.editor.catalog.close")
        home.finish(discard: true)

        home.tap("home.customize")
        home.expectBefore("network", "outages")
        home.checkSize("network", "large")
        home.tap("home.editor.catalog")
        home.require("home.editor.add.localMap")
        home.tap("home.editor.catalog.close")
        home.finish(discard: true)
    }

    /// Sélectionner une disposition dans la galerie ne doit pas l'appliquer.
    func testPresetRequiresApplyAndCanBeUndone() {
        continueAfterFailure = false
        let home = HomeScreen()
        defer { home.app.terminate() }
        home.launch("fr")
        home.tap("home.customize")
        home.option("presets")
        home.expectSelected("home.presets.nearby")
        home.tap("home.presets.essential")
        home.expectSelected("home.presets.essential")
        home.tap("home.presets.close")
        home.expectDismissed("home.presets.close")
        home.require("home.editor.select.localMap")

        home.option("presets")
        home.expectSelected("home.presets.nearby")
        home.tap("home.presets.essential")
        home.tap("home.presets.apply")
        home.expectDismissed("home.presets.close")
        home.expectBefore("network", "outages")
        XCTAssertFalse(home.tile("localMap").exists)
        home.option("undo")
        home.checkSize("localMap", "medium")
        home.finish(discard: true)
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
        XCTAssertTrue(element("home.customize").waitForExistence(timeout: 15))
    }

    func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    func tile(_ module: String) -> XCUIElement { element("home.editor.select.\(module)") }

    @discardableResult
    func require(_ id: String) -> XCUIElement {
        let control = element(id)
        XCTAssertTrue(control.exists || control.waitForExistence(timeout: 5), id)
        return control
    }

    func center(_ id: String) -> XCUICoordinate {
        let control = require(id)
        XCTAssertTrue(control.isHittable, "\(id) \(control.frame)")
        return control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }

    func expectSelected(_ id: String) {
        XCTAssertTrue(require(id).isSelected, id)
    }

    func expectDismissed(_ id: String) {
        XCTAssertTrue(element(id).waitForNonExistence(timeout: 5), id)
    }

    /// Attendre le nouvel ordre visuel après l’animation. Sur iPad, les deux
    /// modules moyens de la disposition Essentiel partagent une ligne.
    func expectBefore(_ first: String, _ second: String) {
        let lhs = require("home.editor.select.\(first)")
        let rhs = require("home.editor.select.\(second)")
        let deadline = Date().addingTimeInterval(5)
        repeat {
            let a = lhs.frame, b = rhs.frame
            let sideBySide = abs(a.minY - b.minY) < 4 && a.maxX <= b.minX
            if !a.isEmpty, !b.isEmpty, a.maxY <= b.minY || sideBySide { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while Date() < deadline
        XCTFail("\(first) \(lhs.frame) devrait précéder \(second) \(rhs.frame)")
    }

    func tap(_ id: String) {
        let item = require(id)
        XCTAssertTrue(item.isEnabled, id)
        item.tap()
    }

    func checkSize(_ module: String, _ expected: String, choosing size: String? = nil) {
        tap("home.editor.select.\(module)")
        expectSelected("home.context.size.\(expected)")
        XCTAssertTrue(element("home.context.move").exists)
        tap("home.context.size.\(size ?? expected)")
        expectDismissed("home.context.move")
    }

    func option(_ name: String) {
        tap("home.editor.options")
        tap("home.editor.\(name)")
    }

    func finish(discard: Bool = false) {
        if discard { option("cancel") } else { tap("home.editor.done") }
        expectDismissed("home.editor.done")
    }
}
#endif
