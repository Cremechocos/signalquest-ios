import CryptoKit
import XCTest
@testable import SignalQuest

/// E2EE-AUTO §7.9 (révision 25), compteurs déclarés : règles contre le vecteur `counter-notice-v1`.
final class E2EEAutoCounterNoticeTests: XCTestCase {
    private static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("contracts/e2ee-auto")

    private struct Vector: Decodable {
        struct Valid: Decodable { let `case`, counter: String; let counters: [String]; let payloadUtf8: String }
        struct Negative: Decodable { let `case`, expected, payloadUtf8: String }
        struct Event: Decodable { let type: String; let counter, clientRequestId: String? }
        struct Open: Decodable { let `case`: String; let events: [Event]; let expected: [String] }
        struct Accepted: Decodable { let counter: String?; let epochNumber: String; let counters: [String]? }
        struct Published: Decodable { let `case`: String; let published: [Accepted]; let expected: Accepted? }
        struct Refused: Decodable { let epochNumber, atMs: String }
        struct Send: Decodable {
            let `case`: String; let open: [String]; let epochNumber: String
            let lastAccepted: Accepted?; let refused: Refused?; let nowMs: String; let expected: [String]?
        }
        struct Queue: Decodable {
            let `case`: String; let blocked: Bool; let serverErrors, unanswered: String
            let serverAnsweredElsewhere, expected: Bool
        }
        struct Manifest: Decodable { let status: String; let deviceIsRecipient, accountWasMember: Bool? }
        struct Keyless: Decodable {
            let `case`, epochNumber: String; let firstOwnEpoch: String?; let manifest: Manifest
            let unreadableShown, expected: Bool
        }
        struct Envelope: Decodable {
            let `case`, delivery, notifyUserId, ttlSeconds: String; let encryptedBlobIds: [String]; let expected: Bool
        }
        struct Notice: Decodable { let counter: String; let counters: [String] }
        struct Gaps: Decodable { let `case`: String; let read, keyless: [String]; let notices: [Notice]; let expected: [String] }
        let kind, delivery, ttlSeconds, maxCounters, maxGaps, refusalMs, queueMaxAttempts: String
        let valid: [Valid], negative: [Negative], open: [Open], send: [Send], queue: [Queue], keyless: [Keyless], gaps: [Gaps]
        let envelopes: [Envelope], accepted: [Published]
    }

    private func vector() throws -> Vector {
        try JSONDecoder().decode(Vector.self, from: Data(contentsOf: Self.directory.appendingPathComponent("counter-notice-v1.json")))
    }

    private func numbers(_ values: [String]) throws -> [Int] { try values.map { try XCTUnwrap(Int($0)) } }

