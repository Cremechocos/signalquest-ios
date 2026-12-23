import XCTest
@testable import SignalQuest

/// Vague 7, appels : phrases d'erreur maison, durée dans la langue de l'app, reçu de retrait du jeton VoIP.
final class Wave7CallMessagesTests: XCTestCase {
    func testMicrophoneOrCameraDeniedOffersTheSettings() {
        XCTAssertTrue(CallMediaErrorText.deviceError(microphoneDenied: true, cameraDenied: false).opensSettings)
        XCTAssertTrue(CallMediaErrorText.deviceError(microphoneDenied: false, cameraDenied: true).opensSettings)
        XCTAssertTrue(CallMediaErrorText.deviceError(microphoneDenied: true, cameraDenied: true).opensSettings)
    }

    func testOtherDeviceFailureDoesNotPretendSettingsFixIt() {
        let message = CallMediaErrorText.deviceError(microphoneDenied: false, cameraDenied: false)
        XCTAssertFalse(message.opensSettings)
        XCTAssertFalse(message.text.hasPrefix("Media device error"), "Le texte du SDK ne s'affiche jamais")
    }

    func testCallDurationKeepsASpaceBeforeTheUnitInEveryLanguage() {
        for identifier in ["fr", "en"] {
            let label = CallThreadEvent.durationLabel(180, locale: Locale(identifier: identifier))
            XCTAssertTrue(label.unicodeScalars.contains { CharacterSet.whitespaces.contains($0) }, "\(identifier) : \(label)")
            XCTAssertTrue(label.contains("3"), label)
        }
    }

    func testCallDurationTruncatesToWholeMinutes() {
        let locale = Locale(identifier: "fr")
        XCTAssertEqual(
            CallThreadEvent.durationLabel(119, locale: locale),
            CallThreadEvent.durationLabel(60, locale: locale)
        )
        XCTAssertNotEqual(
            CallThreadEvent.durationLabel(59, locale: locale),
            CallThreadEvent.durationLabel(60, locale: locale)
        )
    }
}

@MainActor
final class Wave7VoIPTokenReceiptTests: XCTestCase {
    private let environment = "test"
    private let deviceID = "device-1"
    private let token = "voip-token-1"

    private final class World {
        var session: LocalAccountSession? = LocalAccountSession(ownerScopeId: "user:a", sessionId: "s1")
        var secrets: [String]
        var registerCalls = 0
        var sessionRevokes = 0
        var sessionRevokeFails = false
        var receiptRevokes: [String] = []
        var receiptOutcome: VoIPTokenReceipts.Revocation = .done
        var receiptGate: Gate?
        var registerGate: Gate?
        var events: [String] = []
        var onRegister: (() -> Void)?
        var onSessionRevoke: (() -> Void)?
        var ownerOverride: String?
        var includesReceipt = true
        init(secrets: [String]) { self.secrets = secrets }
    }

