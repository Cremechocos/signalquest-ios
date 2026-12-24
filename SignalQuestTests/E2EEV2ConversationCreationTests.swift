import CryptoKit
import XCTest
@testable import SignalQuest

/// Lot 4 (plan 3) : une conversation v2 naît sur l'appareil, avec sa genèse
/// signée et son époque 1 (§3.1, §3.2, §3.5, E.2). Le serveur ne génère rien.
final class E2EEV2ConversationCreationTests: XCTestCase {
    private let bruno = "user_bruno_01J7ABCD23456789"
    private let carla = "user_carla_01J7ABCD23456789"
    private let dora = "user_dora_01J7ABCD234567890"

    /// Appareil distant certifié, avec sa clé d'accord pour relire son enveloppe.
    private struct Remote {
        let device: E2EEV2CertifiedDevice
        let agreement: P256.KeyAgreement.PrivateKey
    }

    func testCreationSignsAGenesisAndAnEpochOneThatEveryRecipientCanVerify() throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let brunoPhone = remote(user: bruno, device: "device_bruno_android_01J7ABCD", platform: "android")
        let brunoWeb = remote(user: bruno, device: "device_bruno_web_01J7ABCD23", platform: "web")
        let doraOld = remote(user: dora, device: "device_dora_ios_01J7ABCD2345", platform: "ios", capabilities: false)
        let devices = fixture.deviceSet(adding: [brunoPhone.device, brunoWeb.device, doraOld.device])
        let epochKey = Data((0..<32).map { UInt8($0) })

        let creation = try fixture.make(
            participants: [bruno, carla, dora], isGroup: true, title: "Équipe terrain", excludesWeb: false,
            devices: devices, epochKey: epochKey
        )

        // Corps exact de la requête (E.2).
        let body = try XCTUnwrap(try E2EEV2CanonicalJSON.parseCanonical(String(decoding: creation.body, as: UTF8.self)).objectValue)
        XCTAssertEqual(Set(body.keys), ["conversationId", "isGroup", "title", "participantIds", "membership", "epoch"])
        XCTAssertEqual(body["isGroup"], .bool(true))
        let epoch = try XCTUnwrap(body["epoch"]?.objectValue)
        XCTAssertEqual(Set(epoch.keys), ["epochNumber", "previousEpochNumber", "manifest", "envelopes"])
        XCTAssertEqual(epoch["epochNumber"], .string("1"))
        XCTAssertEqual(epoch["previousEpochNumber"], .string("0"))
        XCTAssertTrue(creation.conversationId.hasPrefix("conv_") && E2EEV2Canonical.isOpaque(creation.conversationId))

        // Ce qu'un autre membre relira : genèse, puis manifeste lié à la genèse.
        var signingKeys: [String: P256.Signing.PublicKey] = [:]
        for device in devices.devicesByUser.values.flatMap({ $0 }) {
            signingKeys["\(device.userId)/\(device.deviceId)"] = device.signingKey
        }
        let chain = try XCTUnwrap(body["membership"]?.arrayValue).compactMap(E2EEV2MembershipChange.signed(from:))
        let wire = try XCTUnwrap(epoch["manifest"].flatMap(E2EEV2EpochManifest.signed(from:)))
        let manifest = try E2EEV2EpochManifest.verify(
            wire.manifest, recipients: wire.recipients,
            creatorSigningKey: try XCTUnwrap(signingKeys["\(fixture.user)/\(fixture.descriptor.deviceId)"])
        )
        let state = try E2EEV2EpochBinding.verifyGenesis(
            manifest, recipients: wire.recipients, chain: chain, isGroup: true
        ) { signingKeys["\($0)/\($1)"] }
        XCTAssertEqual(state.members, [fixture.user, bruno, carla, dora])
        XCTAssertEqual(state.admins, [fixture.user], "Le créateur administre le groupe")
        XCTAssertEqual(manifest.membershipChangeNumber, chain.count)

        // Destinataires : appareils certifiés et à jour, navigateur compris. Un membre
        // dont TOUS les appareils ont des capacités anciennes n'est plus écarté : ils
        // sont cités (E2EE-MEMBRE r1, 09/11). Seul un membre sans appareil attend.
        let recipientDevices = Set(wire.recipients.compactMap { E2EEV2EpochManifest.Recipient.parse($0)?.deviceId })
        XCTAssertEqual(recipientDevices, [fixture.descriptor.deviceId, brunoPhone.device.deviceId, brunoWeb.device.deviceId, doraOld.device.deviceId])
        XCTAssertEqual(creation.pendingUserIds, [carla])

