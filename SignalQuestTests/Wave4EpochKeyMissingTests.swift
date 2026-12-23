import XCTest
@testable import SignalQuest

/// epoch-key-missing-v1 (MSB-18) : la clé locale de l'époque courante est ABSENTE alors que
/// l'époque est saine. Relecture d'abord, au plus une rotation forcée, même `clientRequestId`.
final class Wave4EpochKeyMissingTests: XCTestCase {
    private let bruno = "user_bruno_01J7ABCD23456789"
    private let requestId = "message_01J7ABCD00000001"
    private var directories: [URL] = []

    override func tearDown() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories = []
        super.tearDown()
    }

    // MARK: Règle pure et état gardé

    func testRotationIsAllowedOnlyOnceEveryTenMinutes() {
        let interval = E2EEV2ConversationStateStore.missingKeyRotationMinimumIntervalMs
        XCTAssertEqual(interval, 600_000)
        XCTAssertTrue(E2EEV2ConversationStateStore.mayRotateForMissingKey(lastAtMs: nil, nowMs: 1_000))
        XCTAssertFalse(E2EEV2ConversationStateStore.mayRotateForMissingKey(lastAtMs: 1_000, nowMs: 1_000))
        XCTAssertFalse(E2EEV2ConversationStateStore.mayRotateForMissingKey(lastAtMs: 1_000, nowMs: 1_000 + interval - 1))
        XCTAssertTrue(E2EEV2ConversationStateStore.mayRotateForMissingKey(lastAtMs: 1_000, nowMs: 1_000 + interval))
        XCTAssertTrue(E2EEV2ConversationStateStore.mayRotateForMissingKey(lastAtMs: 5_000_000, nowMs: 1_000),
                      "Une heure gardée dans le futur ne bloque pas")
    }

    /// Le serveur en est à une autre époque : tourner sur l'ancienne userait l'essai pour rien.
    func testOnlyTheEpochStillServedMayBeRotated() {
        XCTAssertTrue(E2EEV2ConversationMessagingV2.mayForceRotation(after: .upToDate(epochNumber: 1), missingEpoch: 1))
        XCTAssertFalse(E2EEV2ConversationMessagingV2.mayForceRotation(after: .waitingForEpoch, missingEpoch: 1))
        XCTAssertFalse(E2EEV2ConversationMessagingV2.mayForceRotation(after: .upToDate(epochNumber: 2), missingEpoch: 1))
        XCTAssertFalse(E2EEV2ConversationMessagingV2.mayForceRotation(after: .received(epochNumber: 2), missingEpoch: 1))
    }

    func testTheLastRotationSurvivesARestartAndGoesWithTheIdentityReset() throws {
        let vault = InMemoryTokenStore()
        let namespace = "namespace_test"
        let first = E2EEV2ConversationStateStore(tokenStore: vault, allowsOwner: { _ in true })
        XCTAssertNil(try first.lastMissingKeyRotationMs(conversationId: "conversation_a", ownerNamespace: namespace))
        try first.recordMissingKeyRotation(atMs: 42, conversationId: "conversation_a", ownerNamespace: namespace)
        let restarted = E2EEV2ConversationStateStore(tokenStore: vault, allowsOwner: { _ in true })
        XCTAssertEqual(try restarted.lastMissingKeyRotationMs(conversationId: "conversation_a", ownerNamespace: namespace), 42)
        XCTAssertNil(try restarted.lastMissingKeyRotationMs(conversationId: "conversation_b", ownerNamespace: namespace),
                     "Une valeur par conversation")
        try restarted.removeCurrentEpochs(ownerNamespace: namespace)
        XCTAssertNil(try restarted.lastMissingKeyRotationMs(conversationId: "conversation_a", ownerNamespace: namespace))
    }

    func testAbsentMeansNothingInTheVaultAndNeverAnUnreadableVault() throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let namespace = fixture.session.ownerNamespace
        let conversation = "conversation_absent_01J7ABCD"
        XCTAssertTrue(try fixture.keys.isEpochKeyAbsent(conversationId: conversation, epochNumber: 1, ownerNamespace: namespace))
        let key = Data(repeating: 7, count: 32)
        XCTAssertTrue(try fixture.keys.put(
            recordInput: .init(conversationId: conversation, epochId: "epoch_absent_000000000001", epochNumber: 1,
                               keyCommitmentB64: try E2EEV2EpochCrypto.keyCommitment(key)),
            epochKey: key, ownerNamespace: namespace, expectedSession: fixture.session
        ))
        XCTAssertFalse(try fixture.keys.isEpochKeyAbsent(conversationId: conversation, epochNumber: 1, ownerNamespace: namespace))
        XCTAssertTrue(try fixture.keys.isEpochKeyAbsent(conversationId: conversation, epochNumber: 2, ownerNamespace: namespace))
        let locked = Wave4LockableStore(fixture.vault)
        let store = E2EEV2EpochKeyStore(tokenStore: locked)
        locked.isLocked = true
        XCTAssertThrowsError(try store.isEpochKeyAbsent(conversationId: conversation, epochNumber: 2, ownerNamespace: namespace))
    }

    // MARK: Envoi

    func testAMissingKeyIsReadAgainAndKeptWithoutRotation() async throws {
        let (fixture, seeded, server, messaging, devices) = try make()
        defer { fixture.close() }
        try fixture.keys.remove(conversationId: seeded.conversationId, ownerNamespace: fixture.session.ownerNamespace)
        let result = await send(messaging, seeded, devices, fixture)
        guard case .sent = result else { return XCTFail("Envoyé : \(result)") }
        XCTAssertEqual(server.epochPosts, 0, "L'enveloppe de cet appareil s'ouvre : l'époque reste")
        XCTAssertEqual(server.sentEnvelopes.map(\.envelope.clientRequestId), [requestId])
        XCTAssertEqual(server.sentEnvelopes.last?.envelope.epochNumber, 1)
        XCTAssertFalse(try fixture.keys.isEpochKeyAbsent(
            conversationId: seeded.conversationId, epochNumber: 1, ownerNamespace: fixture.session.ownerNamespace))
    }

    func testAMissingKeyAndAnUnusableEnvelopeRotatesOnceWithTheSameRequestId() async throws {
        let (fixture, seeded, server, messaging, devices) = try make(hidesEnvelope: true)
        defer { fixture.close() }
        try fixture.keys.remove(conversationId: seeded.conversationId, ownerNamespace: fixture.session.ownerNamespace)
        let result = await send(messaging, seeded, devices, fixture)
        guard case .sent = result else { return XCTFail("Envoyé après rotation : \(result)") }
        XCTAssertEqual(server.epochPosts, 1, "Une seule rotation forcée")
        XCTAssertEqual(server.sentEnvelopes.map(\.envelope.clientRequestId), [requestId], "Le même clientRequestId")
        XCTAssertEqual(server.sentEnvelopes.last?.envelope.epochNumber, 2)
        XCTAssertNotNil(try fixture.states.lastMissingKeyRotationMs(
            conversationId: seeded.conversationId, ownerNamespace: fixture.session.ownerNamespace))
    }

    func testASecondFailureWithinTenMinutesNeverRotates() async throws {
        let (fixture, seeded, server, messaging, devices) = try make(hidesEnvelope: true)
        defer { fixture.close() }
        let namespace = fixture.session.ownerNamespace
        try fixture.keys.remove(conversationId: seeded.conversationId, ownerNamespace: namespace)
        guard case .sent = await send(messaging, seeded, devices, fixture) else { return XCTFail("Première rotation") }
        XCTAssertEqual(server.epochPosts, 1)
        try fixture.keys.remove(conversationId: seeded.conversationId, ownerNamespace: namespace)
        let again = await send(messaging, seeded, devices, fixture, requestId: "message_01J7ABCD00000002")
        guard case .failure(let failure) = again else { return XCTFail("Erreur attendue : \(again)") }
        XCTAssertTrue(E2EEV2MessageSenderV2.isEpochKeyMissing(failure))
        XCTAssertEqual(server.epochPosts, 1, "Aucune seconde rotation dans les 10 minutes")
        XCTAssertEqual(server.sentEnvelopes.count, 1)
    }

    func testALockedVaultNeverRotates() async throws {
        let fixture = try E2EEV2AccountFixture(); defer { fixture.close() }
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices)
        let server = try Wave4EpochServer(fixture, seeded: seeded)
        MockURLProtocol.requestHandler = server.handle
        let locked = Wave4LockableStore(fixture.vault)
        let messaging = try makeMessaging(fixture, keys: E2EEV2EpochKeyStore(tokenStore: locked))
        locked.isLocked = true
        let result = await send(messaging, seeded, devices, fixture)
        guard case .failure(let failure) = result else { return XCTFail("Erreur attendue : \(result)") }
        XCTAssertFalse(E2EEV2MessageSenderV2.isEpochKeyMissing(failure), "Illisible n'est pas absent : réessayer plus tard")
        XCTAssertEqual(server.epochPosts, 0)
        XCTAssertTrue(server.sentEnvelopes.isEmpty)
    }

    func testAnEpochThatChangedInTheMeantimeIsKeptWithoutRotation() async throws {
        let (fixture, seeded, server, messaging, devices) = try make()
        defer { fixture.close() }
        // Un autre appareil a tourné entre-temps : l'époque 2 et sa clé arrivent avec la relève.
        let box = Wave4SeededBox(seeded)
        server.onEpochRead = { try? fixture.advance(box.seeded, to: 2, epochKey: Data(repeating: 9, count: 32)) }
        try fixture.keys.remove(conversationId: seeded.conversationId, ownerNamespace: fixture.session.ownerNamespace)
        let result = await send(messaging, seeded, devices, fixture)
        guard case .sent = result else { return XCTFail("Envoyé : \(result)") }
        XCTAssertEqual(server.epochPosts, 0, "Ne pas tourner quand l'époque a changé")
        XCTAssertEqual(server.sentEnvelopes.last?.envelope.epochNumber, 2)
        XCTAssertEqual(server.sentEnvelopes.map(\.envelope.clientRequestId), [requestId])
    }

    // MARK: Aides

    private func send(
        _ messaging: E2EEV2ConversationMessagingV2, _ seeded: E2EEV2SeededConversation,
        _ devices: E2EEV2CertifiedDeviceSet, _ fixture: E2EEV2AccountFixture, requestId: String? = nil
    ) async -> E2EEV2MessageSendResultV2 {
        await messaging.send(
            .init(body: .text("Salut"), replyToRef: nil, mentions: [], ttlSeconds: 0),
            clientRequestId: requestId ?? self.requestId, conversationId: seeded.conversationId, isGroup: false,
            devices: devices, expectedOwnerScopeId: fixture.session.ownerScopeId
        )
    }

    private func make(hidesEnvelope: Bool = false) throws -> (E2EEV2AccountFixture, E2EEV2SeededConversation, Wave4EpochServer, E2EEV2ConversationMessagingV2, E2EEV2CertifiedDeviceSet) {
        let fixture = try E2EEV2AccountFixture()
        let phone = E2EEV2TestRemote(user: bruno, device: "device_bruno_android_01J7ABCD")
        let devices = fixture.deviceSet(adding: [phone.device])
        let seeded = try fixture.seedConversation(with: bruno, devices: devices)
        let server = try Wave4EpochServer(fixture, seeded: seeded)
        server.hidesEnvelope = hidesEnvelope
        MockURLProtocol.requestHandler = server.handle
        return (fixture, seeded, server, try makeMessaging(fixture, keys: fixture.keys), devices)
    }

    private func makeMessaging(_ fixture: E2EEV2AccountFixture, keys: E2EEV2EpochKeyStore) throws -> E2EEV2ConversationMessagingV2 {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wave4-" + UUID().uuidString, isDirectory: true)
        directories.append(directory)
        return E2EEV2ConversationMessagingV2(
            api: fixture.api, identityStore: fixture.identity, keyStore: keys, stateStore: fixture.states,
            ledgerStore: try E2EEV2MessageLedgerStore(baseDirectory: directory.appendingPathComponent("ledger")),
            messageStore: E2EEV2MessageStoreV2(rootURL: directory.appendingPathComponent("messages"), keyStore: InMemoryTokenStore()),
            expectedSession: fixture.session
        )
    }
}

