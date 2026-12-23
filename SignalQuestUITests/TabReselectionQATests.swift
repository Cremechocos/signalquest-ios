import XCTest

/// Toucher l'onglet déjà ouvert ramène à sa racine (CPB-1), et la page se rouvre ensuite.
@MainActor
final class TabReselectionQATests: XCTestCase {
    func testTappingTheOpenTabReturnsToItsRootAndThePageOpensAgain() {
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"], locale: "fr")
        defer { app.terminate() }
        let home = SignalQuestUITestSupport.tab(named: "Accueil", in: app)
        XCTAssertTrue(home.waitForExistence(timeout: 15))
        let bell = app.buttons["header.notifications"].firstMatch
        let back = app.buttons["notifications.back"].firstMatch
        XCTAssertTrue(bell.waitForExistence(timeout: 10))

        // Deux fois : après le retour, la navigation doit rester d'accord avec l'écran.
        for pass in 1...2 {
            bell.tap()
            XCTAssertTrue(back.waitForExistence(timeout: 10), "Notifications ne s'ouvre pas (passage \(pass))")
            home.tap()
            XCTAssertTrue(back.waitForNonExistence(timeout: 5), "Toucher Accueil ne revient pas à la racine (passage \(pass))")
            XCTAssertTrue(bell.waitForExistence(timeout: 5))
        }
    }
}