    func testTheVectorIsTheSharedOneAndItsConstantsAreOurs() throws {
        let sums = try String(contentsOf: Self.directory.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let line = try XCTUnwrap(sums.split(separator: "\n").first { $0.hasSuffix("  counter-notice-v1.json") })
        let data = try Data(contentsOf: Self.directory.appendingPathComponent("counter-notice-v1.json"))
        XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), String(line.prefix(64)))
        let vector = try vector()
        XCTAssertEqual(vector.kind, E2EEV2ContentPayloadV2.counterNoticeKind)
        XCTAssertEqual(vector.delivery, E2EEV2Delivery.annotation.rawValue)
        XCTAssertEqual(vector.ttlSeconds, "0")
        XCTAssertEqual(vector.maxCounters, String(E2EEV2ContentPayloadV2.maxDeclaredCounters))
        XCTAssertEqual(vector.maxGaps, String(E2EEAutoCounterNotice.maxGaps))
        XCTAssertEqual(vector.refusalMs, String(E2EEAutoCounterNotice.refusalMs))
        XCTAssertEqual(vector.queueMaxAttempts, String(E2EEAutoSendQueue.maxAttempts))
    }

    func testPayloadsAreReadAndWrittenToTheByte() throws {
        for item in try vector().valid {
            let data = Data(item.payloadUtf8.utf8)
            let payload = try E2EEV2ContentPayloadV2.parse(data)
            XCTAssertEqual(payload.body, .counterNotice(try numbers(item.counters)), item.case)
            XCTAssertEqual(String(payload.counter), item.counter, item.case)
            XCTAssertEqual(try payload.encoded(), data, item.case)
            XCTAssertFalse(E2EEV2ContentPayloadV2.isUnsupported(data), "\(item.case) : jamais « version plus récente »")
        }
        for item in try vector().negative {
            let data = Data(item.payloadUtf8.utf8)
            XCTAssertThrowsError(try E2EEV2ContentPayloadV2.parse(data), item.case)
            // `otherKind` porte un corps de déclaration sous une nature connue : au lecteur de cette nature.
            let isUnsupported = item.expected == "UNSUPPORTED" && item.case != "otherKind"
            XCTAssertEqual(E2EEV2ContentPayloadV2.isUnsupported(data), isUnsupported, item.case)
        }
    }

    func testTheEnvelopeOfANotice() throws {
        let payload = E2EEV2ContentPayloadV2(sentAtMs: 1, counter: 8, replyToRef: nil, mentions: [], body: .counterNotice([5]))
        for item in try vector().envelopes {
            let context = E2EEV2MessageContextV2(
                conversationId: "conversation_01J7ABCD", epochNumber: 1, senderDeviceId: "device_01J7ABCD23456789",
                clientRequestId: "message_01J7ABCD", counter: 8, ttlSeconds: try XCTUnwrap(Int(item.ttlSeconds)),
                encryptedBlobIds: item.encryptedBlobIds, envelopeVersion: 3,
                delivery: try XCTUnwrap(E2EEV2Delivery(rawValue: item.delivery)), notifyUserId: item.notifyUserId
            )
            let conforms = (try? E2EEV2MessageCryptoV2.checkDelivery(context: context, payload: payload)) != nil
            XCTAssertEqual(conforms, item.expected, item.case)
        }
    }

    func testOpenCounters() throws {
        for item in try vector().open {
            var open = E2EEAutoOpenCounters()
            for event in item.events {
                switch event.type {
                case "RESERVED": open.reserve(try XCTUnwrap(event.counter.flatMap { Int($0) }), clientRequestId: try XCTUnwrap(event.clientRequestId))
                case "ACCEPTED", "LISTED": open.publish([try XCTUnwrap(event.counter.flatMap { Int($0) })])
                case "CONFLICT": open.conflict(clientRequestId: try XCTUnwrap(event.clientRequestId))
                default: XCTFail("Événement inconnu : \(event.type)")
                }
            }
            XCTAssertEqual(open.counters, try numbers(item.expected), item.case)
        }
        // L'identité a déjà un compteur publié : un `409` ne dit rien du second.
        var reused = E2EEAutoOpenCounters()
        reused.reserve(3, clientRequestId: "scheduled")
        reused.publish([3])
        reused.reserve(5, clientRequestId: "scheduled")
        reused.conflict(clientRequestId: "scheduled")
        XCTAssertEqual(reused.counters, [5])
    }

    private func accepted(_ item: Vector.Accepted) throws -> E2EEAutoCounterNotice.Accepted {
        .init(
            counter: try item.counter.map { try XCTUnwrap(Int($0)) } ?? 1, epochNumber: try XCTUnwrap(Int(item.epochNumber)),
            counters: try item.counters.map(numbers)
        )
    }

    func testTheLastAcceptedNotice() throws {
        for item in try vector().accepted {
            var last: E2EEAutoCounterNotice.Accepted?
            for notice in item.published { last = .last(last, try accepted(notice)) }
            XCTAssertEqual(last, try item.expected.map(accepted), item.case)
        }
    }

    func testWhenToDeclare() throws {
        for item in try vector().send {
            let list = E2EEAutoCounterNotice.listToSend(
                open: try numbers(item.open), epochNumber: try XCTUnwrap(Int(item.epochNumber)),
                accepted: try item.lastAccepted.map(accepted),
                refusal: try item.refused.map { .init(epochNumber: try XCTUnwrap(Int($0.epochNumber)), atMs: try XCTUnwrap(Int64($0.atMs))) },
                nowMs: try XCTUnwrap(Int64(item.nowMs))
            )
            XCTAssertEqual(list, try item.expected.map(numbers), item.case)
        }
    }

    func testWhatLetsTheNextEnvelopePass() throws {
        for item in try vector().queue {
            XCTAssertEqual(E2EEAutoSendQueue.yields(
                blocked: item.blocked, serverErrors: try XCTUnwrap(Int(item.serverErrors)),
                unanswered: try XCTUnwrap(Int(item.unanswered)), serverAnsweredElsewhere: item.serverAnsweredElsewhere
            ), item.expected, item.case)
        }
        // Une réponse d'après le dernier essai ne prouve rien : l'enveloppe repart d'abord.
        var attempts = E2EEAutoSendQueue.Attempts()
        for nowMs in [1_000, 2_000, 3_000] as [Int64] { attempts.note(.unanswered, nowMs: nowMs, lastAnswerMs: 500) }
        XCTAssertFalse(attempts.yields, "Coupure : rien n'a répondu pendant les essais")
        attempts.note(.unanswered, nowMs: 4_000, lastAnswerMs: 3_500)
        XCTAssertTrue(attempts.yields, "Le serveur répond ailleurs : cette enveloppe seule ne passe pas")
    }

    func testWhichFailuresStopTheQueue() {
        func failure(_ status: Int?, _ code: String? = nil, message: String = "e2ee-http") -> E2EEV2MessageSendResultV2 {
            .failure(.init(
                kind: status.map { E2EEV2TransportFailurePolicy.classify(statusCode: $0, code: code) } ?? .retryable,
                statusCode: status, code: code, message: message
            ))
        }
        for status in [401, 408, 425, 426, 429] { XCTAssertEqual(E2EEAutoSendQueue.verdict(failure(status)), .waiting, "\(status)") }
        XCTAssertEqual(E2EEAutoSendQueue.verdict(failure(409, "E2EE_DEVICE_LIST_STALE")), .waiting, "L'app relit, puis refait l'envoi")
        XCTAssertEqual(E2EEAutoSendQueue.verdict(failure(503)), .serverError)
        XCTAssertEqual(E2EEAutoSendQueue.verdict(failure(nil, message: "e2ee-transport-unavailable")), .unanswered)
        XCTAssertEqual(E2EEAutoSendQueue.verdict(failure(nil, message: "e2ee-device-locked")), .waiting)
        XCTAssertEqual(E2EEAutoSendQueue.verdict(failure(403, "MESSAGE_REQUEST_PENDING")), .blocked)
        XCTAssertEqual(E2EEAutoSendQueue.verdict(.failure(.init(kind: .localState, message: "e2ee-pending-send-expired"))), .blocked)
        for result in [E2EEV2MessageSendResultV2.needsEpoch, .needsRotation, .compromisedEpoch, .membersNotTrusted(["x"])] {
            XCTAssertEqual(E2EEAutoSendQueue.verdict(result), .waiting, "Toute la conversation attend")
        }
        XCTAssertNil(E2EEAutoSendQueue.verdict(.alreadyAccepted(messageRef: "r")))
    }

    func testWhatAKeylessCounterFills() throws {
        for item in try vector().keyless where !item.unreadableShown {
            // iOS n'affiche pas le nombre de messages illisibles : la preuve du manifeste, ou rien.
            let manifest: E2EEAutoCounterNotice.KeylessManifest = item.manifest.status == "VERIFIED"
                ? .verified(deviceIsRecipient: item.manifest.deviceIsRecipient == true, accountWasMember: item.manifest.accountWasMember == true)
                : .inconclusive
            let epoch = try XCTUnwrap(Int(item.epochNumber)), first = item.firstOwnEpoch.flatMap { Int($0) }
            XCTAssertEqual(
                E2EEAutoCounterNotice.keylessCounterFills(epochNumber: epoch, firstOwnEpoch: first, manifest: manifest), item.expected, item.case
            )
            // Le registre suit la même règle.
            var ledger = E2EEV2MessageLedgerV2()
            for counter in [1, 3] { _ = record(&ledger, counter) }
            ledger.recordKeyless(deviceId: "device", counter: 2, epochNumber: epoch, keyCommitmentB64: "cle", firstOwnEpoch: first ?? .max)
            if case .verified(let recipient, let member) = manifest { ledger.judge(epochNumber: epoch, keyCommitmentB64: "cle", fills: !recipient && !member) }
            XCTAssertEqual(ledger.missingCount(deviceId: "device"), item.expected ? 0 : 1, item.case)
            XCTAssertTrue(ledger.isConsistent, item.case)
        }
    }

    func testGaps() throws {
        for item in try vector().gaps {
            var ledger = E2EEV2MessageLedgerV2()
            for counter in try numbers(item.read) { XCTAssertEqual(record(&ledger, counter), .accepted, item.case) }
            for counter in try numbers(item.keyless) {
                ledger.recordKeyless(deviceId: "device", counter: counter, epochNumber: 1, keyCommitmentB64: "cle", firstOwnEpoch: 2)
            }
            for notice in item.notices { ledger.retain(try numbers(notice.counters), deviceId: "device", counter: try XCTUnwrap(Int(notice.counter))) }
            XCTAssertEqual(E2EEAutoCounterNotice.gaps(
                read: ledger.counters["device"] ?? [], keyless: ledger.keyless?["device"] ?? [], declared: ledger.notices?["device"]?.counters ?? []
            ), try numbers(item.expected), item.case)
            XCTAssertEqual(ledger.missingCount(deviceId: "device"), item.expected.count, item.case)
        }
    }

    /// La clé arrive plus tard (historique restauré) : le message s'affiche, sans passer pour un doublon.
    func testAKeylessCounterIsNeverADuplicate() throws {
        var ledger = E2EEV2MessageLedgerV2()
        for counter in [1, 3] { _ = record(&ledger, counter) }
        ledger.recordKeyless(deviceId: "device", counter: 2, epochNumber: 1, keyCommitmentB64: "cle", firstOwnEpoch: 2)
        XCTAssertEqual(record(&ledger, 2), .accepted)
        XCTAssertEqual(ledger.missingCount(deviceId: "device"), 0)
        let decoded = try JSONDecoder().decode(E2EEV2MessageLedgerV2.self, from: JSONEncoder().encode(ledger))
        XCTAssertEqual(decoded, ledger)
    }

    /// Même preuve, reçue avant les enveloppes : elle se compare aussi à celles qui arrivent après.
    func testALateEnvelopeIsComparedWithTheProvenKey() {
        var ledger = E2EEV2MessageLedgerV2()
        for counter in [1, 5] { _ = record(&ledger, counter) }
        ledger.recordKeyless(deviceId: "device", counter: 2, epochNumber: 4, keyCommitmentB64: "absence", firstOwnEpoch: 1)
        ledger.judge(epochNumber: 4, keyCommitmentB64: "absence", fills: true)
        ledger.recordKeyless(deviceId: "device", counter: 3, epochNumber: 4, keyCommitmentB64: "absence", firstOwnEpoch: 1)
        ledger.recordKeyless(deviceId: "device", counter: 4, epochNumber: 4, keyCommitmentB64: "retour", firstOwnEpoch: 1)
        XCTAssertEqual(ledger.missingCount(deviceId: "device"), 1, "Seul le 4, sous l'autre clé")
        XCTAssertEqual(ledger.undecidedEpochs, [])
    }

    /// Les envois d'un import passent à plusieurs, jamais en même temps qu'un autre ; personne ne reste à attendre.
    func testImportsShareTheirTurnWithNothingElse() async {
        actor Probe {
            private var imports = 0, others = 0
            private(set) var mostImports = 0, overlaps = 0, finished = 0
            func enter(_ importing: Bool) {
                if importing { imports += 1 } else { others += 1 }
                mostImports = max(mostImports, imports)
                if others > 1 || (others == 1 && imports > 0) { overlaps += 1 }
            }
            func leave(_ importing: Bool) {
                if importing { imports -= 1 } else { others -= 1 }
                finished += 1
            }
        }
        let probe = Probe(), lane = "test|" + UUID().uuidString
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<24 {
                let importing = index % 6 != 5
                group.addTask {
                    await E2EEAutoSendTurns.run(lane, importing: importing) {
                        await probe.enter(importing)
                        try? await Task.sleep(nanoseconds: 5_000_000)
                        await probe.leave(importing)
                    }
                }
            }
        }
        let (finished, overlaps, mostImports) = await (probe.finished, probe.overlaps, probe.mostImports)
        XCTAssertEqual(finished, 24)
        XCTAssertEqual(overlaps, 0)
        XCTAssertGreaterThan(mostImports, 1, "Les imports ne s'attendent pas entre eux")
    }

    private func record(_ ledger: inout E2EEV2MessageLedgerV2, _ counter: Int) -> E2EEV2MessageLedgerV2.Outcome {
        let ref = E2EEV2MessageRef.make(conversationId: "conversation", senderDeviceId: "device", clientRequestId: "message_\(counter)")
        return ledger.record(messageRef: ref, deviceId: "device", counter: counter, frankTagB64: "tag\(counter)", epochNumber: 2)
    }
}

