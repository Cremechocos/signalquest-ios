import XCTest

/// SOC-01 : supprimer une option de sondage PENDANT sa saisie faisait planter
/// l'app (« Index out of range ») quand les options étaient éditées par index.
/// Ce parcours reproduit exactement ce geste, en mode démo.
@MainActor
final class ComposerPollQATests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testFloatingComposerRemainsAvailableWhileScrolling() {
        checkFloatingComposer(largeText: false)
    }

    func testFloatingComposerRemainsAvailableWithAccessibilityText() {
        checkFloatingComposer(largeText: true)
    }

    private func checkFloatingComposer(largeText: Bool) {
        let app = XCUIApplication()
        let size = largeText ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"] : []
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--qa-demo-friends"] + size)
        defer { app.terminate() }
        let tab = SignalQuestUITestSupport.tab(named: "Communauté", in: app)
        XCTAssertTrue(tab.waitForExistence(timeout: 15))
        tab.tap()
        let pencil = app.buttons["community.header.action.publish"].firstMatch
        XCTAssertTrue(pencil.waitForExistence(timeout: 10))
        let header = app.descendants(matching: .any)["feed.header"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        let actions = ["Explorer", "Messages", "Options du fil"].map { app.buttons[$0].firstMatch }
        for action in actions {
            XCTAssertTrue(action.isHittable)
            XCTAssertGreaterThanOrEqual(action.frame.width, 44)
            XCTAssertGreaterThanOrEqual(action.frame.height, 44)
        }
        for (left, right) in zip(actions, actions.dropFirst()) {
            XCTAssertEqual(left.frame.midY, right.frame.midY, accuracy: 1)
            XCTAssertLessThanOrEqual(left.frame.maxX, right.frame.minX + 1)
        }
        if !largeText {
            XCTAssertEqual(header.frame.midY, actions[0].frame.midY, accuracy: 3)
            XCTAssertLessThanOrEqual(header.frame.maxX, actions[0].frame.minX)
        }
        let start = pencil.frame
        XCTAssertGreaterThan(start.midY, app.frame.height * 0.6)
        XCTAssertGreaterThan(start.midX, app.frame.width * 0.7)
        XCTAssertGreaterThanOrEqual(start.width, 44)
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name + (largeText ? "-AX" : "-standard")
            shot.lifetime = .keepAlways
            add(shot)
        }
        capture("avant")
        app.swipeUp()
        XCTAssertTrue(!header.exists || !header.isHittable, "Le fil doit avoir défilé")
        XCTAssertTrue(pencil.isHittable)
        XCTAssertEqual(pencil.frame.midX, start.midX, accuracy: 1)
        XCTAssertEqual(pencil.frame.midY, start.midY, accuracy: 1)
        capture("après")
        pencil.tap()
        XCTAssertTrue(app.descendants(matching: .any)["feed.composer.text"].firstMatch.waitForExistence(timeout: 10))
        capture("composition")
    }

    func testRemovingAnOptionWhileTypingDoesNotCrash() {
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--qa-demo-friends"], locale: "fr")

        let community = SignalQuestUITestSupport.tab(named: "Communauté", in: app)
        XCTAssertTrue(community.waitForExistence(timeout: 25))
        community.tap()

        let publish = app.descendants(matching: .any)
            .matching(identifier: "community.header.action.publish").firstMatch
        XCTAssertTrue(publish.waitForExistence(timeout: 10), "Bouton « Publier » introuvable")
        publish.tap()

        let pollToggle = app.buttons["Sondage"].firstMatch
        XCTAssertTrue(pollToggle.waitForExistence(timeout: 10), "Bouton « Sondage » introuvable")
        pollToggle.tap()

        // Trois options : la dernière sera supprimée pendant sa saisie.
        let addOption = app.buttons["Ajouter une option"].firstMatch
        XCTAssertTrue(addOption.waitForExistence(timeout: 5))
        addOption.tap()

        let first = app.textFields["Choix 1"].firstMatch
        let second = app.textFields["Choix 2"].firstMatch
        let third = app.textFields["Choix 3"].firstMatch
        XCTAssertTrue(third.waitForExistence(timeout: 5), "Troisième option absente")
        first.tap(); first.typeText("4G")
        second.tap(); second.typeText("5G")
        third.tap(); third.typeText("Pas de réseau")

        // Suppression de l'option en cours d'édition (clavier ouvert).
        let removeThird = app.buttons["Supprimer l'option 3"].firstMatch
        XCTAssertTrue(removeThird.waitForExistence(timeout: 5))
        removeThird.tap()

        XCTAssertTrue(third.waitForNonExistence(timeout: 5), "L'option supprimée est toujours là")
        XCTAssertEqual(app.state, .runningForeground, "L'app a quitté l'avant-plan (crash)")
        XCTAssertEqual(first.value as? String, "4G", "Le texte de l'option 1 a été décalé")
        XCTAssertEqual(second.value as? String, "5G", "Le texte de l'option 2 a été décalé")

        // Suppression au milieu, puis ajout : les textes restants ne bougent pas.
        addOption.tap()
        let removeFirst = app.buttons["Supprimer l'option 1"].firstMatch
        XCTAssertTrue(removeFirst.waitForExistence(timeout: 5))
        removeFirst.tap()
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertEqual(app.textFields["Choix 1"].firstMatch.value as? String, "5G")
    }
}
