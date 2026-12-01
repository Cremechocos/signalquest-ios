import XCTest
@testable import SignalQuest

/// Notes vocales du fil (pièce jointe `audio` d'Android et du Web) : iOS les écartait.
final class FeedVoiceNoteTests: XCTestCase {

    private func item(attachments: String) throws -> UnifiedSocialFeedItem {
        try JSONDecoder.signalQuest.decode(UnifiedSocialFeedItem.self, from: Data("""
        {"id":"post-1","kind":"post","sourceType":"post","sourceId":"1","author":{"id":"a","name":"Auteur"},
         "text":"Note vocale","visibility":"public","attachments":\(attachments)}
        """.utf8))
    }

    private let base = URL(string: "https://api.example.test")!

    func testAnAndroidVoiceNoteIsReadWithItsServedDuration() throws {
        let post = try item(attachments: #"""
        [{"id":"att-1","kind":"audio","url":"https://media.example.test/social/audio/a1.m4a","thumbnailUrl":null,"altText":"Note vocale",
          "durationMs":null,"metadata":{"durationMs":12400,"contentType":"audio/mp4"}}]
        """#)
        let note = try XCTUnwrap(FeedVoiceNote(item: post, apiBaseURL: base))
        XCTAssertEqual(note.key, "att-1")
        XCTAssertEqual(note.url.absoluteString, "https://media.example.test/social/audio/a1.m4a")
        XCTAssertEqual(note.durationMs, 12400)
        XCTAssertEqual(note.durationText, "0:12")
        XCTAssertTrue(note.isPlayableOnIOS)
        XCTAssertTrue(post.imageAttachments.isEmpty, "un audio ne part jamais dans un chargeur d'image")
    }

    func testARelativePathIsReadOnTheAPIAndAMissingDurationShowsNone() throws {
        let post = try item(attachments: #"[{"id":"att-2","kind":"audio","url":"/uploads/social/a2.m4a"}]"#)
        let note = try XCTUnwrap(FeedVoiceNote(item: post, apiBaseURL: base))
        XCTAssertEqual(note.url.absoluteString, "https://api.example.test/uploads/social/a2.m4a")
        XCTAssertNil(note.durationText)
    }

    func testBrowserRecordingsInWebMOrOggAreSaidUnsupportedWithoutDownloading() throws {
        let webm = try item(attachments: #"[{"id":"att-3","kind":"audio","url":"https://media.example.test/a3.webm","metadata":{"durationMs":5000}}]"#)
        XCTAssertEqual(FeedVoiceNote(item: webm, apiBaseURL: base)?.isPlayableOnIOS, false, "WebM/Opus de Chrome")
        let ogg = try item(attachments: #"[{"id":"att-4","kind":"audio","url":"https://media.example.test/a4","metadata":{"contentType":"audio/ogg"}}]"#)
        XCTAssertEqual(FeedVoiceNote(item: ogg, apiBaseURL: base)?.isPlayableOnIOS, false, "Ogg de Firefox, reconnu par son type")
        let mp3 = try item(attachments: #"[{"id":"att-5","kind":"audio","url":"https://media.example.test/a5.mp3"}]"#)
        XCTAssertEqual(FeedVoiceNote(item: mp3, apiBaseURL: base)?.isPlayableOnIOS, true)
    }

    func testOnlyAnAudioWithAnAddressMakesANote() throws {
        XCTAssertNil(FeedVoiceNote(item: try item(attachments: #"[{"id":"i","kind":"image","url":"https://media.example.test/p.jpg"}]"#), apiBaseURL: base))
        XCTAssertNil(FeedVoiceNote(item: try item(attachments: #"[{"id":"a","kind":"audio","url":null}]"#), apiBaseURL: base))
        XCTAssertNil(FeedVoiceNote(item: try item(attachments: "[]"), apiBaseURL: base))
        let mixed = try item(attachments: #"""
        [{"id":"i","kind":"image","url":"https://media.example.test/p.jpg"},{"id":"a","kind":"audio","url":"https://media.example.test/a.m4a"}]
        """#)
        XCTAssertEqual(FeedVoiceNote(item: mixed, apiBaseURL: base)?.key, "a")
        XCTAssertEqual(mixed.imageAttachments.map(\.id), ["i"])
    }

    func testRestingBarsAreStableForANote() throws {
        let note = try XCTUnwrap(FeedVoiceNote(item: try item(attachments: #"[{"id":"att-1","kind":"audio","url":"https://media.example.test/a.m4a"}]"#), apiBaseURL: base))
        XCTAssertEqual(note.placeholderLevels.count, 32)
        XCTAssertEqual(note.placeholderLevels, note.placeholderLevels)
        XCTAssertTrue(note.placeholderLevels.allSatisfy { $0 >= 0.22 && $0 < 0.83 })
    }
}
