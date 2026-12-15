import XCTest

/// En-tête Halo des feuilles (lot UI 1c) : plus de barre système ni de capsule de
/// verre, le titre à gauche et une croix ronde à droite qui ferme. Témoin :
/// « Partager l’image » du Bilan mensuel, ouverte d'emblée par le banc
/// `--qa-monthly-recap-share`, sans réseau.
@MainActor
final class SheetHeaderQATests: XCTestCase {
    func testRecapShareSheetHasTheHaloHeaderInFrench() {
        run(locale: "fr", title: "Partager l’image", close: "Fermer")
    }

    func testRecapShareSheetHasTheHaloHeaderInEnglish() {
        run(locale: "en", title: "Share image", close: "Close")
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