/// Les mêmes règles de bout en bout, contre un faux serveur : file d'envoi, déclaration, lecture.
final class E2EEAutoCounterNoticeMessagingTests: XCTestCase {
    private let bruno = "user_bruno_01J7ABCD23456789"
    private let carol = "user_carol_01J7ABCD23456789"
    private var directories: [URL] = []

    override func setUp() {
        super.setUp()
        E2EEV2ServerGate.counterNoticeOverrideForTesting = true
    }

    override func tearDown() {
        E2EEV2ServerGate.counterNoticeOverrideForTesting = nil
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories = []
        super.tearDown()
    }

    // MARK: Déclaration

    func testAScheduledMessageIsDeclaredBeforeTheNextOne() async throws {
        let stage = try Stage(self); defer { stage.close() }
        guard case .scheduled = await stage.schedule("Rendez-vous demain") else { return XCTFail("Programmé") }
        XCTAssertEqual(try stage.open(), [1], "Déposé n'est pas publié")

        guard case .sent = await stage.send("Salut", "message_01J7ABCD00000001") else { return XCTFail("Envoyé") }
        XCTAssertEqual(try stage.sent(), [.counterNotice([1]), .text("Salut")], "La déclaration part avant l'enveloppe")
        XCTAssertEqual(stage.server.accepted.map(\.envelope.counter), [2, 3])
        let notice = try XCTUnwrap(stage.server.accepted.first).envelope
        XCTAssertEqual(notice.delivery, .annotation)
        XCTAssertEqual(notice.ttlSeconds, 0)

        guard case .sent = await stage.send("Encore moi", "message_01J7ABCD00000002") else { return XCTFail("Envoyé") }
        XCTAssertEqual(try stage.sent().suffix(1), [.text("Encore moi")], "Rien de nouveau à déclarer")

        // L'ordonnanceur publie le programmé : l'appareil le lit dans la liste, et vide sa déclaration.
        stage.server.publishScheduled()
        _ = await stage.refresh()
        XCTAssertEqual(try stage.open(), [])
        guard case .sent = await stage.send("Fini", "message_01J7ABCD00000003") else { return XCTFail("Envoyé") }
        XCTAssertEqual(try stage.sent().suffix(2), [.counterNotice([]), .text("Fini")])
    }

    /// Modifié, le programmé reprend un compteur sous la même identité : l'ancien se déclare, même une fois le neuf paru.
    func testAModifiedScheduledMessageDeclaresItsOldCounter() async throws {
        let stage = try Stage(self); defer { stage.close() }
        guard case .scheduled(let ack) = await stage.schedule("À 18 h", "message_scheduled_0001") else { return XCTFail("Programmé") }
        guard case .scheduled = await stage.schedule("À 19 h", "message_scheduled_0001", replacing: ack.scheduledId) else { return XCTFail("Modifié") }
        XCTAssertEqual(try stage.sent(), [.counterNotice([1])], "Déclaré avant la modification : après, l'échéance peut passer hors ligne")
        XCTAssertEqual(try stage.open(), [1, 3])
        stage.server.publishScheduled()
        _ = await stage.refresh()
        XCTAssertEqual(try stage.open(), [1], "La liste dit lequel est paru")
        guard case .sent = await stage.send("Un", "message_01J7ABCD00000001") else { return XCTFail("Envoyé") }
        XCTAssertEqual(try stage.sent(), [.counterNotice([1]), .text("Un")])
    }

    /// Un autre appareil a déjà importé ces messages : leurs compteurs se déclarent une fois, à la fin.
    func testAnImportDeclaresItsLostCountersOnceAtTheEnd() async throws {
        let stage = try Stage(self); defer { stage.close() }
        stage.server.delay = 0.02
        stage.server.replies = [.status(409, "E2EE_IMPORT_EXISTS"), .status(409, "E2EE_IMPORT_EXISTS")]
        async let one = stage.importLegacy(1)
        async let two = stage.importLegacy(2)
        async let three = stage.importLegacy(3)
        let outcomes = await [one, two, three].map(E2EEAutoHistoryImporter.outcome)
        XCTAssertEqual(outcomes.filter { $0 == .exists }.count, 2)
        XCTAssertGreaterThan(stage.server.mostReserved, 1, "Les imports se préparent ensemble")
        XCTAssertEqual(stage.server.accepted.count, 1, "Aucune déclaration entre eux")
        let lost = try stage.open()
        XCTAssertEqual(lost.count, 2)
        for _ in 0..<2 { _ = await stage.declareAfterImport() }
        XCTAssertEqual(try stage.sent().dropFirst(), [.counterNotice(lost)], "Une seule")
    }

    /// Un compteur s'est ouvert pendant l'attente : la déclaration acceptée ne le listait pas, elle est refaite.
    func testANoticeThatMissesANewCounterIsRepeated() async throws {
        let stage = try Stage(self); defer { stage.close() }
        guard case .scheduled = await stage.schedule("Rendez-vous") else { return XCTFail("Programmé") }
        stage.server.replies = [.acceptedButLost, .status(409, "E2EE_IMPORT_EXISTS")]
        guard case .failure = await stage.send("Un", "message_01J7ABCD00000001", retained: true) else { return XCTFail("Réponse perdue") }
        _ = await stage.importLegacy(1)
        guard case .sent = await stage.send("Un", "message_01J7ABCD00000001", retained: true) else { return XCTFail("Envoyé") }
        XCTAssertEqual(try stage.sent(), [.counterNotice([1]), .counterNotice([1, 3]), .text("Un")])
    }

    func testNothingIsDeclaredWhileTheSwitchIsOffButTheListIsKept() async throws {
        E2EEV2ServerGate.counterNoticeOverrideForTesting = false
        let stage = try Stage(self); defer { stage.close() }
        guard case .scheduled = await stage.schedule("Rendez-vous") else { return XCTFail("Programmé") }
        guard case .sent = await stage.send("Un", "message_01J7ABCD00000001") else { return XCTFail("Envoyé") }
        XCTAssertEqual(try stage.sent(), [.text("Un")])
        E2EEV2ServerGate.counterNoticeOverrideForTesting = true
        guard case .sent = await stage.send("Deux", "message_01J7ABCD00000002") else { return XCTFail("Envoyé") }
        XCTAssertEqual(try stage.sent(), [.text("Un"), .counterNotice([1]), .text("Deux")], "L'allumage ne part pas d'une liste vide")
    }

    /// Une époque non marquée garde ses contrôles de capacité : aucune déclaration n'y part.
    func testNothingIsDeclaredUnderAnUnmarkedEpoch() async throws {
        let stage = try Stage(self, marked: false); defer { stage.close() }
        stage.server.replies = [.status(422, "E2EE_MESSAGE_INVALID")]
        _ = await stage.send("Refusé", "message_01J7ABCD00000001")
        XCTAssertEqual(try stage.open(), [1])
        guard case .sent = await stage.send("Suivant", "message_01J7ABCD00000002") else { return XCTFail("Envoyé") }
        XCTAssertEqual(try stage.sent(), [.text("Suivant")])
    }

    func testANoticeRefusedForItselfDoesNotStopTheMessage() async throws {
        let stage = try Stage(self); defer { stage.close() }
        guard case .scheduled = await stage.schedule("Rendez-vous") else { return XCTFail("Programmé") }
        stage.server.replies = [.status(422, "E2EE_MESSAGE_INVALID")]
        guard case .sent = await stage.send("Un", "message_01J7ABCD00000001") else { return XCTFail("L'enveloppe part quand même") }
        XCTAssertEqual(try stage.open(), [1, 2], "Le compteur de la déclaration refusée est perdu aussi")
        guard case .sent = await stage.send("Deux", "message_01J7ABCD00000002") else { return XCTFail("Envoyé") }
        XCTAssertEqual(try stage.sent(), [.text("Un"), .text("Deux")], "Pas d'autre déclaration avant 24 heures")
        stage.clock.advance(by: 24 * 3_600)
        guard case .sent = await stage.send("Trois", "message_01J7ABCD00000003") else { return XCTFail("Envoyé") }
        XCTAssertEqual(try stage.sent().suffix(2), [.counterNotice([1, 2]), .text("Trois")])
    }

