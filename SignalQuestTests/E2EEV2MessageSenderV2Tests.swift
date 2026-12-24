import CryptoKit
import XCTest
@testable import SignalQuest

/// Lot 5 (plan 3) : envoi d'un message texte v2 (§4, D.7, E.3) et format de
/// transport de l'enveloppe.
final class E2EEV2MessageSenderV2Tests: XCTestCase {
    private let bruno = "user_bruno_01J7ABCD23456789"
    private let tagKeyId = "server_tag_key_01J7ABCD"

    // MARK: Envoi

    func testSendsASignedV2EnvelopeThatTheMembersCanOpen() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices)
        let requests = LockedRequests()
        let bodies = Bodies()
        MockURLProtocol.requestHandler = { [tagKeyId] request in
            let raw = E2EEV2AccountFixture.rawBody(request)
            _ = bodies.append(raw)
            requests.append(request, body: [:])
            let signed = try XCTUnwrap(E2EEV2SignedMessageEnvelopeV2.parse(raw))
            return E2EEV2AccountFixture.response(request, Self.receipt(signed.envelope.clientRequestId, keyId: tagKeyId))
        }
        let sender = E2EEV2MessageSenderV2(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let first = await sender.send(
            draft("Salut Bruno"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001",
            membership: seeded.membership, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        let ref = E2EEV2MessageRef.make(
            conversationId: seeded.conversationId, senderDeviceId: fixture.descriptor.deviceId, clientRequestId: "message_01J7ABCD00000001"
        )
        guard case .sent(let receipt, let messageRef) = first else { return XCTFail("Envoi refusé : \(first)") }
        XCTAssertEqual(messageRef, ref)
        XCTAssertEqual(receipt.keyId, tagKeyId)
        XCTAssertEqual(requests.first?.0.url?.path, "/api/e2ee/v2/conversations/\(seeded.conversationId)/messages")
        XCTAssertEqual(requests.first?.0.httpMethod, "POST")

        // Ce que Bruno reçoit s'ouvre : signature, déchiffrement, franking, compteur.
        let signed = try XCTUnwrap(E2EEV2SignedMessageEnvelopeV2.parse(try XCTUnwrap(bodies.all.first)))
        XCTAssertEqual(signed.encoded, bodies.all.first, "JSON canonique, à l'octet")
        let context = signed.context(conversationId: seeded.conversationId, senderDeviceId: fixture.descriptor.deviceId)
        let ownKey = try P256.Signing.PublicKey(x963Representation: XCTUnwrap(Data(base64Encoded: fixture.descriptor.publicSigningKeyB64)))
        try E2EEV2MessageCryptoV2.verifySignature(context: context, envelope: signed.envelope, signatureDerB64: signed.senderSignatureB64, senderSigningKey: ownKey)
        let opened = try E2EEV2MessageCryptoV2.decrypt(envelope: signed.envelope, epochKey: seeded.epochKey, context: context)
        XCTAssertEqual(opened.payload.body, .text("Salut Bruno"))
        XCTAssertEqual(opened.payload.counter, 1)
        XCTAssertEqual(signed.envelope.epochNumber, 1)
        XCTAssertNil(try fixture.states.pendingSend(
            conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001", ownerNamespace: fixture.session.ownerNamespace
        ), "Rien n'est gardé après l'accusé")

        // Le message suivant prend le compteur suivant.
        _ = await sender.send(
            draft("Tu es là ?"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000002",
            membership: seeded.membership, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        let second = try XCTUnwrap(E2EEV2SignedMessageEnvelopeV2.parse(try XCTUnwrap(bodies.all.last)))
        XCTAssertEqual(second.envelope.counter, 2)
    }

    func testARetryResendsTheSameBytesAndKeepsItsCounter() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices)
        let bodies = Bodies()
        MockURLProtocol.requestHandler = { request in
            if bodies.append(E2EEV2AccountFixture.rawBody(request)) == 1 { throw URLError(.networkConnectionLost) }
            return E2EEV2AccountFixture.response(request, Self.receipt("message_01J7ABCD00000001"))
        }
        let sender = E2EEV2MessageSenderV2(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let failed = await sender.send(
            draft("Premier essai"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001",
            membership: seeded.membership, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        guard case .failure = failed else { return XCTFail("La coupure réseau doit échouer : \(failed)") }
        XCTAssertNotNil(try fixture.states.pendingSend(
            conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001", ownerNamespace: fixture.session.ownerNamespace
        ), "L'envoi reste en attente")
        let retried = await sender.send(
            draft("Texte changé entre-temps"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001",
            membership: seeded.membership, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        guard case .sent = retried else { return XCTFail("Le nouvel essai doit passer : \(retried)") }
        let sent = bodies.all
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent[0], sent[1], "Même enveloppe à l'octet : jamais deux charges pour une identité")
        let signed = try XCTUnwrap(E2EEV2SignedMessageEnvelopeV2.parse(sent[1]))
        let opened = try E2EEV2MessageCryptoV2.decrypt(
            envelope: signed.envelope, epochKey: seeded.epochKey,
            context: signed.context(conversationId: seeded.conversationId, senderDeviceId: fixture.descriptor.deviceId)
        )
        XCTAssertEqual(opened.payload.body, .text("Premier essai"))
        XCTAssertEqual(opened.payload.counter, 1)
    }

    func testAPendingMessageIsReencryptedLocallyWhenItsEpochWasReplaced() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices)
        let bodies = Bodies()
        MockURLProtocol.requestHandler = { request in
            if bodies.append(E2EEV2AccountFixture.rawBody(request)) == 1 { throw URLError(.networkConnectionLost) }
            return E2EEV2AccountFixture.response(request, Self.receipt("message_01J7ABCD00000001"))
        }
        let sender = E2EEV2MessageSenderV2(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        _ = await sender.send(
            draft("Avant la rotation"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001",
            membership: seeded.membership, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        let epochTwo = Data((0..<32).map { UInt8(0x40 + $0) })
        try fixture.advance(seeded, to: 2, epochKey: epochTwo)
        let result = await sender.send(
            draft("Avant la rotation"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001",
            membership: seeded.membership, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        guard case .sent = result else { return XCTFail("Rechiffré puis accepté : \(result)") }
        let sent = bodies.all
        XCTAssertEqual(sent.count, 2, "Jamais renvoyé sous une époque que l'appareil sait remplacée")
        let first = try XCTUnwrap(E2EEV2SignedMessageEnvelopeV2.parse(sent[0]))
        let last = try XCTUnwrap(E2EEV2SignedMessageEnvelopeV2.parse(sent[1]))
        XCTAssertEqual(first.envelope.epochNumber, 1)
        XCTAssertEqual(last.envelope.epochNumber, 2)
        XCTAssertEqual(last.envelope.clientRequestId, first.envelope.clientRequestId)
        XCTAssertEqual(last.envelope.counter, first.envelope.counter)
        XCTAssertEqual(last.envelope.frankTagB64, first.envelope.frankTagB64, "Même fk et même charge : un doublon chez les destinataires")
        let deviceId = fixture.descriptor.deviceId
        let context = { (signed: E2EEV2SignedMessageEnvelopeV2) in
            signed.context(conversationId: seeded.conversationId, senderDeviceId: deviceId)
        }
        let before = try E2EEV2MessageCryptoV2.decrypt(envelope: first.envelope, epochKey: seeded.epochKey, context: context(first))
        let after = try E2EEV2MessageCryptoV2.decrypt(envelope: last.envelope, epochKey: epochTwo, context: context(last))
        XCTAssertEqual(after.payloadBytes, before.payloadBytes, "Même charge, même compteur, même date")
    }

    /// D.16 : une réaction part en enveloppe v3, en annotation, et ne nomme
    /// que l'auteur visé ; sans les trois capacités chez tous, rien ne part.
    func testAReactionLeavesAsAnAnnotationOnlyWhenEveryDeviceReadsIt() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices)
        let sender = E2EEV2MessageSenderV2(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let target = E2EEV2MessageRef.make(
            conversationId: seeded.conversationId, senderDeviceId: phone.device.deviceId, clientRequestId: "message_01J7ABCD00000099"
        )
        let heart = String(String.UnicodeScalarView([Unicode.Scalar(0x2764)!, Unicode.Scalar(0xFE0F)!]))
        let reaction = E2EEV2MessageSenderV2.Draft(
            body: .reaction(targetRef: target, emoji: heart, action: .add), replyToRef: nil, mentions: [], ttlSeconds: 0,
            notifyUserId: bruno
        )
        MockURLProtocol.requestHandler = { request in
            XCTFail("Rien ne part sans la v3 chez tous")
            return E2EEV2AccountFixture.response(request, Data("{}".utf8), status: 500)
        }
        let refused = await sender.send(
            reaction, conversationId: seeded.conversationId, clientRequestId: "reaction_01J7ABCD00000001",
            membership: seeded.membership, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        XCTAssertEqual(refused, .capabilityMissing(["REACTION", "envelopeVersions:3", "reactions"]))

        var reading = devices.devicesByUser
        for (user, list) in reading {
            reading[user] = list.map {
                E2EEV2CertifiedDevice(
                    userId: $0.userId, deviceId: $0.deviceId, keyVersion: $0.keyVersion, platform: $0.platform,
                    identityKeyB64: $0.identityKeyB64, signingKeyB64: $0.signingKeyB64, fingerprint: $0.fingerprint,
                    capabilities: E2EEV2CapabilitiesDocument(
                        userId: $0.userId, deviceId: $0.deviceId, sequence: 2, issuedAtMs: Int64(Date().timeIntervalSince1970 * 1_000),
                        envelopeVersions: ["2", "3"], payloadVersions: ["2"], kinds: ["DELETE", "EDIT", "REACTION", "TEXT"],
                        features: ["reactions"]
                    )
                )
            }
        }
        let bodies = Bodies()
        MockURLProtocol.requestHandler = { [tagKeyId] request in
            let raw = E2EEV2AccountFixture.rawBody(request)
            _ = bodies.append(raw)
            let signed = try XCTUnwrap(E2EEV2SignedMessageEnvelopeV2.parse(raw))
            return E2EEV2AccountFixture.response(request, Self.receipt(signed.envelope.clientRequestId, keyId: tagKeyId))
        }
        let sent = await sender.send(
            reaction, conversationId: seeded.conversationId, clientRequestId: "reaction_01J7ABCD00000002",
            membership: seeded.membership, devices: E2EEV2CertifiedDeviceSet(devicesByUser: reading, refusals: [:]),
            expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        guard case .sent = sent else { return XCTFail("Réaction refusée : \(sent)") }
        let signed = try XCTUnwrap(E2EEV2SignedMessageEnvelopeV2.parse(try XCTUnwrap(bodies.all.first)))
        XCTAssertEqual(signed.envelope.envelopeVersion, 3)
        XCTAssertEqual(signed.envelope.delivery, .annotation)
        XCTAssertEqual(signed.envelope.notifyUserId, bruno)
        let context = signed.context(conversationId: seeded.conversationId, senderDeviceId: fixture.descriptor.deviceId)
        let ownKey = try P256.Signing.PublicKey(x963Representation: XCTUnwrap(Data(base64Encoded: fixture.descriptor.publicSigningKeyB64)))
        try E2EEV2MessageCryptoV2.verifySignature(context: context, envelope: signed.envelope, signatureDerB64: signed.senderSignatureB64, senderSigningKey: ownKey)
        let opened = try E2EEV2MessageCryptoV2.decrypt(envelope: signed.envelope, epochKey: seeded.epochKey, context: context)
        XCTAssertEqual(opened.payload.body, .reaction(targetRef: target, emoji: heart, action: .add))
    }

    /// §12 : rien ne part vers un membre qui ne lit pas ce contenu, et un refus
    /// du serveur garde le message au lieu de l'effacer.
    func testAMissingCapabilitySendsNothingAndKeepsTheMessage() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices)
        let sender = E2EEV2MessageSenderV2(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        // Un appareil de Bruno qui ne lit pas encore le v2 (document vide).
        var silent = devices.devicesByUser
        silent[bruno] = silent[bruno]?.map {
            E2EEV2CertifiedDevice(
                userId: $0.userId, deviceId: $0.deviceId, keyVersion: $0.keyVersion, platform: $0.platform,
                identityKeyB64: $0.identityKeyB64, signingKeyB64: $0.signingKeyB64, fingerprint: $0.fingerprint,
                capabilities: E2EEV2CapabilitiesDocument(
                    userId: $0.userId, deviceId: $0.deviceId, sequence: 2, issuedAtMs: Int64(Date().timeIntervalSince1970 * 1_000),
                    envelopeVersions: [], payloadVersions: [], kinds: [], features: []
                )
            )
        }
        MockURLProtocol.requestHandler = { request in
            XCTFail("Rien ne part")
            return E2EEV2AccountFixture.response(request, Data("{}".utf8), status: 500)
        }
        let local = await sender.send(
            draft("Salut"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000031",
            membership: seeded.membership, devices: E2EEV2CertifiedDeviceSet(devicesByUser: silent, refusals: [:]),
            expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        XCTAssertEqual(local, .capabilityMissing(["TEXT", "envelopeVersion", "payloadVersion"]))

        MockURLProtocol.requestHandler = { request in
            E2EEV2AccountFixture.response(request, Data(#"{"error":"x","code":"E2EE_CAPABILITY_MISSING","details":{"missing":["envelopeVersion"]}}"#.utf8), status: 409)
        }
        let refused = await sender.send(
            draft("Salut"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000032",
            membership: seeded.membership, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        XCTAssertEqual(refused, .capabilityMissing(["envelopeVersion"]))
        XCTAssertNotNil(try fixture.states.pendingSend(
            conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000032", ownerNamespace: fixture.session.ownerNamespace
        ), "Le message reste gardé : il partira quand le membre aura mis à jour")
    }

    func testAConflictMeansAnEarlierVersionWasDelivered() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices)
        MockURLProtocol.requestHandler = { request in
            E2EEV2AccountFixture.response(request, Self.error("E2EE_MESSAGE_CONFLICT"), status: 409)
        }
        let sender = E2EEV2MessageSenderV2(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let result = await sender.send(
            draft("Bonjour"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001",
            membership: seeded.membership, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        XCTAssertEqual(result, .alreadyAccepted(messageRef: E2EEV2MessageRef.make(
            conversationId: seeded.conversationId, senderDeviceId: fixture.descriptor.deviceId, clientRequestId: "message_01J7ABCD00000001"
        )))
        XCTAssertNil(try fixture.states.pendingSend(
            conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001", ownerNamespace: fixture.session.ownerNamespace
        ), "Plus rien à renvoyer, ni charge en clair gardée")
    }

    func testADeliveredMessageIsNeverSentTwiceEvenConcurrently() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices)
        let bodies = Bodies()
        MockURLProtocol.requestHandler = { request in
            _ = bodies.append(E2EEV2AccountFixture.rawBody(request))
            return E2EEV2AccountFixture.response(request, Self.receipt("message_01J7ABCD00000001"))
        }
        let sender = E2EEV2MessageSenderV2(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let owner = fixture.session.ownerScopeId
        let message = draft("Double tape"), conversationId = seeded.conversationId, membership = seeded.membership
        async let one = sender.send(message, conversationId: conversationId, clientRequestId: "message_01J7ABCD00000001",
                                    membership: membership, devices: devices, expectedOwnerScopeId: owner)
        async let two = sender.send(message, conversationId: conversationId, clientRequestId: "message_01J7ABCD00000001",
                                    membership: membership, devices: devices, expectedOwnerScopeId: owner)
        let results = await [one, two]
        XCTAssertEqual(Set(bodies.all).count, 1, "Une seule enveloppe signée pour une identité")
        for result in results { guard case .sent = result else { return XCTFail("Remis : \(result)") } }
        let count = bodies.all.count
        guard case .sent = await sender.send(draft("Double tape"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001",
                                             membership: seeded.membership, devices: devices, expectedOwnerScopeId: owner)
        else { return XCTFail("Déjà remis : le même accusé") }
        XCTAssertEqual(bodies.all.count, count, "Aucun nouvel envoi après l'accusé")
        XCTAssertEqual(try fixture.states.reserveSendCounter(conversationId: seeded.conversationId, deviceId: fixture.descriptor.deviceId,
                                                             clientRequestId: "message_test_0001", ownerNamespace: fixture.session.ownerNamespace), 2, "Un seul compteur réservé")
    }

    func testOversizedOrAbandonedMessagesKeepNothing() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices)
        let namespace = fixture.session.ownerNamespace
        MockURLProtocol.requestHandler = { request in
            E2EEV2AccountFixture.response(request, Data(#"{"error":"bad","code":"E2EE_INVALID_ENVELOPE"}"#.utf8), status: 422)
        }
        let sender = E2EEV2MessageSenderV2(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let owner = fixture.session.ownerScopeId
        // 65 536 octets de texte, mais des caractères de contrôle échappés en six : la charge canonique dépasse sa borne.
        let controls = String(repeating: "\u{1}", count: 65_536)
        let tooLong = await sender.send(draft(controls), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001",
                                        membership: seeded.membership, devices: devices, expectedOwnerScopeId: owner)
        XCTAssertEqual(tooLong, .failure(.init(kind: .localState, message: "e2ee-message-too-long")))
        let refused = await sender.send(draft("Bonjour"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000002",
                                        membership: seeded.membership, devices: devices, expectedOwnerScopeId: owner)
        guard case .failure(let failure) = refused, failure.kind == .permanent else { return XCTFail("Refus définitif : \(refused)") }
        XCTAssertNil(try fixture.states.pendingSend(conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000002", ownerNamespace: namespace),
                     "Refus définitif : la charge en clair est effacée")
        XCTAssertEqual(try fixture.states.reserveSendCounter(conversationId: seeded.conversationId, deviceId: fixture.descriptor.deviceId, clientRequestId: "message_test_0002", ownerNamespace: namespace), 2,
                       "Le message trop long n'a réservé aucun compteur")
    }

    func testTenThousandMessagesCallForANewEpoch() throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices)
        let nowMs = seeded.current.acceptedAtMs + 1_000
        XCTAssertEqual(E2EEV2RotationPolicy.reasons(current: seeded.current, membership: seeded.membership, devices: devices, nowMs: nowMs, messageCount: 9_999), [])
        XCTAssertEqual(E2EEV2RotationPolicy.reasons(current: seeded.current, membership: seeded.membership, devices: devices, nowMs: nowMs, messageCount: 10_000), [.volume])
    }

    func testAStaleEpochTheDeviceDoesNotKnowAsksForASync() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices)
        MockURLProtocol.requestHandler = { request in
            E2EEV2AccountFixture.response(request, Self.error("E2EE_EPOCH_STALE"), status: 409)
        }
        let sender = E2EEV2MessageSenderV2(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let result = await sender.send(
            draft("Bonjour"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001",
            membership: seeded.membership, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        XCTAssertEqual(result, .needsEpoch)
        XCTAssertNotNil(try fixture.states.pendingSend(
            conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001", ownerNamespace: fixture.session.ownerNamespace
        ), "Gardé pour l'essai suivant")
    }

    func testRotationComesBeforeAnySend() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let seeded = try fixture.seedConversation(with: bruno, devices: fixture.deviceSet(adding: [phone.device]))
        MockURLProtocol.requestHandler = { request in
            XCTFail("Aucune requête avant la rotation")
            return E2EEV2AccountFixture.response(request, Data("{}".utf8), status: 500)
        }
        let sender = E2EEV2MessageSenderV2(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let tablet = E2EEV2TestRemote(user: bruno, device: "device_bruno_tablet_01J7ABCD")
        let result = await sender.send(
            draft("Bonjour"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001",
            membership: seeded.membership, devices: fixture.deviceSet(adding: [phone.device, tablet.device]),
            expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        XCTAssertEqual(result, .needsRotation, "Un appareil ajouté impose une nouvelle époque")
        XCTAssertNil(try fixture.states.pendingSend(
            conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001", ownerNamespace: fixture.session.ownerNamespace
        ), "Rien n'est composé sous une époque à remplacer")
    }

    func testRefusesOutsideAV2ConversationOrWhenNotAMember() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices)
        MockURLProtocol.requestHandler = { request in
            XCTFail("Aucune requête")
            return E2EEV2AccountFixture.response(request, Data("{}".utf8), status: 500)
        }
        let sender = E2EEV2MessageSenderV2(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let unknown = await sender.send(
            draft("Bonjour"), conversationId: "conversation_unknown_01J7ABCD", clientRequestId: "message_01J7ABCD00000001",
            membership: seeded.membership, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        XCTAssertEqual(unknown, .failure(.init(kind: .localState, message: "e2ee-send-state-unavailable")))
        var removed = seeded.membership
        removed.members.remove(fixture.user)
        let notMember = await sender.send(
            draft("Bonjour"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001",
            membership: removed, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        XCTAssertEqual(notMember, .failure(.init(kind: .localState, message: "e2ee-sender-not-member")))
        let otherAccount = await sender.send(
            draft("Bonjour"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001",
            membership: seeded.membership, devices: devices, expectedOwnerScopeId: "user:someone_else_01J7ABCD"
        )
        XCTAssertEqual(otherAccount, .failure(.init(kind: .localState, message: "invalid-e2ee-send-scope")))
    }

    func testAnInvalidReceiptKeepsTheMessagePending() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices)
        MockURLProtocol.requestHandler = { request in
            // Autre identité, et l'heure en nombre JSON.
            let body = #"{"clientRequestId":"message_01J7ABCD99999999","envelopeId":"envelope_01J7ABCD23456789","keyId":"server_tag_key_01J7ABCD","serverTagB64":"CQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQk=","serverTimeMs":1790000000250}"#
            return E2EEV2AccountFixture.response(request, Data(body.utf8))
        }
        let sender = E2EEV2MessageSenderV2(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let result = await sender.send(
            draft("Bonjour"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001",
            membership: seeded.membership, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        XCTAssertEqual(result, .failure(.init(kind: .localState, message: "invalid-e2ee-message-receipt")))
        XCTAssertNotNil(try fixture.states.pendingSend(
            conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001", ownerNamespace: fixture.session.ownerNamespace
        ))
    }

    // MARK: Demandes de message (DM-REQ-1)

    /// L'envoi déclare `message_requests_v1` dans l'en-tête v2, lit le bloc `request` du reçu (`remaining`
    /// y est un nombre JSON) et garde toute autre clé hors contrat refusée.
    func testTheSendDeclaresRequestsAndReadsTheSenderRequestBlock() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices)
        let requests = LockedRequests()
        let tag = Data(repeating: 9, count: 32).base64EncodedString()
        MockURLProtocol.requestHandler = { request in
            requests.append(request, body: [:])
            let signed = try XCTUnwrap(E2EEV2SignedMessageEnvelopeV2.parse(E2EEV2AccountFixture.rawBody(request)))
            let id = signed.envelope.clientRequestId
            let body = #"{"envelopeId":"envelope_01J7ABCD23456789","clientRequestId":"\#(id)","serverTagB64":"\#(tag)","serverTimeMs":"1790000000250","keyId":"server_tag_key_01J7ABCD","request":{"role":"sender","status":"pending","remaining":0}}"#
            return E2EEV2AccountFixture.response(request, Data(body.utf8))
        }
        let sender = E2EEV2MessageSenderV2(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let result = await sender.send(
            draft("Bonjour"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001",
            membership: seeded.membership, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        guard case .sent(let receipt, _) = result else { return XCTFail("Envoi refusé : \(result)") }
        XCTAssertEqual(receipt.request?.messageRequest, MessageRequest.senderSent)
        let header = try XCTUnwrap(requests.first?.0.value(forHTTPHeaderField: ClientProtocolContract.capabilitiesHeaderName))
        XCTAssertTrue(header.split(separator: ",").contains("message_requests_v1"), "La capacité part avec l'envoi v2")
        XCTAssertTrue(header.contains(E2EEV2ActivationPolicy.messageEnvelopeCapability))
        XCTAssertFalse(E2EEV2RequestCapabilitySet.media.values.contains(ClientProtocolContract.messageRequestsCapability),
                       "Seuls les envois dont le reçu lit `request` la déclarent")
    }

    /// 403 `MESSAGE_REQUEST_PENDING` : terminal. Rien n'est gardé pour être rejoué, un second essai ne
    /// repart pas seul, et l'erreur se reconnaît pour retourner « Demande envoyée ».
    func testAPendingRequestRefusalIsTerminalAndKeepsNothingToReplay() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices)
        let requests = LockedRequests()
        MockURLProtocol.requestHandler = { request in
            requests.append(request, body: [:])
            let body = #"{"error":"Ta demande de message n'a pas encore été acceptée.","code":"MESSAGE_REQUEST_PENDING","details":{"conversationId":"\#(seeded.conversationId)"}}"#
            return E2EEV2AccountFixture.response(request, Data(body.utf8), status: 403)
        }
        let sender = E2EEV2MessageSenderV2(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let result = await sender.send(
            draft("Bonjour"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001",
            membership: seeded.membership, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        guard case .failure(let failure) = result else { return XCTFail("Un 403 n'est pas un envoi : \(result)") }
        XCTAssertEqual(failure.kind, .permanent)
        XCTAssertTrue(MessageRequestLimitError.isPending(failure))
        XCTAssertNil(try fixture.states.pendingSend(
            conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000001", ownerNamespace: fixture.session.ownerNamespace
        ), "Le refus est terminal : l'enveloppe signée n'est pas gardée pour un rejeu")
        XCTAssertEqual(requests.all.count, 1)
        XCTAssertEqual(EncryptedConversationSurfaces.v2SendFailureMessage(result), String(localized: "Ta demande de message n’a pas encore été acceptée."))
    }

    /// 429 `MESSAGE_REQUEST_LIMIT` : une décision, jamais une panne passagère rejouée.
    func testTheDailyRequestLimitIsPermanentAndCarriesItsDate() {
        let failure = E2EEV2TransportFailure(
            kind: E2EEV2TransportFailurePolicy.classify(statusCode: 429, code: "MESSAGE_REQUEST_LIMIT"),
            statusCode: 429, code: "MESSAGE_REQUEST_LIMIT", message: "limit",
            details: ["until": .string("2026-10-20T00:00:00.000Z")]
        )
        XCTAssertEqual(failure.kind, .permanent)
        XCTAssertTrue(MessageRequestLimitError.isLimit(failure))
        XCTAssertNotNil(MessageRequestLimitError(failure: failure).until)
        XCTAssertEqual(E2EEV2TransportFailurePolicy.classify(statusCode: 429, code: "RATE_LIMITED"), .retryable,
                       "Les autres 429 restent passagers")
    }

    // MARK: Compteur

    func testCountersOnlyMoveForwardAndRestartForANewIdentity() throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let namespace = fixture.session.ownerNamespace
        let conversation = "conversation_counter_01J7ABCD"
        XCTAssertEqual(try fixture.states.reserveSendCounter(conversationId: conversation, deviceId: "device_ios_01J7ABCD2345", clientRequestId: "message_test_0003", ownerNamespace: namespace), 1)
        XCTAssertEqual(try fixture.states.reserveSendCounter(conversationId: conversation, deviceId: "device_ios_01J7ABCD2345", clientRequestId: "message_test_0004", ownerNamespace: namespace), 2)
        XCTAssertEqual(try fixture.states.reserveSendCounter(conversationId: "conversation_other_01J7ABCD", deviceId: "device_ios_01J7ABCD2345", clientRequestId: "message_test_0005", ownerNamespace: namespace), 1,
                       "Un compteur par conversation")
        XCTAssertEqual(try fixture.states.reserveSendCounter(conversationId: conversation, deviceId: "device_ios_new_01J7ABCD", clientRequestId: "message_test_0006", ownerNamespace: namespace), 1,
                       "Une nouvelle identité d'appareil repart de 1")
        XCTAssertEqual(try fixture.states.reserveSendCounter(conversationId: conversation, deviceId: "device_ios_new_01J7ABCD", clientRequestId: "message_test_0007", ownerNamespace: namespace), 2)
        try fixture.states.removeCurrentEpochs(ownerNamespace: namespace)
        XCTAssertEqual(try fixture.states.reserveSendCounter(conversationId: conversation, deviceId: "device_ios_new_01J7ABCD", clientRequestId: "message_test_0008", ownerNamespace: namespace), 1,
                       "Réinitialisation d'identité : compteurs et envois en attente effacés")
    }

    // MARK: Transport

    func testTheWireIsStrict() throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let epoch = E2EEV2StoredEpochKey(
            conversationId: "conversation_01J7ABCD23456789", epochId: "epoch_01J7ABCD23456789", epochNumber: 3,
            keyCommitmentB64: try E2EEV2EpochCrypto.keyCommitment(Data(repeating: 4, count: 32)), epochKey: Data(repeating: 4, count: 32)
        )
        let payload = try E2EEV2ContentPayloadV2(
            sentAtMs: 1_790_000_000_000, counter: 7, replyToRef: nil, mentions: [], body: .text("Bonjour")
        ).encoded()
        let signed = try E2EEV2MessageComposerV2.compose(
            payload: payload, conversationId: epoch.conversationId, clientRequestId: "message_01J7ABCD23456789", ttlSeconds: 86_400,
            epoch: epoch, device: fixture.descriptor, fk: Data(repeating: 5, count: 32), nonce: Data(repeating: 6, count: 12),
            sign: fixture.signer()
        )
        let wire = String(decoding: signed.encoded, as: UTF8.self)
        XCTAssertEqual(E2EEV2SignedMessageEnvelopeV2.parse(signed.encoded), signed)
        XCTAssertTrue(wire.contains(#""counter":"7""#) && wire.contains(#""epochNumber":"3""#) && wire.contains(#""ttlSeconds":"86400""#),
                      "Entiers en chaînes décimales")
        let commitment = signed.envelope.keyCommitmentB64
        let negatives: [(String, String)] = [
            ("compteur en nombre", wire.replacingOccurrences(of: #""counter":"7""#, with: #""counter":7"#)),
            ("époque en nombre", wire.replacingOccurrences(of: #""epochNumber":"3""#, with: #""epochNumber":3"#)),
            ("version 1", wire.replacingOccurrences(of: #""envelopeVersion":"2""#, with: #""envelopeVersion":"1""#)),
            ("compteur nul", wire.replacingOccurrences(of: #""counter":"7""#, with: #""counter":"0""#)),
            ("compteur à zéro initial", wire.replacingOccurrences(of: #""counter":"7""#, with: #""counter":"07""#)),
            ("compteur au-delà de 2³¹ − 2", wire.replacingOccurrences(of: #""counter":"7""#, with: #""counter":"2147483647""#)),
            ("TTL au-delà de 30 jours", wire.replacingOccurrences(of: #""ttlSeconds":"86400""#, with: #""ttlSeconds":"2592001""#)),
            ("appareil lu dans l'enveloppe", wire.replacingOccurrences(of: #"{"aadB64""#, with: #"{"senderDeviceId":"device_ios_01J7ABCD2345","aadB64""#)),
            ("clé dupliquée", wire.replacingOccurrences(of: #"{"aadB64""#, with: #"{"counter":"8","aadB64""#)),
            ("blob dupliqué", wire.replacingOccurrences(of: #""encryptedBlobIds":[]"#, with: #""encryptedBlobIds":["blob_01J7ABCD23456789","blob_01J7ABCD23456789"]"#)),
            ("engagement sans remplissage", wire.replacingOccurrences(of: commitment, with: String(commitment.dropLast()))),
        ]
        for (name, candidate) in negatives {
            XCTAssertNotEqual(candidate, wire, name)
            XCTAssertNil(E2EEV2SignedMessageEnvelopeV2.parse(Data(candidate.utf8)), name)
        }
        // Chiffré hors palier de bourrage.
        var ciphertext = try XCTUnwrap(Data(base64Encoded: signed.envelope.ciphertextB64))
        ciphertext.append(0)
        XCTAssertNil(E2EEV2SignedMessageEnvelopeV2.parse(Data(
            wire.replacingOccurrences(of: signed.envelope.ciphertextB64, with: ciphertext.base64EncodedString()).utf8
        )))
    }

    func testDeliveredPagesFollowTheCursor() throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let epoch = E2EEV2StoredEpochKey(
            conversationId: "conversation_01J7ABCD23456789", epochId: "epoch_01J7ABCD23456789", epochNumber: 1,
            keyCommitmentB64: try E2EEV2EpochCrypto.keyCommitment(Data(repeating: 4, count: 32)), epochKey: Data(repeating: 4, count: 32)
        )
        func item(_ sequence: Int, counter: Int64) throws -> E2EEV2JSON {
            let payload = try E2EEV2ContentPayloadV2(
                sentAtMs: 1_790_000_000_000, counter: counter, replyToRef: nil, mentions: [], body: .text("Message \(sequence)")
            ).encoded()
            let signed = try E2EEV2MessageComposerV2.compose(
                payload: payload, conversationId: epoch.conversationId, clientRequestId: "message_01J7ABCD0000000\(sequence)",
                ttlSeconds: 0, epoch: epoch, device: fixture.descriptor, fk: Data(repeating: 5, count: 32),
                nonce: Data(repeating: 6, count: 12), sign: fixture.signer()
            )
            return .object([
                "envelopeId": .string("envelope_01J7ABCD0000000\(sequence)"), "sequence": .string(String(sequence)),
                "senderUserId": .string(fixture.user), "senderDeviceId": .string(fixture.descriptor.deviceId),
                "envelope": signed.json, "serverTagB64": .string(Data(repeating: 9, count: 32).base64EncodedString()),
                "serverTimeMs": .string("1790000000250"), "keyId": .string(tagKeyId),
            ])
        }
        func page(_ items: [E2EEV2JSON], hasMore: Bool) -> Data {
            E2EEV2CanonicalJSON.encode(.object(["messages": .array(items), "hasMore": .bool(hasMore)]))
        }
        let parsed = try XCTUnwrap(E2EEV2DeliveredMessageV2.parsePage(page([try item(4, counter: 1), try item(5, counter: 2)], hasMore: true), after: 3))
        XCTAssertEqual(parsed.messages.map(\.sequence), [4, 5])
        XCTAssertTrue(parsed.hasMore)
        XCTAssertNil(E2EEV2DeliveredMessageV2.parsePage(page([try item(4, counter: 1)], hasMore: false), after: 4), "Au plus le curseur")
        XCTAssertNil(E2EEV2DeliveredMessageV2.parsePage(page([try item(5, counter: 1), try item(4, counter: 2)], hasMore: false), after: 0), "Ordre croissant")
        XCTAssertNil(E2EEV2DeliveredMessageV2.parsePage(page([], hasMore: true), after: 0), "Page vide qui en annonce d'autres")
        let fetched = E2EEV2CanonicalJSON.encode(.object([
            "conversationId": .string(epoch.conversationId), "message": try item(4, counter: 1),
        ]))
        XCTAssertEqual(E2EEV2DeliveredMessageV2.parseFetch(fetched, envelopeId: "envelope_01J7ABCD00000004")?.conversationId, epoch.conversationId)
        XCTAssertNil(E2EEV2DeliveredMessageV2.parseFetch(fetched, envelopeId: "envelope_01J7ABCD00000005"), "Autre enveloppe")
        XCTAssertNil(E2EEV2DeliveredMessageV2.parseFetch(E2EEV2CanonicalJSON.encode(.object(["message": try item(4, counter: 1)])),
                                                         envelopeId: "envelope_01J7ABCD00000004"), "Sans sa conversation")
    }

    /// D.16 : le serveur ajoute `delivery` à chaque message lu (« message » pour
    /// une enveloppe v2). La page reste lisible avec ou sans, jamais en désaccord.
    func testDeliveredMessageAcceptsServedDeliveryMatchingTheEnvelope() throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let epoch = E2EEV2StoredEpochKey(
            conversationId: "conversation_01J7ABCD23456789", epochId: "epoch_01J7ABCD23456789", epochNumber: 1,
            keyCommitmentB64: try E2EEV2EpochCrypto.keyCommitment(Data(repeating: 4, count: 32)), epochKey: Data(repeating: 4, count: 32)
        )
        let payload = try E2EEV2ContentPayloadV2(
            sentAtMs: 1_790_000_000_000, counter: 1, replyToRef: nil, mentions: [], body: .text("Message")
        ).encoded()
        let signed = try E2EEV2MessageComposerV2.compose(
            payload: payload, conversationId: epoch.conversationId, clientRequestId: "message_01J7ABCD00000004",
            ttlSeconds: 0, epoch: epoch, device: fixture.descriptor, fk: Data(repeating: 5, count: 32),
            nonce: Data(repeating: 6, count: 12), sign: fixture.signer()
        )
        func item(delivery: String?) -> E2EEV2JSON {
            var fields: [String: E2EEV2JSON] = [
                "envelopeId": .string("envelope_01J7ABCD00000004"), "sequence": .string("4"),
                "senderUserId": .string(fixture.user), "senderDeviceId": .string(fixture.descriptor.deviceId),
                "envelope": signed.json, "serverTagB64": .string(Data(repeating: 9, count: 32).base64EncodedString()),
                "serverTimeMs": .string("1790000000250"), "keyId": .string(tagKeyId),
            ]
            if let delivery { fields["delivery"] = .string(delivery) }
            return .object(fields)
        }
        XCTAssertNotNil(E2EEV2DeliveredMessageV2.parse(item(delivery: nil)), "Sans delivery")
        XCTAssertNotNil(E2EEV2DeliveredMessageV2.parse(item(delivery: "message")), "delivery servie par le serveur")
        let page = E2EEV2CanonicalJSON.encode(.object(["messages": .array([item(delivery: "message")]), "hasMore": .bool(false)]))
        XCTAssertEqual(E2EEV2DeliveredMessageV2.parsePage(page, after: 0)?.messages.map(\.sequence), [4])
        for refused in ["annotation", "live_share", "MESSAGE", ""] {
            XCTAssertNil(E2EEV2DeliveredMessageV2.parse(item(delivery: refused)), refused)
        }
    }

    // MARK: Programmés chiffrés (E2EE-AUTO §7.8 F)

    func testSchedulesAV3EnvelopeThatNeverEntersTheSendQueue() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices, marked: true)
        let requests = LockedRequests()
        let bodies = Bodies()
        MockURLProtocol.requestHandler = { request in
            _ = bodies.append(E2EEV2AccountFixture.rawBody(request))
            requests.append(request, body: [:])
            return E2EEV2AccountFixture.response(request, Self.ack("scheduled_01J7ABCD00000001", sendAt: "2026-11-06T09:00:00.000Z"), status: 201)
        }
        let sender = E2EEV2MessageSenderV2(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let sendAt = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-06T09:00:00Z"))
        let result = await sender.schedule(
            draft("À demain"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000101",
            sendAt: sendAt, scheduledId: nil, membership: seeded.membership, devices: devices,
            expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        guard case .scheduled(let ack) = result else { return XCTFail("Programmé refusé : \(result)") }
        XCTAssertEqual(ack.scheduledId, "scheduled_01J7ABCD00000001")
        XCTAssertEqual(ack.status, .scheduled)
        XCTAssertEqual(requests.first?.0.url?.path, "/api/messages/conversations/\(seeded.conversationId)/scheduled")
        XCTAssertEqual(requests.first?.0.httpMethod, "POST")

        // Corps exact { "e2eeMessage", "sendAt" }, en JSON canonique ; enveloppe v3 de nature `message`.
        let body = try XCTUnwrap(bodies.all.first)
        let root = try XCTUnwrap(try E2EEV2CanonicalJSON.parseCanonical(body).objectValue)
        XCTAssertEqual(Set(root.keys), ["e2eeMessage", "sendAt"])
        XCTAssertEqual(root["sendAt"]?.stringValue, "2026-11-06T09:00:00.000Z")
        let signed = try XCTUnwrap(E2EEV2SignedMessageEnvelopeV2.parse(try XCTUnwrap(root["e2eeMessage"])))
        XCTAssertEqual(signed.envelope.envelopeVersion, 3)
        XCTAssertEqual(signed.envelope.delivery, .message)
        XCTAssertEqual(signed.envelope.clientRequestId, "message_01J7ABCD00000101")
        let context = signed.context(conversationId: seeded.conversationId, senderDeviceId: fixture.descriptor.deviceId)
        let ownKey = try P256.Signing.PublicKey(x963Representation: XCTUnwrap(Data(base64Encoded: fixture.descriptor.publicSigningKeyB64)))
        try E2EEV2MessageCryptoV2.verifySignature(context: context, envelope: signed.envelope, signatureDerB64: signed.senderSignatureB64, senderSigningKey: ownKey)
        let opened = try E2EEV2MessageCryptoV2.decrypt(envelope: signed.envelope, epochKey: seeded.epochKey, context: context)
        XCTAssertEqual(opened.payload.body, .text("À demain"))
        XCTAssertEqual(opened.payload.sentAtMs, 1_793_955_600_000, "§7.8 F.6 : sentAtMs = sendAt, pas l'heure de rédaction")
        XCTAssertNil(try fixture.states.pendingSend(
            conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000101", ownerNamespace: fixture.session.ownerNamespace
        ), "Seul l'ordonnanceur publie un programmé : rien dans la file d'envoi")

        // Rechiffrement (point 3) : même `clientRequestId`, compteur neuf, nouveau `frankTag`, par `PUT`.
        let listed = try XCTUnwrap(E2EEAutoScheduledMessage.parse(Self.listed(
            id: "scheduled_01J7ABCD00000001", status: "NEEDS_REENCRYPT", envelope: signed, senderDeviceId: fixture.descriptor.deviceId
        )))
        XCTAssertEqual(listed.status, .needsReencrypt)
        let payload = try XCTUnwrap(sender.openScheduled(
            listed, conversationId: seeded.conversationId, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        ))
        XCTAssertEqual(payload.body, .text("À demain"))
        MockURLProtocol.requestHandler = { request in
            _ = bodies.append(E2EEV2AccountFixture.rawBody(request))
            requests.append(request, body: [:])
            return E2EEV2AccountFixture.response(request, Self.ack("scheduled_01J7ABCD00000001", sendAt: "2026-11-06T09:00:00.000Z"))
        }
        let again = await sender.schedule(
            .init(body: payload.body, replyToRef: payload.replyToRef, mentions: payload.mentions, ttlSeconds: 0),
            conversationId: seeded.conversationId, clientRequestId: listed.clientRequestId, sendAt: nil,
            currentSendAt: listed.sendAt, scheduledId: listed.scheduledId, membership: seeded.membership, devices: devices,
            expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        guard case .scheduled = again else { return XCTFail("Rechiffrement refusé : \(again)") }
        XCTAssertEqual(requests.all.last?.0.url?.path, "/api/messages/conversations/\(seeded.conversationId)/scheduled/scheduled_01J7ABCD00000001")
        XCTAssertEqual(requests.all.last?.0.httpMethod, "PUT")
        let putRoot = try XCTUnwrap(try E2EEV2CanonicalJSON.parseCanonical(try XCTUnwrap(bodies.all.last)).objectValue)
        XCTAssertEqual(Set(putRoot.keys), ["e2eeMessage"], "sendAt facultatif au rechiffrement")
        let resigned = try XCTUnwrap(E2EEV2SignedMessageEnvelopeV2.parse(try XCTUnwrap(putRoot["e2eeMessage"])))
        XCTAssertEqual(resigned.envelope.clientRequestId, signed.envelope.clientRequestId)
        XCTAssertNotEqual(resigned.envelope.counter, signed.envelope.counter)
        XCTAssertNotEqual(resigned.envelope.frankTagB64, signed.envelope.frankTagB64)
        let reopened = try E2EEV2MessageCryptoV2.decrypt(envelope: resigned.envelope, epochKey: seeded.epochKey, context: resigned.context(
            conversationId: seeded.conversationId, senderDeviceId: fixture.descriptor.deviceId
        ))
        XCTAssertEqual(reopened.payload.sentAtMs, Int64(listed.sendAt.timeIntervalSince1970 * 1_000), "PUT sans sendAt : l'échéance en vigueur")

        // Sans échéance connue, rien n'est recomposé : jamais l'heure de rédaction.
        let sentBefore = requests.all.count
        let undated = await sender.schedule(
            .init(body: payload.body, replyToRef: payload.replyToRef, mentions: payload.mentions, ttlSeconds: 0),
            conversationId: seeded.conversationId, clientRequestId: listed.clientRequestId, sendAt: nil,
            scheduledId: listed.scheduledId, membership: seeded.membership, devices: devices,
            expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        guard case .failure(let undatedFailure) = undated else { return XCTFail("Sans échéance : \(undated)") }
        XCTAssertEqual(undatedFailure.message, "invalid-e2ee-schedule-scope")
        XCTAssertEqual(requests.all.count, sentBefore)

        // Un signataire inconnu du compte ne s'ouvre pas.
        let stranger = try XCTUnwrap(E2EEAutoScheduledMessage.parse(Self.listed(
            id: "scheduled_01J7ABCD00000001", status: "SCHEDULED", envelope: signed, senderDeviceId: "device_unknown_01J7ABCD0000"
        )))
        XCTAssertNil(sender.openScheduled(
            stranger, conversationId: seeded.conversationId, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        ))
    }

    func testAnUnmarkedEpochSchedulesNothing() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices)
        let requests = LockedRequests()
        MockURLProtocol.requestHandler = { request in
            requests.append(request, body: [:])
            return E2EEV2AccountFixture.response(request, Data("{}".utf8))
        }
        let sender = E2EEV2MessageSenderV2(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let result = await sender.schedule(
            draft("Pas ici"), conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000102",
            sendAt: Date().addingTimeInterval(3_600), scheduledId: nil, membership: seeded.membership, devices: devices,
            expectedOwnerScopeId: fixture.session.ownerScopeId
        )
        guard case .failure(let failure) = result else { return XCTFail("Une époque non marquée ne programme rien : \(result)") }
        XCTAssertEqual(failure.message, "e2ee-schedule-requires-auto")
        XCTAssertNil(requests.first)
    }

    func testScheduledViewsAreReadStrictly() throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices, marked: true)
        let epoch = try XCTUnwrap(E2EEV2VerifiedEpochKeys.exact(
            conversationId: seeded.conversationId, epochNumber: 1, ownerNamespace: fixture.session.ownerNamespace,
            keyStore: fixture.keys, stateStore: fixture.states
        ))
        func signed(marked: Bool) throws -> E2EEV2SignedMessageEnvelopeV2 {
            let payload = try E2EEV2ContentPayloadV2(sentAtMs: 1, counter: 1, replyToRef: nil, mentions: [], body: .text("x")).encoded()
            return try E2EEV2MessageComposerV2.compose(
                payload: payload, conversationId: seeded.conversationId, clientRequestId: "message_01J7ABCD00000103",
                ttlSeconds: 0, epoch: epoch, device: fixture.descriptor, fk: Data(count: 32), nonce: Data(count: 12), marked: marked
            ) { try fixture.identity.sign(canonicalRequest: $0, ownerNamespace: fixture.session.ownerNamespace) }
        }
        let v3 = try signed(marked: true)
        let failed = try XCTUnwrap(E2EEAutoScheduledMessage.parse(
            Self.listed(id: "scheduled_01J7ABCD00000002", status: "FAILED", envelope: v3, senderDeviceId: fixture.descriptor.deviceId, failureReason: "DEVICE_REVOKED")
        ))
        XCTAssertEqual(failed.status, .failed(reason: "DEVICE_REVOKED"))
        XCTAssertEqual(ScheduledMessagesView.failureLabel("DEVICE_REVOKED"), "Non envoyé : l’appareil qui l’a programmé a été retiré.")
        XCTAssertEqual(ScheduledMessagesView.failureLabel("NOUVELLE_RAISON"), "Échec d’envoi", "Valeur inconnue : texte générique")
        // Statut inconnu, enveloppe v2, ancien format, appareil manquant : rien n'est lu.
        XCTAssertNil(E2EEAutoScheduledMessage.parse(Self.listed(id: "s1", status: "SENT", envelope: v3, senderDeviceId: fixture.descriptor.deviceId)))
        XCTAssertNil(E2EEAutoScheduledMessage.parse(Self.listed(id: "s1", status: "SCHEDULED", envelope: try signed(marked: false), senderDeviceId: fixture.descriptor.deviceId)))
        XCTAssertNil(E2EEAutoScheduledMessage.parse(["id": "legacy", "status": "scheduled", "content": "", "e2eeVersion": 2]))
        var noDevice = Self.listed(id: "s1", status: "SCHEDULED", envelope: v3, senderDeviceId: fixture.descriptor.deviceId)
        noDevice["senderDeviceId"] = NSNull()
        XCTAssertNil(E2EEAutoScheduledMessage.parse(noDevice))
        XCTAssertNil(E2EEAutoScheduledMessage.Ack.parse(Data(#"{"scheduledId":"s1","status":"SCHEDULED"}"#.utf8)))
        XCTAssertEqual(
            E2EEAutoScheduledMessage.Ack.parse(Self.ack("s1", sendAt: "2026-11-06T09:00:00Z"))?.sendAt,
            ISO8601DateFormatter().date(from: "2026-11-06T09:00:00Z")
        )
    }

    // MARK: Aides

    private func draft(_ text: String) -> E2EEV2MessageSenderV2.Draft {
        .init(body: .text(text), replyToRef: nil, mentions: [], ttlSeconds: 0)
    }

    private static func receipt(_ clientRequestId: String, keyId: String = "server_tag_key_01J7ABCD") -> Data {
        E2EEV2CanonicalJSON.encode(.object([
            "envelopeId": .string("envelope_01J7ABCD23456789"), "clientRequestId": .string(clientRequestId),
            "serverTagB64": .string(Data(repeating: 9, count: 32).base64EncodedString()),
            "serverTimeMs": .string("1790000000250"), "keyId": .string(keyId),
        ]))
    }

    private static func ack(_ scheduledId: String, sendAt: String) -> Data {
        Data(#"{"scheduledId":"\#(scheduledId)","status":"SCHEDULED","sendAt":"\#(sendAt)"}"#.utf8)
    }

    /// Un élément de `GET …/scheduled` sous la forme du contrat, l'enveloppe en objet JSON.
    private static func listed(
        id: String, status: String, envelope: E2EEV2SignedMessageEnvelopeV2, senderDeviceId: String, failureReason: String? = nil
    ) -> [String: Any] {
        var object: [String: Any] = [
            "scheduledId": id, "status": status, "sendAt": "2026-11-06T09:00:00.000Z",
            "e2eeMessage": (try? JSONSerialization.jsonObject(with: envelope.encoded)) as Any, "senderDeviceId": senderDeviceId,
        ]
        if let failureReason { object["failureReason"] = failureReason }
        return object
    }

    private static func error(_ code: String) -> Data {
        Data(#"{"error":"stale","code":"\#(code)"}"#.utf8)
    }
}

/// Corps reçus par le faux serveur, dans l'ordre.
private final class Bodies: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Data] = []

    /// Rend le nombre de corps reçus, celui-ci compris.
    func append(_ body: Data) -> Int {
        lock.lock(); defer { lock.unlock() }
        items.append(body)
        return items.count
    }

    var all: [Data] {
        lock.lock(); defer { lock.unlock() }
        return items
    }
}
