import XCTest

/// Brouillons de messagerie : le texte commencé revient à la réouverture, et la
/// liste des conversations le signale (plan 3, vague 1).
@MainActor
final class MessageDraftsQATests: XCTestCase {
    func testDraftComesBackAndShowsInTheList() {
        run(locale: "fr", tab: "Communauté", cancel: "Annuler", back: "Retour", marker: "Brouillon · ")
    }

    func testEnglishDraftComesBackAndShowsInTheList() {
        run(locale: "en", tab: "Community", cancel: "Cancel", back: "Back", marker: "Draft · ")
    }

    /// Une page ouverte clavier sorti : au retour, le clavier revenait par-dessus le champ (24/12).
    func testComposerStaysVisibleAfterAPageOpenedWithTheKeyboard() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"], locale: "fr")
        defer { app.terminate() }
        let community = SignalQuestUITestSupport.tab(named: "Communauté", in: app)
        XCTAssertTrue(community.waitForExistence(timeout: 15))
        community.tap()
        XCTAssertTrue(app.buttons["Messages"].waitForExistence(timeout: 10))
        app.buttons["Messages"].tap()
        let field = openConversation(in: app, cancel: "Annuler")
        try XCTSkipIf(app.buttons["conversation.close"].firstMatch.exists, "Deux colonnes : les pages s'ouvrent en feuille")

        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.buttons["Plus d’options"].firstMatch.tap()
        let scheduled = app.buttons["Messages programmés"].firstMatch
        XCTAssertTrue(scheduled.waitForExistence(timeout: 5))
        scheduled.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        app.buttons["Retour"].firstMatch.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        // Le temps que le clavier revienne, s'il doit revenir.
        _ = app.keyboards.firstMatch.waitForExistence(timeout: 2)
        let keyboard = app.keyboards.firstMatch
        XCTAssertLessThanOrEqual(field.frame.maxY, keyboard.exists ? keyboard.frame.minY : app.frame.maxY)
        XCTAssertTrue(field.isHittable)
        field.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(field.frame.maxY, keyboard.frame.minY)
        leaveConversation(in: app, back: "Retour")
    }

    private func run(locale: String, tab: String, cancel: String, back: String, marker: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"], locale: locale)
        defer { app.terminate() }

        let community = SignalQuestUITestSupport.tab(named: tab, in: app)
        XCTAssertTrue(community.waitForExistence(timeout: 15))
        community.tap()
        let messages = app.buttons["Messages"]
        XCTAssertTrue(messages.waitForExistence(timeout: 10))
        messages.tap()

        let text = "Rendez-vous demain 18h"
        // Un autre essai a pu laisser un brouillon dans une autre conversation : on suit le nôtre.
        let draft = app.staticTexts.matching(identifier: "messages.row.draft")
            .matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        let field = openConversation(in: app, cancel: cancel)
        if app.buttons["conversation.close"].firstMatch.exists {
            let dock = app.descendants(matching: .any)["main.navigation"].firstMatch
            XCTAssertTrue(dock.exists)
            XCTAssertTrue(app.buttons["messages.new"].firstMatch.exists)
            let icons = dock.buttons.allElementsBoundByIndex.map(\.frame.minY)
            XCTAssertLessThanOrEqual(field.frame.maxY, icons.min() ?? 0)
        }
        field.tap()
        // Une exécution interrompue ou un autre essai (SmokeTourQATests) peut avoir
        // laissé un brouillon dans cette conversation : on part d'un champ vide.
        field.typeKey("a", modifierFlags: .command)
        field.typeKey(XCUIKeyboardKey.delete, modifierFlags: [])
        field.typeText(text)
        leaveConversation(in: app, back: back)

        XCTAssertTrue(draft.waitForExistence(timeout: 10), "Le brouillon n'apparaît pas dans la liste")
        XCTAssertEqual(draft.label, marker + text)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "messages-draft-\(locale)"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        _ = openConversation(in: app, cancel: cancel)
        XCTAssertEqual(field.value as? String, text, "Le brouillon doit revenir dans le champ")
        // Curseur en fin de texte : toucher le milieu du champ l'y plaçait au
        // milieu, et seul le début du brouillon s'effaçait.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count + 4))
        XCTAssertNotEqual(field.value as? String, text)
        leaveConversation(in: app, back: back)
        XCTAssertTrue(draft.waitForNonExistence(timeout: 10), "Un champ vidé ne laisse pas de brouillon")
    }

    /// La feuille de déverrouillage du chiffrement peut arriver après la liste,
    /// par-dessus elle : on la referme et on retente l'ouverture.
    private func openConversation(in app: XCUIApplication, cancel: String) -> XCUIElement {
        let field = app.descendants(matching: .any)["composer.field"].firstMatch
        for _ in 0..<3 {
            let unlockCancel = app.buttons[cancel].firstMatch
            if unlockCancel.waitForExistence(timeout: 3) { unlockCancel.tap() }
            let row = app.staticTexts["SignalQuest iOS"]
            XCTAssertTrue(row.waitForExistence(timeout: 10), "Conversation de démo introuvable")
            // Le texte vit dans le bouton de la rangée : on touche sa position.
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if field.waitForExistence(timeout: 10) { return field }
        }
        XCTFail("La conversation de démo ne s'ouvre pas")
        return field
    }

    private func leaveConversation(in app: XCUIApplication, back: String) {
        let splitClose = app.buttons["conversation.close"].firstMatch
        let button = splitClose.exists ? splitClose : app.buttons[back].firstMatch
        if splitClose.exists {
            XCTAssertTrue(app.descendants(matching: .any)["main.navigation"].firstMatch.exists)
        }
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
    }
}