    func testANoticeRefusedForTheConversationSpendsNoOtherCounter() async throws {
        let stage = try Stage(self); defer { stage.close() }
        guard case .scheduled = await stage.schedule("Rendez-vous") else { return XCTFail("Programmé") }
        stage.server.replies = [.status(403, "MESSAGE_REQUEST_PENDING")]
        guard case .failure(let failure) = await stage.send("Un", "message_01J7ABCD00000001") else { return XCTFail("Refusé de même") }
        XCTAssertEqual(failure.code, "MESSAGE_REQUEST_PENDING")
        XCTAssertEqual(try stage.open(), [1, 2], "Le programmé et la déclaration, rien pour l'enveloppe")
        XCTAssertEqual(stage.server.posts, 1)
    }

    /// Une déclaration que le serveur ne prend pas ne retient pas le message plus de trois essais.
    func testAStuckNoticeLetsTheMessagePass() async throws {
        let stage = try Stage(self); defer { stage.close() }
        guard case .scheduled = await stage.schedule("Rendez-vous") else { return XCTFail("Programmé") }
        stage.server.replies = Array(repeating: .status(500, nil), count: 3)
        for _ in 0..<2 {
            guard case .failure = await stage.send("Un", "message_01J7ABCD00000001", retained: true) else { return XCTFail("La file attend") }
        }
        XCTAssertEqual(try stage.open(), [1, 2], "Aucun compteur pour le message qui attend")
        guard case .sent = await stage.send("Un", "message_01J7ABCD00000001", retained: true) else { return XCTFail("Au troisième, il part") }
        XCTAssertEqual(try stage.sent(), [.text("Un")])
        guard case .sent = await stage.send("Deux", "message_01J7ABCD00000002") else { return XCTFail("Envoyé") }
        XCTAssertEqual(try stage.sent(), [.text("Un"), .counterNotice([1, 2]), .text("Deux")], "Déclarée avant le suivant")
    }

    /// Abandonnée sans que l'on sache si elle est parue, une déclaration est à rappeler : trois essais
    /// sans succès, ou sept jours sans réponse.
    func testANoticeOfUnknownFateIsRecalled() async throws {
        for expires in [false, true] {
            let stage = try Stage(self); defer { stage.close() }
            guard case .scheduled = await stage.schedule("Rendez-vous") else { return XCTFail("Programmé") }
            stage.server.replies = expires ? [.acceptedButLost] : Array(repeating: .status(500, nil), count: 3)
            for _ in 0..<(expires ? 1 : 3) { _ = await stage.send("Un", "message_01J7ABCD00000001", retained: true) }
            if expires {
                stage.clock.advance(by: 8 * 24 * 3_600)
                // La suivante est refusée : l'état reste celui de l'abandon.
                stage.server.replies = [.status(403, "MESSAGE_REQUEST_PENDING")]
                _ = await stage.send("Deux", "message_01J7ABCD00000002")
            }
            let kept = try stage.fixture.states.sendCounter(
                conversationId: stage.seeded.conversationId, deviceId: stage.fixture.descriptor.deviceId,
                ownerNamespace: stage.fixture.session.ownerNamespace
            )?.notice
            XCTAssertEqual(kept, .init(counter: 2, epochNumber: 0, counters: nil), "expires=\(expires)")
            XCTAssertEqual(E2EEAutoCounterNotice.listToSend(open: [], epochNumber: 1, accepted: kept, refusal: nil, nowMs: 0), [], "Même par une liste vide")
        }
    }

    /// Même déclaration, acceptée après une attente : elle n'est pas refaite pour la même enveloppe.
    func testANoticeAcceptedAfterAWaitIsNotRepeated() async throws {
        let stage = try Stage(self); defer { stage.close() }
        guard case .scheduled = await stage.schedule("Rendez-vous") else { return XCTFail("Programmé") }
        stage.server.replies = [.acceptedButLost]
        guard case .failure = await stage.send("Un", "message_01J7ABCD00000001", retained: true) else { return XCTFail("Réponse perdue") }
        // Le programmé est paru entre-temps.
        try stage.fixture.states.updateSendCounter(
            conversationId: stage.seeded.conversationId, deviceId: stage.fixture.descriptor.deviceId,
            ownerNamespace: stage.fixture.session.ownerNamespace
        ) { $0.open?.publish([1]) }
        guard case .sent = await stage.send("Un", "message_01J7ABCD00000001", retained: true) else { return XCTFail("Envoyé") }
        XCTAssertEqual(try stage.sent(), [.counterNotice([1]), .text("Un")], "Le compteur en trop attend l'enveloppe suivante")
        guard case .sent = await stage.send("Deux", "message_01J7ABCD00000002") else { return XCTFail("Envoyé") }
        XCTAssertEqual(try stage.sent().suffix(2), [.counterNotice([]), .text("Deux")])
    }

    /// Réponse perdue, puis déclaration relue dans la liste : l'appareil sait qu'il l'a faite, donc il la
    /// corrige. Sinon, le compteur du programmé resterait excusé pour toujours.
    func testANoticeLearnedFromTheListIsCorrectedLater() async throws {
        let stage = try Stage(self); defer { stage.close() }
        guard case .scheduled = await stage.schedule("Rendez-vous") else { return XCTFail("Programmé") }
        stage.server.replies = [.acceptedButLost]
        guard case .failure = await stage.send("Un", "message_01J7ABCD00000001", retained: true) else { return XCTFail("Réponse perdue") }
        stage.server.publishScheduled()
        _ = await stage.refresh()
        XCTAssertEqual(try stage.open(), [])
        XCTAssertTrue(try stage.fixture.states.pendingSends(
            conversationId: stage.seeded.conversationId, ownerNamespace: stage.fixture.session.ownerNamespace
        ).isEmpty, "Plus rien à renvoyer")
        guard case .sent = await stage.send("Un", "message_01J7ABCD00000001", retained: true) else { return XCTFail("Envoyé") }
        XCTAssertEqual(try stage.sent(), [.counterNotice([1]), .counterNotice([]), .text("Un")])
    }

    // MARK: File d'envoi

    func testTwoMessagesNeverLeaveTogether() async throws {
        let stage = try Stage(self); defer { stage.close() }
        stage.server.delay = 0.05
        async let first = stage.send("Un", "message_01J7ABCD00000001")
        async let second = stage.send("Deux", "message_01J7ABCD00000002")
        async let third = stage.send("Trois", "message_01J7ABCD00000003")
        for result in await [first, second, third] { guard case .sent = result else { return XCTFail("Envoyé : \(result)") } }
        XCTAssertEqual(stage.server.mostReserved, 1, "Le suivant attend sans compteur réservé")
        XCTAssertEqual(stage.server.accepted.map(\.envelope.counter), [1, 2, 3], "Aucune déclaration : rien n'est resté ouvert")
    }

    /// Réponse perdue : l'enveloppe repart telle quelle avant la suivante, et le rejeu dit qu'elle est publiée.
    func testALostAnswerIsReplayedBeforeTheNextMessage() async throws {
        let stage = try Stage(self); defer { stage.close() }
        stage.server.replies = [.acceptedButLost]
        guard case .failure = await stage.send("Un", "message_01J7ABCD00000001", retained: true) else { return XCTFail("Réponse perdue") }
        XCTAssertEqual(try stage.open(), [1])
        guard case .sent = await stage.send("Deux", "message_01J7ABCD00000002") else { return XCTFail("Envoyé") }
        XCTAssertEqual(stage.server.posts, 3, "Un, sa répétition, Deux")
        XCTAssertEqual(try stage.sent(), [.text("Un"), .text("Deux")], "Ni doublon ni déclaration")
        XCTAssertEqual(try stage.open(), [])
        guard case .sent = await stage.send("Un", "message_01J7ABCD00000001", retained: true) else { return XCTFail("Son accusé") }
        XCTAssertEqual(stage.server.posts, 3, "Déjà remis : rien ne repart")
    }

    func testDuringAnOutageTheNextMessageWaitsWithoutACounter() async throws {
        let stage = try Stage(self); defer { stage.close() }
        stage.server.replies = Array(repeating: .noAnswer, count: 5)
        _ = await stage.send("Un", "message_01J7ABCD00000001", retained: true)
        for _ in 0..<4 {
            guard case .failure(let failure) = await stage.send("Deux", "message_01J7ABCD00000002", retained: true) else { return XCTFail("Coupure") }
            XCTAssertEqual(E2EEV2PendingSendDisposition(.failure(failure)), .transient, "Il repartira seul")
        }
        XCTAssertEqual(try stage.open(), [1], "Un seul compteur réservé")
        guard case .sent = await stage.send("Deux", "message_01J7ABCD00000002", retained: true) else { return XCTFail("Réseau revenu") }
        XCTAssertEqual(try stage.sent(), [.text("Un"), .text("Deux")], "Dans l'ordre d'écriture")
    }

