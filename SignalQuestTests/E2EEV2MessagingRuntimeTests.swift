import XCTest
@testable import SignalQuest

/// Coordinateur de la messagerie v2 (branchement, plan 3 IOS-A3) : verrous,
/// comptes demandés à l'annuaire, relecture unique sur `E2EE_DEVICE_LIST_STALE`.
final class E2EEV2MessagingRuntimeTests: XCTestCase {
    private let bruno = "user_bruno_01J7ABCD2345"

    private final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]
        func add(_ user: String) { lock.lock(); counts[user, default: 0] += 1; lock.unlock() }
        func count(_ user: String) -> Int { lock.lock(); defer { lock.unlock() }; return counts[user] ?? 0 }
    }

    private func runtime(
        _ fixture: E2EEV2AccountFixture, reads: Reads, ignoresGates: Bool, directoryIsDown: Bool = false
    ) throws -> E2EEV2MessagingRuntime {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("runtime-\(UUID().uuidString)", isDirectory: true)
        let namespace = fixture.session.ownerNamespace
        return E2EEV2MessagingRuntime(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            messageStores: {
                (E2EEV2MessageStoreV2(rootURL: root.appendingPathComponent("store"), keyStore: InMemoryTokenStore()),
                 try E2EEV2MessageLedgerStore(baseDirectory: root.appendingPathComponent("ledger")))
            },
            notificationContext: { nil },
            directory: { session in
                E2EEV2DeviceDirectoryCache(
                    session: session,
                    directory: E2EEV2TrustDirectory(ownerNamespace: namespace, pins: E2EEV2TrustPinStore(tokenStore: InMemoryTokenStore())) { user, _ in
                        reads.add(user)
                        if directoryIsDown { throw URLError(.notConnectedToInternet) }
                        throw E2EEV2TrustDirectory.IdentityNotFound()
                    }
                )
            },
            ignoresGates: ignoresGates
        )
    }

    /// Départ accepté : clés d'époque, brouillon et envois en attente du fil quitté
    /// s'effacent de l'appareil ; ceux d'un autre fil restent.
    func testLeavingForgetsTheLocalCopyOfThatConversationOnly() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let open = try runtime(fixture, reads: Reads(), ignoresGates: true)
        let seeded = try fixture.seedConversation(with: bruno, devices: fixture.deviceSet(adding: []))
        let namespace = fixture.session.ownerNamespace
        let scope = fixture.session.ownerScopeId
        XCTAssertNotNil(try fixture.keys.load(conversationId: seeded.conversationId, ownerNamespace: namespace))

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("drafts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = MessageDraftStore(rootURL: root, keyStore: InMemoryTokenStore())
        let other = "conversation_runtime_other1"
        for id in [seeded.conversationId, other] {
            try await drafts.save("brouillon", conversationId: id, ownerScopeId: scope)
            try await drafts.stageV2Send(.init(
                clientRequestId: "req-\(id)", conversationId: id, isGroup: true, participantIds: [bruno],
                text: "en attente", replyToRef: nil, ttlSeconds: 0, createdAtMs: 1
            ), ownerScopeId: scope)
        }

        await open.forgetLeftConversation(seeded.conversationId, drafts: drafts)

        XCTAssertNil(try fixture.keys.load(conversationId: seeded.conversationId, ownerNamespace: namespace))
        let left = await drafts.text(conversationId: seeded.conversationId, ownerScopeId: scope)
        XCTAssertNil(left)
        let leftSends = await drafts.pendingV2Sends(ownerScopeId: scope, conversationId: seeded.conversationId)
        XCTAssertTrue(leftSends.isEmpty)
        let kept = await drafts.text(conversationId: other, ownerScopeId: scope)
        XCTAssertEqual(kept, "brouillon")
        let keptSends = await drafts.pendingV2Sends(ownerScopeId: scope, conversationId: other)
        XCTAssertEqual(keptSends.map(\.clientRequestId), ["req-\(other)"])
    }

    /// Annuaire coupé au milieu d'un envoi : une réaction annoncée en échec ne garde pas d'enveloppe à
    /// renvoyer plus tard ; un texte de la file durable garde la sienne (E2EE-AUTO §7.9).
    func testAnInterruptedSendKeepsItsEnvelopeOnlyForAQueue() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let open = try runtime(fixture, reads: Reads(), ignoresGates: true, directoryIsDown: true)
        let seeded = try fixture.seedConversation(with: bruno, devices: fixture.deviceSet(adding: []))
        let namespace = fixture.session.ownerNamespace
        for (id, retained) in [("message_reaction_0001", false), ("message_queued_00001", true)] {
            try fixture.states.savePendingSend(.init(
                conversationId: seeded.conversationId, clientRequestId: id, deviceId: fixture.descriptor.deviceId, counter: 1,
                ttlSeconds: 0, payloadB64: "", fkB64: "", epochNumber: 1, createdAtMs: 1, wire: ""
            ), ownerNamespace: namespace)
            guard case .failure = await open.send(
                .init(body: .text("Salut"), replyToRef: nil, mentions: [], ttlSeconds: 0), clientRequestId: id,
                conversationId: seeded.conversationId, isGroup: false, participantIds: [bruno], retained: retained
            ) else { return XCTFail("Annuaire coupé") }
            let kept = try fixture.states.pendingSend(conversationId: seeded.conversationId, clientRequestId: id, ownerNamespace: namespace)
            XCTAssertEqual(kept != nil, retained, id)
        }
    }

    func testNothingRunsWhileTheGatesAreClosed() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let reads = Reads()
        let closed = try runtime(fixture, reads: reads, ignoresGates: false)
        MockURLProtocol.requestHandler = { request in
            XCTFail("Aucune requête verrou fermé : \(request.url?.path ?? "")")
            return E2EEV2AccountFixture.response(request, Data("{}".utf8), status: 500)
        }
        guard case .failure(let failure) = await closed.refresh(conversationId: "conversation_runtime_00001", isGroup: false, participantIds: [bruno])
        else { return XCTFail("Verrou fermé") }
        XCTAssertEqual(failure.kind, .activationBlocked)
        guard case .failure(let creation) = await closed.create(participantIds: [bruno], isGroup: false, title: nil, excludesWeb: false)
        else { return XCTFail("Verrou fermé") }
        XCTAssertEqual(creation.kind, .activationBlocked)
        guard case .failure(let rotation) = await closed.rotate(conversationId: "conversation_runtime_00001")
        else { return XCTFail("Verrou fermé") }
        XCTAssertEqual(rotation.kind, .activationBlocked)
        XCTAssertEqual(reads.count(bruno), 0)
    }

    /// Les comptes demandés couvrent les membres et les auteurs de la chaîne ;
    /// une liste périmée relit les comptes nommés, puis recommence une fois.
    func testAStaleDeviceListRereadsTheNamedAccountsOnce() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let reads = Reads()
        let open = try runtime(fixture, reads: reads, ignoresGates: true)
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let seeded = try fixture.seedConversation(with: bruno, devices: fixture.deviceSet(adding: [phone.device]))
        let parts = try XCTUnwrap(open.current())
        XCTAssertEqual(Set(open.accounts(conversationId: seeded.conversationId, participantIds: [], parts: parts)), [fixture.user, bruno],
                       "Les auteurs de la chaîne gardée sont relus")

        var calls = 0
        let result = try await open.withDevices(
            conversationId: seeded.conversationId, participantIds: [bruno], parts: parts,
            staleUserIds: { (stale: Bool) in stale ? [self.bruno] : nil }
        ) { devices -> Bool in
            calls += 1
            XCTAssertEqual(devices.refusals[self.bruno], .notFound)
            return true
        }
        XCTAssertTrue(result, "Le second résultat est rendu, même encore périmé : jamais de boucle")
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(reads.count(bruno), 2, "Relu une fois")
        XCTAssertEqual(reads.count(fixture.user), 1, "Les autres restent en cache")
    }
}

