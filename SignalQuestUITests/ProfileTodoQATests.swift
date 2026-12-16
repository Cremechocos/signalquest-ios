import XCTest

/// « À faire » du Profil (plan 3, vague 2), sur l'aperçu de démonstration : deux missions à
/// réclamer et une photo en cours de vérification. Depuis « ton espace » allégé (16/12), chaque
/// compte se lit sur sa rangée : Récompenses et Photos.
@MainActor
final class ProfileTodoQATests: XCTestCase {
    func testTodosLeadToWhereTheyAreSettled() {
        run(locale: "fr", profile: "Profil", rewards: "Récompenses")
    }

    func testEnglishTodosLeadToWhereTheyAreSettled() {
        run(locale: "en", profile: "Profile", rewards: "Rewards")
    }

    private func run(locale: String, profile: String, rewards: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"], locale: locale)
        defer { app.terminate() }

        let profileTab = SignalQuestUITestSupport.tab(named: profile, in: app)
        XCTAssertTrue(profileTab.waitForExistence(timeout: 20))
        profileTab.tap()

        let missionsLink = app.buttons["profile.progression.tile.Récompenses"].firstMatch
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(missionsLink, in: app), "Rangée Récompenses absente")
        XCTAssertTrue(missionsLink.label.contains(rewards), "Libellé attendu : \(rewards), lu : \(missionsLink.label)")
        XCTAssertTrue(missionsLink.label.contains("2"), "Deux missions à réclamer attendues : \(missionsLink.label)")
        let photos = app.buttons["profile.menu.photos"].firstMatch
        XCTAssertTrue(photos.exists, "Rangée Photos absente")
        XCTAssertTrue(photos.label.contains("1"), "Une photo en vérification attendue : \(photos.label)")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "profile-todo-\(locale)"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        missionsLink.tap()
        // En-tête Halo : la barre de navigation est masquée, le titre porte l'identifiant.
        let title = app.descendants(matching: .any)["rewards.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), "Les missions s'ouvrent dans Récompenses")
        XCTAssertEqual(title.label, rewards)
    }
}
