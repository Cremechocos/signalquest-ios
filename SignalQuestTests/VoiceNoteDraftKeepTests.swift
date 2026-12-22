import XCTest
@testable import SignalQuest

/// BUL-2 : une note enregistrée mais pas envoyée est gardée quand on quitte la conversation.
/// CHF-4 : un enregistrement que iOS signale en échec n'est jamais proposé comme une note valide.
@MainActor
final class VoiceNoteDraftKeepTests: XCTestCase {
    private let owner = "user:voice-keep"

    private func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice-keep-\(UUID().uuidString).m4a")
        try Data("synthetic voice fixture".utf8).write(to: url)
        return url
    }

    func testParkedNoteComesBackWithItsWaveformAndFile() throws {
        let url = try fixture()
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = VoiceNoteRecorder()
        XCTAssertTrue(recorder.restoreFinishedDraft(url: url, duration: 12, levels: [0.2, 0.9]))

        let parked = try XCTUnwrap(recorder.parkFinished())
        XCTAssertEqual(recorder.state, .idle)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "le fichier est gardé, pas supprimé")

        let store = VoiceNoteDraftStore()
        store.keep(.init(url: parked.url, duration: parked.duration, levels: parked.levels), for: "conv-1", ownerScopeId: owner)
        XCTAssertNil(store.take(for: "conv-2", ownerScopeId: owner))
        let back = try XCTUnwrap(store.take(for: "conv-1", ownerScopeId: owner))
        XCTAssertNil(store.take(for: "conv-1", ownerScopeId: owner), "la note n'est rendue qu'une fois")

        let next = VoiceNoteRecorder()
        XCTAssertTrue(next.restoreFinishedDraft(url: back.url, duration: back.duration, levels: back.levels))
        XCTAssertEqual(next.levels, [0.2, 0.9])
        guard case .finished(let restored, let duration) = next.state else { return XCTFail("\(next.state)") }
        XCTAssertEqual(restored, url)
        XCTAssertEqual(duration, 12)
    }

    func testStoreDropsANoteWhoseFileIsGone() throws {
        let url = try fixture()
        let store = VoiceNoteDraftStore()
        store.keep(.init(url: url, duration: 5, levels: []), for: "c", ownerScopeId: owner)
        try FileManager.default.removeItem(at: url)
        XCTAssertNil(store.take(for: "c", ownerScopeId: owner))
    }

    /// Une note gardée par un compte n'est jamais proposée à un autre, et part avec lui.
    func testANoteStaysWithTheAccountThatRecordedIt() throws {
        let url = try fixture()
        let store = VoiceNoteDraftStore()
        store.keep(.init(url: url, duration: 5, levels: []), for: "groupe", ownerScopeId: "user:a")
        XCTAssertNil(store.take(for: "groupe", ownerScopeId: "user:b"))
        store.purge(ownerScopeId: "user:b")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        store.purge(ownerScopeId: "user:a")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "le fichier part avec le compte")
        XCTAssertNil(store.take(for: "groupe", ownerScopeId: "user:a"))
    }

    /// L'écran se ferme parfois après la déconnexion : plus de compte, donc rien à garder.
    func testANoteKeptAfterSignOutIsDeleted() throws {
        let url = try fixture()
        let store = VoiceNoteDraftStore()
        store.keep(.init(url: url, duration: 5, levels: []), for: "c", ownerScopeId: "guest")
        XCTAssertNil(store.take(for: "c", ownerScopeId: "guest"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testNothingToParkWhenIdle() {
        XCTAssertNil(VoiceNoteRecorder().parkFinished())
    }

    func testFailedFinishWhileIdleChangesNothing() {
        let recorder = VoiceNoteRecorder()
        recorder.recordingDidFinish(successfully: false)
        XCTAssertEqual(recorder.state, .idle, "pas d'enregistrement en cours : rien à échouer")
    }
}