extension E2EEV2MessagingRuntimeTests {
    /// La recette locale ne s'ouvre qu'avec l'argument, hors production et vers
    /// une API en boucle locale ; en Release elle n'existe pas.
    func testTheLocalQAGateNeedsTheArgumentAndALoopbackAPI() {
        let local = AppConfig(environment: .test, appBaseURL: URL(string: "http://127.0.0.1:3201")!,
                              apiBaseURL: URL(string: "http://127.0.0.1:3201")!, debugLogsEnabled: false)
        let remote = AppConfig(environment: .test, appBaseURL: URL(string: "https://api.signalquest.fr")!,
                               apiBaseURL: URL(string: "https://api.signalquest.fr")!, debugLogsEnabled: false)
        XCTAssertTrue(E2EEV2MessagingQAGate.allows(config: local, qaArgumentEnabled: true))
        XCTAssertFalse(E2EEV2MessagingQAGate.allows(config: local, qaArgumentEnabled: false))
        XCTAssertFalse(E2EEV2MessagingQAGate.allows(config: remote, qaArgumentEnabled: true))
        XCTAssertFalse(E2EEV2ServerGate.autoActive, "Le chiffrement automatique reste éteint dans l'hôte de test")
    }
}

extension E2EEV2MessagingRuntimeTests {
    /// File des rotations (§3.3) : une conversation qui n'est pas v2 ici ne
    /// demande rien ; le genre d'une conversation v2 se lit dans sa chaîne
    /// signée, sans dépendre de ce que le serveur en dit.
    func testARotationRequestReadsTheKindFromTheSignedChainAndSkipsOtherConversations() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let open = try runtime(fixture, reads: Reads(), ignoresGates: true)
        MockURLProtocol.requestHandler = { request in
            XCTFail("Aucune requête pour une conversation qui n'est pas v2 : \(request.url?.path ?? "")")
            return E2EEV2AccountFixture.response(request, Data("{}".utf8), status: 500)
        }
        let skipped = await open.rotate(conversationId: "conversation_v1_only_000001")
        XCTAssertEqual(skipped, .noAction)

        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let direct = try fixture.seedConversation(with: bruno, devices: devices)
        let group = try fixture.seedGroup(with: [bruno], devices: devices)
        let parts = try XCTUnwrap(open.current())
        XCTAssertEqual(parts.messaging.storedMembership(conversationId: direct.conversationId),
                       .v2(isGroup: false, members: [fixture.user, bruno].sorted(), excludesWeb: false))
        XCTAssertEqual(parts.messaging.storedMembership(conversationId: group.conversationId),
                       .v2(isGroup: true, members: [fixture.user, bruno].sorted(), excludesWeb: false))
        XCTAssertEqual(parts.messaging.storedMembership(conversationId: "conversation_v1_only_000001"), .notV2)
    }
}