private final class Wave4SeededBox: @unchecked Sendable {
    let seeded: E2EEV2SeededConversation
    init(_ seeded: E2EEV2SeededConversation) { self.seeded = seeded }
}

/// Coffre qui répond « verrouillé » pour les clés d'époque quand on le demande.
private final class Wave4LockableStore: TokenStore, @unchecked Sendable {
    private let inner: TokenStore
    private let lock = NSLock()
    private var locked = false
    struct Locked: Error {}

    init(_ inner: TokenStore) { self.inner = inner }

    var isLocked: Bool {
        get { lock.withLock { locked } }
        set { lock.withLock { locked = newValue } }
    }

    func string(for key: String) throws -> String? {
        if isLocked, key.hasPrefix("epoch-v2") { throw Locked() }
        return try inner.string(for: key)
    }
    func set(_ value: String, for key: String, accessibility: KeychainAccessibility) throws {
        try inner.set(value, for: key, accessibility: accessibility)
    }
    func remove(_ key: String) throws { try inner.remove(key) }
    func keys(withPrefix prefix: String) throws -> [String] { try inner.keys(withPrefix: prefix) }
    func removeAll() throws { try inner.removeAll() }
}

/// Faux serveur des seules routes que la reprise touche : chaîne, époque courante, rotation, envoi.
private final class Wave4EpochServer: @unchecked Sendable {
    private let lock = NSLock()
    private let conversationId: String
    private let ownDeviceId: String
    private let chain: [E2EEV2SignedString]
    private var current: Data
    private var epochs = 0
    private var envelopes: [E2EEV2SignedMessageEnvelopeV2] = []
    private var hides = false
    private var hook: (@Sendable () -> Void)?

