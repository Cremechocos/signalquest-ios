#if DEBUG && targetEnvironment(simulator)
import XCTest

/// Les portraits et les photos de démonstration sont servis par serve-community-qa.py.
/// TEST_RUNNER_SQ_COMMUNITY_QA_PORT active la recette illustrée pour une seule langue.
@MainActor
final class CommunityHaloTests: XCTestCase {
    private let app = XCUIApplication()
    private var locale: String {
        let env = ProcessInfo.processInfo.environment
        return env["SQ_UI_TEST_LOCALE"] ?? env["TEST_RUNNER_SQ_UI_TEST_LOCALE"]
            ?? (Locale.preferredLanguages.first?.hasPrefix("en") == true ? "en" : "fr")
    }

    func testAlbumZoomAndPhotoMosaic() throws {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["SQ_COMMUNITY_QA_PORT"] ?? env["TEST_RUNNER_SQ_COMMUNITY_QA_PORT"] else {
            throw XCTSkip("Démarrer le serveur de photos et transmettre TEST_RUNNER_SQ_COMMUNITY_QA_PORT")
        }
        let port = try XCTUnwrap(UInt16(raw))
        XCTAssertGreaterThan(port, 1023)
        launch(environment: ["SQ_COMMUNITY_QA": "1", "SQ_COMMUNITY_QA_PORT": String(port)])
        defer { app.terminate() }

        let hero = require("feed.hero.halo-photo-1")
        let next = require("feed.hero.next.halo-photo-1")
        let initial = try XCTUnwrap(next.value as? String)
        capture("01-feed")
        // Valider le geste du doigt puis le bouton, alternative accessible.
        let start = hero.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.42))
        let end = hero.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.42))
        start.press(forDuration: 0.07, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.08)
        XCTAssertNotEqual(next.value as? String, initial)
        capture("02-album")
        next.tap()
        XCTAssertEqual(next.value as? String, initial)

        // La légende ouvre la fiche. Le centre du média ouvre la photo seule.
        hero.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.42)).tap()
        let close = app.buttons[locale == "en" ? "Close" : "Fermer"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(app.images["remoteImage.loaded"].firstMatch.waitForExistence(timeout: 8),
                      "Le zoom doit charger une image, même sans les vignettes du fil")
        capture("03-zoom")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        require("feed.hero.caption.halo-photo-1").tap()
        require("signal.detail.close").tap()

        XCTAssertTrue(SignalQuestUITestSupport.selectFeed("photos", in: app))
        let first = require("feed.tile.halo-photo-1")
        let second = require("feed.tile.halo-photo-2")
        XCTAssertTrue(require("feed.mosaic.photos").isSelected)
        XCTAssertLessThanOrEqual(first.frame.maxX, second.frame.minX + 1)
        XCTAssertTrue(first.label.contains("Paris"))
        XCTAssertFalse(app.descendants(matching: .any)["feed.tile.halo-test"].exists)
        capture("04-mosaic")
        first.tap()
        let back = require("post.detail.back")
        capture("05-post")
        back.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        require("feed.mosaic.forYou").tap()
        XCTAssertTrue(hero.waitForExistence(timeout: 5))
    }

    /// Ce parcours n'a besoin ni du serveur de photos, ni d'une autorisation système.
    func testSwitchComposerFormatsWithoutPublishing() {
        launch()
        defer { app.terminate() }
        require("community.header.action.publish").tap()
        require("feed.composer.text")
        require("composer.format.photo").tap()
        XCTAssertTrue(require("composer.format.photo").isSelected)
        capture("06-compose-photo")

        require("composer.format.speedtest").tap()
        let date = require("composer.speedtest.date")
        XCTAssertFalse(date.label.isEmpty)
        capture("07-compose-test")
        require("composer.format.observation").tap()
        XCTAssertTrue(date.waitForNonExistence(timeout: 5), "Le test est resté joint à l’observation")
        XCTAssertTrue(require("composer.format.observation").isSelected)
        capture("08-compose-observation")
        let close = require("composer.close")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(require("community.header.action.publish").isHittable)
    }

    private func launch(environment: [String: String] = [:]) {
        continueAfterFailure = false
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--demo-data", "--qa-tab-community"],
                                       environment: environment, locale: locale)
        // Le choix du fil est mémorisé par compte entre deux tests.
        XCTAssertTrue(SignalQuestUITestSupport.selectFeed("forYou", in: app))
    }

    @discardableResult
    private func require(_ id: String) -> XCUIElement {
        let element = app.descendants(matching: .any)[id].firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 8), id)
        return element
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "community-halo-\(locale)-\(name)"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
#endif