    @MainActor private final class Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        func wait() async { await withCheckedContinuation { continuation = $0 } }
        func open() { continuation?.resume(); continuation = nil }
    }

    private func owner(_ user: String) -> String { PushOwnerScope.id(for: user) }

    private func makeReceipts(_ world: World, identity: InstallationIdentity) -> VoIPTokenReceipts {
        let env = environment
        let device = deviceID
        let transport = VoIPTokenReceipts.Transport(
            register: { _ in
                world.registerCalls += 1
                world.events.append("register")
                world.onRegister?()
                let user = world.session.map { String($0.ownerScopeId.dropFirst(5)) } ?? "a"
                if let gate = world.registerGate { await gate.wait() }
                var json: [String: Any] = ["success": true, "deviceId": device, "environment": env]
                if world.includesReceipt, !world.secrets.isEmpty {
                    json["ownerScope"] = world.ownerOverride ?? PushOwnerScope.id(for: user)
                    json["revocationSecret"] = world.secrets.removeFirst()
                }
                let data = try JSONSerialization.data(withJSONObject: json)
                return try JSONDecoder().decode(DevicePushRegistrationResponse.self, from: data)
            },
            revokeWithSession: { _ in
                world.sessionRevokes += 1
                world.onSessionRevoke?()
                if world.sessionRevokeFails { throw URLError(.notConnectedToInternet) }
            },
            revokeWithReceipt: { _, secret, _ in
                world.events.append("revoke:start")
                if let gate = world.receiptGate { await gate.wait() }
                world.receiptRevokes.append(secret)
                world.events.append("revoke:end")
                return world.receiptOutcome
            }
        )
        return VoIPTokenReceipts(
            identity: identity, transport: transport, deviceID: device, environment: env, session: { world.session }
        )
    }

    private func fixture(secrets: [String] = ["secret-1", "secret-2"]) -> (World, InstallationIdentity, VoIPTokenReceipts) {
        let world = World(secrets: secrets)
        let identity = InstallationIdentity(store: InMemoryTokenStore())
        return (world, identity, makeReceipts(world, identity: identity))
    }

    func testReceiptIsKeptAndTheLatestReplacesThePrevious() async {
        let (world, identity, receipts) = fixture()
        let first = await receipts.register(token: token)
        XCTAssertEqual(first, .registered(receipt: true))
        XCTAssertTrue(receipts.holdsReceipt(for: token))
        XCTAssertEqual(identity.registration(ownerScopeId: owner("a"), kind: .voip)?.revocationSecret, "secret-1")
        _ = await receipts.register(token: token)
        XCTAssertEqual(identity.registration(ownerScopeId: owner("a"), kind: .voip)?.revocationSecret, "secret-2")
        XCTAssertNil(identity.registration(ownerScopeId: owner("a")), "Le jeton de notifications n'est pas touché")
        XCTAssertEqual(world.registerCalls, 2)
    }

    func testReceiptForAnotherAccountIsNotKept() async {
        let (world, identity, receipts) = fixture()
        world.ownerOverride = owner("someone-else")
        let result = await receipts.register(token: token)
        XCTAssertEqual(result, .registered(receipt: false))
        XCTAssertNil(identity.registration(ownerScopeId: owner("a"), kind: .voip))
    }

    func testOldServerGivesNoReceiptAndNothingIsStored() async {
        let (world, identity, receipts) = fixture()
        world.includesReceipt = false
        let result = await receipts.register(token: token)
        XCTAssertEqual(result, .registered(receipt: false))
        XCTAssertFalse(receipts.holdsReceipt(for: token))
        XCTAssertTrue(identity.pendingRevocations(kind: .voip).isEmpty)
    }

    func testUpdatedPhoneSendsOnceMoreThenStopsWhenServerGivesNoReceipt() throws {
        let suite = "wave7-voip-sync-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let record = VoIPTokenSyncRecord(defaults: defaults)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        record.markSynced("fp", now: now) // enregistrement d'avant la mise à jour
        XCTAssertTrue(record.isSynced("fp", now: now, receiptHeld: true))
        XCTAssertFalse(record.isSynced("fp", now: now, receiptHeld: false), "Un envoi de plus pour obtenir le reçu")
        record.markSynced("fp", now: now, receiptIssued: false)
        XCTAssertTrue(record.isSynced("fp", now: now, receiptHeld: false), "Le serveur n'en donne pas : pas de boucle")
        XCTAssertFalse(record.isSynced("fp", now: now.addingTimeInterval(VoIPTokenSyncRecord.maximumAge), receiptHeld: false))
    }

    func testSignOutOfflineQueuesTheReceiptAndReplayRemovesTheToken() async {
        let (world, identity, receipts) = fixture()
        _ = await receipts.register(token: token)
        world.receiptOutcome = .retryLater
        await receipts.unregister(token: token, serverReachable: false, deadline: .seconds(1))
        XCTAssertEqual(world.sessionRevokes, 0, "Hors ligne : aucune requête de session")
        XCTAssertNil(identity.registration(ownerScopeId: owner("a"), kind: .voip))
        XCTAssertEqual(identity.pendingRevocations(kind: .voip).map(\.revocationSecret), ["secret-1"])
        XCTAssertTrue(identity.pendingRevocations().isEmpty, "La file des notifications reste séparée")

        world.session = nil // sans compte connecté
        world.receiptOutcome = .done
        world.receiptRevokes.removeAll()
        await receipts.retryPendingRevocations()
        XCTAssertEqual(world.receiptRevokes, ["secret-1"])
        XCTAssertTrue(identity.pendingRevocations(kind: .voip).isEmpty)
    }

    func testSignOutOnlineWithSessionLeavesNothingPending() async {
        let (world, identity, receipts) = fixture()
        _ = await receipts.register(token: token)
        await receipts.unregister(token: token, serverReachable: true, deadline: .seconds(1))
        XCTAssertEqual(world.sessionRevokes, 1)
        XCTAssertTrue(identity.pendingRevocations(kind: .voip).isEmpty)
        XCTAssertNil(identity.registration(ownerScopeId: owner("a"), kind: .voip))
    }

    func testFailedSessionRemovalFallsBackToTheReceipt() async {
        let (world, identity, receipts) = fixture()
        _ = await receipts.register(token: token)
        world.sessionRevokeFails = true
        world.receiptOutcome = .retryLater
        await receipts.unregister(token: token, serverReachable: true, deadline: .seconds(1))
        XCTAssertEqual(identity.pendingRevocations(kind: .voip).count, 1)
    }

    func testRejectedReceiptIsDroppedAndNeverRetried() async {
        let (world, identity, receipts) = fixture()
        _ = await receipts.register(token: token)
        world.receiptOutcome = .rejected
        await receipts.unregister(token: token, serverReachable: false, deadline: .seconds(1))
        XCTAssertTrue(identity.pendingRevocations(kind: .voip).isEmpty, "401 : abandonné")
        await receipts.retryPendingRevocations()
        XCTAssertEqual(world.receiptRevokes.count, 1)
    }

    func testOutageKeepsTheReceiptForALaterReplay() async {
        let (world, identity, receipts) = fixture()
        _ = await receipts.register(token: token)
        world.receiptOutcome = .retryLater
        await receipts.unregister(token: token, serverReachable: false, deadline: .seconds(1))
        await receipts.retryPendingRevocations()
        XCTAssertEqual(identity.pendingRevocations(kind: .voip).count, 1, "Panne : le reçu reste")
        world.receiptOutcome = .done
        await receipts.retryPendingRevocations()
        XCTAssertTrue(identity.pendingRevocations(kind: .voip).isEmpty)
    }

    func testReconnectingTheSameAccountClearsThePendingRemoval() async {
        let (world, identity, receipts) = fixture(secrets: ["secret-1", "secret-2"])
        _ = await receipts.register(token: token)
        world.receiptOutcome = .retryLater
        await receipts.unregister(token: token, serverReachable: false, deadline: .seconds(1))
        XCTAssertEqual(identity.pendingRevocations(kind: .voip).count, 1)

        world.receiptRevokes.removeAll()
        world.session = LocalAccountSession(ownerScopeId: "user:a", sessionId: "s2")
        let result = await receipts.register(token: token)
        XCTAssertEqual(result, .registered(receipt: true))
        XCTAssertTrue(identity.pendingRevocations(kind: .voip).isEmpty, "Sinon un rejeu ferait taire l'iPhone")
        world.receiptOutcome = .done
        await receipts.retryPendingRevocations()
        XCTAssertTrue(world.receiptRevokes.isEmpty)
        XCTAssertEqual(identity.registration(ownerScopeId: owner("a"), kind: .voip)?.revocationSecret, "secret-2")
    }

    func testAnotherAccountRegisteringTheSameTokenClearsThePendingRemoval() async {
        let (world, identity, receipts) = fixture(secrets: ["secret-a", "secret-b"])
        _ = await receipts.register(token: token)
        world.receiptOutcome = .retryLater
        await receipts.unregister(token: token, serverReachable: false, deadline: .seconds(1))
        world.receiptRevokes.removeAll()
        world.session = LocalAccountSession(ownerScopeId: "user:b", sessionId: "s3")
        _ = await receipts.register(token: token)
        XCTAssertTrue(identity.pendingRevocations(kind: .voip).isEmpty)
        XCTAssertEqual(identity.registration(ownerScopeId: owner("b"), kind: .voip)?.revocationSecret, "secret-b")
        world.receiptOutcome = .done
        await receipts.retryPendingRevocations()
        XCTAssertTrue(world.receiptRevokes.isEmpty)
    }

    func testSessionChangingDuringRegistrationQueuesTheReceipt() async {
        let (world, identity, receipts) = fixture()
        world.receiptOutcome = .retryLater
        world.onRegister = { world.session = nil }
        let result = await receipts.register(token: token)
        XCTAssertEqual(result, .sessionChanged)
        XCTAssertNil(identity.registration(ownerScopeId: owner("a"), kind: .voip))
        XCTAssertEqual(identity.pendingRevocations(kind: .voip).map(\.revocationSecret), ["secret-1"])
        XCTAssertEqual(world.events, ["register", "revoke:start", "revoke:end"], "Le rejeu part aussitôt")
    }

    /// La session locale peut tourner sans déconnexion (clé de chiffrement créée) : le compte reste
    /// connecté, son jeton ne doit pas être retiré.
    func testRotatedLocalSessionOfTheSameAccountKeepsTheTokenRegistered() async {
        let (world, identity, receipts) = fixture()
        world.onRegister = { world.session = LocalAccountSession(ownerScopeId: "user:a", sessionId: "s2") }
        let result = await receipts.register(token: token)
        XCTAssertEqual(result, .registered(receipt: true))
        XCTAssertTrue(world.receiptRevokes.isEmpty, "L'iPhone connecté doit continuer de sonner")
        XCTAssertTrue(identity.pendingRevocations(kind: .voip).isEmpty)
        XCTAssertTrue(receipts.holdsReceipt(for: token))
    }

    /// App fermée pendant la requête de déconnexion : le reçu est déjà dans la file, il partira au prochain lancement.
    func testReceiptIsQueuedBeforeTheOnlineRemovalAnswers() async {
        let (world, identity, receipts) = fixture()
        _ = await receipts.register(token: token)
        var queuedDuringRequest: [String?] = []
        world.onSessionRevoke = { queuedDuringRequest = identity.pendingRevocations(kind: .voip).map(\.revocationSecret) }
        await receipts.unregister(token: token, serverReachable: true, deadline: .seconds(1))
        XCTAssertEqual(queuedDuringRequest, ["secret-1"])
        XCTAssertTrue(identity.pendingRevocations(kind: .voip).isEmpty, "Retrait réussi : plus rien à rejouer")
        XCTAssertTrue(world.receiptRevokes.isEmpty)
    }

    func testReplayInFlightFinishesBeforeANewRegistrationStarts() async {
        let (world, identity, receipts) = fixture(secrets: ["secret-1", "secret-2"])
        _ = await receipts.register(token: token)
        world.receiptOutcome = .retryLater
        await receipts.unregister(token: token, serverReachable: false, deadline: .seconds(1))
        world.events.removeAll()

        let gate = Gate()
        world.receiptGate = gate
        world.receiptOutcome = .done
        let replay = Task { await receipts.retryPendingRevocations() }
        for _ in 0..<50 where !world.events.contains("revoke:start") { await Task.yield() }
        let registration = Task { await receipts.register(token: token) }
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(world.events, ["revoke:start"], "L'inscription attend la fin du rejeu")
        gate.open()
        await replay.value
        let result = await registration.value
        XCTAssertEqual(world.events, ["revoke:start", "revoke:end", "register"])
        XCTAssertEqual(result, .registered(receipt: true))
        XCTAssertTrue(receipts.holdsReceipt(for: token), "Réinscrit après le rejeu")
        XCTAssertTrue(identity.pendingRevocations(kind: .voip).isEmpty)
    }

    func testServerWithoutReceiptStillClearsThePendingRemovalOfTheSameAccount() async {
        let (world, identity, receipts) = fixture(secrets: ["secret-1"])
        _ = await receipts.register(token: token)
        world.receiptOutcome = .retryLater
        await receipts.unregister(token: token, serverReachable: false, deadline: .seconds(1))
        world.receiptRevokes.removeAll()
        world.session = LocalAccountSession(ownerScopeId: "user:a", sessionId: "s2")
        world.includesReceipt = false
        let result = await receipts.register(token: token)
        XCTAssertEqual(result, .registered(receipt: false))
        XCTAssertTrue(identity.pendingRevocations(kind: .voip).isEmpty)
        world.receiptOutcome = .done
        await receipts.retryPendingRevocations()
        XCTAssertTrue(world.receiptRevokes.isEmpty, "Reconnecté, l'iPhone ne se fait pas taire lui-même")
    }

    /// La déconnexion hors ligne n'attend qu'une seconde : le reçu doit déjà être dans la file, même si
    /// une inscription occupe encore la file des requêtes.
    func testOfflineSignOutQueuesTheReceiptBeforeAnythingElse() async {
        let (world, identity, receipts) = fixture()
        _ = await receipts.register(token: token)
        let gate = Gate()
        world.receiptGate = gate
        world.receiptOutcome = .retryLater
        let blocker = PushRegistrationRecord(ownerScopeId: owner("old"), token: "other", deviceID: deviceID,
                                             revocationSecret: "old", registeredAt: Date(timeIntervalSince1970: 0))
        identity.enqueuePendingRevocation(blocker, kind: .voip)
        let replay = Task { await receipts.retryPendingRevocations() }
        for _ in 0..<50 where !world.events.contains("revoke:start") { await Task.yield() }
        let signOut = Task { await receipts.unregister(token: token, serverReachable: false, deadline: .seconds(1)) }
        for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(identity.pendingRevocations(kind: .voip).contains { $0.revocationSecret == "secret-1" })
        world.receiptGate = nil
        gate.open()
        await replay.value
        await signOut.value
    }

    /// L'ancien reçu ne remplace pas celui qu'une inscription tardive vient de rendre.
    func testLateRegistrationReceiptWinsOverTheOldOne() async {
        let (world, identity, receipts) = fixture(secrets: ["secret-1", "secret-2"])
        _ = await receipts.register(token: token)
        world.receiptOutcome = .retryLater
        world.sessionRevokeFails = true
        let gate = Gate()
        world.registerGate = gate
        let token = token
        let late = Task { await receipts.register(token: token) }
        for _ in 0..<50 where world.registerCalls < 2 { await Task.yield() }
        // Déconnexion pendant l'inscription : l'ancien reçu entre en file, la session se ferme, puis le serveur répond.
        let signOut = Task { await receipts.unregister(token: token, serverReachable: true, deadline: .seconds(1)) }
        for _ in 0..<50 where identity.pendingRevocations(kind: .voip).isEmpty { await Task.yield() }
        XCTAssertEqual(identity.pendingRevocations(kind: .voip).map(\.revocationSecret), ["secret-1"])
        world.session = nil
        gate.open()
        let result = await late.value
        await signOut.value
        XCTAssertEqual(result, .sessionChanged)
        XCTAssertEqual(identity.pendingRevocations(kind: .voip).map(\.revocationSecret), ["secret-2"])
    }

    /// Avant le premier déverrouillage, le Keychain ne se lit pas : rien ne doit être effacé.
    func testUnreadableKeychainErasesNothing() {
        final class LockedStore: TokenStore, @unchecked Sendable {
            struct Locked: Error {}
            var values: [String: String] = [:]
            var locked = false
            func string(for key: String) throws -> String? { if locked { throw Locked() }; return values[key] }
            func set(_ value: String, for key: String, accessibility: KeychainAccessibility) throws { values[key] = value }
            func remove(_ key: String) throws { values[key] = nil }
            func keys(withPrefix prefix: String) throws -> [String] { values.keys.filter { $0.hasPrefix(prefix) } }
            func removeAll() throws { values.removeAll() }
        }
        let store = LockedStore()
        let identity = InstallationIdentity(store: store)
        let record = PushRegistrationRecord(ownerScopeId: owner("a"), token: "t", deviceID: "d",
                                            revocationSecret: "s", registeredAt: Date(timeIntervalSince1970: 0))
        for kind in [PushTokenKind.voip, .notification] {
            XCTAssertTrue(identity.saveRegistration(record, kind: kind))
            identity.enqueuePendingRevocation(record, kind: kind)
            store.locked = true
            XCTAssertNil(identity.registration(ownerScopeId: owner("a"), kind: kind))
            XCTAssertTrue(identity.pendingRevocations(kind: kind).isEmpty)
            store.locked = false
            XCTAssertEqual(identity.registration(ownerScopeId: owner("a"), kind: kind), record)
            XCTAssertEqual(identity.pendingRevocations(kind: kind), [record])
        }
    }

    func testReceiptsOfTheTwoTokenKindsUseSeparateStorage() {
        let identity = InstallationIdentity(store: InMemoryTokenStore())
        let record = PushRegistrationRecord(
            ownerScopeId: owner("a"), token: "t", deviceID: "d", revocationSecret: "s", registeredAt: Date(timeIntervalSince1970: 0)
        )
        identity.enqueuePendingRevocation(record, kind: .voip)
        XCTAssertEqual(identity.pendingRevocations(kind: .voip), [record])
        XCTAssertTrue(identity.pendingRevocations(kind: .notification).isEmpty)
        XCTAssertTrue(identity.saveRegistration(record, kind: .notification))
        XCTAssertEqual(identity.pendingRevocations(kind: .voip), [record], "Un jeton de notifications ne vide pas la file VoIP")
        XCTAssertNil(identity.registration(ownerScopeId: owner("a"), kind: .voip))
    }
}