    func testAMessageTheServerCannotTakeLetsTheOthersPass() async throws {
        let stage = try Stage(self); defer { stage.close() }
        stage.server.replies = Array(repeating: .status(500, nil), count: 3)
        _ = await stage.send("Bloqué", "message_01J7ABCD00000001", retained: true)
        guard case .failure = await stage.send("Suivant", "message_01J7ABCD00000002", retained: true) else { return XCTFail("Deuxième 500") }
        guard case .sent = await stage.send("Suivant", "message_01J7ABCD00000002", retained: true) else { return XCTFail("Après trois 500") }
        XCTAssertEqual(try stage.sent(), [.counterNotice([1]), .text("Suivant")])
        guard case .sent = await stage.send("Bloqué", "message_01J7ABCD00000001", retained: true) else { return XCTFail("Il reste réessayé") }
        XCTAssertEqual(stage.server.accepted.last?.envelope.counter, 1, "La même enveloppe, sous son compteur")
        XCTAssertEqual(try stage.open(), [])
    }

    /// Un transfert ou une réaction en échec est annoncé : il ne part jamais plus tard, à l'insu de son auteur.
    func testAMessageNobodyKeepsIsNeverSentLater() async throws {
        let stage = try Stage(self); defer { stage.close() }
        stage.server.replies = [.noAnswer]
        guard case .failure = await stage.send("Transfert raté", "message_01J7ABCD00000001") else { return XCTFail("Coupure") }
        guard case .sent = await stage.send("Nouvel essai", "message_01J7ABCD00000002") else { return XCTFail("Envoyé") }
        XCTAssertEqual(try stage.sent(), [.counterNotice([1]), .text("Nouvel essai")])
    }

    func testADeletedMessageIsNeverSentLater() async throws {
        let stage = try Stage(self); defer { stage.close() }
        stage.server.replies = [.noAnswer]
        _ = await stage.send("Supprimé", "message_01J7ABCD00000001", retained: true)
        stage.messaging.abandon(clientRequestId: "message_01J7ABCD00000001", conversationId: stage.seeded.conversationId)
        guard case .sent = await stage.send("Suivant", "message_01J7ABCD00000002") else { return XCTFail("Envoyé") }
        XCTAssertEqual(try stage.sent(), [.counterNotice([1]), .text("Suivant")])
    }

    func testRetryAfterHoldsEverySend() async throws {
        let stage = try Stage(self); defer { stage.close() }
        stage.server.replies = [.status(429, "RATE_LIMITED", retryAfter: 30)]
        _ = await stage.send("Un", "message_01J7ABCD00000001", retained: true)
        guard case .failure(let failure) = await stage.send("Deux", "message_01J7ABCD00000002", retained: true) else { return XCTFail("Freiné") }
        XCTAssertEqual(failure.statusCode, 429)
        XCTAssertEqual(stage.server.posts, 1, "Rien ne part avant l'heure dite")
        stage.clock.advance(by: 31)
        guard case .sent = await stage.send("Deux", "message_01J7ABCD00000002", retained: true) else { return XCTFail("Reprise") }
        XCTAssertEqual(try stage.sent(), [.text("Un"), .text("Deux")])
    }

