import Foundation
import SwiftUI
import XCTest
@testable import SignalQuest

/// Brouillons de messagerie chiffrés sur l'appareil (plan 3, vague 1).
final class MessageDraftStoreTests: XCTestCase {
    private let alice = "user:" + String(repeating: "a", count: 64)
    private let bruno = "user:" + String(repeating: "b", count: 64)

    private func temporaryRoot() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MessageDraftStoreTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func draftFiles(in root: URL) -> [URL] {
        (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? [])
            .filter { $0.lastPathComponent == "drafts.json.enc" }
    }

    func testDraftIsEncryptedAtRestSurvivesRelaunchAndIsolatesAccounts() async throws {
        let root = temporaryRoot()
        let keys = InMemoryTokenStore()
        let store = MessageDraftStore(rootURL: root, keyStore: keys)
        try await store.save("Rendez-vous à 18 h devant l’antenne", conversationId: "c1", ownerScopeId: alice)

        let file = try XCTUnwrap(draftFiles(in: root).first)
        let bytes = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        XCTAssertFalse(bytes.contains("Rendez-vous"))
        XCTAssertFalse(bytes.contains("c1"))

        // Nouvelle instance = relance de l'app : même fichier, même trousseau.
        let relaunched = MessageDraftStore(rootURL: root, keyStore: keys)
        let restored = await relaunched.text(conversationId: "c1", ownerScopeId: alice)
        XCTAssertEqual(restored, "Rendez-vous à 18 h devant l’antenne")
        let other = await relaunched.text(conversationId: "c1", ownerScopeId: bruno)
        XCTAssertNil(other)
    }

    private func pendingV2(_ id: String, conversation: String = "c1", createdAtMs: Int64 = 1_790_000_000_000) -> MessageDraftStore.PendingV2Send {
        .init(clientRequestId: id, conversationId: conversation, isGroup: false, participantIds: ["a", "b"],
              text: "Texte secret \(id)", replyToRef: nil, ttlSeconds: 0, createdAtMs: createdAtMs)
    }

