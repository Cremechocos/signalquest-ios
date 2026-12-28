import AVFAudio
import LiveKit
import XCTest
@testable import SignalQuest

/// Essai de bout en bout d'un appel chiffré v2 contre une pile serveur locale
/// et un `livekit-server` en boucle locale (plan 3, IOS-CALL) : deux comptes
/// déjà dotés d'une identité v2, un groupe v2, puis un appel audio. L'appelant
/// signe son descripteur et initie ; l'appelé voit l'appel dans `pending`, le
/// vérifie, répond ; chacun bâtit sa session LiveKit v2 (clé de trame, preuves
/// de jonction) ; l'appel prend fin. Rien n'est simulé côté réseau.
///
/// Opt-in : `TEST_RUNNER_SQ_E2EE_V2_CALL_QA_BASE_URL` (boucle locale),
/// `…_EMAILS` (deux comptes amis, identités déjà créées et gardées sous
/// `…_RUN`, par exemple par l'essai de messagerie) et `…_PASSWORD`.
final class E2EEV2LocalCallQATests: XCTestCase {
    private struct Account {
        let email: String
        let userId: String
        let token: String
        let run: String
        var vault: KeychainStore { KeychainStore(service: "fr.signalquest.ios.tests.e2ee.msg.\(run).\(userId)") }
    }

    private struct Session {
        let api: APIClient
        let messaging: E2EEV2MessagingRuntime
        let calls: E2EEV2CallRuntime
        let service: CallsService
        /// Lie la session à l'appareil par une requête signée qui consomme sa
        /// preuve, comme l'app au démarrage : sans cela, un appel chiffré ne
        /// sonne pas dans `pending`.
        let bind: @Sendable () async -> Bool
    }

    private func environment(_ name: String) -> String? {
        let values = ProcessInfo.processInfo.environment
        return values[name] ?? values["TEST_RUNNER_\(name)"]
    }