    /// Enveloppes laissées par une version d'avant : leurs compteurs se déclarent, mais rien ne repart seul.
    func testEnvelopesOfAnOlderVersionAreDeclaredNotResent() async throws {
        let stage = try Stage(self); defer { stage.close() }
        stage.server.replies = [.noAnswer]
        _ = await stage.send("D'une version d'avant", "message_01J7ABCD00000001", retained: true)
        let vault = stage.fixture.vault
        for key in try vault.keys(withPrefix: "") where key.hasSuffix(":counter") || key.contains(":send:") {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(try vault.string(for: key)).utf8)) as? [String: Any])
            for field in ["open", "notice", "noticeRefusal", "attempts", "declared"] { object[field] = nil }
            try vault.set(String(decoding: JSONSerialization.data(withJSONObject: object), as: UTF8.self), for: key, accessibility: .afterFirstUnlock)
        }
        guard case .sent = await stage.send("Nouvelle version", "message_01J7ABCD00000002") else { return XCTFail("Envoyé") }
        XCTAssertEqual(try stage.sent(), [.counterNotice([1]), .text("Nouvelle version")])
        guard case .sent = await stage.send("", "message_01J7ABCD00000001", retained: true) else { return XCTFail("Son auteur le renvoie") }
        XCTAssertEqual(try stage.sent().last, .text("D'une version d'avant"))
    }

    // MARK: Lecture

    func testADeclaredGapIsNotReported() async throws {
        let stage = try Stage(self); defer { stage.close() }
        stage.server.add(try stage.message(counter: 1, .text("Un")))
        stage.server.add(try stage.message(counter: 3, .counterNotice([2])))
        stage.server.add(try stage.message(counter: 4, .text("Deux")))
        let first = try await stage.refreshed()
        XCTAssertEqual(first.missingByDevice, [:])
        XCTAssertEqual(first.snapshot.messages.map(\.text), ["Un", "Deux"], "Une déclaration ne fait pas de ligne")
        XCTAssertTrue(first.unsupported.isEmpty)
        stage.server.add(try stage.message(counter: 6, .text("Trois")))
        let second = try await stage.refreshed()
        XCTAssertEqual(second.missingByDevice, [stage.phone.device.deviceId: 1], "Le 5 manque vraiment")
    }

    /// Reçue par une version d'avant comme « contenu inconnu », la déclaration se relit une fois, sans
    /// bouger le curseur.
    func testAnOlderLedgerIsRereadOnce() async throws {
        let stage = try Stage(self); defer { stage.close() }
        stage.server.add(try stage.message(counter: 1, .text("Un")))
        stage.server.add(try stage.message(counter: 3, .counterNotice([2])))
        _ = try await stage.refreshed()
        try stage.forgetInLedger(["notices", "gapsReread"])
        let reread = try await stage.refreshed()
        XCTAssertEqual(reread.missingByDevice, [:])
        XCTAssertEqual(reread.snapshot.cursor, 2)
        XCTAssertEqual(stage.server.listAfters, ["0", "2", "0"])
        _ = try await stage.refreshed()
        XCTAssertEqual(stage.server.listAfters.last, "2", "Une seule relecture")
    }

    /// Coffre illisible pendant la relecture : elle n'a rien lu, elle se refera.
    func testARereadThatReadNothingIsDoneAgain() async throws {
        let stage = try Stage(self); defer { stage.close() }
        stage.server.add(try stage.message(counter: 1, .text("Un")))
        stage.server.add(try stage.message(counter: 3, .counterNotice([2])))
        _ = try await stage.refreshed()
        try stage.forgetInLedger(["notices", "gapsReread"])
        let namespace = stage.fixture.session.ownerNamespace, conversationId = stage.seeded.conversationId
        let genesis = try XCTUnwrap(stage.fixture.vault.keys(withPrefix: E2EEV2ConversationStateStore.prefix(ownerNamespace: namespace))
            .first { $0.hasSuffix(":accepted") })
        let accepted = try XCTUnwrap(stage.fixture.vault.string(for: genesis))
        stage.server.onList = { after in
            // La relecture part de zéro : l'état devient illisible à ce moment-là, et revient ensuite.
            if after == "0" { try? stage.fixture.vault.set("illisible", for: genesis, accessibility: .afterFirstUnlock) }
        }
        let failed = try await stage.refreshed()
        XCTAssertEqual(failed.missingByDevice, [stage.phone.device.deviceId: 1])
        stage.server.onList = nil
        try stage.fixture.vault.set(accepted, for: genesis, accessibility: .afterFirstUnlock)
        stage.clock.advance(by: 16 * 60)
        let reread = try await stage.refreshed()
        XCTAssertEqual(reread.missingByDevice, [:], conversationId)
    }

    // MARK: Retour dans un groupe (MSB-25)

    func testMessagesOfAnAbsenceAreNotMissing() async throws {
        let stage = try readmitted(epochThreeState: .duringTheAbsence); defer { stage.close() }
        let first = try await stage.refreshed()
        XCTAssertEqual(first.missingByDevice, [:], "Ils n'étaient pas pour ce compte")
        XCTAssertEqual(stage.server.manifestReads, ["3", "2"])
        _ = try await stage.refreshed()
        XCTAssertEqual(stage.server.manifestReads, ["3", "2"], "Lu une fois par époque sautée")
    }

    func testAKeyWithheldFromAMemberStaysReported() async throws {
        let stage = try readmitted(epochThreeState: .whileMember); defer { stage.close() }
        let messages = try await stage.refreshed()
        XCTAssertEqual(messages.missingByDevice, [stage.phone.device.deviceId: 2], "Membre à cette époque : le trou reste")
    }

    func testAnUnprovenAbsenceStaysReported() async throws {
        let stage = try readmitted(epochThreeState: .manifestMissing); defer { stage.close() }
        let messages = try await stage.refreshed()
        XCTAssertEqual(messages.missingByDevice, [stage.phone.device.deviceId: 2])
        XCTAssertEqual(stage.server.manifestReads, ["3"])
        _ = try await stage.refreshed()
        XCTAssertEqual(stage.server.manifestReads, ["3"], "Pas à chaque relève")
        stage.clock.advance(by: 16 * 60)
        _ = try await stage.refreshed()
        XCTAssertEqual(stage.server.manifestReads, ["3", "3"], "Une lecture sans conclusion se retente")
    }

    /// Remis dans le groupe avant que la clé tourne, et sans pouvoir la faire tourner : les messages de
    /// l'absence sont passés pendant l'attente. Leurs compteurs se jugent une fois la nouvelle clé reçue.
    func testCountersPassedWhileWaitingForTheKeyAreJudgedLater() async throws {
        let (stage, receiveKey) = try readmission(epochThreeState: .duringTheAbsence); defer { stage.close() }
        stage.server.withholdsKey = true
        for _ in 0..<2 {
            let waiting = try await stage.refreshed()
            XCTAssertTrue(waiting.waitingForEpoch)
            XCTAssertEqual(waiting.snapshot.cursor, 4, "Ils ne se liront jamais : la relève les dépasse")
            XCTAssertEqual(waiting.missingByDevice, [:])
        }
        stage.server.withholdsKey = false
        try receiveKey(4)
        let after = try await stage.refreshed()
        XCTAssertEqual(after.snapshot.messages.count, 3, "Deux d'avant, un d'après")
        XCTAssertEqual(after.missingByDevice, [:], "Ils n'étaient pas pour ce compte")
        XCTAssertEqual(stage.server.manifestReads, ["3", "2"])
        XCTAssertEqual(stage.server.listAfters.suffix(2), ["4", "2"], "Relue à partir du premier message passé")
    }

    /// Le manifeste servi prouve l'absence, mais pas pour la clé de ces enveloppes : le numéro d'époque
    /// ne suffit pas, l'avis sort.
    func testAProofOnlyHoldsForItsOwnKey() async throws {
        let stage = try readmitted(epochThreeState: .manifestOfAnotherKey); defer { stage.close() }
        for _ in 0..<2 {
            let messages = try await stage.refreshed()
            XCTAssertEqual(messages.missingByDevice, [stage.phone.device.deviceId: 2])
        }
        XCTAssertEqual(stage.server.manifestReads, ["3"], "Le manifeste a tranché : il ne se relit pas")
    }

    /// Même attente, avec un expéditeur dont rien n'avait été lu : aucun trou ne le dit, et la relecture
    /// se fait quand même, avec la clé arrivée entre-temps.
    func testMessagesPassedWhileWaitingAreRereadWithoutAnyGap() async throws {
        let (stage, receiveKey) = try readmission(epochThreeState: .duringTheAbsence, saidBefore: false); defer { stage.close() }
        stage.server.withholdsKey = true
        let waiting = try await stage.refreshed()
        XCTAssertEqual(waiting.snapshot.cursor, 2)
        stage.server.withholdsKey = false
        try receiveKey(4)
        let after = try await stage.refreshed()
        XCTAssertEqual(after.snapshot.messages.count, 1)
        XCTAssertEqual(after.missingByDevice, [:])
        XCTAssertEqual(stage.server.listAfters, ["0", "2", "0"])
        _ = try await stage.refreshed()
        XCTAssertEqual(stage.server.listAfters.last, "3", "Une seule relecture")
    }

    /// La clé de ces messages était bien pour ce compte, et n'arrive qu'après : ils s'affichent.
    func testMessagesPassedWhileWaitingOpenOnceTheirKeyArrives() async throws {
        let (stage, receiveKey) = try readmission(epochThreeState: .whileMember); defer { stage.close() }
        stage.server.withholdsKey = true
        _ = try await stage.refreshed()
        stage.server.withholdsKey = false
        try receiveKey(3)
        let after = try await stage.refreshed()
        XCTAssertEqual(after.snapshot.messages.count, 5, "Dès cette relève")
        XCTAssertEqual(after.missingByDevice, [:])
        XCTAssertEqual(stage.server.manifestReads, [])
    }

    private enum EpochThree { case duringTheAbsence, whileMember, manifestMissing, manifestOfAnotherKey }

    private func readmitted(epochThreeState: EpochThree) throws -> Stage {
        let (stage, receiveKey) = try readmission(epochThreeState: epochThreeState)
        try receiveKey(4)
        return stage
    }

    /// Groupe dont Bruno retire ce compte, puis l'y remet : époque 1 avant, 2 et 3 pendant, 4 après
    /// `receiveKey`, avec le premier message qu'elle porte.
    private func readmission(
        epochThreeState: EpochThree, saidBefore: Bool = true
    ) throws -> (stage: Stage, receiveKey: (Int) throws -> Void) {
        let stage = try Stage(self, group: [bruno, carol], marked: false)
        let fixture = stage.fixture, conversationId = stage.seeded.conversationId, namespace = fixture.session.ownerNamespace
        var chain = try fixture.states.membershipChain(conversationId: conversationId, ownerNamespace: namespace)
        let genesis = chain.count
        func change(_ action: String, target: String, byBruno: Bool) throws {
            let canonical = E2EEV2MembershipChange(
                conversationId: conversationId, changeNumber: chain.count + 1, action: action, targetUserId: target,
                actorUserId: byBruno ? bruno : fixture.user, actorDeviceId: byBruno ? stage.phone.device.deviceId : fixture.descriptor.deviceId,
                previousChangeDigest: E2EEV2MembershipChange.digest(of: try XCTUnwrap(chain.last).canonical), createdAtMs: stage.startMs
            ).canonical
            chain.append(byBruno
                ? try E2EEV2SignedString.sign(canonical, with: stage.phone.signing)
                : .init(canonical: canonical, signatureB64: try fixture.signer()(Data(canonical.utf8)).base64EncodedString()))
        }
        try change("ROLE_ADMIN", target: bruno, byBruno: false)
        try change("REMOVE", target: fixture.user, byBruno: true)
        try change("ADD", target: fixture.user, byBruno: true)
        try fixture.states.appendMembership(Array(chain.dropFirst(genesis)), conversationId: conversationId, ownerNamespace: namespace)
        stage.server.chain = chain

        let changeCount = chain.count
        let receiveKey = { (epoch: Int) in
            let key = Data(repeating: UInt8(epoch), count: 32), epochId = "epoch_seeded_00000000000\(epoch)"
            XCTAssertTrue(try fixture.keys.put(
                recordInput: .init(conversationId: conversationId, epochId: epochId, epochNumber: epoch,
                                   keyCommitmentB64: try E2EEV2EpochCrypto.keyCommitment(key)),
                epochKey: key, ownerNamespace: namespace, expectedSession: fixture.session
            ))
            let current = stage.seeded.current
            try fixture.states.recordCurrentEpoch(
                .init(conversationId: conversationId, epochNumber: epoch, membershipChangeNumber: changeCount, memberIds: current.memberIds,
                      recipientsDigest: current.recipientsDigest, excludesWeb: false, createdAtMs: stage.startMs, acceptedAtMs: stage.startMs,
                      epochId: epochId, keyCommitmentB64: try E2EEV2EpochCrypto.keyCommitment(key)),
                ownerNamespace: namespace
            )
            stage.server.add(try stage.message(counter: 5, .text("Après"), epoch: (epoch, key)))
        }
        // Pendant l'absence, deux époques ; ailleurs, une seule sautée.
        let skipped = epochThreeState == .duringTheAbsence ? [2, 3] : [3]
        for epoch in skipped where epochThreeState != .manifestMissing {
            // Pendant l'absence : l'état du retrait. Sinon, celui d'avant, où ce compte est membre mais son appareil omis.
            let number = epochThreeState == .whileMember ? genesis + 1 : genesis + 2
            let lines = [stage.phone, stage.carolPhone].map {
                E2EEV2EpochManifest.recipient(userId: $0.device.userId, deviceId: $0.device.deviceId, platform: $0.device.platform, fingerprint: $0.device.fingerprint)
            }.sorted()
            let manifest = E2EEV2EpochManifest.make(
                conversationId: conversationId, epochNumber: epoch, creatorUserId: bruno, creatorDeviceId: stage.phone.device.deviceId,
                keyCommitmentB64: try E2EEV2EpochCrypto.keyCommitment(
                    Data(repeating: UInt8(epoch + (epochThreeState == .manifestOfAnotherKey ? 100 : 0)), count: 32)
                ), recipients: lines, excludesWeb: false,
                membershipChangeNumber: number, membershipDigest: E2EEV2MembershipChange.digest(of: chain[number - 1].canonical),
                createdAtMs: stage.startMs
            )
            let signed = try E2EEV2SignedString.sign(manifest.canonical, with: stage.phone.signing)
            stage.server.manifests[String(epoch)] = E2EEV2CanonicalJSON.encode(.object([
                "epochNumber": .string(String(epoch)), "manifest": E2EEV2EpochManifest.json(signed, recipients: lines),
            ]))
        }
        for counter in saidBefore ? [1, 2] : [] { stage.server.add(try stage.message(counter: counter, .text("Avant \(counter)"))) }
        for (counter, epoch) in [(3, skipped[0]), (4, 3)] {
            stage.server.add(try stage.message(counter: counter, .text("Pendant"), epoch: (epoch, Data(repeating: UInt8(epoch), count: 32))))
        }
        return (stage, receiveKey)
    }

    // MARK: Aides

    /// Horloge réglable, au départ sur l'heure réelle.
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var offset: TimeInterval = 0
        var now: Date { Date().addingTimeInterval(lock.withLock { offset }) }
        func advance(by seconds: TimeInterval) { lock.withLock { offset += seconds } }
    }

    /// Une conversation à deux sous une époque marquée (ou un groupe), sa messagerie et son faux serveur.
    private final class Stage: @unchecked Sendable {
        let fixture: E2EEV2AccountFixture
        let phone: E2EEV2TestRemote
        let carolPhone: E2EEV2TestRemote
        let devices: E2EEV2CertifiedDeviceSet
        let seeded: E2EEV2SeededConversation
        let server: CounterServer
        let clock = Clock()
        let messaging: E2EEV2ConversationMessagingV2
        let startMs = Int64(Date().timeIntervalSince1970 * 1_000)
        private let isGroup: Bool
        private let ledgerDirectory: URL

        init(_ test: E2EEAutoCounterNoticeMessagingTests, group: [String]? = nil, marked: Bool = true) throws {
            fixture = try E2EEV2AccountFixture()
            phone = E2EEV2TestRemote(user: test.bruno, device: "device_bruno_android_01J7ABCD")
            carolPhone = E2EEV2TestRemote(user: test.carol, device: "device_carol_android_01J7ABCD")
            devices = fixture.deviceSet(adding: group == nil ? [phone.device] : [phone.device, carolPhone.device])
            isGroup = group != nil
            if let group {
                seeded = try fixture.seedGroup(with: group, devices: devices)
            } else {
                seeded = try fixture.seedConversation(with: test.bruno, devices: devices, marked: marked)
            }
            server = try CounterServer(fixture, seeded: seeded)
            // Le faux réseau répond une requête à la fois : les envois simultanés se voient aux compteurs réservés.
            let (states, conversationId, deviceId) = (fixture.states, seeded.conversationId, fixture.descriptor.deviceId)
            let ownerNamespace = fixture.session.ownerNamespace
            server.reserved = {
                (try? states.sendCounter(conversationId: conversationId, deviceId: deviceId, ownerNamespace: ownerNamespace))?
                    .open?.counters.count ?? 0
            }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("counters-" + UUID().uuidString, isDirectory: true)
            test.directories.append(directory)
            ledgerDirectory = directory.appendingPathComponent("ledger")
            messaging = E2EEV2ConversationMessagingV2(
                api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
                ledgerStore: try E2EEV2MessageLedgerStore(baseDirectory: ledgerDirectory),
                messageStore: E2EEV2MessageStoreV2(rootURL: directory.appendingPathComponent("messages"), keyStore: InMemoryTokenStore()),
                expectedSession: fixture.session, now: { [clock] in clock.now }
            )
            MockURLProtocol.requestHandler = server.handle
        }

        func close() { fixture.close() }

        func send(_ text: String, _ clientRequestId: String, retained: Bool = false) async -> E2EEV2MessageSendResultV2 {
            await messaging.send(
                .init(body: .text(text), replyToRef: nil, mentions: [], ttlSeconds: 0), clientRequestId: clientRequestId,
                conversationId: seeded.conversationId, isGroup: isGroup, devices: devices,
                expectedOwnerScopeId: fixture.session.ownerScopeId, retained: retained
            )
        }

        func importLegacy(_ number: Int) async -> E2EEV2MessageSendResultV2 {
            let body = E2EEV2HistoryImportBody(
                sourceB64: Data("source \(number)".utf8).base64EncodedString(), sourceHash: String(repeating: "a", count: 64), attachments: []
            )
            return await messaging.send(
                .init(body: .historyImport(body), replyToRef: nil, mentions: [], ttlSeconds: 0),
                clientRequestId: "history:message_\(number):0123456789abcdef", conversationId: seeded.conversationId, isGroup: isGroup,
                devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId, retained: true
            )
        }

        func declareAfterImport() async -> E2EEV2MessageSendResultV2? {
            await messaging.declareAfterImport(
                conversationId: seeded.conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
            )
        }

        func schedule(
            _ text: String, _ clientRequestId: String = UUID().uuidString, replacing scheduledId: String? = nil
        ) async -> E2EEV2ScheduleResultV2 {
            await messaging.schedule(
                .init(body: .text(text), replyToRef: nil, mentions: [], ttlSeconds: 0), clientRequestId: clientRequestId,
                sendAt: Date().addingTimeInterval(3_600), scheduledId: scheduledId, conversationId: seeded.conversationId, isGroup: isGroup,
                devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
            )
        }

        func refresh() async -> E2EEV2RefreshResultV2 {
            await messaging.refresh(
                conversationId: seeded.conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
            )
        }

        func refreshed() async throws -> E2EEV2MessagesV2 {
            let result = await refresh()
            guard case .refreshed(let messages) = result else {
                XCTFail("Relève : \(result)")
                throw E2EEV2MessageV2Error.invalidEnvelope
            }
            return messages
        }

        /// Compteurs que cet appareil ne sait pas publiés.
        func open() throws -> [Int] {
            try fixture.states.sendCounter(
                conversationId: seeded.conversationId, deviceId: fixture.descriptor.deviceId, ownerNamespace: fixture.session.ownerNamespace
            )?.open?.counters ?? []
        }

        /// Ce que le serveur a accepté, dans l'ordre, ouvert comme par un membre.
        func sent() throws -> [E2EEV2ContentPayloadV2.Body] {
            try server.accepted.map {
                let context = $0.context(conversationId: seeded.conversationId, senderDeviceId: fixture.descriptor.deviceId)
                return try E2EEV2MessageCryptoV2.decrypt(envelope: $0.envelope, epochKey: seeded.epochKey, context: context).payload.body
            }
        }

        /// Une enveloppe du téléphone de Bruno.
        func message(counter: Int, _ body: E2EEV2ContentPayloadV2.Body, epoch: (Int, Data)? = nil) throws -> CounterServer.Item {
            let (number, key) = epoch ?? (1, seeded.epochKey)
            let payload = try E2EEV2ContentPayloadV2(sentAtMs: startMs, counter: Int64(counter), replyToRef: nil, mentions: [], body: body).encoded()
            let signed = try E2EEV2MessageComposerV2.compose(
                payload: payload, conversationId: seeded.conversationId, clientRequestId: "message_bruno_0000_\(counter)", ttlSeconds: 0,
                epoch: E2EEV2StoredEpochKey(
                    conversationId: seeded.conversationId, epochId: "epoch_seeded_00000000000\(number)", epochNumber: number,
                    keyCommitmentB64: try E2EEV2EpochCrypto.keyCommitment(key), epochKey: key
                ),
                device: E2EEV2DeviceDescriptor(
                    deviceId: phone.device.deviceId, platform: phone.device.platform, label: nil,
                    publicIdentityKeyB64: phone.device.identityKeyB64, publicSigningKeyB64: phone.device.signingKeyB64,
                    identityKeyAlgorithm: "P256_ECDH", signingKeyAlgorithm: "P256_ECDSA_SHA256", keyVersion: 1
                ),
                fk: E2EEV2MessageComposerV2.randomBytes(32), nonce: E2EEV2MessageComposerV2.randomBytes(12),
                sign: { try E2EEV2LowS.sign($0, with: phone.signing) }
            )
            return .init(senderUserId: phone.device.userId, senderDeviceId: phone.device.deviceId, signed: signed)
        }

        /// Le registre tel qu'une version d'avant l'aurait laissé.
        func forgetInLedger(_ fields: [String]) throws {
            for path in try FileManager.default.subpathsOfDirectory(atPath: ledgerDirectory.path) where path.hasSuffix(".json") {
                let url = ledgerDirectory.appendingPathComponent(path)
                var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
                for field in fields { object[field] = nil }
                try JSONSerialization.data(withJSONObject: object).write(to: url)
            }
        }
    }

    /// Faux serveur des routes de messages : rejeu à l'octet, conflit d'identité, programmés, pannes choisies.
    private final class CounterServer: @unchecked Sendable {
        struct Item {
            let senderUserId: String
            let senderDeviceId: String
            let signed: E2EEV2SignedMessageEnvelopeV2
        }

        enum Reply {
            case acceptedButLost, noAnswer
            case status(Int, String?, retryAfter: Int? = nil)
        }

        private let lock = NSLock()
        private let own: (user: String, device: String)
        private let current: Data
        private var items: [Item] = []
        private var ownAccepted: [E2EEV2SignedMessageEnvelopeV2] = []
        private var scheduled: [E2EEV2SignedMessageEnvelopeV2] = []
        /// Compteurs ouverts chez l'appareil, au plus, au moment de répondre à un envoi.
        private(set) var mostReserved = 0
        var reserved: () -> Int = { 0 }
        private(set) var posts = 0
        private(set) var listAfters: [String] = []
        private(set) var manifestReads: [String] = []
        var chain: [E2EEV2SignedString]
        var manifests: [String: Data] = [:]
        /// Réponses des prochains envois ; vide : acceptés.
        var replies: [Reply] = []
        var delay: TimeInterval = 0
        /// Ce compte est membre, mais pas destinataire de l'époque courante, et n'en crée pas non plus.
        var withholdsKey = false
        /// Appelé avant de servir une page de la liste.
        var onList: ((String) -> Void)?

        init(_ fixture: E2EEV2AccountFixture, seeded: E2EEV2SeededConversation) throws {
            own = (fixture.user, fixture.descriptor.deviceId)
            current = seeded.servedCurrent
            chain = try fixture.states.membershipChain(conversationId: seeded.conversationId, ownerNamespace: fixture.session.ownerNamespace)
        }

        var accepted: [E2EEV2SignedMessageEnvelopeV2] { lock.withLock { ownAccepted } }
        func add(_ item: Item) { lock.withLock { items.append(item) } }

        /// L'échéance des programmés est passée.
        func publishScheduled() {
            lock.withLock {
                items += scheduled.map { Item(senderUserId: own.user, senderDeviceId: own.device, signed: $0) }
                scheduled = []
            }
        }

        func handle(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
            if let ack = E2EEV2AccountFixture.ackResponse(request) { return ack }
            let path = request.url?.path ?? ""
            let after = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "after" }?.value ?? "0"
            let post = request.httpMethod == "POST"
            if path.hasSuffix("/messages"), post { return try accept(request) }
            lock.lock(); defer { lock.unlock() }
            if path.contains("/scheduled"), post || request.httpMethod == "PUT" {
                // Une modification remplace le corps gardé.
                if !post { scheduled.removeLast() }
                let body = try E2EEV2CanonicalJSON.parseStrict(E2EEV2AccountFixture.rawBody(request)).objectValue
                scheduled.append(try XCTUnwrap(body?["e2eeMessage"].flatMap { E2EEV2SignedMessageEnvelopeV2.parse($0) }))
                return respond(request, .object([
                    "scheduledId": .string("scheduled_\(scheduled.count)"), "status": .string("SCHEDULED"),
                    "sendAt": body?["sendAt"] ?? .null,
                ]), status: post ? 201 : 200)
            }
            if path.hasSuffix("/membership") {
                let page = chain.dropFirst(Int(after) ?? 0).map(E2EEV2MembershipChange.json)
                return respond(request, .object(["changes": .array(Array(page)), "hasMore": .bool(false)]))
            }
            if withholdsKey, !path.hasSuffix("/messages") {
                let isCurrent = path.hasSuffix("/epochs/current")
                let body = Data(#"{"code":"\#(isCurrent ? "E2EE_EPOCH_ENVELOPE_NOT_FOUND" : "UNAVAILABLE")"}"#.utf8)
                return E2EEV2AccountFixture.response(request, body, status: isCurrent ? 404 : 503)
            }
            if path.hasSuffix("/epochs/current") { return E2EEV2AccountFixture.response(request, current) }
            if path.hasSuffix("/manifest") {
                let number = String(path.split(separator: "/").dropLast().last ?? "")
                manifestReads.append(number)
                return E2EEV2AccountFixture.response(request, manifests[number] ?? Data("{}".utf8), status: manifests[number] == nil ? 404 : 200)
            }
            if path.hasSuffix("/messages") {
                listAfters.append(after)
                onList?(after)
                let start = Int(after) ?? 0
                let messages: [E2EEV2JSON] = items.enumerated().dropFirst(start).map { index, item in
                    .object([
                        "envelopeId": .string("envelope_fake_0000000\(index + 1)"), "sequence": .string(String(index + 1)),
                        "senderUserId": .string(item.senderUserId), "senderDeviceId": .string(item.senderDeviceId),
                        "envelope": item.signed.json, "serverTagB64": .string(Data(repeating: 9, count: 32).base64EncodedString()),
                        "serverTimeMs": .string(String(Int64(Date().timeIntervalSince1970 * 1_000))), "keyId": .string("server_tag_key_01J7ABCD"),
                    ])
                }
                return respond(request, .object(["messages": .array(messages), "hasMore": .bool(false)]))
            }
            XCTFail("Route inattendue : \(request.httpMethod ?? "") \(path)")
            return E2EEV2AccountFixture.response(request, Data("{}".utf8), status: 404)
        }

        private func accept(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
            let reply: Reply? = lock.withLock {
                posts += 1
                return replies.isEmpty ? nil : replies.removeFirst()
            }
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            let open = reserved()
            lock.lock(); defer { lock.unlock() }
            mostReserved = max(mostReserved, open)
            switch reply {
            case .noAnswer?: throw URLError(.networkConnectionLost)
            case .status(let status, let code, let retryAfter)?:
                let body = try JSONSerialization.data(withJSONObject: code.map { ["code": $0, "error": $0] } ?? [:])
                var headers = ["Content-Type": "application/json"]
                if let retryAfter { headers["Retry-After"] = String(retryAfter) }
                return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!, body)
            case .acceptedButLost?, nil: break
            }
            let signed = try XCTUnwrap(E2EEV2SignedMessageEnvelopeV2.parse(E2EEV2AccountFixture.rawBody(request)))
            let known = ownAccepted.first { $0.envelope.clientRequestId == signed.envelope.clientRequestId }
            if let known, known != signed {
                return E2EEV2AccountFixture.response(request, Data(#"{"code":"E2EE_MESSAGE_CONFLICT"}"#.utf8), status: 409)
            }
            if known == nil {
                ownAccepted.append(signed)
                items.append(Item(senderUserId: own.user, senderDeviceId: own.device, signed: signed))
            }
            if case .acceptedButLost? = reply { throw URLError(.networkConnectionLost) }
            return respond(request, .object([
                "envelopeId": .string("envelope_fake_0000000\(items.count)"), "clientRequestId": .string(signed.envelope.clientRequestId),
                "serverTagB64": .string(Data(repeating: 9, count: 32).base64EncodedString()),
                "serverTimeMs": .string(String(Int64(Date().timeIntervalSince1970 * 1_000))), "keyId": .string("server_tag_key_01J7ABCD"),
            ]), status: known == nil ? 201 : 200)
        }

        private func respond(_ request: URLRequest, _ value: E2EEV2JSON, status: Int = 200) -> (HTTPURLResponse, Data) {
            E2EEV2AccountFixture.response(request, E2EEV2CanonicalJSON.encode(value), status: status)
        }
    }
}