    init(_ fixture: E2EEV2AccountFixture, seeded: E2EEV2SeededConversation) throws {
        conversationId = seeded.conversationId
        ownDeviceId = fixture.descriptor.deviceId
        chain = try fixture.states.membershipChain(conversationId: seeded.conversationId, ownerNamespace: fixture.session.ownerNamespace)
        current = seeded.servedCurrent
    }

    var epochPosts: Int { lock.withLock { epochs } }
    var sentEnvelopes: [E2EEV2SignedMessageEnvelopeV2] { lock.withLock { envelopes } }
    /// L'enveloppe de cet appareil n'est plus servie : elle ne peut plus s'ouvrir.
    var hidesEnvelope: Bool {
        get { lock.withLock { hides } }
        set { lock.withLock { hides = newValue } }
    }
    /// Appelé à chaque lecture de l'époque courante.
    var onEpochRead: (@Sendable () -> Void)? {
        get { lock.withLock { hook } }
        set { lock.withLock { hook = newValue } }
    }

    func handle(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        if let ack = E2EEV2AccountFixture.ackResponse(request) { return ack }
        let path = request.url?.path ?? ""
        let post = request.httpMethod == "POST"
        if path.hasSuffix("/epochs/current"), !post {
            onEpochRead?()
            lock.lock(); defer { lock.unlock() }
            guard hides, var object = try E2EEV2CanonicalJSON.parseStrict(current).objectValue else {
                return E2EEV2AccountFixture.response(request, current)
            }
            object["envelope"] = .null
            return E2EEV2AccountFixture.response(request, E2EEV2CanonicalJSON.encode(.object(object)))
        }
        lock.lock(); defer { lock.unlock() }
        if path.hasSuffix("/membership"), !post {
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let after = query.first { $0.name == "after" }?.value.flatMap(Int.init) ?? 0
            return respond(request, .object(["changes": .array(chain.dropFirst(after).map(E2EEV2MembershipChange.json)), "hasMore": .bool(false)]))
        }
        if path.hasSuffix("/epochs"), post {
            let body = try XCTUnwrap(try E2EEV2CanonicalJSON.parseStrict(E2EEV2AccountFixture.rawBody(request)).objectValue)
            let number = try XCTUnwrap(body["epochNumber"]?.stringValue)
            let list = try XCTUnwrap(body["envelopes"]?.arrayValue)
            let own = try XCTUnwrap(list.first { $0.objectValue?["recipientDeviceId"]?.stringValue == ownDeviceId })
            let epoch: E2EEV2JSON = .object([
                "id": .string("epoch_fake_00000000000" + number), "epochNumber": .string(number), "status": .string("active"),
                "createdAt": .string("2026-10-01T06:30:00.000Z"),
            ])
            current = E2EEV2CanonicalJSON.encode(.object([
                "conversationId": .string(conversationId), "epoch": epoch,
                "manifest": try XCTUnwrap(body["manifest"]), "envelope": own,
            ]))
            epochs += 1
            return respond(request, .object(["epoch": epoch, "recipientCount": .string(String(list.count))]))
        }
        if path.hasSuffix("/messages"), post {
            let signed = try XCTUnwrap(E2EEV2SignedMessageEnvelopeV2.parse(E2EEV2AccountFixture.rawBody(request)))
            envelopes.append(signed)
            return respond(request, .object([
                "envelopeId": .string("envelope_fake_0000000\(envelopes.count)"), "clientRequestId": .string(signed.envelope.clientRequestId),
                "serverTagB64": .string(Data(repeating: 9, count: 32).base64EncodedString()),
                "serverTimeMs": .string(String(Int64(Date().timeIntervalSince1970 * 1_000))), "keyId": .string("server_tag_key_01J7ABCD"),
            ]))
        }
        XCTFail("Route inattendue : \(request.httpMethod ?? "") \(path)")
        return E2EEV2AccountFixture.response(request, Data("{}".utf8), status: 404)
    }

    private func respond(_ request: URLRequest, _ value: E2EEV2JSON) -> (HTTPURLResponse, Data) {
        E2EEV2AccountFixture.response(request, E2EEV2CanonicalJSON.encode(value))
    }
}