    private func login(email: String, password: String, base: URL, run: String) async throws -> Account {
        var request = URLRequest(url: base.appendingPathComponent("api/auth/login"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["email": email, "password": password])
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, "Connexion de \(email)")
        let cookie = try XCTUnwrap((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Set-Cookie"))
        let token = try XCTUnwrap(cookie.components(separatedBy: ";").first?.components(separatedBy: "=").dropFirst().joined(separator: "="))
        let user = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["user"] as? [String: Any])
        return Account(email: email, userId: try XCTUnwrap(user["id"] as? String), token: token, run: run)
    }

    /// Inscription au journal automatique, comme l'app à la connexion (E2EE-AUTO §4.1). La clé du journal de
    /// test demande `--qa-auto-log-vector-keys` et une app compilée vers la boucle locale.
    private func enroll(_ account: Account, api: APIClient) async throws {
        XCTAssertTrue(AppEnvironment.pinsAutoLogVectorKeysQA, "Clé du journal de test")
        // Interrupteur que l'app lit dans `version-policy` : le chiffrement automatique est actif, comme en production.
        E2EEV2ServerGate.autoActiveOverrideForTesting = true
        addTeardownBlock { E2EEV2ServerGate.autoActiveOverrideForTesting = nil }
        let store = E2EEV2DeviceIdentityStore(tokenStore: account.vault, allowsOwner: { _ in true }, identityChanged: { _ in })
        let outcome = await E2EEAutoEnrollment.runLive(api: api, label: "iPhone", identityStore: store, markerStore: account.vault)
        print("[QA appel croisé] inscription : \(outcome.map { "\($0)" } ?? "aucune")")
        XCTAssertEqual(outcome?.deviceAccepted, true, "Appareil inscrit")
    }

    private func become(_ account: Account, base: URL, root: URL) throws -> Session {
        LocalAccountScope.deactivate()
        LocalAccountScope.activate(userId: account.userId)
        let credentials = CredentialStore(tokenStore: KeychainStore(service: "fr.signalquest.ios.tests.e2ee.call.\(account.run).\(account.userId).auth"))
        try credentials.setAccessToken(account.token)
        let config = AppConfig(environment: .test, appBaseURL: base, apiBaseURL: base, debugLogsEnabled: false)
        let api = APIClient(config: config, credentials: credentials, session: APIClient.makeSession())
        let vault = account.vault
        // Deux comptes dans un même processus : chaque coffre signe pour son
        // compte même quand l'autre est le compte courant (preuves de jonction).
        let identity = E2EEV2DeviceIdentityStore(tokenStore: vault, allowsOwner: { _ in true }, identityChanged: { _ in })
        let keys = E2EEV2EpochKeyStore(tokenStore: vault)
        let states = E2EEV2ConversationStateStore(tokenStore: vault)
        let accounts = E2EEV2AccountIdentityStore(tokenStore: vault)
        let pins = E2EEV2TrustPinStore(tokenStore: vault)
        let folder = root.appendingPathComponent(account.userId, isDirectory: true)
        let messaging = E2EEV2MessagingRuntime(
            api: api, identityStore: identity, keyStore: keys, stateStore: states,
            accountIdentityStore: accounts, pins: pins,
            messageStores: {
                (E2EEV2MessageStoreV2(rootURL: folder.appendingPathComponent("store"), keyStore: vault),
                 try E2EEV2MessageLedgerStore(baseDirectory: folder.appendingPathComponent("ledger")))
            },
            notificationContext: { nil }, ignoresGates: true
        )
        let calls = E2EEV2CallRuntime(
            members: { await messaging.callMembers(conversationId: $0, synchronizing: $1) },
            identityStore: identity, keyStore: keys, stateStore: states,
            nonces: E2EEV2CallNonceLedger(fileURL: nil), contextStore: { nil },
            controlPlaneOpen: { true }, mediaOpen: { url in ["127.0.0.1", "localhost"].contains(url.host ?? "") }
        )
        let requirements = E2EEV2RotationRequirementsClient(
            api: api, identityStore: identity, expectedSession: try XCTUnwrap(LocalAccountScope.sessionSnapshot())
        )
        let ownerScopeId = "user:\(account.userId)"
        return Session(
            api: api, messaging: messaging, calls: calls,
            service: CallsService(api: api, e2eeTransport: E2EEV2APITransport(api: api, identityStore: identity)),
            bind: {
                if case .success = await requirements.pending(expectedOwnerScopeId: ownerScopeId) { return true }
                return false
            }
        )
    }

    func testAnEncryptedCallIsSignedRungVerifiedAnsweredAndJoined() async throws {
        guard let rawBase = environment("SQ_E2EE_V2_CALL_QA_BASE_URL"), let base = URL(string: rawBase),
              ["127.0.0.1", "localhost", "::1"].contains(base.host ?? ""),
              let emails = environment("SQ_E2EE_V2_CALL_QA_EMAILS")?.split(separator: ",").map(String.init), emails.count == 2,
              let password = environment("SQ_E2EE_V2_CALL_QA_PASSWORD"),
              let run = environment("SQ_E2EE_V2_CALL_QA_RUN") else {
            throw XCTSkip("Essai d'appel v2 local non demandé")
        }
        let previousUserId = LocalAccountScope.currentUserId
        E2EEV2CapabilitiesPublicationStore.announcesCallsForLocalQA = true
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(run, isDirectory: true)
            .appendingPathComponent("v2", isDirectory: true)
        defer {
            E2EEV2CapabilitiesPublicationStore.announcesCallsForLocalQA = false
            LocalAccountScope.deactivate()
            if let previousUserId { LocalAccountScope.activate(userId: previousUserId) }
        }
        let caller = try await login(email: emails[0], password: password, base: base, run: run)
        let callee = try await login(email: emails[1], password: password, base: base, run: run)

        // 1. Chacun lie sa session à son appareil par une requête signée ; le
        //    serveur fait sonner les appareils actifs du journal (E2EE-AUTO §7.3).
        for person in [callee, caller] {
            let session = try become(person, base: base, root: root)
            guard await session.bind() else { return XCTFail("Session de \(person.email)") }
        }

        // 2. L'appelant crée un groupe v2 et signe son descripteur.
        var session = try become(caller, base: base, root: root)
        let created = await session.messaging.create(participantIds: [callee.userId], isGroup: true, title: "QA appel", excludesWeb: false)
        guard case .created(let conversationId, _) = created else { return XCTFail("Création v2 : \(created)") }
        XCTAssertTrue(session.calls.canStart(conversationId: conversationId))
        guard case .prepared(let descriptor) = session.calls.prepareOutgoing(conversationId: conversationId) else {
            return XCTFail("Descripteur de l'appelant")
        }
        let initiated = try await session.service.initiate(conversationId: conversationId, mode: "audio", e2ee: descriptor)
        XCTAssertEqual(initiated.id, descriptor.descriptor.callId, "L'appel porte l'identifiant tiré par l'appelant")
        XCTAssertEqual(initiated.e2eeV2, descriptor)
        let callId = initiated.id
        let callerURL = try XCTUnwrap(initiated.liveKitUrl)
        let callerMedia = try await session.calls.liveKitSession(for: descriptor, liveKitURL: callerURL)

        // 3. L'appelé lie sa session, voit l'appel sans nom servi, le vérifie et répond.
        session = try become(callee, base: base, root: root)
        _ = await session.messaging.callMembers(conversationId: conversationId, synchronizing: true)
        let pending = try await session.service.pending()
        let ringing = try XCTUnwrap(pending.first { $0.id == callId }, "L'appel chiffré sonne chez l'appelé")
        XCTAssertEqual(ringing.e2eeV2, descriptor, "Le descripteur relayé tel quel")
        let verification = await session.calls.verify(descriptor, conversationId: conversationId, callId: callId, ringing: true)
        XCTAssertEqual(verification, .verified(descriptor.descriptor))
        let answered = try await session.service.answer(callId: callId, e2ee: true)
        XCTAssertEqual(answered.e2eeV2, descriptor)
        let calleeURL = try XCTUnwrap(answered.liveKitUrl)
        let calleeMedia = try await session.calls.liveKitSession(for: descriptor, liveKitURL: calleeURL)
        XCTAssertNotNil(answered.liveKitToken)

        // 3 bis. Média réel : les deux appareils rejoignent le LiveKit local avec
        // leurs jetons, se prouvent l'un à l'autre, puis échangent une donnée chiffrée.
        try await Self.exchange(caller: (initiated, callerMedia), callee: (answered, calleeMedia))

        // 4. Une seconde réponse ne gagne pas.
        do {
            _ = try await session.service.answer(callId: callId, e2ee: true)
            XCTFail("Une seconde réponse doit être refusée")
        } catch {
            XCTAssertEqual(error as? CallsServiceError, .refused(code: "CALL_PARTICIPANT_ALREADY_ANSWERED"))
        }

        // 5. Fin de l'appel des deux côtés.
        try await session.service.end(callId: callId)
        session = try become(caller, base: base, root: root)
        try await session.service.end(callId: callId)
    }

    /// Appel croisé iOS ↔ Android (plan 3, X-1) : iOS crée un groupe v2 avec
    /// le compte appelé, initie un appel chiffré et écrit la passation
    /// (`…_HANDOFF`) ; l'appareil Android de l'appelé le vérifie, répond et
    /// rejoint. Chacun prouve sa jonction, puis échange un paquet chiffré sur
    /// `sq.qa.cross` ; iOS n'accepte que celui de l'identité prouvée de l'appelé.
    func testACrossPlatformEncryptedCallIsAnsweredAndProvenByAnotherPlatform() async throws {
        guard let rawBase = environment("SQ_E2EE_V2_CROSS_CALL_BASE_URL"), let base = URL(string: rawBase),
              ["127.0.0.1", "localhost", "::1"].contains(base.host ?? ""),
              let callerEmail = environment("SQ_E2EE_V2_CROSS_CALL_CALLER_EMAIL"),
              let calleeEmail = environment("SQ_E2EE_V2_CROSS_CALL_CALLEE_EMAIL"),
              let password = environment("SQ_E2EE_V2_CROSS_CALL_PASSWORD"),
              let run = environment("SQ_E2EE_V2_CROSS_CALL_RUN"),
              let handoff = environment("SQ_E2EE_V2_CROSS_CALL_HANDOFF") else {
            throw XCTSkip("Appel croisé local non demandé")
        }
        let wait = TimeInterval(environment("SQ_E2EE_V2_CROSS_CALL_WAIT_SECONDS").flatMap(Int.init) ?? 300)
        let previousUserId = LocalAccountScope.currentUserId
        E2EEV2CapabilitiesPublicationStore.announcesCallsForLocalQA = true
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(run, isDirectory: true)
            .appendingPathComponent("v2", isDirectory: true)
        defer {
            E2EEV2CapabilitiesPublicationStore.announcesCallsForLocalQA = false
            LocalAccountScope.deactivate()
            if let previousUserId { LocalAccountScope.activate(userId: previousUserId) }
        }
        let caller = try await login(email: callerEmail, password: password, base: base, run: run)
        // Seulement pour l'identifiant de l'appelé : aucun appareil n'est créé pour lui ici.
        let calleeUserId = try await login(email: calleeEmail, password: password, base: base, run: run).userId

        let session = try become(caller, base: base, root: root)
        try await enroll(caller, api: session.api)
        guard await session.bind() else { return XCTFail("Session de l'appelant") }
        // Une conversation v2 existante (`…_CONVERSATION`), synchronisée, ou un groupe neuf.
        let conversationId: String
        if let existing = environment("SQ_E2EE_V2_CROSS_CALL_CONVERSATION"), !existing.isEmpty {
            conversationId = existing
            _ = await session.messaging.callMembers(conversationId: existing, synchronizing: true)
        } else {
            let created = await session.messaging.create(participantIds: [calleeUserId], isGroup: true, title: "QA appel croisé", excludesWeb: false)
            guard case .created(let newId, _) = created else { return XCTFail("Création v2 : \(created)") }
            conversationId = newId
        }
        XCTAssertTrue(session.calls.canStart(conversationId: conversationId),
                      "Tous les appareils certifiés de l'appelé doivent annoncer « appels »")
        guard case .prepared(let descriptor) = session.calls.prepareOutgoing(conversationId: conversationId) else {
            return XCTFail("Descripteur de l'appelant")
        }
        let initiated = try await session.service.initiate(conversationId: conversationId, mode: "audio", e2ee: descriptor)
        let media = try await session.calls.liveKitSession(for: descriptor, liveKitURL: try XCTUnwrap(initiated.liveKitUrl))
        defer { Task { try? await session.service.end(callId: initiated.id) } }

        let handoffURL = URL(fileURLWithPath: handoff)
        try FileManager.default.createDirectory(at: handoffURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: [
            "conversationId": conversationId, "callId": initiated.id, "callerUserId": caller.userId,
            "callerDeviceId": descriptor.descriptor.callerDeviceId, "livekitIdentity": initiated.livekitIdentity ?? "",
            "calleeUserId": calleeUserId, "createdAtMs": descriptor.descriptor.createdAtMs,
            "passage": environment("SQ_E2EE_V2_CROSS_CALL_PASSAGE") ?? "",
        ], options: [.sortedKeys]).write(to: handoffURL, options: .atomic)

        if environment("SQ_E2EE_V2_CROSS_CALL_MEDIA") == "0" {
            // Étape sans média : le banc de l'autre plateforme vérifie le descripteur,
            // répond signé, puis écrit son reçu à côté de la passation.
            let answer = handoffURL.deletingLastPathComponent().appendingPathComponent("answer.json")
            let deadline = Date().addingTimeInterval(wait)
            var receipt: [String: Any]?
            while receipt == nil, Date() < deadline {
                try await Task.sleep(for: .seconds(1))
                receipt = (try? Data(contentsOf: answer)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                if receipt?["callId"] as? String != initiated.id { receipt = nil }
            }
            let received = try XCTUnwrap(receipt, "Reçu de l'appelé")
            XCTAssertEqual(received["descriptorVerified"] as? Bool, true, "Descripteur vérifié par l'appelé")
            XCTAssertEqual(received["answered"] as? Bool, true, "Réponse signée acceptée par le serveur : \(received)")
        } else {
            try await Self.crossExchange(call: initiated, media: media, calleeUserId: calleeUserId, wait: wait, service: session.service, api: session.api, descriptor: descriptor)
        }
        try await session.service.end(callId: initiated.id)
    }

    /// Sens inverse (plan 3, X-1) : l'autre plateforme appelle. Elle écrit sa
    /// passation (`…_INBOUND`, avec `callId` et `conversationId`) ; iOS voit
    /// l'appel dans `pending`, synchronise la conversation v2, vérifie le
    /// descripteur à la sonnerie, répond signé et rejoint avec sa preuve.
    func testAnEncryptedCallFromAnotherPlatformIsVerifiedAnsweredAndJoined() async throws {
        guard let rawBase = environment("SQ_E2EE_V2_CROSS_CALL_BASE_URL"), let base = URL(string: rawBase),
              ["127.0.0.1", "localhost", "::1"].contains(base.host ?? ""),
              let calleeEmail = environment("SQ_E2EE_V2_CROSS_CALL_CALLEE_EMAIL"),
              let callerEmail = environment("SQ_E2EE_V2_CROSS_CALL_CALLER_EMAIL"),
              let password = environment("SQ_E2EE_V2_CROSS_CALL_PASSWORD"),
              let run = environment("SQ_E2EE_V2_CROSS_CALL_RUN"),
              let inbound = environment("SQ_E2EE_V2_CROSS_CALL_INBOUND") else {
            throw XCTSkip("Appel croisé entrant local non demandé")
        }
        let wait = TimeInterval(environment("SQ_E2EE_V2_CROSS_CALL_WAIT_SECONDS").flatMap(Int.init) ?? 300)
        let previousUserId = LocalAccountScope.currentUserId
        E2EEV2CapabilitiesPublicationStore.announcesCallsForLocalQA = true
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(run, isDirectory: true)
            .appendingPathComponent("v2", isDirectory: true)
        defer {
            E2EEV2CapabilitiesPublicationStore.announcesCallsForLocalQA = false
            LocalAccountScope.deactivate()
            if let previousUserId { LocalAccountScope.activate(userId: previousUserId) }
        }
        let callee = try await login(email: calleeEmail, password: password, base: base, run: run)
        let callerUserId = try await login(email: callerEmail, password: password, base: base, run: run).userId
        let session = try become(callee, base: base, root: root)
        try await enroll(callee, api: session.api)
        let bound = await session.bind()
        XCTAssertTrue(bound, "Session liée à l'appareil")
        // Prêt : l'autre plateforme peut appeler.
        let inboundURL = URL(fileURLWithPath: inbound)
        let ready = inboundURL.deletingLastPathComponent().appendingPathComponent("ios-ready.json")
        try FileManager.default.createDirectory(at: ready.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["calleeUserId": callee.userId, "readyAtMs": Int64(Date().timeIntervalSince1970 * 1_000)])
            .write(to: ready, options: .atomic)

        // L'appel annoncé, puis sa sonnerie dans `pending`.
        let deadline = Date().addingTimeInterval(wait)
        var handoff: [String: Any]?
        while handoff == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(500))
            handoff = (try? Data(contentsOf: inboundURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            if let at = handoff?["createdAtMs"] as? Int64 ?? (handoff?["createdAtMs"] as? NSNumber)?.int64Value,
               Double(at) / 1_000 < Date().timeIntervalSince1970 - 120 { handoff = nil }
        }
        let announced = try XCTUnwrap(handoff, "Passation de l'appelant")
        let callId = try XCTUnwrap(announced["callId"] as? String)
        let conversationId = try XCTUnwrap(announced["conversationId"] as? String)
        _ = await session.messaging.callMembers(conversationId: conversationId, synchronizing: true)
        // Les messages v2 de l'appelant, relevés et déchiffrés sur l'appareil.
        _ = await session.messaging.refresh(conversationId: conversationId, isGroup: true, participantIds: [callee.userId, callerUserId])
        print("[QA appel croisé] dernier message v2 lu : \(session.messaging.latestPreview(conversationId: conversationId)?.text ?? "aucun")")
        var ringing: CallSession?
        for _ in 0..<20 where ringing == nil {
            ringing = try await session.service.pending().first { $0.id == callId }
            if ringing == nil { try await Task.sleep(for: .milliseconds(500)) }
        }
        let call = try XCTUnwrap(ringing, "L'appel chiffré sonne chez iOS")
        let descriptor = try XCTUnwrap(call.e2eeV2, "Appel v2")
        let verification = await session.calls.verify(descriptor, conversationId: conversationId, callId: callId, ringing: true)
        XCTAssertEqual(verification, .verified(descriptor.descriptor), "Descripteur de \(callerUserId) vérifié")
        guard case .verified = verification else { return }
        // `…_ANSWER_AFTER` : laisse sonner, le temps que l'appelant perde son réseau.
        if let delay = environment("SQ_E2EE_V2_CROSS_CALL_ANSWER_AFTER").flatMap(TimeInterval.init) {
            qaMark("ça sonne, réponse dans \(Int(delay)) s")
            try await Task.sleep(for: .seconds(delay))
        }
        let answered = try await session.service.answer(callId: callId, e2ee: true)
        qaMark("décroché")
        let media = try await session.calls.liveKitSession(for: descriptor, liveKitURL: try XCTUnwrap(answered.liveKitUrl))
        defer { Task { try? await session.service.end(callId: callId) } }
        try await Self.crossExchange(call: answered, media: media, calleeUserId: callerUserId, wait: 60, service: session.service, api: session.api, descriptor: descriptor, isOutgoing: false)
        try await session.service.end(callId: callId)
    }

    /// Prépare un appel à plusieurs plateformes : l'appareil iOS de QA crée un
    /// groupe v2 avec les comptes donnés (leurs appareils certifiés, toutes
    /// plateformes comprises, reçoivent l'époque 1) et écrit son identifiant
    /// dans `…_GROUP_FILE`.
    func testAGroupForACrossPlatformCallIsCreatedOnIOS() async throws {
        guard let rawBase = environment("SQ_E2EE_V2_GROUP_QA_BASE_URL"), let base = URL(string: rawBase),
              ["127.0.0.1", "localhost", "::1"].contains(base.host ?? ""),
              let ownerEmail = environment("SQ_E2EE_V2_GROUP_QA_OWNER_EMAIL"),
              let memberEmails = environment("SQ_E2EE_V2_GROUP_QA_MEMBER_EMAILS")?.split(separator: ",").map(String.init),
              let password = environment("SQ_E2EE_V2_GROUP_QA_PASSWORD"),
              let run = environment("SQ_E2EE_V2_GROUP_QA_RUN"),
              let groupFile = environment("SQ_E2EE_V2_GROUP_QA_FILE") else {
            throw XCTSkip("Groupe d'appel croisé local non demandé")
        }
        let previousUserId = LocalAccountScope.currentUserId
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(run, isDirectory: true)
            .appendingPathComponent("v2", isDirectory: true)
        defer {
            LocalAccountScope.deactivate()
            if let previousUserId { LocalAccountScope.activate(userId: previousUserId) }
        }
        var memberIds: [String] = []
        for email in memberEmails { memberIds.append(try await login(email: email, password: password, base: base, run: run).userId) }
        let owner = try await login(email: ownerEmail, password: password, base: base, run: run)
        let session = try become(owner, base: base, root: root)
        let created = await session.messaging.create(participantIds: memberIds, isGroup: true, title: "QA appel à trois", excludesWeb: false)
        guard case .created(let conversationId, let pending) = created else { return XCTFail("Création v2 : \(created)") }
        XCTAssertEqual(pending, [], "Chaque membre a un appareil certifié")
        let url = URL(fileURLWithPath: groupFile)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["conversationId": conversationId, "ownerUserId": owner.userId, "memberUserIds": memberIds])
            .write(to: url, options: .atomic)
        print("[QA groupe] \(conversationId) membres=\(memberIds.count + 1)")
    }

    /// Recette croisée iOS + web (lot 6 du web) : une conversation v2 créée ou
    /// changée sur le web est lue ici, puis reçoit une réponse ; un groupe créé
    /// ici reçoit un message ; une conversation chiffrée v1 migre ici en v2.
    /// Chaque étape écrit son bilan dans `…_FILE` pour l'autre plateforme.
    /// `…_ACTION` : `read` (défaut), `create-group` ou `migrate`.
    func testAConversationAcrossTheWebIsReadAnsweredCreatedOrMigrated() async throws {
        guard let rawBase = environment("SQ_E2EE_V2_WEB_QA_BASE_URL"), let base = URL(string: rawBase),
              ["127.0.0.1", "localhost", "::1"].contains(base.host ?? ""),
              let email = environment("SQ_E2EE_V2_WEB_QA_EMAIL"),
              let password = environment("SQ_E2EE_V2_WEB_QA_PASSWORD"),
              let run = environment("SQ_E2EE_V2_WEB_QA_RUN"),
              let file = environment("SQ_E2EE_V2_WEB_QA_FILE") else {
            throw XCTSkip("Recette croisée avec le web non demandée")
        }
        let action = environment("SQ_E2EE_V2_WEB_QA_ACTION") ?? "read"
        let previousUserId = LocalAccountScope.currentUserId
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(run, isDirectory: true)
            .appendingPathComponent("v2", isDirectory: true)
        defer {
            LocalAccountScope.deactivate()
            if let previousUserId { LocalAccountScope.activate(userId: previousUserId) }
        }
        var memberIds: [String] = []
        for other in (environment("SQ_E2EE_V2_WEB_QA_MEMBER_EMAILS") ?? "").split(separator: ",").map(String.init) {
            memberIds.append(try await login(email: other, password: password, base: base, run: run).userId)
        }
        let account = try await login(email: email, password: password, base: base, run: run)
        let session = try become(account, base: base, root: root)
        struct Detail: Decodable { let conversation: MessageConversation }
        func detail(_ id: String) async throws -> MessageConversation {
            try await session.api.request(APIEndpoint(path: "/api/messages/conversations/\(id)"), as: Detail.self).conversation
        }
        var report: [String: Any] = ["action": action, "userId": account.userId]

        var conversationId = environment("SQ_E2EE_V2_WEB_QA_CONVERSATION") ?? ""
        switch action {
        case "create-group":
            let created = await session.messaging.create(
                participantIds: memberIds, isGroup: true, title: "QA iOS vers web", excludesWeb: false
            )
            guard case .created(let id, let pending) = created else { return XCTFail("Création v2 : \(created)") }
            XCTAssertEqual(pending, [], "Chaque membre a un appareil certifié")
            conversationId = id
        case "migrate":
            let conversation = try await detail(conversationId)
            XCTAssertEqual(conversation.e2eeEnabled, true, "Conversation chiffrée v1 attendue")
            let migrated = await session.messaging.migrateIfReady(conversation, trigger: .opening(holdsV1Key: true)) == .v2
            report["migrated"] = migrated
            XCTAssertTrue(migrated, "Migration v1 → v2 à l'ouverture (§14.2)")
        default:
            break
        }
        let conversation = try await detail(conversationId)
        let participantIds = conversation.participants.map(\.userId)
        guard case .thread(let before) = await session.messaging.thread(
            conversationId: conversationId, isGroup: conversation.isGroup, participants: conversation.participants
        ) else { return XCTFail("Lecture v2 impossible") }
        let readTexts = before.messages.compactMap(\.content)
        print("[QA web] \(action) \(conversationId) : \(before.messages.count) messages lus, avis=\(before.notices.count)")
        for text in readTexts { print("[QA web] lu : \(text)") }

        let reply = environment("SQ_E2EE_V2_WEB_QA_REPLY") ?? "Réponse d'iOS (\(action))"
        let clientRequestId = "msg_ios_web_qa_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(20).lowercased())"
        let sent = await session.messaging.send(
            .init(body: .text(reply), replyToRef: nil, mentions: [], ttlSeconds: 0),
            clientRequestId: clientRequestId, conversationId: conversationId, isGroup: conversation.isGroup,
            participantIds: participantIds
        )
        switch sent {
        case .sent, .alreadyAccepted: break
        default: XCTFail("Envoi v2 : \(sent)")
        }
        guard case .thread(let after) = await session.messaging.thread(
            conversationId: conversationId, isGroup: conversation.isGroup, participants: conversation.participants
        ) else { return XCTFail("Relecture v2 impossible") }
        XCTAssertTrue(after.messages.contains { $0.content == reply }, "La réponse est relue en clair ici")

        report["conversationId"] = conversationId
        report["isGroup"] = conversation.isGroup
        report["memberUserIds"] = participantIds
        report["readCount"] = before.messages.count
        report["readTexts"] = readTexts
        report["reply"] = reply
        report["notices"] = before.notices.count
        report["at"] = ISO8601DateFormatter().string(from: Date())
        let url = URL(fileURLWithPath: file)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
    }

    @MainActor
    private static func crossExchange(
        call: CallSession, media: E2EEV2LiveKitSession, calleeUserId: String, wait: TimeInterval,
        service: CallsService, api: APIClient, descriptor: E2EEV2SignedCallDescriptor, isOutgoing: Bool = true
    ) async throws {
        let environment = ProcessInfo.processInfo.environment
        func setting(_ name: String) -> String? {
            environment["SQ_E2EE_V2_CROSS_CALL_\(name)"] ?? environment["TEST_RUNNER_SQ_E2EE_V2_CROSS_CALL_\(name)"]
        }
        var received: [(sender: String?, text: String)] = []
        var losses: [E2EEV2CallTrustLoss] = []
        // Le gestionnaire d'appels de l'app, sans CallKit : ses essais, ses attentes et ses fins sont ceux d'un vrai appel.
        let network = QACutCallsService(service)
        let manager = CallManager(callsService: network, api: api)
        let client = manager.liveKit
        manager.debugAdopt(.init(
            id: UUID(), callId: call.id, conversationId: descriptor.descriptor.conversationId, handle: "Appel croisé",
            hasVideo: false, isOutgoing: isOutgoing, isAnswered: true, requiresE2EE: true, e2eeDescriptor: descriptor
        ))
        client.onDataReceived = { sender, data, topic in
            if topic == "sq.qa.cross" { received.append((sender, String(decoding: data, as: UTF8.self))) }
        }
        let endsOnTrustLoss = client.onE2EETrustLost
        client.onE2EETrustLost = { losses.append($0); endsOnTrustLoss?($0) }
        let start = Date()
        LiveKitClient.qaDataTrace = { print(String(format: "[QA appel croisé] +%.2f s ", Date().timeIntervalSince(start)) + $0) }
        defer {
            LiveKitClient.qaDataTrace = nil
            Task { @MainActor in await client.disconnect() }
        }
        await client.connect(
            url: try XCTUnwrap(call.liveKitUrl), token: try XCTUnwrap(call.liveKitToken),
            room: try XCTUnwrap(call.liveKitRoom), video: false, managesAudioSession: false,
            e2eeSession: media, mediaSetupMode: .localQADataOnly
        )
        XCTAssertEqual(client.state, .connected)
        manager.watchAbsentPeople()
        let sendsTone = setting("TONE") == "1"
        let voice = try setting("VOICE").map { try QAVoiceSource(url: URL(fileURLWithPath: $0)) }
        // `…_CUT` : secondes sans réseau de cet appareil, simulées, `…_CUT_AT` secondes après le début de la voix.
        let cut = setting("CUT").flatMap(TimeInterval.init), cutAt = setting("CUT_AT").flatMap(TimeInterval.init) ?? 20
        let watchesDeparture = client.onParticipantLeft, rejoins = client.onRejoinNeeded
        client.onParticipantLeft = { userId in qaMark("l'autre a quitté la salle"); watchesDeparture?(userId) }
        client.onRejoinNeeded = { qaMark("salle à quitter et à rejoindre"); rejoins?() }
        let ear = QAToneMeter()
        if sendsTone {
            // 660 Hz d'ici, 440 Hz d'Android : chacun reconnaît le son de l'autre, pas le sien.
            AudioManager.shared.capturePostProcessingDelegate = QAToneSource(hertz: 660)
            AudioManager.shared.renderPreProcessingDelegate = ear
        }
        // Le paquet de l'appelé n'arrive qu'une fois sa jonction prouvée. Un état
        // toutes les 5 s, pour situer un blocage avec l'autre plateforme.
        let deadline = Date().addingTimeInterval(wait)
        var lastReport = Date.distantPast
        // Réussite : un paquet de l'identité prouvée de l'appelé, ou son appareil
        // prouvé et sa piste audio chiffrée reçue (un SDK qui ne remplit pas
        // l'émetteur d'un paquet chiffré rend ses autres paquets inattribuables).
        // Appel à plusieurs : autant de pistes distantes que de pairs attendus.
        let peers = Int(ProcessInfo.processInfo.environment["SQ_E2EE_V2_CROSS_CALL_PEERS"]
            ?? ProcessInfo.processInfo.environment["TEST_RUNNER_SQ_E2EE_V2_CROSS_CALL_PEERS"] ?? "") ?? 1
        func done() -> Bool {
            if peers > 1 { return client.isE2EEVerified && client.remoteAudios.count >= peers }
            return !received.isEmpty || (client.isE2EEVerified && !(client.remoteAudios.isEmpty && client.remoteVideos.isEmpty))
        }
        while !done(), Date() < deadline, client.state != .ended {
            if Date().timeIntervalSince(lastReport) >= 5 {
                lastReport = Date()
                print("[QA appel croisé] état=\(client.state) arrivé=\(client.remoteJoinedAt.map { "\($0)" } ?? "non")"
                      + " vérifié=\(client.isE2EEVerified) échecsDéchiffrement=\(client.e2eeDataDecryptionFailureCount)"
                      + " pistesAudio=\(client.remoteAudios.count) pertes=\(losses)")
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        if !done(), setting("EXPECT") == "ended" {
            qaMark("fin sans preuve : état=\(client.state) message=\(manager.endNotice.map { "\($0.title) \($0.message ?? "")" } ?? "aucun")")
            return XCTAssertEqual(client.state, .ended, "L'appel devait prendre fin")
        }
        guard done() else { return XCTFail("Délai dépassé : ni paquet ni piste prouvée de l'appelé") }
        if let sender = received.first?.sender {
            XCTAssertTrue(sender.hasPrefix(calleeUserId + "."), "Identité LiveKit prouvée de l'appelé : \(sender)")
        }
        XCTAssertTrue(client.isE2EEVerified)
        if let voice {
            AudioManager.shared.capturePostProcessingDelegate = voice
            AudioManager.shared.renderPreProcessingDelegate = ear
            try await client.debugPublishSyntheticMicrophone()
            voice.start()
            qaMark("voix lancée")
            var hasCut = false, published = 0
            let seconds = setting("SECONDS").flatMap(Int.init) ?? Int(voice.duration) + 2
            for second in 1...seconds where client.state == .connected {
                try await Task.sleep(for: .seconds(1))
                if let cut, !hasCut, second >= Int(cutAt) {
                    hasCut = true
                    qaMark("coupure simulée de \(Int(cut)) s")
                    network.cut(for: cut) {
                        manager.debugNetworkReturned()
                        // Comme `SignalQuestApp` au retour du réseau.
                        Task { await manager.retryPendingCallTerminations() }
                    }
                    if let hangUp = setting("HANGUP").flatMap(TimeInterval.init) {
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(hangUp))
                            qaMark("je raccroche")
                            manager.endActiveCall()
                        }
                    }
                    try? await client.debugSimulate(.fullReconnect)
                }
                // Le micro synthétique du banc n'est pas republié par l'app.
                if client.rejoinBudget.rejoined > published, !client.isRejoining {
                    published = client.rejoinBudget.rejoined
                    qaMark("salle rejointe, reprise n° \(published)")
                    try? await client.debugPublishSyntheticMicrophone()
                }
                qaMark("s=\(second) reçu \(ear.summary) vérifié=\(client.isE2EEVerified)"
                     + " reconnexion=\(client.isReconnecting) attendu=\(manager.awaitedName ?? "personne") liaisonsPerdues=\(client.lostUserIds.count) cadenas=\(client.showsVerifiedLock) pertes=\(losses)")
            }
            qaMark("fin de la voix : état=\(client.state) reprises=\(client.rejoinBudget.rejoined)"
                 + " message=\(manager.endNotice.map { "\($0.title) \($0.message ?? "")" } ?? "aucun")")
            if setting("EXPECT") == "ended" {
                XCTAssertEqual(client.state, .ended, "L'appel devait prendre fin")
                // Le serveur ne doit l'apprendre que par l'app.
                while network.isCut { try await Task.sleep(for: .milliseconds(200)) }
                try await Task.sleep(for: .seconds(3))
                return
            }
            XCTAssertTrue(client.isE2EEVerified, "Appel vérifié à la fin")
            if cut != nil { XCTAssertEqual(client.rejoinBudget.rejoined, 1, "Une reprise") }
        } else if sendsTone {
            try await client.debugPublishSyntheticMicrophone()
            print("[QA appel croisé] tonalité de 660 Hz publiée")
            for _ in 0..<10 where client.state == .connected {
                try await Task.sleep(for: .seconds(2))
                print("[QA appel croisé] son reçu : \(ear.summary) vérifié=\(client.isE2EEVerified) pertes=\(losses)")
            }
        }
        // Laisse passer quelques secondes de média pour compter les échecs.
        try await Task.sleep(for: .seconds(5))
        print("[QA appel croisé] fin : paquets=\(received.count) pistesAudio=\(client.remoteAudios.count) pistesVidéo=\(client.remoteVideos.count) échecsDéchiffrement=\(client.e2eeDataDecryptionFailureCount)")
        XCTAssertEqual(client.e2eeDataDecryptionFailureCount, 0)
        // Plusieurs envois, le temps que l'appelé confirme de son côté.
        // L'autre plateforme peut mettre fin à l'appel dès son propre critère
        // rempli : un envoi dans une salle fermée n'est pas un échec de l'essai.
        for _ in 0..<5 where client.state == .connected {
            do { try await client.publishData(Data("bonjour depuis iOS".utf8), topic: "sq.qa.cross") } catch { break }
            try await Task.sleep(for: .seconds(2))
        }
        XCTAssertEqual(losses, [])
    }

    @MainActor
    private static func exchange(
        caller: (call: CallSession, media: E2EEV2LiveKitSession),
        callee: (call: CallSession, media: E2EEV2LiveKitSession)
    ) async throws {
        var received: [(sender: String?, topic: String)] = []
        var losses: [E2EEV2CallTrustLoss] = []
        let callerClient = LiveKitClient(), calleeClient = LiveKitClient()
        calleeClient.onDataReceived = { sender, _, topic in received.append((sender, topic)) }
        callerClient.onE2EETrustLost = { losses.append($0) }
        calleeClient.onE2EETrustLost = { losses.append($0) }
        defer {
            Task { @MainActor in
                await callerClient.disconnect()
                await calleeClient.disconnect()
            }
        }
        for (client, side) in [(callerClient, caller), (calleeClient, callee)] {
            await client.connect(
                url: try XCTUnwrap(side.call.liveKitUrl), token: try XCTUnwrap(side.call.liveKitToken),
                room: try XCTUnwrap(side.call.liveKitRoom), video: false, managesAudioSession: false,
                e2eeSession: side.media, mediaSetupMode: .localQADataOnly
            )
            XCTAssertEqual(client.state, .connected)
        }
        try await waitUntil("preuves de jonction échangées") { callerClient.isE2EEVerified && calleeClient.isE2EEVerified }
        try await callerClient.publishData(Data("bonjour chiffré".utf8), topic: "sq.qa.call")
        try await waitUntil("donnée reçue de l'appelant prouvé") { received.contains { $0.topic == "sq.qa.call" } }
        XCTAssertEqual(received.first { $0.topic == "sq.qa.call" }?.sender, caller.call.livekitIdentity,
                       "Identité LiveKit <userId>.<deviceId>")
        XCTAssertFalse(received.contains { $0.topic == E2EEV2CallJoinProof.topic }, "Une preuve n'atteint jamais l'app")
        XCTAssertEqual(losses, [])
    }

    @MainActor
    private static func waitUntil(_ label: String, timeout: TimeInterval = 15, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Délai dépassé : \(label)") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}

/// Ligne horodatée à la milliseconde, pour la rapprocher de celles de l'autre plateforme.
private func qaMark(_ text: String) {
    print("[QA appel croisé] \(Date().ISO8601Format(.iso8601(timeZone: .current, includingFractionalSeconds: true))) \(text)")
}

/// Service d'appels réel, dont la route de reprise répond « réseau absent » pendant une coupure simulée.
private final class QACutCallsService: CallsServicing, @unchecked Sendable {
    private let service: CallsService
    private let lock = NSLock()
    private var backAt: Date?

    init(_ service: CallsService) { self.service = service }

    @MainActor
    func cut(for seconds: TimeInterval, then returned: @escaping @MainActor () -> Void) {
        lock.withLock { backAt = Date().addingTimeInterval(seconds) }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            qaMark("réseau simulé revenu")
            returned()
        }
    }

    var isCut: Bool { lock.withLock { backAt.map { $0 > Date() } ?? false } }

    func rejoin(_ descriptor: E2EEV2SignedCallDescriptor) async -> CallRejoinOutcome {
        guard !isCut else {
            qaMark("essai de reprise sans réseau")
            return .retry
        }
        let outcome = await service.rejoin(descriptor)
        switch outcome {
        case .joined: qaMark("route de reprise : jeton reçu")
        case .retry: qaMark("route de reprise : à réessayer")
        case .ended(let code): qaMark("route de reprise : \(code)")
        }
        return outcome
    }

    func liveState(callId: String) async throws -> CallLiveState {
        let state = try await service.liveState(callId: callId)
        qaMark("état lu : \(state.status) \(state.participants.map(\.status))")
        return state
    }

    func initiate(conversationId: String, mode: String, e2ee: E2EEV2SignedCallDescriptor?) async throws -> CallSession {
        try await service.initiate(conversationId: conversationId, mode: mode, e2ee: e2ee)
    }
    func answer(callId: String, e2ee: Bool) async throws -> CallSession { try await service.answer(callId: callId, e2ee: e2ee) }
    func reject(callId: String) async throws { try await service.reject(callId: callId) }
    func end(callId: String) async throws {
        guard !isCut else {
            qaMark("raccrochage sans réseau, gardé pour le retour")
            throw URLError(.notConnectedToInternet)
        }
        qaMark("raccroché auprès du serveur")
        try await service.end(callId: callId)
    }
    func pending() async throws -> [CallSession] { try await service.pending() }
    func history() async throws -> [CallSession] { try await service.history() }
    func clearHistory() async throws { try await service.clearHistory() }
    func deleteEntry(callId: String) async throws { try await service.deleteEntry(callId: callId) }
}

/// Remplace le micro par un enregistrement, à l'heure où il en serait : après une coupure, il reprend plus loin, et
/// ce qui manque chez l'autre se lit directement.
private final class QAVoiceSource: NSObject, AudioCustomProcessingDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let samples: [Int16]
    private let fileRate: Double
    private var rate = 48_000.0
    private var position = 0.0
    private var startedAt: ContinuousClock.Instant?

    var duration: TimeInterval { Double(samples.count) / fileRate }

    /// WAV mono 16 bits, comme `~/Site/qa/cross-call/voix-120s.wav`.
    init(url: URL) throws {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        samples = Array(UnsafeBufferPointer(start: try XCTUnwrap(buffer.int16ChannelData)[0], count: Int(buffer.frameLength)))
        fileRate = file.processingFormat.sampleRate
    }

    func start() { lock.withLock { startedAt = .now; position = 0 } }

    func audioProcessingInitialize(sampleRate sampleRateHz: Int, channels: Int) { lock.withLock { rate = Double(sampleRateHz) } }

    func audioProcessingProcess(audioBuffer: LKAudioBuffer) {
        lock.withLock {
            if let startedAt {
                let elapsed = startedAt.duration(to: .now)
                let expected = (Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18) * fileRate
                if abs(expected - position) > fileRate / 5 { position = expected }
            }
            for frame in 0..<audioBuffer.frames {
                let index = Int(position)
                let value = startedAt != nil && samples.indices.contains(index) ? Float(samples[index]) : 0
                for channel in 0..<audioBuffer.channels { audioBuffer.rawBuffer(forChannel: channel)[frame] = value }
                if startedAt != nil { position += fileRate / rate }
            }
        }
    }

    func audioProcessingRelease() {}
}

/// Remplace le micro par une tonalité pure.
private final class QAToneSource: NSObject, AudioCustomProcessingDelegate, @unchecked Sendable {
    private let hertz: Double
    private var rate = 48_000.0
    private var phase = 0.0

