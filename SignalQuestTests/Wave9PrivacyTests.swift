import UserNotifications
import XCTest
@testable import SignalQuest

/// Vague 9 : ce que l'app avait déchiffré ne reste pas sur l'appareil plus longtemps que prévu.
final class Wave9PrivacyTests: XCTestCase {
    private var folder: URL!
    private let fileManager = FileManager.default

    override func setUpWithError() throws {
        folder = fileManager.temporaryDirectory.appendingPathComponent("wave9-privacy-" + UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? fileManager.removeItem(at: folder) }

    private func add(_ path: String) throws {
        let url = folder.appendingPathComponent(path)
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    private func exists(_ path: String) -> Bool { fileManager.fileExists(atPath: folder.appendingPathComponent(path).path) }

    /// Une app coupée en route laisse un vocal, une copie à transcrire ou une vidéo : balayés au lancement,
    /// sans toucher aux autres fichiers temporaires ni à une reprise de téléchargement.
    func testLaunchSweepsClearCopiesOnly() throws {
        let id = UUID().uuidString
        let swept = ["voice-\(id).m4a", "transcribe-\(id).m4a", "\(id).mov", "\(id).MP4", "sq-e2ee-history-abc.bin", "e2ee-blobs/ancien.blob"]
        let kept = ["sq-demo-bug-\(id).mp4", "SignalQuest-2026-12.png", "trajet.gpx", "note.m4a", "e2ee-blobs/compte/.resume-1.blob", "\(id)/carte.png"]
        for path in swept + kept { try add(path) }
        E2EEAutoMediaCache.purgeTemporaryCopies(in: folder)
        XCTAssertEqual(swept.filter(exists), [])
        XCTAssertEqual(kept.filter(exists), kept)
    }

    /// Le cache des versions d'avant part une seule fois, et seulement noté quand il est vraiment parti.
    func testOlderCacheIsDroppedOnce() throws {
        let suite = "wave9.privacy.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = folder.appendingPathComponent("e2ee-media", isDirectory: true)
        try add("e2ee-media/compte/piece/photo.jpg")

        // App coupée avant la fin : le dossier n'est plus servi, et le lancement suivant termine.
        E2EEAutoMediaCache.dropCacheFromOlderVersions(defaults: defaults, rootURL: root, finish: { _ in })
        XCTAssertFalse(exists("e2ee-media/compte/piece/photo.jpg"))
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: folder.path).count, 1, "Pas encore effacé")
        E2EEAutoMediaCache.dropCacheFromOlderVersions(defaults: defaults, rootURL: root, finish: { $0() })
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: folder.path), [])

        try add("e2ee-media/compte/piece/photo.jpg")
        E2EEAutoMediaCache.dropCacheFromOlderVersions(defaults: defaults, rootURL: root, finish: { $0() })
        XCTAssertTrue(exists("e2ee-media/compte/piece/photo.jpg"), "Une seule fois")
    }

    func testRemindersOfTheLeavingAccountAreErasedAndOthersStay() throws {
        let suite = "wave9.reminders.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func entry(_ id: String, _ owner: String) -> MessageReminderNotifications.Entry {
            .init(reminderId: id, ownerScopeId: owner, conversationId: "c", messageId: "m", fireDate: .distantFuture,
                  name: "Léa", reason: nil, messageText: "à demain", hidesContent: false)
        }
        MessageReminderNotifications.save([entry("1", "user:a"), entry("2", "user:b")], defaults: defaults)
        MessageReminderNotifications.erase(ownerScopeId: "user:a", defaults: defaults)
        XCTAssertEqual(MessageReminderNotifications.load(defaults: defaults).map(\.reminderId), ["2"])
        MessageReminderNotifications.erase(ownerScopeId: "user:b", defaults: defaults)
        XCTAssertEqual(MessageReminderNotifications.load(defaults: defaults), [])
    }
}
