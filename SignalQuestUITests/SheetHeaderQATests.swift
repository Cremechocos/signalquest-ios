import XCTest

/// En-tête Halo des feuilles (lot UI 1c) : plus de barre système ni de capsule de
/// verre, le titre à gauche et une croix ronde à droite qui ferme. Témoins :
/// « Partager l’image » du Bilan mensuel, ouverte d'emblée par le banc
/// `--qa-monthly-recap-share`, et « Signaler », par `--qa-e2ee-report`, sans réseau.
@MainActor
final class SheetHeaderQATests: XCTestCase {
    func testRecapShareSheetHasTheHaloHeaderInFrench() {
        run(locale: "fr", title: "Partager l’image", close: "Fermer")
    }

    func testRecapShareSheetHasTheHaloHeaderInEnglish() {
        run(locale: "en", title: "Share image", close: "Close")
    }

    /// Seconde moitié du lot : « Signaler », dont la croix était à gauche, dans le
    /// contenu, et partait au défilement. Banc `--qa-e2ee-report`, sans réseau.
    func testReportSheetClosesFromTheRightAndKeepsItsCloseWhenScrolled() {
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--qa-e2ee-report"], locale: "fr")
        defer { app.terminate() }

        let send = app.buttons["report.send"]
        if !send.waitForExistence(timeout: 10) { app.buttons["report.qa.open"].tap() }
        XCTAssertTrue(send.waitForExistence(timeout: 10), "La feuille « Signaler » ne s'est pas ouverte")
        XCTAssertTrue(app.staticTexts["Signaler"].firstMatch.exists, "Le titre n'est pas dans l'en-tête")

        let cancel = app.buttons["report.cancel"].firstMatch
        XCTAssertTrue(cancel.isHittable, "La croix est hors d'atteinte")
        XCTAssertEqual(cancel.label, "Annuler")
        XCTAssertGreaterThan(cancel.frame.midX, app.frame.midX, "La croix n'est pas à droite")

        // En-tête fixe : la croix reste là quand le contenu défile.
        app.swipeUp()
        XCTAssertTrue(cancel.isHittable, "La croix part avec le défilement")

        cancel.tap()
        XCTAssertTrue(send.waitForNonExistence(timeout: 5), "La croix ne ferme pas la feuille")
    }

    private func run(locale: String, title: String, close: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--qa-monthly-recap-share"], locale: locale)
        defer { app.terminate() }

        let send = app.buttons["recap.share.send"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 20), "La feuille « \(title) » ne s'est pas ouverte")
        XCTAssertTrue(app.staticTexts[title].firstMatch.exists, "Le titre n'est pas dans l'en-tête de la feuille")
        XCTAssertFalse(app.navigationBars[title].exists, "La feuille garde la barre système")

        let closeButton = app.buttons["recap.share.close"].firstMatch
        XCTAssertTrue(closeButton.isHittable, "La croix de l'en-tête est hors d'atteinte")
        XCTAssertEqual(closeButton.label, close)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "sheet-header-recap-share-\(locale)"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        closeButton.tap()
        XCTAssertTrue(send.waitForNonExistence(timeout: 5), "La croix ne ferme pas la feuille")
    }
}
