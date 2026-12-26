import CryptoKit
import XCTest
@testable import SignalQuest

/// Lot 5 (plan 3) : messages v2 gardés sur l'appareil (§4, §5.3, §11, §13).
final class E2EEV2MessageStoreV2Tests: XCTestCase {
    private let conversationId = "conversation_01J7ABCD23456789"
    private let owner = "user:" + String(repeating: "a", count: 64)
    private let bruno = "user_bruno_01J7ABCD23456789"
    private let carol = "user_carol_01J7ABCD23456789"
    private let nowMs: Int64 = 1_790_000_000_000
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("v2-messages-" + UUID().uuidString, isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    func testKeepsTextSealedAndAdvancesTheCursor() throws {
        let store = makeStore()
        try store.apply([try message(1, from: bruno, .text("Salut"))], equivocal: [], cursor: 7, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        let snapshot = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertEqual(snapshot.cursor, 7)
        XCTAssertEqual(snapshot.messages.map(\.text), ["Salut"])
        let files = try FileManager.default.subpathsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".sealed") }
        XCTAssertEqual(files.count, 1)
        let raw = try Data(contentsOf: root.appendingPathComponent(try XCTUnwrap(files.first)))
        XCTAssertNil(raw.range(of: Data("Salut".utf8)), "Scellé sur le disque")
        try store.apply([], equivocal: [], cursor: 3, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        let after = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertEqual(after.cursor, 7, "Le curseur ne recule pas")

        // Clé d'époque confirmée après coup (§2.8) : la liste se relit, les messages restent.
        try store.rewindCursor(conversationId: conversationId, ownerScopeId: owner)
        let rewound = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertEqual(rewound.cursor, 0)
        XCTAssertEqual(rewound.messages.map(\.text), ["Salut"])
    }

    /// « Effacer de cet iPhone » (cmw9quitter0leave0a2deux1) : une seule conversation.
    func testRemovingAConversationErasesOnlyIt() throws {
        let store = makeStore()
        try store.apply([try message(1, from: bruno, .text("Salut"))], equivocal: [], cursor: 7, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        try store.remove(conversationId: "conversation_01J7OTHER23456789", ownerScopeId: owner)
        XCTAssertEqual(try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs).messages.map(\.text), ["Salut"])
        try store.remove(conversationId: conversationId, ownerScopeId: owner)
        let after = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertTrue(after.messages.isEmpty)
        XCTAssertEqual(after.cursor, 0)
        XCTAssertTrue(try FileManager.default.subpathsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".sealed") }.isEmpty)
    }

    /// Perf (CHF-1) : l'aperçu de la liste ne relit le fichier scellé qu'après une écriture ou un effacement.
    func testPreviewIsKeptInMemoryUntilTheFileChanges() throws {
        let store = makeStore()
        var made = 0
        func preview(owner: String? = nil) throws -> String? {
            try store.latestPreview(conversationId: conversationId, ownerScopeId: owner ?? self.owner, nowMs: nowMs) { messages in
                made += 1
                return messages.last?.text.map { (envelopeId: "e", text: $0) }
            }?.text
        }
        try store.apply([try message(1, from: bruno, .text("Salut"))], equivocal: [], cursor: 1, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertEqual(try preview(), "Salut")
        XCTAssertEqual(try preview(), "Salut")
        XCTAssertEqual(made, 1, "La deuxième lecture vient de la mémoire")
        try store.apply([try message(2, from: bruno, .text("Bonjour"))], equivocal: [], cursor: 2, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertEqual(try preview(), "Bonjour")
        XCTAssertEqual(made, 2, "Une écriture invalide l'aperçu")
        XCTAssertNil(try preview(owner: "user:" + String(repeating: "b", count: 64)), "Jamais l'aperçu d'un autre compte")
        XCTAssertEqual(made, 3)
        try store.remove(conversationId: conversationId, ownerScopeId: owner)
        XCTAssertNil(try preview())
        XCTAssertEqual(made, 4, "Un effacement invalide l'aperçu")
    }

    /// Un éphémère expiré quitte le disque au passage suivant de la liste, même s'il n'est pas le dernier.
    func testPreviewIsReadAgainWhenAnyEphemeralMessageExpires() throws {
        let store = makeStore()
        var made = 0
        func preview(at now: Int64) throws {
            _ = try store.latestPreview(conversationId: conversationId, ownerScopeId: owner, nowMs: now) { _ in
                made += 1
                return nil
            }
        }
        try store.apply(
            [try message(1, from: bruno, .text("Éphémère"), expiresAtMs: nowMs + 60_000), try message(2, from: bruno, .text("Salut"))],
            equivocal: [], cursor: 2, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs
        )
        try preview(at: nowMs)
        try preview(at: nowMs + 59_000)
        XCTAssertEqual(made, 1)
        try preview(at: nowMs + 61_000)
        XCTAssertEqual(made, 2, "L'échéance d'un message plus ancien relit le fichier")
        try preview(at: nowMs + 62_000)
        XCTAssertEqual(made, 2, "Plus rien n'expire : l'aperçu reste en mémoire")
    }

    /// Pour le serveur, une modification ou une suppression est un message non lu ; une réaction, non.
    func testEditsAndDeletionsMoveTheLastSequenceButReactionsDoNot() throws {
        let store = makeStore()
        let original = try message(1, from: bruno, .text("Salut"))
        func apply(_ received: E2EEV2ReceivedMessageV2, cursor: Int64) throws -> [String: Int64] {
            try store.apply([received], equivocal: [], cursor: cursor, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
            return try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs).lastSequences
        }
        XCTAssertEqual(try apply(original, cursor: 1), [bruno: 1])
        XCTAssertEqual(try apply(message(2, from: carol, .text("Bien reçu")), cursor: 2), [bruno: 1, carol: 2])
        XCTAssertEqual(try apply(message(3, from: bruno, .reaction(targetRef: original.messageRef, emoji: "\u{2764}\u{FE0F}", action: .add)), cursor: 3),
                       [bruno: 1, carol: 2])
        XCTAssertEqual(try apply(message(4, from: bruno, .edit(targetRef: original.messageRef, text: "Salut !")), cursor: 4),
                       [bruno: 4, carol: 2])
        XCTAssertEqual(try apply(message(5, from: bruno, .delete(targetRef: original.messageRef)), cursor: 5),
                       [bruno: 5, carol: 2])
    }

    func testOnlyTheAuthorEditsOrDeletesInAnyArrivalOrder() throws {
        let store = makeStore()
        let original = try message(1, from: bruno, .text("Rendez-vous à 8 h"))
        let ref = original.messageRef
        // L'édition arrive avant le message ; une autre vient de Carol.
        try store.apply(
            [try message(2, from: bruno, .edit(targetRef: ref, text: "Rendez-vous à 9 h"), sentAtMs: nowMs + 10),
             try message(3, from: carol, .edit(targetRef: ref, text: "Piraté"), sentAtMs: nowMs + 20)],
            equivocal: [], cursor: 3, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs
        )
        try store.apply([original], equivocal: [], cursor: 4, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        var snapshot = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertEqual(snapshot.messages.map(\.text), ["Rendez-vous à 9 h"], "Édition de l'auteur seulement, appliquée à l'arrivée de la cible")
        XCTAssertEqual(snapshot.messages.first?.editedAtMs, nowMs + 10)

        try store.apply([try message(4, from: carol, .delete(targetRef: ref))], equivocal: [], cursor: 5, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        snapshot = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertFalse(try XCTUnwrap(snapshot.messages.first).deleted, "Carol ne supprime pas le message de Bruno")

        try store.apply([try message(5, from: bruno, .delete(targetRef: ref))], equivocal: [], cursor: 6, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        snapshot = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        let deleted = try XCTUnwrap(snapshot.messages.first)
        XCTAssertTrue(deleted.deleted)
        XCTAssertNil(deleted.text)
        XCTAssertNil(deleted.payloadB64, "La charge part avec le message")
        XCTAssertTrue(try store.reportGroups([ref], conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs).isEmpty,
                      "Un message supprimé ne se signale plus")
        let edit = try XCTUnwrap(try store.stored(
            try message(2, from: bruno, .edit(targetRef: ref, text: "Rendez-vous à 9 h"), sentAtMs: nowMs + 10).messageRef,
            conversationId: conversationId, ownerScopeId: owner
        ))
        XCTAssertNil(edit.text, "Son édition part avec lui")
        XCTAssertNil(edit.payloadB64)
        XCTAssertNil(edit.fkB64)

        // Une édition qui arrive après la suppression ne garde rien non plus.
        let late = try message(6, from: bruno, .edit(targetRef: ref, text: "Revenu"), sentAtMs: nowMs + 30)
        try store.apply([late], equivocal: [], cursor: 7, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        let lateStored = try XCTUnwrap(try store.stored(late.messageRef, conversationId: conversationId, ownerScopeId: owner))
        XCTAssertNil(lateStored.text)
        XCTAssertNil(lateStored.payloadB64)
        XCTAssertTrue(try XCTUnwrap(store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs).messages.first).deleted)
    }

    func testEquivocalAndExpiredMessagesAreNeverShown() throws {
        let store = makeStore()
        let kept = try message(1, from: bruno, .text("Gardé"))
        let twin = try message(2, from: bruno, .text("Équivoque"))
        let ephemeral = try message(3, from: bruno, .text("Éphémère"), expiresAtMs: nowMs + 60_000)
        try store.apply([kept, twin, ephemeral], equivocal: [twin.messageRef], cursor: 3, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        let now = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertEqual(now.messages.map(\.text), ["Gardé", "Éphémère"])
        XCTAssertEqual(now.equivocalRefs, [twin.messageRef])
        let later = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs + 61_000)
        XCTAssertEqual(later.messages.map(\.text), ["Gardé"])
        try store.apply([], equivocal: [], cursor: 3, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs + 61_000)
        XCTAssertTrue(try store.reportGroups([ephemeral.messageRef], conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs + 61_000).isEmpty,
                      "Un éphémère expiré quitte l'appareil")
    }

    func testAnExpiredMessageIsNotReportableEvenBeforeItsPurge() throws {
        let store = makeStore()
        let ephemeral = try message(1, from: bruno, .text("Éphémère"), expiresAtMs: nowMs + 60_000)
        try store.apply([ephemeral], equivocal: [], cursor: 1, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertEqual(try store.reportGroups([ephemeral.messageRef], conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs).count, 1)
        XCTAssertTrue(try store.reportGroups([ephemeral.messageRef], conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs + 60_000).isEmpty,
                      "Expiré entre deux relèves : plus signalable")
    }

    func testReportableMessagesKeepTheirExactPayloadAndFrankingKey() throws {
        let store = makeStore()
        let received = try message(1, from: bruno, .text("À signaler"))
        try store.apply([received], equivocal: [], cursor: 1, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        let groups = try store.reportGroups([received.messageRef], conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertEqual(groups[received.messageRef], .init(displayed: received, history: []))
    }

    func testAReportCarriesTheEditsTheReporterSaw() throws {
        let store = makeStore()
        let original = try message(1, from: bruno, .text("Salut"))
        let edit = try message(2, from: bruno, .edit(targetRef: original.messageRef, text: "Insulte"), sentAtMs: nowMs + 10)
        let foreign = try message(3, from: carol, .edit(targetRef: original.messageRef, text: "Piraté"), sentAtMs: nowMs + 20)
        try store.apply([original, edit, foreign], equivocal: [], cursor: 3, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        let groups = try store.reportGroups([original.messageRef], conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertEqual(groups[original.messageRef], .init(displayed: edit, history: [original]),
                       "La version affichée, puis l'original ; jamais l'édition d'un autre")
        let foreignStored = try XCTUnwrap(try store.stored(foreign.messageRef, conversationId: conversationId, ownerScopeId: owner))
        XCTAssertNil(foreignStored.text, "Action d'un autre membre gardée sans contenu (§5.3)")
        XCTAssertNil(foreignStored.payloadB64)
    }

    func testTheHistoryComesNewestFirstAfterTheOriginal() throws {
        let store = makeStore()
        let original = try message(1, from: bruno, .text("v0"))
        let edits = try (2...4).map { try message($0, from: bruno, .edit(targetRef: original.messageRef, text: "v\($0 - 1)"), sentAtMs: nowMs + Int64($0)) }
        try store.apply([original] + edits, equivocal: [], cursor: 4, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        let group = try XCTUnwrap(try store.reportGroups([original.messageRef], conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)[original.messageRef])
        XCTAssertEqual(group.displayed, edits[2])
        XCTAssertEqual(group.history, [original, edits[1], edits[0]])
    }

    func testAnExpiredEditStopsCountingAndAnExpiredMessageTakesItsEdits() throws {
        let store = makeStore()
        let original = try message(1, from: bruno, .text("Salut"))
        let edit = try message(2, from: bruno, .edit(targetRef: original.messageRef, text: "Insulte"), sentAtMs: nowMs + 10, expiresAtMs: nowMs + 60_000)
        try store.apply([original, edit], equivocal: [], cursor: 2, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertEqual(try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs).messages.map(\.text), ["Insulte"])
        try store.apply([], equivocal: [], cursor: 2, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs + 61_000)
        let shown = try XCTUnwrap(store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs + 61_000).messages.first)
        XCTAssertEqual(shown.text, "Salut", "L'édition expirée cesse de compter")
        XCTAssertNil(shown.editedAtMs)
        XCTAssertNil(try store.stored(edit.messageRef, conversationId: conversationId, ownerScopeId: owner), "Elle quitte l'appareil")

        let ephemeral = try message(3, from: bruno, .text("Éphémère"), expiresAtMs: nowMs + 60_000)
        let lasting = try message(4, from: bruno, .edit(targetRef: ephemeral.messageRef, text: "Éphémère modifié"), sentAtMs: nowMs + 20)
        try store.apply([ephemeral, lasting], equivocal: [], cursor: 4, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        try store.apply([], equivocal: [], cursor: 4, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs + 61_000)
        XCTAssertNil(try store.stored(ephemeral.messageRef, conversationId: conversationId, ownerScopeId: owner))
        XCTAssertNil(try store.stored(lasting.messageRef, conversationId: conversationId, ownerScopeId: owner), "Ses éditions partent avec lui")
    }

    func testAnEditsExpiryShowsAtOnceWithoutWaitingForTheNextRead() throws {
        let store = makeStore()
        let original = try message(1, from: bruno, .text("Salut"))
        let edit = try message(2, from: bruno, .edit(targetRef: original.messageRef, text: "Bientôt parti"), sentAtMs: nowMs + 10, expiresAtMs: nowMs + 60_000)
        try store.apply([original, edit], equivocal: [], cursor: 2, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        // Aucune relève depuis l'expiration de l'édition.
        let later = nowMs + 61_000
        XCTAssertEqual(try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: later).messages.map(\.text), ["Salut"])
        let group = try XCTUnwrap(try store.reportGroups([original.messageRef], conversationId: conversationId, ownerScopeId: owner, nowMs: later)[original.messageRef],
                                  "Le message affiché reste signalable")
        XCTAssertEqual(group.displayed, original)
    }

    func testAnEquivocalEditStopsCounting() throws {
        let store = makeStore()
        let original = try message(1, from: bruno, .text("Salut"))
        let edit = try message(2, from: bruno, .edit(targetRef: original.messageRef, text: "Autre"), sentAtMs: nowMs + 10)
        try store.apply([original, edit], equivocal: [], cursor: 2, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        try store.apply([], equivocal: [edit.messageRef], cursor: 2, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertEqual(try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs).messages.map(\.text), ["Salut"])
        let group = try XCTUnwrap(try store.reportGroups([original.messageRef], conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)[original.messageRef])
        XCTAssertEqual(group.displayed, original)
    }

    /// Relecture Android du 04/10 : l'expiration vue s'écrit aussitôt, et la
    /// suppression d'un message efface aussi ses éditions équivoques.
    func testAnExpiryIsWrittenWhenSeenAndADeletionErasesEquivocalEdits() throws {
        let store = makeStore()
        let ephemeral = try message(1, from: bruno, .text("Éphémère"), expiresAtMs: nowMs + 60_000)
        try store.apply([ephemeral], equivocal: [], cursor: 1, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        _ = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs + 61_000)
        XCTAssertNil(try store.stored(ephemeral.messageRef, conversationId: conversationId, ownerScopeId: owner)?.text,
                     "Effacé du disque dès qu'on l'a vu expiré")

        let original = try message(2, from: bruno, .text("Salut"))
        let twin = try message(3, from: bruno, .edit(targetRef: original.messageRef, text: "Secret"), sentAtMs: nowMs + 10)
        let deletion = try message(4, from: bruno, .delete(targetRef: original.messageRef), sentAtMs: nowMs + 20)
        try store.apply([original, twin, deletion], equivocal: [twin.messageRef], cursor: 4, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        let kept = try store.stored(twin.messageRef, conversationId: conversationId, ownerScopeId: owner)
        XCTAssertNil(kept?.text, "Rien ne reste d'une édition équivoque d'un message supprimé")
        XCTAssertNil(kept?.payloadB64)
    }

    func testPurgeAndTamperingLeaveNothingReadable() throws {
        let keys = InMemoryTokenStore()
        let store = makeStore(keys: keys)
        try store.apply([try message(1, from: bruno, .text("Salut"))], equivocal: [], cursor: 1, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        let file = try XCTUnwrap(FileManager.default.subpathsOfDirectory(atPath: root.path).first { $0.hasSuffix(".sealed") })
        let url = root.appendingPathComponent(file)
        var raw = try Data(contentsOf: url)
        raw[raw.count - 1] ^= 0x01
        try raw.write(to: url)
        do {
            _ = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
            XCTFail("Un fichier altéré ne se lit pas")
        } catch {}
        try store.purge(ownerScopeId: owner)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(try keys.keys(withPrefix: "").isEmpty, "La clé part avec le compte")
        let empty = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertTrue(empty.messages.isEmpty)
    }

    /// D.16 : le dernier événement dans l'ordre du serveur l'emporte, jamais
    /// l'heure de l'émetteur ; une réaction attend sa cible sans rien afficher
    /// et ne devient jamais une bulle.
    func testReactionsFollowServerOrderAndWaitForTheirTarget() throws {
        let store = makeStore()
        let original = try message(1, from: bruno, .text("Antenne en panne"))
        let ref = original.messageRef
        try store.apply([try message(2, from: carol, .reaction(targetRef: ref, emoji: heart, action: .add))],
                        equivocal: [], cursor: 2, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        var snapshot = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertTrue(snapshot.messages.isEmpty)
        XCTAssertTrue(snapshot.reactions.isEmpty, "Cible inconnue : rien ne s'affiche")
        try store.apply([original], equivocal: [], cursor: 3, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        snapshot = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertEqual(snapshot.messages.map(\.messageRef), [ref], "Une réaction n'est jamais une bulle")
        XCTAssertEqual(snapshot.reactions[ref], [.init(userId: carol, emoji: heart)])
        // Retrait daté plus tôt par son horloge, mais séquencé après : il l'emporte.
        try store.apply([try message(3, from: carol, .reaction(targetRef: ref, emoji: heart, action: .remove), sentAtMs: nowMs - 60_000),
                         try message(4, from: bruno, .reaction(targetRef: ref, emoji: heart, action: .add))],
                        equivocal: [], cursor: 4, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        snapshot = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertEqual(snapshot.reactions[ref], [.init(userId: bruno, emoji: heart)])
        // Cible modifiée : les réactions restent ; supprimée : elles partent avec elle.
        try store.apply([try message(5, from: bruno, .edit(targetRef: ref, text: "Antenne réparée"))],
                        equivocal: [], cursor: 5, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertEqual(try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs).reactions[ref]?.count, 1)
        try store.apply([try message(6, from: bruno, .delete(targetRef: ref))],
                        equivocal: [], cursor: 6, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertTrue(try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs).reactions.isEmpty)
    }

    /// D.16 : 20 emojis actifs au plus par (utilisateur, cible) ; une cible
    /// expirée emporte ses réactions.
    func testReactionCapAndExpiredTarget() throws {
        let store = makeStore()
        let original = try message(1, from: bruno, .text("Éphémère"), expiresAtMs: nowMs + 1_000)
        let ref = original.messageRef
        let emojis = E2EEV2EmojiRGI.list.split(separator: "\n").prefix(21).map { line in
            String(String.UnicodeScalarView(line.split(separator: " ").compactMap { UInt32($0, radix: 16).flatMap(Unicode.Scalar.init) }))
        }
        let reactions = try emojis.enumerated().map { index, emoji in
            try message(index + 2, from: carol, .reaction(targetRef: ref, emoji: emoji, action: .add))
        }
        try store.apply([original] + reactions, equivocal: [], cursor: 30, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        let active = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs).reactions[ref] ?? []
        XCTAssertEqual(active.map(\.emoji), Array(emojis.prefix(E2EEV2MessageStoreV2.maxReactionsPerUser)), "Le 21e est ignoré")
        XCTAssertTrue(try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs + 2_000).reactions.isEmpty)
    }

    /// CHF-3 : les réactions ne mangent pas la place des messages, et ce que le plafond écarte est noté
    /// (l'écran peut le dire) au lieu de disparaître sans trace.
    func testCapCountsDisplayedMessagesOnlyAndRemembersWhatItDropped() throws {
        let store = makeStore()
        let extra = 3
        let total = E2EEV2MessageStoreV2.maxMessages + extra
        var batch = try (1...total).map { try message($0, from: bruno, .text("m\($0)")) }
        let target = batch[total - 1].messageRef
        // Des réactions plus récentes que tous les messages : elles ne doivent écarter aucun message.
        batch += try (1...50).map {
            try message(total + $0, from: carol, .reaction(targetRef: target, emoji: heart, action: .add))
        }
        try store.apply(batch, equivocal: [], cursor: Int64(total + 50), conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        let snapshot = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        XCTAssertEqual(snapshot.messages.count, E2EEV2MessageStoreV2.maxMessages)
        XCTAssertEqual(snapshot.messages.first?.sequence, Int64(extra + 1), "seuls les plus anciens tombent")
        XCTAssertEqual(snapshot.trimmedThroughSequence, Int64(extra), "l'écart est connu")
        XCTAssertFalse(snapshot.reactions[target, default: []].isEmpty)

        let small = makeStore()
        try small.apply([try message(1, from: bruno, .text("a"))], equivocal: [], cursor: 1, conversationId: "conversation_01J7OTHER23456789", ownerScopeId: owner, nowMs: nowMs)
        XCTAssertNil(try small.snapshot(conversationId: "conversation_01J7OTHER23456789", ownerScopeId: owner, nowMs: nowMs).trimmedThroughSequence)
    }

    // MARK: Pièces déjà déchiffrées

    /// Un message supprimé, expiré, ou effacé avec sa conversation, ne laisse pas sa photo en clair ici.
    func testDecryptedAttachmentsLeaveWithTheirMessage() async throws {
        let media = root.appendingPathComponent("media", isDirectory: true)
        let store = E2EEV2MessageStoreV2(rootURL: root, keyStore: InMemoryTokenStore(), mediaCacheRoot: media)
        let cache = E2EEAutoMediaCache(rootURL: media)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let clear = root.appendingPathComponent("photo.jpg")
        try Data("en clair".utf8).write(to: clear)
        func blob(_ number: Int) -> String { "blob_store_01J7ABCD2345678\(number)" }
        func kept(_ number: Int) async -> Bool {
            await cache.cached(blobId: blob(number), fileName: "photo.jpg", ownerScopeId: owner) != nil
        }
        let messages = try (1...4).map {
            try message($0, from: bruno, photo(blob($0)), expiresAtMs: $0 == 2 ? nowMs + 1_000 : nil)
        }
        try store.apply(messages, equivocal: [], cursor: 4, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        for number in 1...4 { await cache.adopt(clear, blobId: blob(number), fileName: "photo.jpg", ownerScopeId: owner) }

        // La suppression d'un autre membre ne compte pas ; celle de l'auteur, oui.
        try store.apply([
            try message(5, from: bruno, .delete(targetRef: messages[0].messageRef)),
            try message(6, from: carol, .delete(targetRef: messages[2].messageRef)),
        ], equivocal: [], cursor: 6, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        var state: [Bool] = []
        for number in 1...4 { state.append(await kept(number)) }
        XCTAssertEqual(state, [false, true, true, true], "Supprimé par son auteur")

        // Éphémère : la simple lecture du fil, une fois l'heure passée, suffit.
        _ = try store.snapshot(conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs + 2_000)
        state = []
        for number in 1...4 { state.append(await kept(number)) }
        XCTAssertEqual(state, [false, false, true, true], "Éphémère expiré")

        try store.remove(conversationId: conversationId, ownerScopeId: owner)
        state = []
        for number in 1...4 { state.append(await kept(number)) }
        XCTAssertEqual(state, [false, false, false, false], "« Effacer de cet iPhone »")
    }

    /// Une photo transférée garde le même `blobId` : supprimer l'original n'efface pas celle qui reste
    /// affichée ; elle part avec le dernier message qui la cite.
    func testAnAttachmentStillCitedInTheConversationIsKept() async throws {
        let media = root.appendingPathComponent("media", isDirectory: true)
        let store = E2EEV2MessageStoreV2(rootURL: root, keyStore: InMemoryTokenStore(), mediaCacheRoot: media)
        let cache = E2EEAutoMediaCache(rootURL: media)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let clear = root.appendingPathComponent("photo.jpg")
        try Data("photo".utf8).write(to: clear)
        let shared = "blob_store_01J7ABCD23456789"
        let original = try message(1, from: bruno, photo(shared))
        let forwarded = try message(2, from: bruno, photo(shared))
        try store.apply([original, forwarded], equivocal: [], cursor: 2, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        await cache.adopt(clear, blobId: shared, fileName: "photo.jpg", ownerScopeId: owner)

        try store.apply([try message(3, from: bruno, .delete(targetRef: original.messageRef))],
                        equivocal: [], cursor: 3, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        let kept = await cache.cached(blobId: shared, fileName: "photo.jpg", ownerScopeId: owner)
        XCTAssertNotNil(kept, "Le second message la montre encore")

        try store.apply([try message(4, from: bruno, .delete(targetRef: forwarded.messageRef))],
                        equivocal: [], cursor: 4, conversationId: conversationId, ownerScopeId: owner, nowMs: nowMs)
        let gone = await cache.cached(blobId: shared, fileName: "photo.jpg", ownerScopeId: owner)
        XCTAssertNil(gone, "Plus aucun message ne la cite")
    }

    private func photo(_ blobId: String) -> E2EEV2ContentPayloadV2.Body {
        let hash = String(repeating: "a", count: 64)
        let file = E2EEAutoContentR17.Manifest(
            blobId: blobId, mediaKeyB64: Data(repeating: 1, count: 32).base64EncodedString(),
            noncePrefixB64: Data(repeating: 2, count: 8).base64EncodedString(), plaintextSize: 8, ciphertextSize: 24,
            plaintextSha256: hash, ciphertextSha256: hash, fileName: "photo.jpg", mimeType: "image/jpeg",
            width: 10, height: 10, durationMs: nil
        )
        return .r17(.media(caption: nil, attachments: [.init(file: file, thumbnail: nil)]))
    }

    private var heart: String { String(String.UnicodeScalarView([Unicode.Scalar(0x2764)!, Unicode.Scalar(0xFE0F)!])) }

    // MARK: Aides

    private func makeStore(keys: TokenStore = InMemoryTokenStore()) -> E2EEV2MessageStoreV2 {
        E2EEV2MessageStoreV2(rootURL: root, keyStore: keys)
    }

    private func message(
        _ sequence: Int,
        from sender: String,
        _ body: E2EEV2ContentPayloadV2.Body,
        sentAtMs: Int64? = nil,
        expiresAtMs: Int64? = nil
    ) throws -> E2EEV2ReceivedMessageV2 {
        let device = sender == bruno ? "device_bruno_android_01J7ABCD" : "device_carol_android_01J7ABCD"
        let clientRequestId = "message_store_000000000\(sequence)"
        let payload = E2EEV2ContentPayloadV2(
            sentAtMs: sentAtMs ?? nowMs, counter: Int64(sequence), replyToRef: nil, mentions: [], body: body
        )
        let bytes = try payload.encoded()
        let fk = Data(repeating: UInt8(sequence % 256), count: 32)
        return E2EEV2ReceivedMessageV2(
            envelopeId: "envelope_store_000000000\(sequence)", sequence: Int64(sequence),
            messageRef: E2EEV2MessageRef.make(conversationId: conversationId, senderDeviceId: device, clientRequestId: clientRequestId),
            senderUserId: sender, senderDeviceId: device, clientRequestId: clientRequestId, epochNumber: 1,
            frankTagB64: E2EEV2Franking.frankTag(
                fk: fk, conversationId: conversationId, senderDeviceId: device, clientRequestId: clientRequestId, payload: bytes
            ).base64EncodedString(),
            serverTagB64: Data(repeating: 9, count: 32).base64EncodedString(), serverTimeMs: nowMs + 250,
            keyId: "server_tag_key_01J7ABCD", payload: payload, payloadBytes: bytes, fk: fk, expiresAtMs: expiresAtMs
        )
    }
}
