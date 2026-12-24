import XCTest

/// Accueil sans compte (« Aperçu utile », vague 8) : tester, voir les antennes autour de soi, puis ce
/// qu'apporte un compte. Rien de grisé, rien d'inaccessible sous la barre.
@MainActor
final class GuestHomeQATests: XCTestCase {
    func testGuestHomeLeadsToTheTestTheMapAndTheAccount() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--reset-auth"], locale: "fr")
        defer { app.terminate() }
        let later = app.buttons["login.continueGuest"]
        XCTAssertTrue(later.waitForExistence(timeout: 20), "Écran de connexion absent")
        later.tap()
        let test = app.buttons["home.action.speedtest"].firstMatch
        XCTAssertTrue(test.waitForExistence(timeout: 15), "« Tester » absent de l'Accueil")
        XCTAssertTrue(test.isHittable)
        Thread.sleep(forTimeInterval: 8)
        snap(app, "invite-haut")

        let signup = app.buttons["home.guest.signup"].firstMatch
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(signup, in: app), "« Créer un compte » inaccessible")
        XCTAssertTrue(app.buttons["home.guest.login"].firstMatch.exists)
        // Le bouton répond déjà quand il dépasse à peine de la barre : on va au bout de la page.
        app.swipeUp()
        Thread.sleep(forTimeInterval: 1)
        snap(app, "invite-bas")
        let dock = app.descendants(matching: .any)["main.navigation"].firstMatch
        if dock.exists { XCTAssertLessThan(signup.frame.maxY, dock.frame.minY, "Bouton sous la barre") }

        for _ in 0..<3 where !test.isHittable { app.swipeDown() }
        test.tap()
        XCTAssertTrue(app.buttons["speedtest.mode"].firstMatch.waitForExistence(timeout: 10), "« Tester » n'ouvre pas le Speedtest")
    }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