    /// Un sondage attend son acceptation, scellé, un par conversation : l'app fermée pendant une coupure
    /// le perdait. Le dernier effacé emporte le fichier (24/12).
    func testAPollIsKeptSealedUntilItIsAccepted() async throws {
        let root = temporaryRoot()
        let keys = InMemoryTokenStore()
        let store = MessageDraftStore(rootURL: root, keyStore: keys)
        let poll = MessageDraftStore.PollDraft(
            question: "Où se retrouver ?", options: ["Au pied du pylône", "À la gare"], multiSelect: true,
            endsAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        try await store.savePollDraft(poll, conversationId: "c1", ownerScopeId: alice)

        let file = try XCTUnwrap(draftFiles(in: root).first)
        XCTAssertFalse(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("pylône"))

        let relaunched = MessageDraftStore(rootURL: root, keyStore: keys)
        let restored = await relaunched.pollDraft(conversationId: "c1", ownerScopeId: alice)
        XCTAssertEqual(restored, poll)
        let elsewhere = await relaunched.pollDraft(conversationId: "c2", ownerScopeId: alice)
        XCTAssertNil(elsewhere)
        let texts = await relaunched.all(ownerScopeId: alice)
        XCTAssertTrue(texts.isEmpty, "Un sondage n'est pas un brouillon de texte dans la liste")

        try await relaunched.savePollDraft(nil, conversationId: "c1", ownerScopeId: alice)
        let gone = await relaunched.pollDraft(conversationId: "c1", ownerScopeId: alice)
        XCTAssertNil(gone)
        XCTAssertTrue(draftFiles(in: root).isEmpty)
    }

    /// B02 : un texte chiffré v2 refusé reste gardé, scellé, par compte, et se retire à l'accusé.
    func testPendingV2SendsAreSealedIsolatedAndRemovedOnceAccepted() async throws {
        let root = temporaryRoot()
        let keys = InMemoryTokenStore()
        let store = MessageDraftStore(rootURL: root, keyStore: keys)
        try await store.stageV2Send(pendingV2("req-1"), ownerScopeId: alice)
        try await store.stageV2Send(pendingV2("req-2", conversation: "c2"), ownerScopeId: alice)
        try await store.stageV2Send(pendingV2("req-1"), ownerScopeId: alice)

        let file = try XCTUnwrap(draftFiles(in: root).first)
        XCTAssertFalse(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("Texte secret"))

        let relaunched = MessageDraftStore(rootURL: root, keyStore: keys)
        let all = await relaunched.pendingV2Sends(ownerScopeId: alice)
        XCTAssertEqual(all.map(\.clientRequestId).sorted(), ["req-1", "req-2"], "Le même identifiant ne se range qu'une fois")
        let inC2 = await relaunched.pendingV2Sends(ownerScopeId: alice, conversationId: "c2")
        XCTAssertEqual(inC2.map(\.clientRequestId), ["req-2"])
        let others = await relaunched.pendingV2Sends(ownerScopeId: bruno)
        XCTAssertTrue(others.isEmpty)

        await relaunched.removeV2Send(clientRequestId: "req-1", ownerScopeId: alice)
        await relaunched.removeV2Send(clientRequestId: "req-2", ownerScopeId: alice)
        let left = await relaunched.pendingV2Sends(ownerScopeId: alice)
        XCTAssertTrue(left.isEmpty)
        XCTAssertTrue(draftFiles(in: root).isEmpty, "Plus rien à garder : le fichier disparaît")
    }

    /// DM-REQ-1 : un texte refusé pour de bon reste affiché mais marqué, et un nouvel essai explicite l'efface.
    func testARefusedV2SendKeepsItsReasonUntilItIsStagedAgain() async throws {
        let store = MessageDraftStore(rootURL: temporaryRoot(), keyStore: InMemoryTokenStore())
        try await store.stageV2Send(pendingV2("req-1"), ownerScopeId: alice)
        try await store.stageV2Send(pendingV2("req-2", conversation: "c2"), ownerScopeId: alice)
        await store.markV2SendFailed(clientRequestId: "req-1", reason: "Pas encore acceptée", ownerScopeId: alice)
        await store.markV2SendFailed(clientRequestId: "inconnu", reason: "x", ownerScopeId: alice)
        let marked = await store.pendingV2Sends(ownerScopeId: alice)
        XCTAssertEqual(marked.first { $0.clientRequestId == "req-1" }?.failureReason, "Pas encore acceptée")
        XCTAssertNil(marked.first { $0.clientRequestId == "req-2" }?.failureReason)
        XCTAssertEqual(marked.filter { $0.failureReason == nil }.map(\.clientRequestId), ["req-2"],
                       "La reprise en arrière-plan ne rejoue que ce qui n'est pas marqué")
        try await store.stageV2Send(pendingV2("req-1"), ownerScopeId: alice)
        let restaged = await store.pendingV2Sends(ownerScopeId: alice)
        XCTAssertNil(restaged.first { $0.clientRequestId == "req-1" }?.failureReason)
    }

    func testPendingV2SendsKeepTheMostRecentOnesAndDieWithTheAccountPurge() async throws {
        let store = MessageDraftStore(rootURL: temporaryRoot(), keyStore: InMemoryTokenStore())
        for index in 0..<(MessageDraftStore.maxPendingV2Sends + 3) {
            try await store.stageV2Send(pendingV2("req-\(index)", createdAtMs: 1_790_000_000_000 + Int64(index)), ownerScopeId: alice)
        }
        let kept = await store.pendingV2Sends(ownerScopeId: alice)
        XCTAssertEqual(kept.count, MessageDraftStore.maxPendingV2Sends)
        XCTAssertFalse(kept.contains { $0.clientRequestId == "req-0" })
        XCTAssertTrue(kept.contains { $0.clientRequestId == "req-\(MessageDraftStore.maxPendingV2Sends + 2)" })

        await store.purge(ownerScopeId: alice)
        let afterPurge = await store.pendingV2Sends(ownerScopeId: alice)
        XCTAssertTrue(afterPurge.isEmpty)
    }

    func testBlankTextRemovesTheDraftAndTheFile() async throws {
        let root = temporaryRoot()
        let store = MessageDraftStore(rootURL: root, keyStore: InMemoryTokenStore())
        try await store.save("Salut", conversationId: "c1", ownerScopeId: alice)
        try await store.save("  \n ", conversationId: "c1", ownerScopeId: alice)
        let text = await store.text(conversationId: "c1", ownerScopeId: alice)
        XCTAssertNil(text)
        XCTAssertTrue(draftFiles(in: root).isEmpty)
    }

    func testKeepsTheMostRecentDrafts() async throws {
        let store = MessageDraftStore(rootURL: temporaryRoot(), keyStore: InMemoryTokenStore())
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for index in 0..<(MessageDraftStore.maxDrafts + 5) {
            try await store.save("Brouillon \(index)", conversationId: "c\(index)", ownerScopeId: alice,
                                 now: start.addingTimeInterval(TimeInterval(index)))
        }
        let all = await store.all(ownerScopeId: alice)
        XCTAssertEqual(all.count, MessageDraftStore.maxDrafts)
        XCTAssertNil(all["c0"], "Le plus ancien tombe en premier")
        XCTAssertEqual(all["c\(MessageDraftStore.maxDrafts + 4)"], "Brouillon \(MessageDraftStore.maxDrafts + 4)")
    }

    func testUnreadableFileIsReplacedInsteadOfBlocking() async throws {
        let keys = InMemoryTokenStore()
        let store = MessageDraftStore(rootURL: temporaryRoot(), keyStore: keys)
        try await store.save("Ancien", conversationId: "c1", ownerScopeId: alice)
        // Clé perdue (restauration sur un autre appareil) : le fichier ne se lit plus.
        try keys.removeAll()
        let lost = await store.text(conversationId: "c1", ownerScopeId: alice)
        XCTAssertNil(lost)
        try await store.save("Nouveau", conversationId: "c2", ownerScopeId: alice)
        let all = await store.all(ownerScopeId: alice)
        XCTAssertEqual(all, ["c2": "Nouveau"])
    }

    func testPurgeRemovesTheFileAndItsKey() async throws {
        let root = temporaryRoot()
        let keys = InMemoryTokenStore()
        let store = MessageDraftStore(rootURL: root, keyStore: keys)
        try await store.save("Salut", conversationId: "c1", ownerScopeId: alice)
        try await store.save("Coucou", conversationId: "c1", ownerScopeId: bruno)
        await store.purge(ownerScopeId: alice)
        let purged = await store.all(ownerScopeId: alice)
        XCTAssertTrue(purged.isEmpty)
        XCTAssertEqual(try keys.keys(withPrefix: "key:").count, 1, "Seule la clé de l'autre compte reste")
        let kept = await store.text(conversationId: "c1", ownerScopeId: bruno)
        XCTAssertEqual(kept, "Coucou")
    }

    func testDraftsStayOutOfDeviceBackups() async throws {
        let root = temporaryRoot()
        let store = MessageDraftStore(rootURL: root, keyStore: InMemoryTokenStore())
        try await store.save("Salut", conversationId: "c1", ownerScopeId: alice)
        let values = try root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    @MainActor
    func testAutosaverSavesAfterAPauseAndDiscardsOnSend() async throws {
        let store = MessageDraftStore(rootURL: temporaryRoot(), keyStore: InMemoryTokenStore())
        let scope = LocalAccountScope.currentOwnerScopeId
        let autosaver = MessageDraftAutosaver(conversationId: "c1", ownerScopeId: scope, store: store)
        autosaver.textChanged("Sal")
        autosaver.textChanged("Salut")
        try await Task.sleep(nanoseconds: 1_200_000_000)
        let saved = await store.text(conversationId: "c1", ownerScopeId: scope)
        XCTAssertEqual(saved, "Salut")

        autosaver.discard()
        try await Task.sleep(nanoseconds: 300_000_000)
        let afterSend = await store.text(conversationId: "c1", ownerScopeId: scope)
        XCTAssertNil(afterSend)
    }

    @MainActor
    func testAutosaverNeverOverwritesWhatIsBeingTyped() async throws {
        let store = MessageDraftStore(rootURL: temporaryRoot(), keyStore: InMemoryTokenStore())
        let scope = LocalAccountScope.currentOwnerScopeId
        try await store.save("Ancien", conversationId: "c1", ownerScopeId: scope)

        let typing = MessageDraftAutosaver(conversationId: "c1", ownerScopeId: scope, store: store)
        typing.textChanged("Nouveau")
        let seeded = await typing.load()
        XCTAssertNil(seeded)
        XCTAssertEqual(typing.text, "Nouveau")

        let reopened = MessageDraftAutosaver(conversationId: "c1", ownerScopeId: scope, store: store)
        let restored = await reopened.load()
        XCTAssertEqual(restored, "Ancien")
    }

    @MainActor
    func testAutosaverWritesNothingForAnotherAccount() async throws {
        let store = MessageDraftStore(rootURL: temporaryRoot(), keyStore: InMemoryTokenStore())
        let stale = "user:" + String(repeating: "c", count: 64)
        XCTAssertNotEqual(LocalAccountScope.currentOwnerScopeId, stale)
        let autosaver = MessageDraftAutosaver(conversationId: "c1", ownerScopeId: stale, store: store)
        autosaver.textChanged("Salut")
        await autosaver.flush()
        let written = await store.text(conversationId: "c1", ownerScopeId: stale)
        XCTAssertNil(written)
    }
}

@MainActor
final class ConversationContinuityTests: XCTestCase {
    func testResizeKeepsComposerForCurrentConversationOnly() {
        let session = SQConversationContinuity()
        let draft = session.draft(for: "qa-one")
        session.focus(true, id: "qa-one", split: true)
        XCTAssertTrue(session.shouldRestoreFocus(id: "qa-one", split: false))
        XCTAssertFalse(session.shouldRestoreFocus(id: "qa-one", split: true))
        XCTAssertTrue(draft === session.draft(for: "qa-one"))
        XCTAssertFalse(draft === session.draft(for: "qa-two"))
        XCTAssertFalse(session.shouldRestoreFocus(id: "qa-one", split: false))
        let other = session.draft(for: "qa-two")
        session.clear()
        XCTAssertFalse(other === session.draft(for: "qa-two"))
    }

    /// iPhone Duo : les pièces en préparation suivent la conversation quand on plie ou déplie, sans
    /// jamais passer dans une autre.
    func testFoldingKeepsStagedAttachmentsForCurrentConversationOnly() {
        let session = SQConversationContinuity()
        _ = session.draft(for: "qa-one")
        let photo = StagedAttachment(data: Data([1]), filename: "photo.jpg", mimeType: "image/jpeg",
                                     kind: "IMAGE", width: 1, height: 1)
        session.stagedAttachments = [photo]
        _ = session.draft(for: "qa-one")
        XCTAssertEqual(session.stagedAttachments, [photo])
        _ = session.draft(for: "qa-two")
        XCTAssertTrue(session.stagedAttachments.isEmpty)
        session.stagedAttachments = [photo]
        session.clear()
        XCTAssertTrue(session.stagedAttachments.isEmpty)
    }
}

/// 29/12 : le message partait, et son texte restait dans le champ. iOS applique la correction automatique au toucher sur
/// « Envoyer » ; arrivée pendant le vidage, elle laissait le champ plein alors que l'app le croyait vide.
@MainActor
final class MessageComposerClearingTests: XCTestCase {
    private final class Page: ObservableObject {
        @Published var token = 0
        /// Dernier texte annoncé par la barre : c'est lui que la conversation garde comme brouillon.
        var typed = ""
    }

    private struct Screen: View {
        @ObservedObject var page: Page
        var body: some View {
            MessageComposerBar(
                canSend: true, isSending: false, isSharingLocation: false, isE2EE: false,
                seedText: "", seedToken: page.token, ephemeralEnabled: .constant(false),
                onTyping: { page.typed = $0 }, onSend: { _ in }, onPoll: {}, onSchedule: { _ in }, onShareLocation: {},
                onLiveShare: {}, onPickPhotos: { _, _ in }, onCapturePhoto: { _, _ in }, onVoiceNote: { _, _ in }
            )
        }
    }

    private func field(in view: UIView) -> UITextView? {
        (view as? UITextView) ?? view.subviews.lazy.compactMap { self.field(in: $0) }.first
    }

    private func open(_ page: Page) async throws -> (field: UITextView, window: UIWindow) {
        let api = APIClient(config: .test, credentials: CredentialStore(tokenStore: InMemoryTokenStore()), session: .shared)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Screen(page: page)
            .environmentObject(CallManager(callsService: CallsService(api: api), api: api)))
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in window.isHidden = true }
        try await Task.sleep(for: .milliseconds(300))
        let field = try XCTUnwrap(field(in: window))
        XCTAssertTrue(field.becomeFirstResponder())
        return (field, window)
    }

