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

    /// Lot 1d : une page de réglages garde son retour dans la barre Halo fixe ; avec
    /// l'ancien en-tête maison, le retour défilait avec le contenu et disparaissait.
    /// Puis la barre posée sur une `List` laissait les rangées passer sous le retour.
    func testSettingsBackStaysReachableWhenScrolled() {
        continueAfterFailure = false
        let app = XCUIApplication()
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth"], locale: "fr")
        defer { app.terminate() }

        let profile = SignalQuestUITestSupport.tab(named: "Profil", in: app)
        XCTAssertTrue(profile.waitForExistence(timeout: 20))
        profile.tap()
        let settings = app.staticTexts["Réglages"].firstMatch
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(settings, in: app), "Entrée « Réglages » introuvable")
        settings.tap()

        let back = app.buttons["settings.back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10), "Page Réglages absente")
        XCTAssertTrue(back.isHittable)
        // Glissé au milieu de l'écran : un `swipeUp()` de l'app peut partir du dock, qui suit le doigt.
        for _ in 0..<2 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)))
        }
        // Le retour reste à sa place, et aucune rangée de la liste passée sous la barre ne le
        // recouvre pour l'accessibilité : XCTest le dit atteignable, VoiceOver le trouve.
        XCTAssertTrue(back.exists, "Le retour part avec le défilement")
        XCTAssertEqual(back.frame.minY, 66, accuracy: 30, "Le retour a bougé avec le contenu")
        // La liste commence sous la barre : un toucher sur le retour ne peut plus atteindre une
        // rangée (le cadre d'une cellule à cheval dépasse, mais la liste ne s'étend plus dessous).
        let list = app.collectionViews.firstMatch
        XCTAssertGreaterThanOrEqual(list.frame.minY, back.frame.maxY, "La liste passe sous la barre")
        XCTAssertTrue(back.isHittable, "Le retour est recouvert par le contenu")
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 5), "Le retour ne quitte pas la page Réglages")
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