    init(hertz: Double) { self.hertz = hertz }

    func audioProcessingInitialize(sampleRate sampleRateHz: Int, channels: Int) { rate = Double(sampleRateHz) }

    func audioProcessingProcess(audioBuffer: LKAudioBuffer) {
        let step = 2 * Double.pi * hertz / rate
        for frame in 0..<audioBuffer.frames {
            // Échantillons à l'échelle du 16 bits, comme tout le traitement de WebRTC.
            let value = Float(sin(phase) * 8_000)
            for channel in 0..<audioBuffer.channels { audioBuffer.rawBuffer(forChannel: channel)[frame] = value }
            phase = (phase + step).truncatingRemainder(dividingBy: 2 * Double.pi)
        }
    }

    func audioProcessingRelease() {}
}

/// Mesure le son décodé, juste avant qu'il soit joué : niveau, et part de chaque tonalité attendue.
private final class QAToneMeter: NSObject, AudioCustomProcessingDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var rate = 48_000.0
    private var samples: [Float] = []
    private var total = 0

    func audioProcessingInitialize(sampleRate sampleRateHz: Int, channels: Int) {
        lock.withLock { rate = Double(sampleRateHz); samples.removeAll() }
    }

    func audioProcessingProcess(audioBuffer: LKAudioBuffer) {
        guard audioBuffer.channels > 0 else { return }
        let chunk = UnsafeBufferPointer(start: audioBuffer.rawBuffer(forChannel: 0), count: audioBuffer.frames)
        lock.withLock {
            total += chunk.count
            samples.append(contentsOf: chunk)
            if samples.count > Int(rate) { samples.removeFirst(samples.count - Int(rate)) }
        }
    }

    func audioProcessingRelease() {}

    var summary: String {
        let (window, rate, total) = lock.withLock { (samples, rate, total) }
        guard !window.isEmpty else { return "rien (\(total) échantillons)" }
        let energy = window.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(window.count)
        func share(_ hertz: Double) -> Int {
            var (re, im) = (0.0, 0.0)
            for (index, sample) in window.enumerated() {
                let angle = 2 * Double.pi * hertz * Double(index) / rate
                re += Double(sample) * cos(angle); im += Double(sample) * sin(angle)
            }
            let n = Double(window.count)
            return energy > 0 ? Int((200 * (re * re + im * im) / (n * n) / energy).rounded()) : 0
        }
        return "niveau=\(Int(energy.squareRoot())) 440 Hz=\(share(440)) % 660 Hz=\(share(660)) % sur \(total) échantillons"
    }
}