    /// Le brouillon est oublié, puis le champ se vide : l'ordre de `ConversationDetailView.send`.
    private func send(_ text: String, from field: UITextView, _ page: Page) async throws {
        field.insertText(text)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(page.typed, text)
        page.typed = ""
    }

    private func correctLastWord(_ field: UITextView) {
        guard let start = field.position(from: field.endOfDocument, offset: -4),
              let word = field.textRange(from: start, to: field.endOfDocument) else { return }
        field.replace(word, withText: "bien")
    }

    func testACorrectionAppliedDuringTheClearingLeavesTheFieldEmpty() async throws {
        let page = Page()
        let (field, window) = try await open(page)
        // Plusieurs tours : la toute première ouverture du champ ne reproduit pas toujours le défaut.
        for round in 0..<3 {
            for comesFirst in [true, false] {
                try await send("Tres bien", from: field, page)
                if comesFirst { correctLastWord(field); window.layoutIfNeeded() }
                page.token += 1
                if !comesFirst { correctLastWord(field) }
                try await Task.sleep(for: .milliseconds(400))
                XCTAssertEqual(field.text, "", "tour \(round), correction d'abord : \(comesFirst)")
                XCTAssertEqual(page.typed, "", "Le message envoyé redevient un brouillon")
                // Le champ sert encore : ce qu'on écrit ensuite s'affiche et se transmet, seul.
                try await send("Salut", from: field, page)
                XCTAssertEqual(field.text, "Salut")
                page.token += 1
                try await Task.sleep(for: .milliseconds(150))
                XCTAssertEqual(field.text, "")
            }
        }
    }

    func testALetterDeliveredDuringTheClearingLeavesNoDraft() async throws {
        let page = Page()
        let (field, window) = try await open(page)
        for _ in 0..<3 {
            try await send("Tres bien", from: field, page)
            field.insertText("r")
            window.layoutIfNeeded()
            page.token += 1
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertEqual(field.text, "")
            XCTAssertEqual(page.typed, "", "Le message envoyé redevient un brouillon")
        }
    }

    /// La relecture du champ vidé ne touche pas à la suite, même écrite tout de suite.
    func testWhatIsWrittenRightAfterSendingStays() async throws {
        let page = Page()
        let (field, _) = try await open(page)
        try await send("Tres bien", from: field, page)
        page.token += 1
        try await Task.sleep(for: .milliseconds(120))
        field.insertText("Et demain ?")
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(field.text, "Et demain ?")
        XCTAssertEqual(page.typed, "Et demain ?")
    }
}