        // Chaque destinataire retrouve la clé de l'époque dans son enveloppe.
        for remote in [brunoPhone, brunoWeb] {
            let envelope = try XCTUnwrap(creation.epoch.envelopes.first { $0.recipientDeviceId == remote.device.deviceId })
            let unwrapped = try E2EEV2EpochCrypto.unwrap(
                envelope: envelope.cryptoEnvelope, keyCommitmentB64: manifest.keyCommitmentB64,
                recipientPrivateKey: remote.agreement,
                context: .init(
                    conversationId: creation.conversationId, epochNumber: 1,
                    senderDeviceId: fixture.descriptor.deviceId, recipientDeviceId: remote.device.deviceId
                )
            )
            XCTAssertEqual(unwrapped, epochKey)
        }
    }

    func testExcludedBrowsersStayOutOfTheFirstEpoch() throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let brunoPhone = remote(user: bruno, device: "device_bruno_android_01J7ABCD", platform: "android")
        let brunoWeb = remote(user: bruno, device: "device_bruno_web_01J7ABCD23", platform: "web")
        let creation = try fixture.make(
            participants: [bruno], isGroup: false, title: nil, excludesWeb: true,
            devices: fixture.deviceSet(adding: [brunoPhone.device, brunoWeb.device]), epochKey: Data(repeating: 7, count: 32)
        )
        XCTAssertTrue(creation.genesis.excludesWeb)
        XCTAssertEqual(creation.membership.last.flatMap { try? E2EEV2MembershipChange.parse($0.canonical, previousCanonical: creation.membership.dropLast().last?.canonical) }?.action, "EXCLUDE_WEB_ON")
        XCTAssertFalse(creation.epoch.recipients.contains { $0.contains("\nweb\n") }, "Aucun navigateur dans l'époque 1")
        XCTAssertTrue(creation.genesis.admins.isEmpty, "Pas d'administrateur en tête-à-tête")
    }

    func testCreationRefusesAnUncertifiedDeviceOrInvalidMembers() throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let brunoPhone = remote(user: bruno, device: "device_bruno_android_01J7ABCD", platform: "android")
        let empty = E2EEV2CertifiedDeviceSet(devicesByUser: [bruno: [brunoPhone.device]], refusals: [:])
        XCTAssertThrowsError(try fixture.make(participants: [bruno], isGroup: false, title: nil, excludesWeb: false, devices: empty, epochKey: Data(count: 32))) {
            XCTAssertEqual($0 as? E2EEV2ConversationCreation.Failure, .deviceNotCertified)
        }
        let impostor = E2EEV2CertifiedDevice(
            userId: fixture.user, deviceId: fixture.descriptor.deviceId, keyVersion: 1, platform: "ios",
            identityKeyB64: brunoPhone.device.identityKeyB64, signingKeyB64: fixture.descriptor.publicSigningKeyB64,
            fingerprint: brunoPhone.device.fingerprint, capabilities: brunoPhone.device.capabilities
        )
        let swapped = E2EEV2CertifiedDeviceSet(devicesByUser: [fixture.user: [impostor], bruno: [brunoPhone.device]], refusals: [:])
        XCTAssertThrowsError(try fixture.make(participants: [bruno], isGroup: false, title: nil, excludesWeb: false, devices: swapped, epochKey: Data(count: 32)),
                             "L'annuaire ne connaît pas cet appareil avec ces clés")
        let devices = fixture.deviceSet(adding: [brunoPhone.device])
        XCTAssertThrowsError(try fixture.make(participants: [bruno, carla], isGroup: false, title: nil, excludesWeb: false, devices: devices, epochKey: Data(count: 32))) {
            XCTAssertEqual($0 as? E2EEV2ConversationCreation.Failure, .invalidMembers, "Un tête-à-tête a deux membres")
        }
        XCTAssertThrowsError(try fixture.make(participants: [fixture.user, bruno], isGroup: true, title: nil, excludesWeb: false, devices: devices, epochKey: Data(count: 32))) {
            XCTAssertEqual($0 as? E2EEV2ConversationCreation.Failure, .invalidMembers, "L'auteur n'est pas un participant invité")
        }
        let refused = E2EEV2CertifiedDeviceSet(devicesByUser: fixture.deviceSet(adding: []).devicesByUser, refusals: [bruno: .uikChanged])
        XCTAssertThrowsError(try fixture.make(participants: [bruno], isGroup: false, title: nil, excludesWeb: false, devices: refused, epochKey: Data(count: 32))) {
            XCTAssertEqual($0 as? E2EEV2ConversationCreation.Failure, .membersNotTrusted([bruno]),
                           "Pas de conversation qui l'exclurait en silence")
        }
    }

    /// §3.1 : une époque ne sert qu'acceptée. La clé et l'état « v2 » ne sont
    /// gardés qu'après le reçu du serveur, exact.
    func testCreatorKeepsTheKeyOnlyOnceTheServerAcceptsTheConversation() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let brunoPhone = remote(user: bruno, device: "device_bruno_android_01J7ABCD", platform: "android")
        let devices = fixture.deviceSet(adding: [brunoPhone.device])
        let creator = E2EEV2ConversationCreator(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )

        // Conflit d'identifiant : rien n'est gardé.
        MockURLProtocol.requestHandler = { request in
            E2EEV2AccountFixture.response(request, Data(#"{"error":"Identifiant déjà utilisé.","code":"CONVERSATION_ID_TAKEN"}"#.utf8), status: 409)
        }
        guard case .failure(let conflict) = await creator.create(
            participantIds: [bruno], isGroup: false, title: nil, excludesWeb: false, devices: devices,
            expectedOwnerScopeId: fixture.session.ownerScopeId
        ) else { return XCTFail("Un 409 n'est pas une création") }
        XCTAssertEqual(conflict.code, "CONVERSATION_ID_TAKEN")
        XCTAssertTrue(try fixture.storedNothing())

        // Reçu inexact (nombre d'enveloppes) : rien n'est gardé non plus.
        MockURLProtocol.requestHandler = { request in
            if let ack = E2EEV2AccountFixture.ackResponse(request) { return ack }
            let body = try E2EEV2AccountFixture.body(request)
            return E2EEV2AccountFixture.response(request, try E2EEV2AccountFixture.receipt(for: body, recipientCount: 99))
        }
        guard case .failure(let invalid) = await creator.create(
            participantIds: [bruno], isGroup: false, title: nil, excludesWeb: false, devices: devices,
            expectedOwnerScopeId: fixture.session.ownerScopeId
        ) else { return XCTFail("Un reçu inexact n'est pas une création") }
        XCTAssertEqual(invalid.message, "invalid-e2ee-conversation-creation-response")
        // Le serveur a peut-être créé la conversation : seul le corps reste gardé, ni clé ni état « v2 ».
        XCTAssertTrue(try fixture.vault.keys(withPrefix: "epoch-v2:\(fixture.session.ownerNamespace):").isEmpty)
        XCTAssertNotNil(try fixture.states.pendingCreation(
            request: E2EEV2ConversationCreator.creationRequest(participantIds: [bruno], isGroup: false, title: nil, excludesWeb: false),
            ownerNamespace: fixture.session.ownerNamespace
        ))

        // Reçu exact : la clé de l'époque 1 et l'état « v2 » sont gardés.
        let captured = LockedRequests()
        let acks = AckLog()
        MockURLProtocol.requestHandler = { request in
            if let ack = E2EEV2AccountFixture.ackResponse(request, acks: acks) { return ack }
            let body = try E2EEV2AccountFixture.body(request)
            captured.append(request, body: body)
            let envelopes = (body["epoch"] as? [String: Any])?["envelopes"] as? [[String: Any]] ?? []
            return E2EEV2AccountFixture.response(request, try E2EEV2AccountFixture.receipt(for: body, recipientCount: envelopes.count))
        }
        guard case .created(let conversationId, let pending) = await creator.create(
            participantIds: [bruno], isGroup: false, title: nil, excludesWeb: false, devices: devices,
            expectedOwnerScopeId: fixture.session.ownerScopeId
        ) else { return XCTFail("Création refusée") }
        XCTAssertEqual(pending, [])
        let request = try XCTUnwrap(captured.first)
        XCTAssertEqual(request.0.httpMethod, "POST")
        XCTAssertEqual(request.0.url?.path, "/api/e2ee/v2/conversations")
        // DM-REQ-1 : la création v2 déclare la capacité, le reçu pouvant porter `request`.
        let capabilities = try XCTUnwrap(request.0.value(forHTTPHeaderField: ClientProtocolContract.capabilitiesHeaderName))
        XCTAssertTrue(capabilities.split(separator: ",").contains("message_requests_v1"))
        XCTAssertEqual(request.1["conversationId"] as? String, conversationId)
        let stored = try XCTUnwrap(try fixture.keys.load(conversationId: conversationId, ownerNamespace: fixture.session.ownerNamespace))
        XCTAssertEqual(stored.epochNumber, 1)
        XCTAssertEqual(stored.epochId, "epoch_" + conversationId)
        XCTAssertTrue(try fixture.states.isV2(conversationId: conversationId, ownerNamespace: fixture.session.ownerNamespace))
        XCTAssertEqual(acks.paths, ["/api/e2ee/v2/conversations/\(conversationId)/epochs/1/ack"],
                       "Le créateur accuse sa première époque, une fois la clé gardée (v0.4.26)")
    }

    /// Genèse marquée par le serveur (E2EE-AUTO §7.2) : le créateur garde le
    /// marqueur, sinon il publierait en v1 sous une époque marquée (426).
    func testCreatorKeepsTheMarkerOfAGenesisTheServerMarked() async throws {
        for marked in [false, true] {
            let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
            let devices = fixture.deviceSet(adding: [remote(user: bruno, device: "device_bruno_android_01J7ABCD", platform: "android").device])
            let creator = E2EEV2ConversationCreator(
                api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
                expectedSession: fixture.session
            )
            MockURLProtocol.requestHandler = { request in
                if let ack = E2EEV2AccountFixture.ackResponse(request) { return ack }
                let body = try E2EEV2AccountFixture.body(request)
                let envelopes = (body["epoch"] as? [String: Any])?["envelopes"] as? [[String: Any]] ?? []
                return E2EEV2AccountFixture.response(request, try E2EEV2AccountFixture.receipt(
                    for: body, recipientCount: envelopes.count, e2eeAuto: marked
                ))
            }
            guard case .created(let conversationId, _) = await creator.create(
                participantIds: [bruno], isGroup: false, title: nil, excludesWeb: false, devices: devices,
                expectedOwnerScopeId: fixture.session.ownerScopeId
            ) else { return XCTFail("Création refusée") }
            let current = try XCTUnwrap(try fixture.states.currentEpoch(conversationId: conversationId, ownerNamespace: fixture.session.ownerNamespace))
            XCTAssertEqual(current.e2eeAuto == true, marked)
        }
    }

    // MARK: - Demandes de message (DM-REQ-1)

    private func receiptJSON(request: String?, extra: String = "") -> Data {
        let block = request.map { ",\"request\":\($0)" } ?? ""
        let epoch = "{\"id\":\"epoch_conv_0123456789abcdef\",\"epochNumber\":\"1\",\"status\":\"active\",\"createdAt\":\"2026-10-01T05:40:00.000Z\"}"
        return Data("{\"conversationId\":\"conv_0123456789abcdef\",\"epoch\":\(epoch),\"recipientCount\":\"2\"\(block)\(extra)}".utf8)
    }

    /// Le bloc `request` du reçu de création est admis, avec `remaining` en nombre comme le serveur l'écrit ;
    /// sans lui le reçu se lit comme avant, et toute autre clé reste refusée.
    func testCreationReceiptAcceptsTheRequestBlockAndStillRefusesUnknownKeys() {
        let block = #"{"role":"sender","status":"pending","remaining":1}"#
        func parse(_ data: Data) -> E2EEV2EpochContractV2.Accepted? {
            E2EEV2ConversationCreationReceipt.parse(data, conversationId: "conv_0123456789abcdef", recipientCount: 2)
        }
        XCTAssertNotNil(parse(receiptJSON(request: nil)))
        XCTAssertNotNil(parse(receiptJSON(request: block)))
        XCTAssertEqual(E2EEV2ConversationCreationReceipt.request(in: receiptJSON(request: block))?.remaining, 1)
        XCTAssertNil(E2EEV2ConversationCreationReceipt.request(in: receiptJSON(request: nil)))
        XCTAssertNil(parse(receiptJSON(request: block, extra: ",\"surprise\":\"x\"")))
        XCTAssertNil(parse(receiptJSON(request: "\"oui\"")))
        // Un nombre n'est admis que sous `remaining` : `recipientCount` en nombre reste refusé.
        let epoch = "{\"id\":\"epoch_conv_0123456789abcdef\",\"epochNumber\":\"1\",\"status\":\"active\",\"createdAt\":\"2026-10-01T05:40:00.000Z\"}"
        XCTAssertNil(parse(Data("{\"conversationId\":\"conv_0123456789abcdef\",\"epoch\":\(epoch),\"recipientCount\":2}".utf8)))
        // Un bloc d'une autre forme ne se lit pas, sans invalider la création.
        let odd = #"{"role":"sender","status":"pending","remaining":7}"#
        XCTAssertNil(E2EEV2ConversationCreationReceipt.request(in: receiptJSON(request: odd)))
        XCTAssertNotNil(parse(receiptJSON(request: odd)))
    }

    /// Même règle pour le reçu d'un envoi v2.
    func testSendReceiptReadsTheOptionalRequestBlock() {
        let tag = Data(repeating: 7, count: 32).base64EncodedString()
        func receipt(_ request: String?, extra: String = "") -> Data {
            let block = request.map { ",\"request\":\($0)" } ?? ""
            return Data("{\"envelopeId\":\"env_0123456789abcdef\",\"clientRequestId\":\"req_0123456789abcdef\",\"serverTagB64\":\"\(tag)\",\"serverTimeMs\":\"1790000000000\",\"keyId\":\"key_0123456789abcdef\"\(block)\(extra)}".utf8)
        }
        XCTAssertNotNil(E2EEV2MessageReceiptV2.parse(receipt(nil), clientRequestId: "req_0123456789abcdef"))
        XCTAssertNil(E2EEV2MessageReceiptV2.parse(receipt(nil), clientRequestId: "req_0123456789abcdef")?.request)
        let sent = E2EEV2MessageReceiptV2.parse(receipt(#"{"role":"sender","status":"pending","remaining":0}"#), clientRequestId: "req_0123456789abcdef")
        XCTAssertEqual(sent?.request?.remaining, 0)
        XCTAssertEqual(sent?.request?.messageRequest, MessageRequest.senderSent)
        XCTAssertNil(E2EEV2MessageReceiptV2.parse(receipt(#"{"role":"sender","status":"pending","remaining":0}"#, extra: ",\"autre\":\"x\""), clientRequestId: "req_0123456789abcdef"))
    }

    /// Point 5 du relevé Android (04/10) : un reçu perdu ne laisse jamais de
    /// conversation orpheline ; la même demande renvoie le même corps.
    func testALostReceiptIsReplayedWithTheSameConversationAndBytes() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let brunoPhone = remote(user: bruno, device: "device_bruno_android_01J7ABCD", platform: "android")
        let devices = fixture.deviceSet(adding: [brunoPhone.device])
        let creator = E2EEV2ConversationCreator(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let bodies = LockedRequests()
        MockURLProtocol.requestHandler = { request in
            bodies.append(request, body: [:])
            _ = E2EEV2AccountFixture.rawBody(request)
            return E2EEV2AccountFixture.response(request, Data(#"{"error":"x","code":"INTERNAL_ERROR"}"#.utf8), status: 503)
        }
        guard case .failure = await creator.create(
            participantIds: [bruno], isGroup: false, title: nil, excludesWeb: false, devices: devices,
            expectedOwnerScopeId: fixture.session.ownerScopeId
        ) else { return XCTFail("503 attendu") }
        let raw = LockedRequests()
        MockURLProtocol.requestHandler = { request in
            if let ack = E2EEV2AccountFixture.ackResponse(request) { return ack }
            let body = try E2EEV2AccountFixture.body(request)
            raw.append(request, body: body)
            let envelopes = (body["epoch"] as? [String: Any])?["envelopes"] as? [[String: Any]] ?? []
            return E2EEV2AccountFixture.response(request, try E2EEV2AccountFixture.receipt(for: body, recipientCount: envelopes.count))
        }
        guard case .created(let conversationId, _) = await creator.create(
            participantIds: [bruno], isGroup: false, title: nil, excludesWeb: false, devices: devices,
            expectedOwnerScopeId: fixture.session.ownerScopeId
        ) else { return XCTFail("Création reprise") }
        let first = try XCTUnwrap(bodies.first?.0), second = try XCTUnwrap(raw.first?.0)
        XCTAssertEqual(E2EEV2AccountFixture.rawBody(second), E2EEV2AccountFixture.rawBody(first), "Les mêmes octets")
        XCTAssertEqual(raw.first?.1["conversationId"] as? String, conversationId)
        XCTAssertNil(try fixture.states.pendingCreation(
            request: E2EEV2ConversationCreator.creationRequest(participantIds: [bruno], isGroup: false, title: nil, excludesWeb: false),
            ownerNamespace: fixture.session.ownerNamespace
        ), "Plus rien en attente après le reçu")
    }

    // MARK: Migration (§14.2)

    func testAnEncryptedV1ConversationMigratesOnceEveryMemberHasACertifiedDevice() throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
        let brunoPhone = remote(user: bruno, device: "device_bruno_android_01J7ABCD", platform: "android")
        let carlaPhone = remote(user: carla, device: "device_carla_ios_01J7ABCD2345", platform: "ios")
        let group = v1Conversation(group: true, participants: [(fixture.user, "member"), (bruno, "owner"), (carla, "admin")])
        let partial = fixture.deviceSet(adding: [brunoPhone.device])
        let all = fixture.deviceSet(adding: [brunoPhone.device, carlaPhone.device])

        XCTAssertEqual(E2EEV2ConversationMigration.decide(group, isV2: false, devices: partial, nowMs: nowMs), .membersWaiting([carla]))
        // Sans aucune identité v2 (404 E2EE_IDENTITY_NOT_FOUND), le membre n'a pas activé : on peut le dire.
        // Les autres refus (clé changée…) restent une attente muette.
        let notActivated = E2EEV2CertifiedDeviceSet(devicesByUser: partial.devicesByUser, refusals: [carla: .notFound])
        XCTAssertEqual(E2EEV2ConversationMigration.decide(group, isV2: false, devices: notActivated, nowMs: nowMs),
                       .membersNotActivated([carla]))
        let changed = E2EEV2CertifiedDeviceSet(devicesByUser: partial.devicesByUser, refusals: [carla: .uikChanged])
        XCTAssertEqual(E2EEV2ConversationMigration.decide(group, isV2: false, devices: changed, nowMs: nowMs),
                       .membersWaiting([carla]))
        XCTAssertEqual(E2EEV2ConversationMigration.decide(group, isV2: false, devices: all, nowMs: nowMs), .migrate)
        XCTAssertEqual(E2EEV2ConversationMigration.decide(group, isV2: true, devices: all, nowMs: nowMs), .alreadyV2)
        let plain = v1Conversation(group: false, participants: [(fixture.user, "member"), (bruno, "member")], encrypted: false)
        XCTAssertEqual(E2EEV2ConversationMigration.decide(plain, isV2: false, devices: all, nowMs: nowMs), .notEncrypted)
        // Genèse auto (E2EE-AUTO §8) : en clair comme en v1, sans attendre les membres ; jamais sur un doute.
        for (conversation, devices) in [(group, partial), (group, notActivated), (plain, partial)] {
            XCTAssertEqual(E2EEV2ConversationMigration.decide(
                conversation, isV2: false, devices: devices, nowMs: nowMs, autoActive: true
            ), .migrate)
        }
        XCTAssertEqual(E2EEV2ConversationMigration.decide(plain, isV2: nil, devices: all, nowMs: nowMs, autoActive: true), .alreadyV2)
        XCTAssertEqual(E2EEV2ConversationMigration.decide(plain, isV2: true, devices: all, nowMs: nowMs, autoActive: true), .alreadyV2)
        // Règle commune iOS et Android (v0.4.17) : un appareil qui ne lit pas encore le v2 retient la migration.
        var silent = all.devicesByUser
        silent[carla] = silent[carla]?.map { device in
            E2EEV2CertifiedDevice(
                userId: device.userId, deviceId: device.deviceId, keyVersion: device.keyVersion, platform: device.platform,
                identityKeyB64: device.identityKeyB64, signingKeyB64: device.signingKeyB64, fingerprint: device.fingerprint,
                capabilities: E2EEV2CapabilitiesDocument(
                    userId: device.userId, deviceId: device.deviceId, sequence: 1, issuedAtMs: nowMs,
                    envelopeVersions: [], payloadVersions: [], kinds: [], features: []
                )
            )
        }
        XCTAssertEqual(E2EEV2ConversationMigration.decide(
            group, isV2: false, devices: E2EEV2CertifiedDeviceSet(devicesByUser: silent, refusals: [:]), nowMs: nowMs
        ), .capabilityWaiting)

        let epochKey = Data(repeating: 3, count: 32)
        let migration = try E2EEV2ConversationMigration.make(
            group, ownUserId: fixture.user, device: fixture.descriptor, devices: all, epochKey: epochKey, nowMs: nowMs,
            sign: fixture.signer(), wrap: fixture.wrapper(epochKey: epochKey)
        )
        XCTAssertEqual(migration.conversationId, group.id, "La conversation garde son identifiant")
        XCTAssertEqual(migration.genesis.members, [fixture.user, bruno, carla])
        XCTAssertEqual(migration.genesis.admins, [bruno, carla], "Propriétaire et administrateurs v1, l'auteur reste membre")
        XCTAssertEqual(migration.genesis.genesisActor?.userId, fixture.user)
        let body = try XCTUnwrap(try E2EEV2CanonicalJSON.parseCanonical(String(decoding: migration.migrationBody, as: UTF8.self)).objectValue)
        XCTAssertEqual(Set(body.keys), ["membership", "epoch"])

        let stranger = v1Conversation(group: true, participants: [(bruno, "owner"), (carla, "member")])
        XCTAssertThrowsError(try E2EEV2ConversationMigration.make(
            stranger, ownUserId: fixture.user, device: fixture.descriptor, devices: all, epochKey: epochKey, nowMs: nowMs,
            sign: fixture.signer(), wrap: fixture.wrapper(epochKey: epochKey)
        ), "Seul un membre migre une conversation")
    }

    func testMigrationIsPostedOnTheGenesisRouteAndKeptOnlyOnceAccepted() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let brunoPhone = remote(user: bruno, device: "device_bruno_android_01J7ABCD", platform: "android")
        let devices = fixture.deviceSet(adding: [brunoPhone.device])
        let direct = v1Conversation(group: false, participants: [(fixture.user, "member"), (bruno, "member")])
        let creator = E2EEV2ConversationCreator(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let captured = LockedRequests()
        MockURLProtocol.requestHandler = { request in
            if let ack = E2EEV2AccountFixture.ackResponse(request) { return ack }
            let body = try E2EEV2AccountFixture.body(request)
            captured.append(request, body: body)
            let envelopes = (body["epoch"] as? [String: Any])?["envelopes"] as? [[String: Any]] ?? []
            return E2EEV2AccountFixture.response(request, try E2EEV2AccountFixture.receipt(conversationId: direct.id, recipientCount: envelopes.count))
        }
        guard case .created(let conversationId, _) = await creator.migrate(
            direct, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        ) else { return XCTFail("Migration refusée") }
        XCTAssertEqual(conversationId, direct.id)
        let (request, body) = try XCTUnwrap(captured.first)
        XCTAssertEqual(request.url?.path, "/api/e2ee/v2/conversations/\(direct.id)/genesis")
        XCTAssertEqual(Set(body.keys), ["membership", "epoch"])
        XCTAssertTrue(try fixture.states.isV2(conversationId: direct.id, ownerNamespace: fixture.session.ownerNamespace))
        XCTAssertEqual(try fixture.states.currentEpoch(conversationId: direct.id, ownerNamespace: fixture.session.ownerNamespace)?.epochNumber, 1)
    }

    /// Un compte que le journal ne sert pas (404) n'est pas une panne : rien ne part, et l'app le dit.
    /// Les comptes se relisent quand même une fois ; un journal en retard garde l'échec d'avant.
    func testCreationNamesAnAccountTheLogDoesNotServe() async throws {
        let fixture = try E2EEV2AccountFixture()
        E2EEV2ServerGate.autoActiveOverrideForTesting = true
        defer { E2EEV2ServerGate.autoActiveOverrideForTesting = nil; fixture.close() }
        let creator = E2EEV2ConversationCreator(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        MockURLProtocol.requestHandler = { request in
            XCTFail("Aucune requête attendue : \(request.url?.path ?? "")")
            return E2EEV2AccountFixture.response(request, Data("{}".utf8), status: 500)
        }
        for (refusal, message) in [
            (E2EEV2IdentityVerification.Failure.notFound, E2EEV2DeviceListReread.notServed), (.logEntryMissing, "e2ee-v2-members-unread"),
        ] {
            let devices = E2EEV2CertifiedDeviceSet(
                devicesByUser: fixture.deviceSet(adding: []).devicesByUser, refusals: [bruno: refusal], logSeqs: [fixture.user: 12]
            )
            guard case .failure(let failure) = await creator.create(
                participantIds: [bruno], isGroup: false, title: nil, excludesWeb: false, devices: devices,
                expectedOwnerScopeId: fixture.session.ownerScopeId
            ) else { return XCTFail("Une conversation est née sans le journal de Bruno") }
            XCTAssertEqual(failure.message, message)
            XCTAssertEqual(failure.staleUserIds, [bruno], "Relu une fois avant de conclure")
        }
    }

    /// Relecture indépendante du lot 4 : une migration ne signe qu'une genèse.
    /// Après un échec, le nouvel essai renvoie le même corps, octet pour octet.
    func testAFailedMigrationIsRetriedWithTheSameSignedBody() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let brunoPhone = remote(user: bruno, device: "device_bruno_android_01J7ABCD", platform: "android")
        let devices = fixture.deviceSet(adding: [brunoPhone.device])
        let direct = v1Conversation(group: false, participants: [(fixture.user, "member"), (bruno, "member")])
        XCTAssertEqual(E2EEV2ConversationMigration.decide(direct, isV2: nil, devices: devices, nowMs: 0), .alreadyV2,
                       "État « v2 » illisible : jamais de migration")
        let creator = E2EEV2ConversationCreator(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let bodies = LockedRequests()
        MockURLProtocol.requestHandler = { request in
            bodies.append(request, body: try E2EEV2AccountFixture.body(request))
            return E2EEV2AccountFixture.response(request, Data(#"{"error":"Indisponible.","code":"UNAVAILABLE"}"#.utf8), status: 503)
        }
        guard case .failure = await creator.migrate(direct, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId)
        else { return XCTFail("Un 503 n'est pas une migration") }
        let namespace = fixture.session.ownerNamespace
        XCTAssertNotNil(try fixture.states.pendingGenesis(conversationId: direct.id, ownerNamespace: namespace))

        MockURLProtocol.requestHandler = { request in
            if let ack = E2EEV2AccountFixture.ackResponse(request) { return ack }
            let body = try E2EEV2AccountFixture.body(request)
            bodies.append(request, body: body)
            let envelopes = (body["epoch"] as? [String: Any])?["envelopes"] as? [[String: Any]] ?? []
            return E2EEV2AccountFixture.response(request, try E2EEV2AccountFixture.receipt(conversationId: direct.id, recipientCount: envelopes.count))
        }
        guard case .created = await creator.migrate(direct, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId)
        else { return XCTFail("Nouvel essai refusé") }
        let sent = bodies.all
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(
            try JSONSerialization.data(withJSONObject: sent[0].1, options: [.sortedKeys]),
            try JSONSerialization.data(withJSONObject: sent[1].1, options: [.sortedKeys]),
            "Même genèse, même époque 1, mêmes signatures"
        )
        XCTAssertNil(try fixture.states.pendingGenesis(conversationId: direct.id, ownerNamespace: namespace), "Effacé une fois acceptée")
        XCTAssertTrue(try fixture.states.isV2(conversationId: direct.id, ownerNamespace: namespace))
    }

    /// E2EE-AUTO révision 13 : après la bascule, la genèse porte `memberLogSeqs`
    /// hors signature, sinon le serveur la refuse (400 E2EE_AUTO_REQUIRED).
    func testAnAutoGenesisCarriesTheMembersLogSeqs() async throws {
        defer { E2EEV2ServerGate.autoActiveOverrideForTesting = nil }
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let brunoPhone = remote(user: bruno, device: "device_bruno_android_01J7ABCD", platform: "android")
        var devices = fixture.deviceSet(adding: [brunoPhone.device])
        devices.logSeqs = [fixture.user: 9, bruno: 31, carla: 4]
        E2EEV2ServerGate.autoActiveOverrideForTesting = true
        let direct = v1Conversation(group: false, participants: [(fixture.user, "member"), (bruno, "member")], encrypted: false)
        let creator = E2EEV2ConversationCreator(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let captured = LockedRequests()
        MockURLProtocol.requestHandler = { request in
            if let ack = E2EEV2AccountFixture.ackResponse(request) { return ack }
            let body = try E2EEV2AccountFixture.body(request)
            captured.append(request, body: body)
            let envelopes = (body["epoch"] as? [String: Any])?["envelopes"] as? [[String: Any]] ?? []
            return E2EEV2AccountFixture.response(request, try E2EEV2AccountFixture.receipt(conversationId: direct.id, recipientCount: envelopes.count))
        }
        guard case .created = await creator.migrate(direct, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId)
        else { return XCTFail("Genèse auto refusée") }
        let (request, body) = try XCTUnwrap(captured.first)
        XCTAssertEqual(request.url?.path, "/api/e2ee/v2/conversations/\(direct.id)/genesis")
        XCTAssertEqual(Set(body.keys), ["membership", "epoch", "memberLogSeqs"])
        XCTAssertEqual(body["memberLogSeqs"] as? [String: String], [fixture.user: "9", bruno: "31"], "Les membres seulement, en décimal")
    }

    /// Une genèse gardée avant la bascule (sans `memberLogSeqs`) n'est pas
    /// rejouée après : elle est recomposée avec les `lastSeq` des membres.
    func testAGenesisKeptBeforeTheSwitchIsRebuiltAfterIt() async throws {
        defer { E2EEV2ServerGate.autoActiveOverrideForTesting = nil }
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let brunoPhone = remote(user: bruno, device: "device_bruno_android_01J7ABCD", platform: "android")
        var devices = fixture.deviceSet(adding: [brunoPhone.device])
        devices.logSeqs = [fixture.user: 9, bruno: 31]
        let direct = v1Conversation(group: false, participants: [(fixture.user, "member"), (bruno, "member")])
        let creator = E2EEV2ConversationCreator(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        let bodies = LockedRequests()
        E2EEV2ServerGate.autoActiveOverrideForTesting = false
        MockURLProtocol.requestHandler = { request in
            bodies.append(request, body: try E2EEV2AccountFixture.body(request))
            return E2EEV2AccountFixture.response(request, Data(#"{"error":"Indisponible.","code":"UNAVAILABLE"}"#.utf8), status: 503)
        }
        guard case .failure = await creator.migrate(direct, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId)
        else { return XCTFail("Un 503 n'est pas une migration") }
        XCTAssertNotNil(try fixture.states.pendingGenesis(conversationId: direct.id, ownerNamespace: fixture.session.ownerNamespace))

        E2EEV2ServerGate.autoActiveOverrideForTesting = true
        MockURLProtocol.requestHandler = { request in
            if let ack = E2EEV2AccountFixture.ackResponse(request) { return ack }
            let body = try E2EEV2AccountFixture.body(request)
            bodies.append(request, body: body)
            let envelopes = (body["epoch"] as? [String: Any])?["envelopes"] as? [[String: Any]] ?? []
            return E2EEV2AccountFixture.response(request, try E2EEV2AccountFixture.receipt(conversationId: direct.id, recipientCount: envelopes.count))
        }
        guard case .created = await creator.migrate(direct, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId)
        else { return XCTFail("Genèse recomposée refusée") }
        let sent = bodies.all
        XCTAssertEqual(sent.count, 2)
        XCTAssertNil(sent[0].1["memberLogSeqs"])
        XCTAssertEqual(sent[1].1["memberLogSeqs"] as? [String: String], [fixture.user: "9", bruno: "31"])
    }

    /// v0.4.16 : une genèse refusée pour de bon n'est jamais renvoyée.
    func testAGenesisRefusedForGoodIsForgotten() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let brunoPhone = remote(user: bruno, device: "device_bruno_android_01J7ABCD", platform: "android")
        let devices = fixture.deviceSet(adding: [brunoPhone.device])
        let direct = v1Conversation(group: false, participants: [(fixture.user, "member"), (bruno, "member")])
        let creator = E2EEV2ConversationCreator(
            api: fixture.api, identityStore: fixture.identity, keyStore: fixture.keys, stateStore: fixture.states,
            expectedSession: fixture.session
        )
        for code in ["E2EE_CONVERSATION_ALREADY_V2", "E2EE_GENESIS_NOT_ELIGIBLE"] {
            MockURLProtocol.requestHandler = { request in
                E2EEV2AccountFixture.response(request, Data(#"{"error":"x","code":"\#(code)"}"#.utf8), status: 409)
            }
            guard case .failure(let failure) = await creator.migrate(direct, devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId)
            else { return XCTFail("409 attendu") }
            XCTAssertEqual(failure.code, code)
            XCTAssertNil(try fixture.states.pendingGenesis(conversationId: direct.id, ownerNamespace: fixture.session.ownerNamespace), code)
        }
    }

    // MARK: Outils

    private func v1Conversation(group: Bool, participants: [(String, String)], encrypted: Bool = true) -> MessageConversation {
        MessageConversation(
            id: "conversation_v1_0123456789AB", title: group ? "Équipe terrain" : nil, isGroup: group, e2eeEnabled: encrypted,
            groupPhotoUrl: nil, createdAt: nil, updatedAt: nil, lastMessageAt: nil, lastReadAt: nil, pinnedAt: nil,
            participants: participants.map {
                ConversationParticipant(
                    userId: $0.0, role: $0.1, joinedAt: nil, lastReadAt: nil,
                    user: MessageUser(id: $0.0, name: nil, email: "", avatarUrl: nil), presence: nil
                )
            },
            lastMessage: nil
        )
    }

    private func remote(user: String, device: String, platform: String, capabilities: Bool = true) -> Remote {
        let agreement = P256.KeyAgreement.PrivateKey()
        let signing = P256.Signing.PrivateKey()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
        return Remote(
            device: E2EEV2CertifiedDevice(
                userId: user, deviceId: device, keyVersion: 1, platform: platform,
                identityKeyB64: agreement.publicKey.x963Representation.base64EncodedString(),
                signingKeyB64: signing.publicKey.x963Representation.base64EncodedString(),
                fingerprint: E2EEV2Canonical.deviceFingerprint(
                    identityKeyX963: agreement.publicKey.x963Representation,
                    signingKeyX963: signing.publicKey.x963Representation
                ),
                capabilities: capabilities ? E2EEV2CapabilitiesDocument(
                    userId: user, deviceId: device, sequence: 1, issuedAtMs: nowMs,
                    envelopeVersions: ["2"], payloadVersions: ["2"], kinds: ["DELETE", "EDIT", "TEXT"], features: ["calls"]
                ) : nil
            ),
            agreement: agreement
        )
    }
}