extension E2EEV2MessagingRuntimeTests {
    /// §14.2 (v0.4.20) : la genèse d'un tête-à-tête compte l'autre participant
    /// même s'il a archivé, que les routes v1 de lecture cachent.
    func testAnArchivedDirectPeerStaysAMemberOfTheMigrationGenesis() throws {
        let data = Data(#"""
        {"id": "conversation_direct_0000000001", "isGroup": false, "e2eeEnabled": true,
         "participants": [{"userId": "user_me_01J7ABCD23456789", "user": {"id": "user_me_01J7ABCD23456789", "email": "me@example.test"}}],
         "directPeerUserId": "user_peer_01J7ABCD2345678"}
        """#.utf8)
        let conversation = try JSONDecoder.signalQuest.decode(MessageConversation.self, from: data)
        XCTAssertEqual(conversation.migrationMemberIds, ["user_me_01J7ABCD23456789", "user_peer_01J7ABCD2345678"])
        let group = Data(#"""
        {"id": "conversation_group_00000000001", "isGroup": true, "participants": [], "directPeerUserId": "user_peer_01J7ABCD2345678"}
        """#.utf8)
        XCTAssertEqual(try JSONDecoder.signalQuest.decode(MessageConversation.self, from: group).migrationMemberIds, [],
                       "Un groupe garde la règle « non archivé »")
    }

    /// Aperçu de la liste (demande d'Alexandre, 08/11) : le vrai dernier
    /// message en clair, jamais un import ; la nature d'un message sans texte.
    func testTheListPreviewIsTheLastMessageInClear() {
        func stored(_ id: String, _ kind: String, _ text: String?, deleted: Bool = false) -> E2EEV2MessageStoreV2.Stored {
            E2EEV2MessageStoreV2.Stored(
                messageRef: "ref_\(id)", envelopeId: id, sequence: 1, senderUserId: bruno, senderDeviceId: "d",
                clientRequestId: "c", epochNumber: 1, serverTimeMs: 0, serverTagB64: "", keyId: "k", frankTagB64: "",
                kind: kind, targetRef: nil, replyToRef: nil, sentAtMs: 0, expiresAtMs: nil, text: text, deleted: deleted
            )
        }
        XCTAssertNil(E2EEV2MessagingRuntime.preview(of: []))
        XCTAssertNil(E2EEV2MessagingRuntime.preview(of: [stored("i", E2EEV2MessageStoreV2.importKind, nil)]))
        let text = E2EEV2MessagingRuntime.preview(of: [stored("a", "TEXT", "Salut"), stored("b", "TEXT", "On se voit\nà 8 h"), stored("i", E2EEV2MessageStoreV2.importKind, nil)])
        XCTAssertEqual(text?.envelopeId, "b")
        XCTAssertEqual(text?.text, "On se voit à 8 h")
        XCTAssertEqual(E2EEV2MessagingRuntime.preview(of: [stored("a", "TEXT", "Salut"), stored("p", "POLL", nil)])?.envelopeId, "p")
        XCTAssertEqual(E2EEV2MessagingRuntime.preview(of: [stored("m", "MEDIA", nil)])?.envelopeId, "m")
        let deleted = E2EEV2MessagingRuntime.preview(of: [stored("d", "TEXT", "secret", deleted: true)])
        XCTAssertEqual(deleted?.envelopeId, "d")
        XCTAssertNotEqual(deleted?.text, "secret")
    }
}
