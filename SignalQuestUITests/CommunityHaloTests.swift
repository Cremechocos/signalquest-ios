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

    private func launchIllustrated(_ scenario: String) throws {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["SQ_COMMUNITY_QA_PORT"] ?? env["TEST_RUNNER_SQ_COMMUNITY_QA_PORT"] else {
            throw XCTSkip("Démarrer le serveur de photos et transmettre TEST_RUNNER_SQ_COMMUNITY_QA_PORT")
        }
        let port = try XCTUnwrap(UInt16(raw))
        XCTAssertGreaterThan(port, 1023)
        launch(environment: ["SQ_COMMUNITY_QA": "1", "SQ_COMMUNITY_QA_PORT": String(port),
                             "SQ_COMMUNITY_QA_SCENARIO": scenario])
    }

    func testAlbumZoomAndPhotoMosaic() throws {
        try launchIllustrated("album")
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

    /// Chaque capture recouvre la précédente. Le passage du centre à l’écran
    /// ne prouve ni la lisibilité de tous les textes ni le chargement des images.
    func testFeedContentMatrix() throws {
        try launchIllustrated("matrix")
        defer { app.terminate() }
        require("feed.item.halo-photo-1")

        let cards = [
            "photo-1", "test", "photo-2", "note", "photo-3", "photo-4",
            "long", "mixed", "repost", "quote", "poll", "test-photo", "quest", "level", "site-photo",
            "validation", "coverage", "drive", "outage", "partial", "rating", "unrated", "experience"
        ]
        let images = ["photo-1", "photo-2", "photo-3", "photo-4", "long", "mixed", "repost", "test-photo", "site-photo"]
        let required = Set(cards.map { "feed.item.halo-" + $0 } + images.map { "feed.hero.halo-" + $0 })
        let attachedPoll = "feed.supplement.poll.halo-test-photo"
        var seen = Set<String>()
        var clipped = Set<String>()
        var previous: [String: CGRect] = [:]
        var stalled = 0

        for page in 1...52 {
            let tree = try app.snapshot()
            // Laisser de la place à la barre d’état et aux commandes flottantes.
            var viewport = tree.frame
            viewport.origin.y += 64
            viewport.size.height -= 64 + 110
            var visible: [String: CGRect] = [:]
            func inspect(_ node: XCUIElementSnapshot) {
                let key = node.identifier
                if required.contains(key) || key == attachedPoll {
                    let frame = node.frame
                    if !frame.isEmpty, viewport.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                        visible[key] = frame
                        if key.hasPrefix("feed.item."), frame.minX < viewport.minX - 2 || frame.maxX > viewport.maxX + 2 {
                            clipped.insert(key)
                        }
                    }
                }
                for child in node.children { inspect(child) }
            }
            inspect(tree)
            let names = cards.filter { visible["feed.item.halo-" + $0] != nil }
            capture("matrix-" + String(format: "%02d", page) + "-" + names.joined(separator: "-"))
            seen.formUnion(visible.keys)
            stalled = visible == previous ? stalled + 1 : 0
            if required.isSubset(of: seen) && seen.contains(attachedPoll) || stalled >= 2 { break }
            previous = visible

            // Un glissement mesuré sans lancer d’inertie, y compris sur l’iPhone SE.
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.18)
        }
        XCTAssertTrue(seen.contains(attachedPoll), "Le sondage joint au test illustré doit rester visible")
        let missing = required.subtracting(seen).sorted()
        XCTAssertTrue(missing.isEmpty, "Éléments absents de la zone de lecture : \(missing)")
        XCTAssertTrue(clipped.isEmpty, "Cartes plus larges que l’écran : \(clipped.sorted())")
    }

    func testLongCaptionCanExpandWithoutLosingTheAlbum() throws {
        try launchIllustrated("caption")
        defer { app.terminate() }
        let next = require("feed.hero.next.halo-long")
        let initial = try XCTUnwrap(next.value as? String)
        next.tap()
        let second = try XCTUnwrap(next.value as? String)
        XCTAssertNotEqual(initial, second)
        let expand = require("feed.expand.halo-long")
        let full = app.descendants(matching: .any)["feed.caption.full.halo-long"].firstMatch
        XCTAssertFalse(full.exists)
        expand.tap()
        XCTAssertTrue(full.waitForExistence(timeout: 5))
        XCTAssertTrue(full.label.contains(locale == "en" ? "which way they face" : "leur orientation"))
        XCTAssertTrue(SignalQuestUITestSupport.scrollToHittable(full, in: app))
        capture("caption-expanded")
        expand.tap()
        XCTAssertTrue(full.waitForNonExistence(timeout: 5))
        XCTAssertEqual(next.value as? String, second)
    }

    func testEmptyFeedAndPhotoError() throws {
        try launchIllustrated("states")
        defer { app.terminate() }
        let empty = require("feed.empty.explore")
        XCTAssertTrue(require("community.header.action.publish").isHittable)
        XCTAssertTrue(empty.isHittable)
        XCTAssertFalse(app.buttons["state.error.retry"].exists)
        capture("states-01-empty")

        XCTAssertTrue(SignalQuestUITestSupport.selectFeed("photos", in: app))
        let retry = require("state.error.retry")
        XCTAssertFalse(empty.exists)
        XCTAssertFalse(app.buttons["feed.tile.halo-photo-1"].exists)
        capture("states-02-error")
        retry.tap()
        let first = require("feed.tile.halo-photo-1")
        XCTAssertTrue(first.isHittable)
        XCTAssertTrue(retry.waitForNonExistence(timeout: 5))
        // La réponse de démo place une vidéo sans vignette avant les photos.
        XCTAssertFalse(app.descendants(matching: .any)["feed.tile.halo-clip"].exists)
        capture("states-03-recovered")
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

    func testRealPhotoPreviewAndSwitchToTextWithoutSending() throws {
        try launchIllustrated("preview")
        defer { app.terminate() }
        require("community.header.action.publish").tap()
        require("composer.edit")
        require("composer.preview").tap()
        let preview = require("composer.preview.photo")
        XCTAssertGreaterThan(preview.frame.width, min(320, app.frame.width * 0.8))
        capture("preview-image")
        require("composer.preview").tap()
        require("composer.format.observation").tap()
        XCTAssertTrue(app.descendants(matching: .any)["composer.edit"].firstMatch.waitForNonExistence(timeout: 5))
        require("composer.format.photo").tap()
        require("composer.edit")
        require("composer.close").tap()
    }

    func testStoryPausePreviousAndNewStory() throws {
        try launchIllustrated("album")
        defer { app.terminate() }
        require("feed.story.halo-story-1").tap()
        require("story.pause").tap()
        let previous = require("story.previous")
        XCTAssertTrue(previous.isEnabled)
        capture("story-paused")
        previous.tap()
        let close = require("story.close")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        require("feed.story.compose").tap()
        let dismiss = require("story.composer.close")
        require("story.caption")
        capture("story-composer")
        dismiss.tap()
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 5))
    }

    func testActionsAndSharePreviewWithoutSending() throws {
        try launchIllustrated("album")
        defer { app.terminate() }
        let share = require("feed.action.share.halo-photo-1")
        XCTAssertTrue(share.isHittable)
        share.tap()
        let close = require("post.share.close")
        require("post.share.external")
        capture("share")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(require("feed.action.like.halo-photo-1").isHittable)
        XCTAssertTrue(require("feed.action.comment.halo-photo-1").isHittable)
        XCTAssertTrue(require("feed.action.favorite.halo-photo-1").isHittable)
    }

    func testReplyFromCommentThenCancel() {
        continueAfterFailure = false
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--qa-comments"], locale: locale)
        defer { app.terminate() }
        let reply = app.buttons["comments.reply.parent-0"].firstMatch
        if !reply.waitForExistence(timeout: 4), app.buttons["comments.qa.open"].exists {
            app.buttons["comments.qa.open"].tap()
        }
        XCTAssertTrue(reply.waitForExistence(timeout: 6))
        capture("comments")
        reply.tap()
        let cancel = require("comments.cancelReply")
        capture("comments-reply")
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
    }


    private func launch(environment: [String: String] = [:]) {
        continueAfterFailure = false
        var isolated = environment
        isolated["SQ_COMMUNITY_QA_SCOPE"] = UUID().uuidString
        SignalQuestUITestSupport.launch(app, arguments: ["--mock-auth", "--demo-data", "--qa-tab-community"],
                                       environment: isolated, locale: locale)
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
