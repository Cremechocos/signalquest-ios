import AVFoundation
import SwiftUI
import XCTest
@testable import SignalQuest

/// Bulles de conversation : citation sans texte, fenêtre de modification, sondage,
/// arrêt de la note vocale à la sortie, annulation du partage en direct (audit du 22/12).
@MainActor
final class ConversationBubbleFixesTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.requestHandler = nil
        VoiceNotePlayer.shared.stop()
        super.tearDown()
    }

    // MARK: Citation (BUL-3)

    private func message(
        kind: String = "TEXT", content: String? = nil, deletedAt: Date? = nil,
        attachments: [MessageAttachment] = [], createdAt: Date? = nil
    ) -> MessageItem {
        MessageItem(
            id: "m1", conversationId: "c1", senderId: "u1", kind: kind, content: content,
            e2eeVersion: nil, e2eeIvB64: nil, e2eeCiphertextB64: nil, e2eeAadB64: nil, metadata: nil,
            createdAt: createdAt, editedAt: nil, deletedAt: deletedAt, replyToId: nil, threadReplyCount: nil,
            sender: nil, attachments: attachments, reactions: []
        )
    }

    private func attachment(_ kind: String, _ contentType: String? = nil) -> MessageAttachment {
        MessageAttachment(id: "a1", kind: kind, url: URL(string: "https://example.com/a"), fileName: nil,
                          contentType: contentType, size: nil, width: nil, height: nil)
    }

    private func preview(_ item: MessageItem, text: String = "", poll: Bool = false, location: Bool = false, card: Bool = false) -> String {
        EncryptedConversationSurfaces.quotePreview(for: item, text: text, hasPoll: poll, hasLocation: location, hasCard: card)
    }

    func testQuotePreviewNamesTheKindWhenThereIsNoText() {
        XCTAssertEqual(preview(message(attachments: [attachment("IMAGE")])), String(localized: "Photo"))
        XCTAssertEqual(preview(message(attachments: [attachment("FILE", "video/mp4")])), String(localized: "Vidéo"))
        XCTAssertEqual(preview(message(kind: "AUDIO", attachments: [attachment("AUDIO")])), String(localized: "Note vocale"))
        XCTAssertEqual(preview(message(), poll: true), String(localized: "Sondage"))
        XCTAssertEqual(preview(message(), location: true), String(localized: "Position"))
        XCTAssertEqual(preview(message(attachments: [attachment("FILE", "application/pdf")])), String(localized: "Pièce jointe"))
        XCTAssertEqual(preview(message(deletedAt: Date(timeIntervalSince1970: 0))), String(localized: "Message supprimé"))
    }

    func testQuotePreviewKeepsTheTextWhenThereIsOne() {
        XCTAssertEqual(preview(message(attachments: [attachment("IMAGE")]), text: "Regarde"), "Regarde")
    }

    // MARK: Modifier / Supprimer pour tous (MSB-4, BUL-4)

    func testAuthorMutationWindowIsTenMinutesOutsideV2() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let window = EncryptedConversationSurfaces.authorMutationWindow
        XCTAssertTrue(EncryptedConversationSurfaces.allowsAuthorMutation(createdAt: now.addingTimeInterval(-window), isV2: false, now: now))
        XCTAssertFalse(EncryptedConversationSurfaces.allowsAuthorMutation(createdAt: now.addingTimeInterval(-window - 1), isV2: false, now: now))
        XCTAssertTrue(EncryptedConversationSurfaces.allowsAuthorMutation(createdAt: now.addingTimeInterval(-window * 100), isV2: true, now: now))
        XCTAssertTrue(EncryptedConversationSurfaces.allowsAuthorMutation(createdAt: nil, isV2: false, now: now))
    }

    func testTextEditIsRefusedOnStructuredMessages() {
        XCTAssertTrue(EncryptedConversationSurfaces.allowsTextEdit(hasPoll: false, hasLocation: false, hasCard: false, hasVoiceNote: false))
        XCTAssertFalse(EncryptedConversationSurfaces.allowsTextEdit(hasPoll: true, hasLocation: false, hasCard: false, hasVoiceNote: false))
        XCTAssertFalse(EncryptedConversationSurfaces.allowsTextEdit(hasPoll: false, hasLocation: true, hasCard: false, hasVoiceNote: false))
        XCTAssertFalse(EncryptedConversationSurfaces.allowsTextEdit(hasPoll: false, hasLocation: false, hasCard: true, hasVoiceNote: false))
        XCTAssertFalse(EncryptedConversationSurfaces.allowsTextEdit(hasPoll: false, hasLocation: false, hasCard: false, hasVoiceNote: true))
    }

    // MARK: Sondage (BUL-8)

    func testLastChoiceCanBeClearedOnlyWhenTheServerAcceptsAnEmptyVote() {
        // Chiffré : retirer le dernier choix envoie un vote vide.
        XCTAssertEqual(PollBubble.nextSelection(current: ["a"], tapped: "a", multiSelect: true, allowsEmpty: true), [])
        XCTAssertEqual(PollBubble.nextSelection(current: ["a"], tapped: "a", multiSelect: false, allowsEmpty: true), [])
        // En clair : le vote reste tel quel (le serveur répondrait « Option de vote invalide »).
        XCTAssertEqual(PollBubble.nextSelection(current: ["a"], tapped: "a", multiSelect: true, allowsEmpty: false), ["a"])
        // Le reste ne change pas.
        XCTAssertEqual(PollBubble.nextSelection(current: ["a", "b"], tapped: "a", multiSelect: true, allowsEmpty: false), ["b"])
        XCTAssertEqual(PollBubble.nextSelection(current: ["a"], tapped: "b", multiSelect: true, allowsEmpty: false), ["a", "b"])
        XCTAssertEqual(PollBubble.nextSelection(current: ["a"], tapped: "b", multiSelect: false, allowsEmpty: false), ["b"])
    }

    func testApplyingMyVoteMovesTheCounts() {
        let poll = MessagePoll(
            pollId: "p", question: "Q",
            options: [PollOption(id: "a", text: "A", count: 2), PollOption(id: "b", text: "B", count: 1)],
            multiSelect: false, createdById: nil, closedAt: nil, endsAt: nil, totalVotes: 3, votesByMe: ["a"]
        )
        let moved = poll.applyingMyVote(["b"])
        XCTAssertEqual(moved.options.map(\.count), [1, 2])
        XCTAssertEqual(moved.totalVotes, 3)
        XCTAssertEqual(moved.votesByMe, ["b"])

        let cleared = poll.applyingMyVote([])
        XCTAssertEqual(cleared.options.map(\.count), [1, 1])
        XCTAssertEqual(cleared.totalVotes, 2)
        XCTAssertEqual(cleared.votesByMe, [])
        XCTAssertEqual(cleared.applyingMyVote(["a"]), poll)
    }

    // MARK: « Lu » (MSB-10)

    func testAMessageBelowTheScreenIsReadOnlyOnceTheBottomIsBack() {
        var gate = BottomReadGate()
        XCTAssertTrue(gate.allowsReading(isNearBottom: true))
        XCTAssertFalse(gate.reachedBottom(), "rien n'attendait")
        XCTAssertFalse(gate.allowsReading(isNearBottom: false))
        XCTAssertTrue(gate.reachedBottom(), "le message arrivé plus bas est enfin vu")
        XCTAssertFalse(gate.reachedBottom(), "une seule fois")
    }

    // MARK: Note vocale (BUL-1)

    func testLeavingTheConversationStopsTheVoiceNoteUnlessAPageOpens() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bul1-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.silentWav().write(to: url)
        let player = VoiceNotePlayer.shared
        player.toggle(url: url)
        try XCTSkipIf(player.playingURL == nil, "Lecture audio indisponible dans cet environnement.")

        player.conversationDidDisappear(keepsPlaying: true)
        XCTAssertEqual(player.playingURL, url, "une page de la conversation s'ouvre : la note continue")

        player.conversationDidDisappear(keepsPlaying: false)
        XCTAssertNil(player.playingURL, "on quitte la conversation : la note s'arrête")
    }

    /// Dix secondes de silence en PCM 16 bits mono 8 kHz.
    private static func silentWav() -> Data {
        let samples = 8_000 * 10
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + samples * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(8_000)); append(UInt32(16_000)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(samples * 2))
        data.append(Data(count: samples * 2))
        return data
    }

    // MARK: Partage en direct (BUG-1)

    private func makeCoordinator() -> ConversationLiveShareCoordinator {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let service = MessagesService(
            api: APIClient(
                config: .test,
                credentials: CredentialStore(tokenStore: InMemoryTokenStore()),
                session: URLSession(configuration: config)
            )
        )
        return ConversationLiveShareCoordinator(service: service, location: LocationService(), networkPath: NetworkPathMonitor())
    }

    func testCancelledLoadDoesNotShowAnErrorBanner() async {
        MockURLProtocol.requestHandler = { _ in throw URLError(.cancelled) }
        let coordinator = makeCoordinator()
        await coordinator.load(conversationId: "c1", currentUserId: "me")
        XCTAssertNil(coordinator.errorMessage)
        await coordinator.bootstrap(currentUserId: "me")
        XCTAssertNil(coordinator.errorMessage)
    }

    func testRealFailureStillShowsTheBanner() async {
        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        let coordinator = makeCoordinator()
        await coordinator.load(conversationId: "c1", currentUserId: "me")
        XCTAssertNotNil(coordinator.errorMessage)
    }

    // MARK: Citation

    /// Une citation souple partageait la hauteur de la bulle avec le message, coupé par « … ».
    func testAQuoteNeverTakesTheRoomOfTheMessage() {
        let quote = BubbleQuote(mine: true) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "Sofia").font(SQType.micro)
                Text(verbatim: "Bien reçu").font(SQType.caption)
            }
        }
        let host = UIHostingController(rootView: quote)
        XCTAssertLessThan(host.sizeThatFits(in: CGSize(width: 240, height: 500)).height, 70)
    }

    // MARK: Bas de la conversation (MSB-35)

    private func change(
        from old: (top: CGFloat, height: CGFloat), to new: (top: CGFloat, height: CGFloat),
        visible: (CGFloat, CGFloat) = (400, 400), wasNear: Bool = true, isAnchored: Bool = true, isScrolling: Bool = false,
        justResized: Bool = false
    ) -> ThreadPlace.Change? {
        ThreadPlace.change(
            from: ThreadPlace(top: old.top, visibleHeight: visible.0, height: old.height),
            to: ThreadPlace(top: new.top, visibleHeight: visible.1, height: new.height), wasNear: wasNear, isAnchored: isAnchored,
            isScrolling: isScrolling, justResized: justResized
        )
    }

    func testAThreadThatGrowsUnderTheReaderIsStillFollowed() {
        XCTAssertEqual(change(from: (600, 1_000), to: (600, 1_200)), .grew, "Un message de 200 points arrive")
        XCTAssertNil(change(from: (600, 1_200), to: (640, 1_200)), "Le fil descend : rien à redemander")
        XCTAssertEqual(change(from: (600, 1_000), to: (600, 1_000), visible: (400, 150)), .grew, "Le clavier s'ouvre")
        XCTAssertEqual(
            change(from: (600, 1_057), to: (508, 1_057), justResized: true), .grew, "« écrit… » apparaît : iOS remonte la liste lui-même"
        )
    }

    func testABubbleGrowingByOneLineKeepsTheBottomInView() {
        XCTAssertEqual(change(from: (600, 1_016), to: (600, 1_038)), .grew, "Un message modifié prend une ligne")
        XCTAssertNil(change(from: (600, 1_000), to: (600, 1_016)), "La marge sous la dernière ligne n'est pas un écart")
        XCTAssertEqual(change(from: (600, 1_000), to: (600, 1_000), visible: (400, 348)), .grew, "Le bandeau « Modifier » apparaît")
        XCTAssertNil(change(from: (600, 1_000), to: (622, 1_022)), "iOS a déjà suivi")
        XCTAssertNil(change(from: (600, 1_000), to: (600, 1_000), visible: (400, 460)), "Le clavier se ferme")
        XCTAssertNil(change(from: (600, 1_000), to: (600, 1_022), isScrolling: true), "Le doigt garde la main")
        XCTAssertNil(change(from: (540, 1_000), to: (540, 1_022), isAnchored: false), "Un peu plus haut, la lecture ne bouge pas")
        XCTAssertEqual(change(from: (590, 1_000), to: (590, 1_000), visible: (400, 380)), .grew, "Le champ grandit encore")
    }

    func testOnlyAScrollLeavesTheBottom() {
        XCTAssertEqual(change(from: (600, 1_000), to: (450, 1_000), isScrolling: true, justResized: true), .left)
        XCTAssertEqual(
            change(from: (600, 1_000), to: (610, 1_160), isScrolling: true), .left, "Une ligne d'au-dessus se mesure pendant le geste"
        )
        XCTAssertEqual(change(from: (600, 1_000), to: (100, 1_000)), .left, "Saut sans animation")
        XCTAssertNil(change(from: (450, 1_000), to: (450, 1_200), wasNear: false), "Plus haut dans le fil, on y reste")
    }

    func testReachingTheBottomAndOutgrowingTheScreen() {
        XCTAssertEqual(change(from: (400, 1_000), to: (520, 1_000), wasNear: false, isScrolling: true), .reached)
        XCTAssertNil(change(from: (590, 1_000), to: (600, 1_000), isScrolling: true))
        XCTAssertEqual(change(from: (0, 300), to: (0, 900)), .overflowed)
    }
}
