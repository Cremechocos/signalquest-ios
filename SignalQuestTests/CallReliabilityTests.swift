import CallKit
import Combine
import CryptoKit
import SwiftUI
import XCTest
@testable import SignalQuest
#if canImport(LiveKit)
import LiveKit
#endif

final class CallReliabilityTests: XCTestCase {
    private let decoder = JSONDecoder.signalQuest

    override func tearDown() {
        MockURLProtocol.requestHandler = nil
        super.tearDown()
    }

    /// 28/12, premier appel chiffré sur un vrai iPhone : CallKit n'ouvre le micro qu'une fois l'action accomplie,
    /// et la connexion attend ce micro. L'action s'accomplit donc avant la connexion, pour répondre comme pour appeler.
    @MainActor
    func testCallKitActionsAreFulfilledBeforeTheMediaConnection() async throws {
        final class Answer: CXAnswerCallAction, @unchecked Sendable {
            var outcome: String?
            override func fulfill() { outcome = outcome ?? "accomplie" }
            override func fail() { outcome = outcome ?? "échouée" }
        }
        final class Start: CXStartCallAction, @unchecked Sendable {
            var outcome: String?
            override func fulfill() { outcome = outcome ?? "accomplie" }
            override func fail() { outcome = outcome ?? "échouée" }
        }
        let session = try decoder.decode(CallSession.self, from: Data(#"""
        {"callId":"call-order","conversationId":"conversation-9","callerName":"Alice","callType":"AUDIO","status":"RINGING",
         "e2eeRequired":false,"wsUrl":"ws://127.0.0.1:9","token":"jeton","roomName":"salle"}
        """#.utf8))
        XCTAssertNotNil(session.liveKitUrl)
        XCTAssertNotNil(session.liveKitToken)
        XCTAssertNotNil(session.liveKitRoom)
        for isOutgoing in [false, true] {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [MockURLProtocol.self]
            let network = URLSession(configuration: configuration)
            defer { network.invalidateAndCancel() }
            let api = APIClient(config: .test, credentials: CredentialStore(tokenStore: InMemoryTokenStore()), session: network)
            let manager = CallManager(callsService: ReachableCalls(session: session), api: api)
            let id = UUID()
            manager.debugAdopt(.init(
                id: id, callId: isOutgoing ? nil : "call-order", conversationId: "conversation-9", handle: "Alice",
                hasVideo: false, isOutgoing: isOutgoing, requiresE2EE: false
            ))
            let provider = CXProvider(configuration: CXProviderConfiguration())
            defer { provider.invalidate() }
            let answer = Answer(call: id), start = Start(call: id, handle: CXHandle(type: .generic, value: "Alice"))
            // Aucun serveur à cette adresse : la connexion échoue, après l'action.
            if isOutgoing { manager.provider(provider, perform: start) } else { manager.provider(provider, perform: answer) }
            let end = ContinuousClock.now + .seconds(20)
            while (isOutgoing ? start.outcome : answer.outcome) == nil, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(isOutgoing ? start.outcome : answer.outcome, "accomplie", isOutgoing ? "Appel sortant" : "Réponse")
            await manager.liveKit.disconnect()
        }
    }

    /// 29/12, premier appel vidéo sur un vrai iPhone : l'écran se redessinait sans fin et iOS fermait l'app. Une fois
    /// affiché, il ne publie plus rien tant que rien ne change.
    @MainActor
    func testTheVideoCallScreenSettles() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let session = try decoder.decode(CallSession.self, from: Data(#"{"callId":"call-video","status":"RINGING"}"#.utf8))
        let manager = CallManager(
            callsService: ReachableCalls(session: session),
            api: APIClient(config: .test, credentials: CredentialStore(tokenStore: InMemoryTokenStore()), session: .shared)
        )
        manager.debugAdopt(.init(
            id: UUID(), callId: nil, conversationId: "conversation-9", handle: "Alice",
            hasVideo: true, isOutgoing: true, requiresE2EE: false
        ))
        var publications = 0
        let watch = manager.liveKit.objectWillChange.sink { publications += 1 }
        defer { watch.cancel() }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: CallScreen(callManager: manager))
        window.windowLevel = .normal + 1
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1))
        let settled = publications
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(publications, settled, "L'écran se redessine sans fin")
        XCTAssertLessThan(settled, 10)
        // Chaque affichage repasse par là.
        manager.liveKit.configurePictureInPicture(sourceView: UIView())
        manager.liveKit.configurePictureInPicture(sourceView: UIView())
        XCTAssertEqual(publications, settled, "Publié sans que rien ne change")
    }

    /// 28/12 : raccroché en mode avion, l'iPhone ne prévenait le serveur qu'à la prochaine ouverture de l'app, et
    /// l'autre attendait son retour. Il le prévient dès que le réseau revient.
    @MainActor
    func testHangingUpOfflineTellsTheServerAsSoonAsTheNetworkReturns() async throws {
        LocalAccountScope.activate(userId: "raccroche")
        defer { LocalAccountScope.deactivate() }
        let session = try decoder.decode(CallSession.self, from: Data(#"{"callId":"call-offline","status":"ACTIVE"}"#.utf8))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let network = URLSession(configuration: configuration)
        defer { network.invalidateAndCancel() }
        let suite = "call-offline-tests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CallTerminationRetryStore(defaults: defaults)
        let calls = ReachableCalls(session: session)
        calls.isOnline = false
        let manager = CallManager(
            callsService: calls,
            api: APIClient(config: .test, credentials: CredentialStore(tokenStore: InMemoryTokenStore()), session: network),
            terminationRetryStore: store
        )
        manager.networkReturns = { _ in
            calls.isOnline = true
            return true
        }
        let id = UUID()
        manager.debugAdopt(.init(
            id: id, callId: "call-offline", conversationId: "conversation-9", handle: "Alice",
            hasVideo: false, isOutgoing: true, requiresE2EE: false
        ))
        let provider = CXProvider(configuration: CXProviderConfiguration())
        defer { provider.invalidate() }
        manager.provider(provider, perform: CXEndCallAction(call: id))
        for _ in 0..<250 where calls.ended.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(calls.ended, ["call-offline"])
        XCTAssertEqual(calls.attempts, 2, "un essai hors réseau, un au retour")
        for _ in 0..<50 where !store.pending(ownerScopeId: "user:raccroche").isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(store.pending(ownerScopeId: "user:raccroche").isEmpty)
    }

    final class ReachableCalls: CallsServicing, @unchecked Sendable {
        let session: CallSession
        var isOnline = true
        var attempts = 0
        var ended: [String] = []
        init(session: CallSession) { self.session = session }
        func initiate(conversationId: String, mode: String, e2ee: E2EEV2SignedCallDescriptor?) async throws -> CallSession { session }
        func answer(callId: String, e2ee: Bool) async throws -> CallSession { session }
        func reject(callId: String) async throws {}
        func end(callId: String) async throws {
            attempts += 1
            guard isOnline else { throw URLError(.notConnectedToInternet) }
            ended.append(callId)
        }
        func leave(callId: String) async throws {}
        func pending() async throws -> [CallSession] { [session] }
        func history() async throws -> [CallSession] { [] }
        func history(page: Int, limit: Int) async throws -> [CallSession] { [] }
        func cachedHistory() async -> [CallSession] { [] }
        func clearHistory() async throws {}
        func deleteEntry(callId: String) async throws {}
    }

    func testPendingSingletonContractDecodesCanonicalBackendShape() throws {
        let data = Data(#"""
        {
          "pending": true,
          "callId": "call-123",
          "conversationId": "conversation-9",
          "callerName": "Alice",
          "type": "sync",
          "callType": "VIDEO",
          "status": "RINGING",
          "startedAt": "2026-07-10T10:00:00.000Z",
          "isGroup": true
        }
        """#.utf8)

        let response = try decoder.decode(PendingCallsResponse.self, from: data)

        XCTAssertEqual(response.calls.count, 1)
        XCTAssertEqual(response.calls[0].id, "call-123")
        XCTAssertEqual(response.calls[0].mode, "video")
        XCTAssertEqual(response.calls[0].status, "ringing")
        XCTAssertEqual(response.calls[0].isPending, true)
        XCTAssertEqual(response.calls[0].displayName, "Alice")
        XCTAssertTrue(response.calls[0].isGroup)
    }

    func testPendingFalseIsAnEmptyListRatherThanSyntheticCall() throws {
        let response = try decoder.decode(
            PendingCallsResponse.self,
            from: Data(#"{"pending":false}"#.utf8)
        )

        XCTAssertTrue(response.calls.isEmpty)
    }

    func testTransferredActiveCallRemainsPendingForThisParticipant() throws {
        let response = try decoder.decode(
            PendingCallsResponse.self,
            from: Data(
                #"{"pending":true,"callId":"transfer-1","callType":"AUDIO","status":"ACTIVE"}"#.utf8
            )
        )
        let call = try XCTUnwrap(response.calls.first)

        XCTAssertTrue(CallLifecyclePolicy.isRinging(call.status, pending: call.isPending))
        XCTAssertEqual(
            CallLifecyclePolicy.terminationAction(
                isOutgoing: false,
                isAnswered: false,
                serverStatus: call.status
            ),
            .leave
        )
    }

    func testPendingLegacyArrayRemainsCompatible() throws {
        let data = Data(#"{"calls":[{"id":"legacy","type":"AUDIO","status":"pending"}]}"#.utf8)
        let response = try decoder.decode(PendingCallsResponse.self, from: data)

        XCTAssertEqual(response.calls.map(\.id), ["legacy"])
        XCTAssertEqual(response.calls.first?.mode, "audio")
    }

    func testMalformedCallDoesNotReceiveRandomIdentity() {
        XCTAssertThrowsError(
            try decoder.decode(CallSession.self, from: Data(#"{"status":"RINGING"}"#.utf8))
        )
    }

    func testHistoryParticipantNamesAndConversationTitleDecode() throws {
        let data = Data(#"""
        {
          "id":"history-1",
          "type":"VIDEO",
          "status":"ENDED",
          "startedAt":"2026-07-10T10:00:00.000Z",
          "otherParticipants":[{"id":"u2","name":"Bob"}],
          "conversation":{"title":"Équipe terrain","isGroup":true}
        }
        """#.utf8)
        let call = try decoder.decode(CallSession.self, from: data)

        XCTAssertEqual(call.participants, ["Bob"])
        XCTAssertEqual(call.displayName, "Équipe terrain")
        XCTAssertEqual(call.mode, "video")
        XCTAssertEqual(call.status, "ended")
        XCTAssertTrue(call.isGroup)
    }

    func testHistoryDurationStartsWhenTheCallIsAnswered() throws {
        let answered = try decoder.decode(CallSession.self, from: Data(#"""
        {"id":"h-1","status":"ENDED","startedAt":"2026-07-10T10:00:00.000Z",
         "answeredAt":"2026-07-10T10:00:20.000Z","endedAt":"2026-07-10T10:02:20.000Z"}
        """#.utf8))
        XCTAssertEqual(answered.talkDuration, 120)

        let missed = try decoder.decode(CallSession.self, from: Data(#"""
        {"id":"h-2","status":"MISSED","startedAt":"2026-07-10T10:00:00.000Z",
         "answeredAt":null,"endedAt":"2026-07-10T10:00:30.000Z"}
        """#.utf8))
        XCTAssertNil(missed.talkDuration)

        // Le cache disque garde le décroché, et un ancien cache sans lui se relit.
        let cached = try JSONDecoder().decode(
            CachedCallSession.self, from: JSONEncoder().encode(CachedCallSession(answered))
        )
        XCTAssertEqual(cached.session.talkDuration, 120)
        let legacy = try JSONDecoder().decode(
            CachedCallSession.self, from: Data(#"{"id":"h-3","isGroup":false}"#.utf8)
        )
        XCTAssertNil(legacy.session.talkDuration)
    }

    func testLifecyclePolicyIsCaseInsensitiveAndChoosesCorrectTermination() {
        XCTAssertTrue(CallLifecyclePolicy.isRinging("RINGING"))
        XCTAssertTrue(CallLifecyclePolicy.isRinging("pending"))
        XCTAssertTrue(CallLifecyclePolicy.isRinging("ACTIVE", pending: true))
        XCTAssertFalse(CallLifecyclePolicy.isRinging("ENDED"))
        XCTAssertEqual(
            CallLifecyclePolicy.terminationAction(isOutgoing: false, isAnswered: false),
            .reject
        )
        XCTAssertEqual(
            CallLifecyclePolicy.terminationAction(isOutgoing: false, isAnswered: true),
            .leave
        )
        XCTAssertEqual(
            CallLifecyclePolicy.terminationAction(isOutgoing: true, isAnswered: false),
            .leave
        )
        XCTAssertEqual(
            CallLifecyclePolicy.terminationAction(
                isOutgoing: false,
                isAnswered: false,
                serverStatus: "ACTIVE"
            ),
            .leave
        )
    }

    func testCallKitIdentityIsStablePerBackendCall() {
        let first = CallLifecyclePolicy.callKitUUID(callId: "call-123")
        XCTAssertEqual(first, CallLifecyclePolicy.callKitUUID(callId: "call-123"))
        XCTAssertNotEqual(first, CallLifecyclePolicy.callKitUUID(callId: "call-456"))
    }

    /// Pendant sa préparation, un appel qui doit être chiffré ne se dit pas « non chiffré ».
    func testAnEncryptedCallIsNeverShownAsUnencryptedWhileItStarts() {
        XCTAssertEqual(CallEncryptionState(requiresE2EE: true, isVerified: false), .checking)
        XCTAssertEqual(CallEncryptionState(requiresE2EE: true, isVerified: true), .verified)
        XCTAssertEqual(CallEncryptionState(requiresE2EE: false, isVerified: false), CallEncryptionState.none)
        XCTAssertEqual(CallEncryptionState(requiresE2EE: nil, isVerified: false), CallEncryptionState.none)
    }

    func testCallsAreLimitedToTwoThroughEightParticipants() {
        XCTAssertFalse(CallLifecyclePolicy.canStartCall(participantCount: 1))
        XCTAssertTrue(CallLifecyclePolicy.canStartCall(participantCount: 2))
        XCTAssertTrue(CallLifecyclePolicy.canStartCall(participantCount: 8))
        XCTAssertFalse(CallLifecyclePolicy.canStartCall(participantCount: 9))
    }

    func testAudioRouteDefaultsYieldToBluetoothAndPreserveExplicitChoice() {
        XCTAssertTrue(CallAudioRoutePolicy.wantsSpeaker(
            video: true, userOverride: nil, hasExternalRoute: false
        ))
        XCTAssertFalse(CallAudioRoutePolicy.wantsSpeaker(
            video: true, userOverride: nil, hasExternalRoute: true
        ))
        XCTAssertFalse(CallAudioRoutePolicy.wantsSpeaker(
            video: false, userOverride: nil, hasExternalRoute: false
        ))
        XCTAssertTrue(CallAudioRoutePolicy.wantsSpeaker(
            video: true, userOverride: true, hasExternalRoute: true
        ))
        XCTAssertFalse(CallAudioRoutePolicy.wantsSpeaker(
            video: true, userOverride: false, hasExternalRoute: false
        ))
        XCTAssertTrue(CallBackgroundMediaPolicy.suspendLocalVideoTracks)
    }

    func testOfflineTerminationOutboxPersistsDeduplicatesAndIsolatesAccounts() throws {
        let suiteName = "CallTerminationRetryStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let key = "test-outbox"
        let now = Date(timeIntervalSince1970: 10_000)
        let first = CallTerminationRetryStore(defaults: defaults, key: key)

        first.enqueue(
            ownerScopeId: "user:alice",
            callId: "expired",
            action: .leave,
            now: now.addingTimeInterval(-CallTerminationRetryStore.maximumAge - 1)
        )
        first.enqueue(ownerScopeId: "user:alice", callId: "call-a", action: .reject, now: now)
        first.enqueue(ownerScopeId: "user:alice", callId: "call-a", action: .leave, now: now.addingTimeInterval(1))
        first.enqueue(ownerScopeId: "user:bob", callId: "call-b", action: .reject, now: now)

        let reloaded = CallTerminationRetryStore(defaults: defaults, key: key)
        XCTAssertEqual(
            reloaded.pending(ownerScopeId: "user:alice", now: now),
            [.init(ownerScopeId: "user:alice", callId: "call-a", action: .leave, createdAt: now)]
        )
        XCTAssertEqual(reloaded.pending(ownerScopeId: "user:bob", now: now).map(\.callId), ["call-b"])
        XCTAssertTrue(reloaded.pending(ownerScopeId: "guest", now: now).isEmpty)

        reloaded.remove(ownerScopeId: "user:alice", callId: "call-a", now: now)
        XCTAssertTrue(reloaded.pending(ownerScopeId: "user:alice", now: now).isEmpty)
        XCTAssertEqual(reloaded.pending(ownerScopeId: "user:bob", now: now).map(\.callId), ["call-b"])
    }

    /// Dans une conversation chiffrée, un appel sans v2 n'est jamais silencieux :
    /// il demande une confirmation (décision du 30/09, E2E-02).
    func testEncryptedConversationAsksBeforeTransportOnlyCall() {
        XCTAssertEqual(CallLifecyclePolicy.outgoingCallMode(conversationE2EE: false, conversationV2: false, verifiedV2: false), .standard)
        XCTAssertEqual(CallLifecyclePolicy.outgoingCallMode(conversationE2EE: true, conversationV2: false, verifiedV2: false), .confirmTransportOnly)
        XCTAssertEqual(CallLifecyclePolicy.outgoingCallMode(conversationE2EE: true, conversationV2: false, verifiedV2: true), .endToEnd)
        // §10.0 : une conversation v2 n'a jamais d'appel en transport seul.
        XCTAssertEqual(CallLifecyclePolicy.outgoingCallMode(conversationE2EE: true, conversationV2: true, verifiedV2: false), .unavailable)
        XCTAssertEqual(CallLifecyclePolicy.outgoingCallMode(conversationE2EE: true, conversationV2: true, verifiedV2: true), .endToEnd)
    }

    #if DEBUG
    /// Les appels chiffrés s'ouvrent avec le chiffrement automatique et la
    /// capacité d'appels que le serveur publie (§7.3, révision 16), médias en `wss`.
    func testCallsOpenWithTheAutoSwitchAndTheServerCallCapability() throws {
        defer {
            E2EEV2ServerGate.overrideForTesting = nil
            E2EEV2ServerGate.autoActiveOverrideForTesting = nil
        }
        let production = AppConfig(
            environment: .production,
            appBaseURL: try XCTUnwrap(URL(string: "https://signalquest.fr")),
            apiBaseURL: try XCTUnwrap(URL(string: "https://api.signalquest.fr")),
            debugLogsEnabled: false
        )
        let secureMedia = try XCTUnwrap(URL(string: "wss://livekit.signalquest.fr"))
        let clearMedia = try XCTUnwrap(URL(string: "ws://livekit.signalquest.fr"))

        E2EEV2ServerGate.autoActiveOverrideForTesting = false
        E2EEV2ServerGate.overrideForTesting = ["e2ee_verified_calls_v2"]
        XCTAssertFalse(E2EEV2CallRuntimeGate.allowsControlPlane(config: production, qaArgumentEnabled: false))
        XCTAssertFalse(E2EEV2CallRuntimeGate.allowsMedia(liveKitURL: secureMedia, config: production, qaArgumentEnabled: false))

        E2EEV2ServerGate.autoActiveOverrideForTesting = true
        E2EEV2ServerGate.overrideForTesting = []
        XCTAssertFalse(E2EEV2CallRuntimeGate.allowsControlPlane(config: production, qaArgumentEnabled: false))

        E2EEV2ServerGate.overrideForTesting = ["e2ee_verified_calls_v2"]
        XCTAssertTrue(E2EEV2CallRuntimeGate.allowsControlPlane(config: production, qaArgumentEnabled: false))
        XCTAssertTrue(E2EEV2CallRuntimeGate.allowsMedia(liveKitURL: secureMedia, config: production, qaArgumentEnabled: false))
        XCTAssertFalse(E2EEV2CallRuntimeGate.allowsMedia(liveKitURL: clearMedia, config: production, qaArgumentEnabled: false))
        // La recette locale ne vise jamais la production, porte ouverte ou non.
        XCTAssertFalse(E2EEV2CallRuntimeGate.allowsControlPlane(config: production, qaArgumentEnabled: true))
    }

    /// D.16 : l'appareil n'annonce les réactions chiffrées (enveloppe v3,
    /// `REACTION`, `reactions`) qu'une fois le chiffrement automatique actif.
    func testEncryptedReactionsFollowTheAutoSwitch() {
        defer { E2EEV2ServerGate.autoActiveOverrideForTesting = nil }
        E2EEV2ServerGate.autoActiveOverrideForTesting = false
        XCTAssertFalse(E2EEV2CapabilitiesPublicationStore.announcesReactions)
        XCTAssertEqual(E2EEV2CapabilitiesPublicationStore.envelopeVersions, ["2"])
        XCTAssertEqual(E2EEV2CapabilitiesPublicationStore.kinds, ["DELETE", "EDIT", "TEXT"])
        XCTAssertFalse(E2EEV2CapabilitiesPublicationStore.features.contains("reactions"))

        E2EEV2ServerGate.autoActiveOverrideForTesting = true
        XCTAssertEqual(E2EEV2CapabilitiesPublicationStore.announcesReactions, SQFeatures.e2eeReactionsEnabled)
        if SQFeatures.e2eeReactionsEnabled {
            XCTAssertEqual(E2EEV2CapabilitiesPublicationStore.envelopeVersions, ["2", "3"])
            XCTAssertEqual(E2EEV2CapabilitiesPublicationStore.kinds, ["DELETE", "EDIT", "REACTION", "TEXT"])
            XCTAssertTrue(E2EEV2CapabilitiesPublicationStore.features.contains("reactions"))
        }
    }
    #endif

    func testE2EECallQAGateRequiresExplicitDebugFlagAndStrictLoopbackEndpoints() throws {
        let local = AppConfig(
            environment: .test,
            appBaseURL: try XCTUnwrap(URL(string: "http://127.0.0.1:4173")),
            apiBaseURL: try XCTUnwrap(URL(string: "http://127.0.0.1:4182")),
            debugLogsEnabled: false
        )
        let production = AppConfig(
            environment: .production,
            appBaseURL: try XCTUnwrap(URL(string: "https://signalquest.fr")),
            apiBaseURL: try XCTUnwrap(URL(string: "http://127.0.0.1:4182")),
            debugLogsEnabled: false
        )

        XCTAssertFalse(E2EEV2ServerGate.autoActive)
        XCTAssertFalse(E2EEV2CallRuntimeGate.allowsControlPlane(
            config: local,
            qaArgumentEnabled: false
        ))
        XCTAssertFalse(E2EEV2CallRuntimeGate.allowsControlPlane(
            config: production,
            qaArgumentEnabled: true
        ))

        #if DEBUG
        XCTAssertTrue(E2EEV2CallRuntimeGate.allowsControlPlane(
            config: local,
            qaArgumentEnabled: true
        ))
        XCTAssertTrue(E2EEV2CallRuntimeGate.allowsMedia(
            liveKitURL: try XCTUnwrap(URL(string: "ws://localhost:7880")),
            config: local,
            qaArgumentEnabled: true
        ))
        for unsafeURL in [
            "wss://livekit.signalquest.fr",
            "ws://127.0.0.2:7880",
            "ws://localhost.evil:7880",
            "ws://user@localhost:7880",
            "ws://localhost:7880/room",
            "ws://localhost:7880?token=leak",
            "ws://localhost",
        ] {
            XCTAssertFalse(E2EEV2CallRuntimeGate.allowsMedia(
                liveKitURL: try XCTUnwrap(URL(string: unsafeURL)),
                config: local,
                qaArgumentEnabled: true
            ), unsafeURL)
        }
        let publicAPI = AppConfig(
            environment: .test,
            appBaseURL: local.appBaseURL,
            apiBaseURL: try XCTUnwrap(URL(string: "https://api.signalquest.fr")),
            debugLogsEnabled: false
        )
        XCTAssertFalse(E2EEV2CallRuntimeGate.allowsControlPlane(
            config: publicAPI,
            qaArgumentEnabled: true
        ))
        #else
        XCTAssertFalse(E2EEV2CallRuntimeGate.allowsControlPlane(
            config: local,
            qaArgumentEnabled: true
        ))
        XCTAssertFalse(E2EEV2CallRuntimeGate.allowsMedia(
            liveKitURL: try XCTUnwrap(URL(string: "ws://localhost:7880")),
            config: local,
            qaArgumentEnabled: true
        ))
        #endif
    }

    func testE2EECallDataChannelIsFailClosed() {
        #if canImport(LiveKit)
        XCTAssertTrue(E2EEV2CallDataPolicy.canPublish(
            requiresE2EE: false,
            cryptorsVerified: false
        ))
        XCTAssertFalse(E2EEV2CallDataPolicy.canPublish(
            requiresE2EE: true,
            cryptorsVerified: false
        ))
        XCTAssertTrue(E2EEV2CallDataPolicy.canPublish(
            requiresE2EE: true,
            cryptorsVerified: true
        ))
        XCTAssertEqual(E2EEV2CallDataPolicy.verdict(
            requiresE2EE: true,
            senderIdentity: "remote",
            encryptionType: .none
        ), .endCall)
        XCTAssertEqual(E2EEV2CallDataPolicy.verdict(
            requiresE2EE: true,
            senderIdentity: nil,
            encryptionType: .none
        ), .endCall, "En clair, même d'un émetteur inconnu")
        XCTAssertEqual(E2EEV2CallDataPolicy.verdict(
            requiresE2EE: true,
            senderIdentity: nil,
            encryptionType: .gcm
        ), .ignore, "Émetteur pas encore annoncé par le serveur : ni accepté, ni motif de coupure")
        XCTAssertEqual(E2EEV2CallDataPolicy.verdict(
            requiresE2EE: true,
            senderIdentity: "remote",
            encryptionType: .gcm
        ), .accept)
        XCTAssertEqual(E2EEV2CallDataPolicy.verdict(
            requiresE2EE: false,
            senderIdentity: nil,
            encryptionType: .none
        ), .accept, "Appel en clair : inchangé")
        #endif
    }

    /// Le serveur média remplit lui-même une piste qui s'arrête ou se coupe. Seul ce cas attend.
    func testOnlyARemoteDecryptionFailureMayBeServerFiller() {
        XCTAssertTrue(E2EEV2CallCryptorPolicy.mayBeFiller(.decryption_failed, isRemote: true))
        XCTAssertFalse(E2EEV2CallCryptorPolicy.mayBeFiller(.decryption_failed, isRemote: false), "ma propre piste")
        for state in [E2EEState.new, .ok, .missing_key, .encryption_failed, .internal_error, .key_ratcheted] {
            XCTAssertFalse(E2EEV2CallCryptorPolicy.mayBeFiller(state, isRemote: true), "\(state)")
        }
    }

    private func verifiedTrio() -> E2EEV2LiveKitVerification {
        let verification = E2EEV2LiveKitVerification()
        for (participant, track) in [("alice", "TR_a"), ("bruno", "TR_b"), ("chloe", "TR_c")] {
            verification.expect(participantID: participant, trackID: track)
            verification.update(track, state: .ok)
        }
        XCTAssertTrue(verification.isVerified)
        return verification
    }

    /// L'état tardif d'une piste retirée ne concerne plus l'appel ; une piste jamais annoncée reste un échec.
    func testALateStateOfARemovedTrackDoesNotFailTheCall() {
        let verification = verifiedTrio()
        XCTAssertEqual(verification.update("TR_b", state: .decryption_failed), .tracked(owner: "bruno"),
                       "Le propriétaire est lu avec l'état : le départ peut suivre avant le jugement")
        XCTAssertFalse(verification.isTrackVerified("TR_b"), "Son image n'est plus montrée")
        XCTAssertTrue(verification.isVerified, "Rien d'indéchiffrable n'est rendu : le cadenas attend le verdict")
        verification.removeParticipant("bruno")
        verification.remove(participantID: "bruno", trackID: "TR_b")
        XCTAssertEqual(verification.update("TR_b", state: .decryption_failed), .removed)
        XCTAssertEqual(verification.count(100, on: "TR_b"), .settled)
        XCTAssertTrue(verification.isVerified, "Les deux autres restent vérifiés")
        XCTAssertEqual(verification.update("TR_inconnue", state: .ok), .unknown)
        XCTAssertFalse(verification.isVerified, "Une piste jamais annoncée reste un échec")
    }

    /// Une piste ouverte et indéchiffrable coupe l'appel après son délai, sauf si elle se rétablit.
    func testAnOpenUndecryptableTrackFailsAfterItsGrace() {
        let verification = verifiedTrio()
        verification.update("TR_b", state: .decryption_failed)
        XCTAssertEqual(verification.count(4, on: "TR_b"), .waiting)
        XCTAssertEqual(verification.count(1, on: "TR_b"), .failed)
        verification.update("TR_b", state: .ok)
        XCTAssertEqual(verification.count(100, on: "TR_b"), .settled)
        XCTAssertTrue(verification.isVerified)
    }

    /// Micro coupé : les silences du serveur ne comptent pas, que l'échec arrive avant ou après l'annonce.
    func testServerSilenceOnAMutedMicrophoneIsNotAFailure() {
        for failureFirst in [true, false] {
            let verification = verifiedTrio()
            if failureFirst { verification.update("TR_b", state: .decryption_failed) }
            XCTAssertFalse(verification.setMuted("TR_b", true))
            if !failureFirst { verification.update("TR_b", state: .decryption_failed) }
            XCTAssertTrue(verification.isVerified, "Rien d'indéchiffrable n'est rendu : toujours vérifié")
            XCTAssertFalse(verification.isTrackVerified("TR_b"), "La piste, elle, n'est pas montrée")
            XCTAssertEqual(verification.count(10_000, on: "TR_b"), .settled, "Un long silence ne coupe pas")

            XCTAssertTrue(verification.setMuted("TR_b", false), "Remis : à juger")
            XCTAssertEqual(verification.count(9, on: "TR_b"), .waiting)
            XCTAssertEqual(verification.count(1, on: "TR_b"), .failed, "Toujours rien de déchiffré : l'appel s'arrête")
            verification.update("TR_b", state: .ok)
            XCTAssertEqual(verification.count(10, on: "TR_b"), .settled)
            XCTAssertTrue(verification.isTrackVerified("TR_b"))
            // L'excuse ne vaut qu'une fois : ouverte, la piste retrouve le délai court.
            verification.update("TR_b", state: .decryption_failed)
            XCTAssertEqual(verification.count(5, on: "TR_b"), .failed)
        }
    }

    /// Une piste jamais déchiffrée n'a droit à aucun cadenas, même pendant le délai.
    func testATrackNeverDecryptedIsNeverCalledVerified() {
        let verification = E2EEV2LiveKitVerification()
        verification.expect(participantID: "alice", trackID: "TR_a")
        verification.expect(participantID: "bruno", trackID: "TR_b")
        verification.update("TR_a", state: .ok)
        verification.update("TR_b", state: .decryption_failed)
        XCTAssertFalse(verification.isVerified)
        XCTAssertEqual(verification.count(5, on: "TR_b"), .failed)
    }

    /// Une coupure de réseau au mauvais moment n'est pas un échec : le délai repart à la reconnexion.
    func testReconnectingGivesAFailingTrackANewDelay() {
        let verification = verifiedTrio()
        verification.update("TR_b", state: .decryption_failed)
        XCTAssertEqual(verification.count(4, on: "TR_b"), .waiting)
        XCTAssertEqual(verification.postponeVerdicts(), ["TR_b"])
        XCTAssertEqual(verification.count(9, on: "TR_b"), .waiting)
        XCTAssertEqual(verification.count(1, on: "TR_b"), .failed)
        _ = verification.setMuted("TR_b", true)
        XCTAssertEqual(verification.postponeVerdicts(), [], "Micro coupé : rien à juger")
    }

    // MARK: Attente comptée en secondes de paquets (§10.4, v0.4.42)

    private typealias Reading = E2EEV2CallPacketClock.Reading

    /// Les paquets arrivent : tout le temps compte, y compris celui d'avant le premier relevé.
    func testTimeCountsWhilePacketsArrive() {
        var clock = E2EEV2CallPacketClock()
        XCTAssertEqual(clock.counted(1, reading: nil), 0, "Pas encore de relevé")
        XCTAssertEqual(clock.counted(1, reading: Reading(packets: 40, takenAt: 1)), 0, "Rien à comparer")
        XCTAssertEqual(clock.counted(1, reading: Reading(packets: 90, takenAt: 2)), 3)
        XCTAssertEqual(clock.counted(1, reading: Reading(packets: 91, takenAt: 3)), 1, "Un seul paquet suffit")
    }

    /// Coupure de réseau : les relevés continuent, les paquets non. Rien ne compte, puis l'attente reprend.
    func testANetworkOutageDoesNotCount() {
        var clock = E2EEV2CallPacketClock()
        _ = clock.counted(1, reading: Reading(packets: 40, takenAt: 1))
        for second in 2...60 {
            XCTAssertEqual(clock.counted(1, reading: Reading(packets: 40, takenAt: Double(second))), 0)
        }
        XCTAssertEqual(clock.counted(1, reading: Reading(packets: 41, takenAt: 61)), 1)
    }

    /// Le relevé peut avoir une seconde de retard sur l'attente : le même relu ne vaut ni paquet, ni silence.
    func testARepeatedReadingWaitsForTheNextOne() {
        var clock = E2EEV2CallPacketClock()
        _ = clock.counted(1, reading: Reading(packets: 40, takenAt: 1))
        XCTAssertEqual(clock.counted(1, reading: Reading(packets: 40, takenAt: 1)), 0)
        XCTAssertEqual(clock.counted(1, reading: Reading(packets: 80, takenAt: 2)), 3)
        XCTAssertEqual(clock.counted(1, reading: Reading(packets: 80, takenAt: 2)), 0)
        XCTAssertEqual(clock.counted(1, reading: Reading(packets: 80, takenAt: 3)), 0, "Silence : le temps gardé est oublié")
        XCTAssertEqual(clock.counted(1, reading: Reading(packets: 99, takenAt: 4)), 1)
    }

    /// Compteur illisible ou figé : le temps compte toujours, un échec réel n'est jamais oublié.
    func testAnUnreadableCounterStillCounts() {
        var absent = E2EEV2CallPacketClock()
        XCTAssertEqual((0..<9).reduce(0.0) { total, _ in total + absent.counted(1, reading: nil) }, 9)
        var frozen = E2EEV2CallPacketClock()
        XCTAssertEqual((0..<10).reduce(0.0) { total, _ in
            total + frozen.counted(1, reading: Reading(packets: 40, takenAt: 1))
        }, 9, accuracy: 1)
    }

    /// Ensemble : vingt secondes de coupure au retour du micro, puis l'échec réel est jugé sur ce qui reste.
    func testAnOutagePausesTheWaitWithoutRestartingIt() {
        let verification = verifiedTrio()
        _ = verification.setMuted("TR_b", true)
        verification.update("TR_b", state: .decryption_failed)
        XCTAssertTrue(verification.setMuted("TR_b", false))
        var clock = E2EEV2CallPacketClock()
        var packets: UInt64 = 0
        func second(_ time: Int, arriving: Bool) -> E2EEV2LiveKitVerification.Wait {
            if arriving { packets += 30 }
            return verification.count(clock.counted(1, reading: Reading(packets: packets, takenAt: Double(time))), on: "TR_b")
        }
        for time in 1...6 { XCTAssertEqual(second(time, arriving: true), .waiting) }
        for time in 7...26 { XCTAssertEqual(second(time, arriving: false), .waiting) }
        for time in 27...29 { XCTAssertEqual(second(time, arriving: true), .waiting) }
        XCTAssertEqual(second(30, arriving: true), .failed)
    }

    /// Une coupure n'excuse que l'échec de déchiffrement : une clé manquante reste un échec.
    func testMutingDoesNotExcuseAnyOtherFailure() {
        let verification = verifiedTrio()
        _ = verification.setMuted("TR_b", true)
        verification.update("TR_b", state: .missing_key)
        XCTAssertFalse(verification.isVerified)
        XCTAssertFalse(verification.setMuted("TR_inconnue", true), "Piste jamais annoncée : ignorée")
    }

    func testE2EECryptorRejectsRatchetRevokedOrMissingKeys() {
        #if canImport(LiveKit)
        let verification = E2EEV2LiveKitVerification()
        verification.expectParticipant("local")
        verification.expectParticipant("remote")
        verification.expect(participantID: "local", trackID: "local-audio")
        verification.expect(participantID: "remote", trackID: "remote-audio")
        verification.update("local-audio", state: .ok)
        verification.update("remote-audio", state: .ok)
        XCTAssertTrue(verification.isVerified)
        XCTAssertTrue(verification.isTrackVerified("remote-audio"))

        verification.expect(participantID: "remote", trackID: "remote-video")
        XCTAssertFalse(verification.isVerified)
        XCTAssertFalse(verification.isTrackVerified("remote-video"), "Rien n'est montré avant « OK »")
        // Spec §10.3 : pas de ratchet, une clé par appel. Une clé qui bouge
        // est un échec, pas une rotation acceptable.
        verification.update("local-audio", state: .key_ratcheted)
        verification.update("remote-audio", state: .key_ratcheted)
        XCTAssertFalse(verification.isVerified)
        XCTAssertTrue(E2EEV2CallCryptorPolicy.isTerminalFailure(.key_ratcheted))

        verification.update("remote-audio", state: .missing_key)
        XCTAssertFalse(verification.isVerified)
        XCTAssertTrue(E2EEV2CallCryptorPolicy.isTerminalFailure(.missing_key))
        XCTAssertTrue(E2EEV2CallCryptorPolicy.isTerminalFailure(.decryption_failed))
        XCTAssertFalse(E2EEV2CallCryptorPolicy.isTerminalFailure(.new))
        XCTAssertFalse(E2EEV2CallCryptorPolicy.isTerminalFailure(.ok))

        verification.update("local-audio", state: .ok)
        verification.failGlobally()
        XCTAssertFalse(verification.isTrackVerified("local-audio"), "Un échec global cache tout")
        #endif
    }

    func testEncryptedCallAcceptsOnlyGCMTracks() {
        #if canImport(LiveKit)
        XCTAssertTrue(E2EEV2CallMediaPolicy.accepts(requiresE2EE: true, encryptionType: .gcm))
        XCTAssertFalse(E2EEV2CallMediaPolicy.accepts(requiresE2EE: true, encryptionType: .none),
                       "Une piste en clair met fin à un appel chiffré")
        XCTAssertFalse(E2EEV2CallMediaPolicy.accepts(requiresE2EE: true, encryptionType: .custom))
        XCTAssertTrue(E2EEV2CallMediaPolicy.accepts(requiresE2EE: false, encryptionType: .none),
                      "Un appel non chiffré garde ses pistes")
        #endif
    }

    func testEncryptedLocalTrackStaysMutedUntilItsCryptorIsOK() {
        #if canImport(LiveKit)
        XCTAssertFalse(E2EEV2CallLocalTrackPolicy.mayUnmute(encryptionType: .gcm, cryptorState: nil),
                       "Chiffreur pas encore attaché : la piste reste muette")
        XCTAssertFalse(E2EEV2CallLocalTrackPolicy.mayUnmute(encryptionType: .gcm, cryptorState: .new))
        XCTAssertFalse(E2EEV2CallLocalTrackPolicy.mayUnmute(encryptionType: .gcm, cryptorState: .key_ratcheted))
        XCTAssertFalse(E2EEV2CallLocalTrackPolicy.mayUnmute(encryptionType: .gcm, cryptorState: .encryption_failed))
        XCTAssertFalse(E2EEV2CallLocalTrackPolicy.mayUnmute(encryptionType: .none, cryptorState: .ok),
                       "Publiée en clair : jamais réactivée")
        XCTAssertTrue(E2EEV2CallLocalTrackPolicy.mayUnmute(encryptionType: .gcm, cryptorState: .ok))

        let verification = E2EEV2LiveKitVerification(requiresJoinProof: true)
        verification.expect(participantID: "local", trackID: "local-audio")
        XCTAssertEqual(verification.state(of: "local-audio"), .new)
        verification.update("local-audio", state: .ok)
        XCTAssertEqual(verification.state(of: "local-audio"), .ok, "Notre piste chiffre, preuve de jonction ou non")
        XCTAssertNil(verification.state(of: "absente"))
        verification.failGlobally()
        XCTAssertNil(verification.state(of: "local-audio"), "Après un échec global, plus rien n'est réactivé")
        #endif
    }

    // MARK: Appels chiffrés v2 (D.11, E.4)

    private static let callerKey = P256.Signing.PrivateKey()

    /// Descripteur signé par un appareil appelant de test.
    private func signedDescriptor(
        callId: String = "call_1234567890123456",
        epochNumber: Int = 4
    ) throws -> E2EEV2SignedCallDescriptor {
        try E2EEV2CallDescriptorFactory.make(
            conversationId: "conversation_1234567890123456",
            callId: callId,
            callerDeviceId: "device_caller_1234567890",
            epochId: "epoch_1234567890123456",
            epochNumber: epochNumber,
            keyCommitmentB64: Data(repeating: 3, count: 32).base64EncodedString(),
            callNonceB64: Data(repeating: 7, count: 32).base64EncodedString(),
            createdAtMs: 1_760_000_000_000,
            sign: { try E2EEV2LowS.sign($0, with: Self.callerKey) }
        )
    }

    private func json(_ descriptor: E2EEV2SignedCallDescriptor) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: [
            "descriptor": descriptor.signed.canonical,
            "signatureB64": descriptor.signed.signatureB64,
            "callerDeviceId": descriptor.callerDeviceId,
        ], options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    func testPendingE2EECallRequiresAnExactDescriptor() throws {
        let descriptor = try signedDescriptor()
        let data = Data("""
        {
          "pending": true,
          "callId": "call_1234567890123456",
          "conversationId": "conversation_1234567890123456",
          "callType": "AUDIO",
          "status": "RINGING",
          "callerName": null,
          "e2eeV2": \(try json(descriptor))
        }
        """.utf8)

        let call = try XCTUnwrap(decoder.decode(PendingCallsResponse.self, from: data).calls.first)
        XCTAssertTrue(call.e2eeRequired)
        XCTAssertEqual(call.e2eeV2, descriptor)

        // Une clé de trop dans `e2eeV2` : rien n'est lu.
        let extra = Data("""
        {"pending": true, "callId": "call_1234567890123456", "status": "RINGING",
         "e2eeV2": {"descriptor": "x", "signatureB64": "AA==", "callerDeviceId": "device_caller_1234567890", "epochKey": "AA=="}}
        """.utf8)
        XCTAssertThrowsError(try decoder.decode(PendingCallsResponse.self, from: extra))
    }

    func testPendingE2EERequiredMarkerWithoutDescriptorFailsClosed() {
        let data = Data(#"""
        {
          "pending": true,
          "callId": "call_1234567890123456",
          "conversationId": "conversation_1234567890123456",
          "callType": "AUDIO",
          "status": "RINGING",
          "e2eeRequired": true
        }
        """#.utf8)

        XCTAssertThrowsError(try decoder.decode(PendingCallsResponse.self, from: data))
    }

    func testIncomingVoipE2EEPayloadIsFailClosedAndLegacyPushesStayReconcilable() throws {
        XCTAssertEqual(IncomingCallE2EEContract.parse(["callId": "legacy"]), .unresolved)
        XCTAssertEqual(IncomingCallE2EEContract.parse(["e2eeRequired": false]), .legacy)
        XCTAssertEqual(IncomingCallE2EEContract.parse(["e2eeRequired": true]), .invalid)

        let descriptor = try signedDescriptor(epochNumber: 9)
        let object: [String: Any] = [
            "descriptor": descriptor.signed.canonical,
            "signatureB64": descriptor.signed.signatureB64,
            "callerDeviceId": descriptor.callerDeviceId,
        ]
        guard case .required(let value) = IncomingCallE2EEContract.parse(["callId": "call_1234567890123456", "e2eeV2": object]) else {
            return XCTFail("Le descripteur VoIP exact doit être accepté")
        }
        XCTAssertEqual(value, descriptor)
        XCTAssertEqual(value.descriptor.epochNumber, 9)

        var malformed = object
        malformed["epochKey"] = Data(repeating: 1, count: 32).base64EncodedString()
        XCTAssertEqual(IncomingCallE2EEContract.parse(["e2eeV2": malformed]), .invalid)
        var otherCaller = object
        otherCaller["callerDeviceId"] = "device_other_123456789012"
        XCTAssertEqual(IncomingCallE2EEContract.parse(["e2eeV2": otherCaller]), .invalid,
                       "L'appareil annoncé doit être celui que le descripteur signe")
        XCTAssertEqual(IncomingCallE2EEContract.parse(["e2eeRequired": false, "e2eeV2": object]), .invalid)
    }

    func testE2EECallWireSendsTheSignedDescriptorAndRejectsADowngradedResponse() throws {
        let descriptor = try signedDescriptor(epochNumber: 5)
        let body = CallE2EEV2Wire.initiateBody(conversationId: "conversation_1234567890123456", type: "VIDEO", descriptor: descriptor)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["conversationId", "type", "callId", "e2eeV2"])
        XCTAssertEqual(object["callId"] as? String, descriptor.descriptor.callId)
        XCTAssertEqual(Set((object["e2eeV2"] as? [String: Any])?.keys ?? [:].keys), ["descriptor", "signatureB64", "callerDeviceId"])
        XCTAssertEqual(
            try XCTUnwrap(JSONSerialization.jsonObject(with: CallE2EEV2Wire.answerBody(callId: "call_1234567890123456")) as? [String: String]),
            ["callId": "call_1234567890123456"]
        )

        func response(_ e2eeV2: String?, callId: String = "call_1234567890123456") -> Data {
            Data("""
            {"callId": "\(callId)", "roomName": "call-room", "token": "livekit-token-value",
             "wsUrl": "wss://livekit.example.test", "type": "VIDEO", "livekitIdentity": "user_a.device_a"\(e2eeV2.map { ", \"e2eeV2\": \($0)" } ?? "")}
            """.utf8)
        }
        let valid = try CallE2EEV2Wire.decodeInitiated(response(try json(descriptor)), sent: descriptor)
        XCTAssertEqual(valid.id, "call_1234567890123456")
        XCTAssertEqual(valid.livekitIdentity, "user_a.device_a")
        XCTAssertThrowsError(try CallE2EEV2Wire.decodeInitiated(response(nil), sent: descriptor), "Réponse sans descripteur")
        let other = try signedDescriptor(epochNumber: 6)
        XCTAssertThrowsError(try CallE2EEV2Wire.decodeInitiated(response(try json(other)), sent: descriptor), "Autre descripteur")
        XCTAssertEqual(try CallE2EEV2Wire.decodeAnswered(response(try json(descriptor)), callId: "call_1234567890123456").e2eeV2, descriptor)
        XCTAssertThrowsError(try CallE2EEV2Wire.decodeAnswered(response(nil), callId: "call_1234567890123456"))
    }

    // MARK: Vague 2 de l'audit des appels

    func testBusyReasonIsOnlyReadWhenTheServerSaysBusy() throws {
        func session(_ extra: String) throws -> CallSession {
            try decoder.decode(
                CallSession.self,
                from: Data(#"{"callId":"call_busy_1","type":"AUDIO","status":"RINGING"\#(extra)}"#.utf8)
            )
        }
        XCTAssertTrue(try session(#","endReason":"busy""#).isBusy)
        XCTAssertFalse(try session("").isBusy)
        XCTAssertFalse(try session(#","endReason":"declined""#).isBusy)
        XCTAssertFalse(try session(#","endReason":null"#).isBusy)
        XCTAssertFalse(try session(#","endReason":3"#).isBusy)
    }

    func testBusyEncryptedInitiateStillComparesTheSentDescriptor() throws {
        let descriptor = try signedDescriptor(epochNumber: 5)
        func response(_ e2eeV2: String?) -> Data {
            Data("""
            {"callId": "call_1234567890123456", "type": "AUDIO", "endReason": "busy"\(e2eeV2.map { ", \"e2eeV2\": \($0)" } ?? "")}
            """.utf8)
        }
        let busy = try CallE2EEV2Wire.decodeInitiated(response(try json(descriptor)), sent: descriptor)
        XCTAssertTrue(busy.isBusy)
        XCTAssertThrowsError(try CallE2EEV2Wire.decodeInitiated(response(nil), sent: descriptor))
        let other = try signedDescriptor(epochNumber: 6)
        XCTAssertThrowsError(try CallE2EEV2Wire.decodeInitiated(response(try json(other)), sent: descriptor))
    }

    @MainActor
    private func ringingCall(callId: String? = "call_ring_1", isOutgoing: Bool = false) -> CallManager.ActiveCall {
        CallManager.ActiveCall(
            id: UUID(), callId: callId, conversationId: "conversation_1",
            handle: "Camille", hasVideo: false, isOutgoing: isOutgoing
        )
    }

    @MainActor
    func testRingingPollNeverClosesACallThatIsBeingAnswered() {
        var call = ringingCall()
        XCTAssertTrue(CallLifecyclePolicy.reconciliationMayClose(call))
        call.isAnswering = true
        XCTAssertFalse(CallLifecyclePolicy.reconciliationMayClose(call))
        call.isAnswering = false
        call.isAnswered = true
        XCTAssertFalse(CallLifecyclePolicy.reconciliationMayClose(call))
        call.isAnswered = false
        call.isEnding = true
        XCTAssertFalse(CallLifecyclePolicy.reconciliationMayClose(call))
        XCTAssertFalse(CallLifecyclePolicy.reconciliationMayClose(ringingCall(isOutgoing: true)))
    }

    @MainActor
    func testCancellationAnnouncementClosesOnlyTheRingingCallWithThatId() {
        var call = ringingCall()
        XCTAssertTrue(CallLifecyclePolicy.closesOnRemoteCancellation(call, callId: "call_ring_1"))
        XCTAssertFalse(CallLifecyclePolicy.closesOnRemoteCancellation(call, callId: "call_other"))
        XCTAssertFalse(CallLifecyclePolicy.closesOnRemoteCancellation(nil, callId: "call_ring_1"))
        XCTAssertFalse(CallLifecyclePolicy.closesOnRemoteCancellation(ringingCall(isOutgoing: true), callId: "call_ring_1"))
        call.isAnswering = true
        XCTAssertFalse(CallLifecyclePolicy.closesOnRemoteCancellation(call, callId: "call_ring_1"))
        call.isAnswering = false
        call.isAnswered = true
        XCTAssertFalse(CallLifecyclePolicy.closesOnRemoteCancellation(call, callId: "call_ring_1"))
    }

    @MainActor
    func testOutgoingCallHungUpDuringCreationIsNotJoined() {
        var call = ringingCall(isOutgoing: true)
        XCTAssertTrue(CallLifecyclePolicy.outgoingCallIsStillWanted(call, uuid: call.id))
        XCTAssertFalse(CallLifecyclePolicy.outgoingCallIsStillWanted(nil, uuid: call.id), "Écran déjà fermé")
        XCTAssertFalse(CallLifecyclePolicy.outgoingCallIsStillWanted(call, uuid: UUID()), "Un autre appel a pris la place")
        call.isEnding = true
        XCTAssertFalse(CallLifecyclePolicy.outgoingCallIsStillWanted(call, uuid: call.id))
    }

    func testIncomingCallDoesNotRingWithoutTheRightSession() {
        let mine = PushOwnerScope.id(for: "user-a")
        let other = PushOwnerScope.id(for: "user-b")
        XCTAssertTrue(IncomingCallRecipient.shouldRing(declaredOwnerScope: mine, currentOwnerScopeId: mine, sessionIsReadable: true))
        XCTAssertTrue(IncomingCallRecipient.shouldRing(declaredOwnerScope: nil, currentOwnerScopeId: mine, sessionIsReadable: true),
                      "Une annonce sans destinataire garde le comportement d'avant")
        XCTAssertFalse(IncomingCallRecipient.shouldRing(declaredOwnerScope: other, currentOwnerScopeId: mine, sessionIsReadable: true))
        XCTAssertFalse(IncomingCallRecipient.shouldRing(declaredOwnerScope: mine, currentOwnerScopeId: nil, sessionIsReadable: true))
        XCTAssertFalse(IncomingCallRecipient.shouldRing(declaredOwnerScope: nil, currentOwnerScopeId: nil, sessionIsReadable: true))
        // Avant le premier déverrouillage après un redémarrage, le compte n'est pas lisible.
        XCTAssertTrue(IncomingCallRecipient.shouldRing(declaredOwnerScope: mine, currentOwnerScopeId: nil, sessionIsReadable: false))
        XCTAssertFalse(IncomingCallRecipient.shouldRing(declaredOwnerScope: other, currentOwnerScopeId: mine, sessionIsReadable: false))
    }

    func testOnlyAFocusFilterTurnsAnIncomingCallIntoAMissedOne() {
        // Valeurs de CXError.h : 3 = FilteredByDoNotDisturb, 4 = FilteredByBlockList.
        XCTAssertTrue(IncomingCallReportFailure.isFilteredByFocus(
            NSError(domain: CXErrorDomainIncomingCall, code: 3)
        ))
        XCTAssertFalse(IncomingCallReportFailure.isFilteredByFocus(
            NSError(domain: CXErrorDomainIncomingCall, code: 4)
        ))
        XCTAssertFalse(IncomingCallReportFailure.isFilteredByFocus(
            NSError(domain: CXErrorDomainIncomingCall, code: 2)
        ))
        XCTAssertFalse(IncomingCallReportFailure.isFilteredByFocus(
            NSError(domain: NSCocoaErrorDomain, code: 3)
        ))
    }

    func testSpeakerChosenOutsideTheAppIsFollowedNotUndone() {
        // Le haut-parleur d'iOS : route « override » qui contredit la sortie voulue.
        XCTAssertEqual(CallAudioRoutePolicy.speakerChoiceMadeOutsideTheApp(
            isOverrideChange: true, onSpeaker: true, desiredSpeaker: false
        ), true)
        XCTAssertEqual(CallAudioRoutePolicy.speakerChoiceMadeOutsideTheApp(
            isOverrideChange: true, onSpeaker: false, desiredSpeaker: true
        ), false)
        // Ce que l'app a elle-même posé, ou un autre motif (casque branché) : aucun choix.
        XCTAssertNil(CallAudioRoutePolicy.speakerChoiceMadeOutsideTheApp(
            isOverrideChange: true, onSpeaker: true, desiredSpeaker: true
        ))
        XCTAssertNil(CallAudioRoutePolicy.speakerChoiceMadeOutsideTheApp(
            isOverrideChange: false, onSpeaker: true, desiredSpeaker: false
        ))
    }

    #if canImport(LiveKit)
    func testOnlyANetworkFailureIsReadAsALostConnection() {
        XCTAssertTrue(LiveKitDisconnectCause.isNetworkLoss(LiveKitError(.network)))
        XCTAssertTrue(LiveKitDisconnectCause.isNetworkLoss(LiveKitError(.timedOut)))
        XCTAssertTrue(LiveKitDisconnectCause.isNetworkLoss(LiveKitError(.serverPingTimedOut)))
        XCTAssertTrue(LiveKitDisconnectCause.isNetworkLoss(LiveKitError(.stateMismatch)))
        XCTAssertFalse(LiveKitDisconnectCause.isNetworkLoss(LiveKitError(.roomDeleted)))
        XCTAssertFalse(LiveKitDisconnectCause.isNetworkLoss(LiveKitError(.participantRemoved)))
        XCTAssertFalse(LiveKitDisconnectCause.isNetworkLoss(nil))
    }
    #endif

    func testCallsServiceSendsTheSignedV2BodyOnceAndBindsTheResponse() async throws {
        let previousUserId = LocalAccountScope.currentUserId
        LocalAccountScope.activate(userId: "call-wire-test-user")
        defer {
            if let previousUserId {
                LocalAccountScope.activate(userId: previousUserId)
            } else {
                LocalAccountScope.deactivate()
            }
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("call-wire-access-token")
        let api = APIClient(
            config: .test,
            credentials: credentials,
            session: URLSession(configuration: configuration)
        )
        let identityStore = E2EEV2DeviceIdentityStore(tokenStore: InMemoryTokenStore(), allowsOwner: { _ in true })
        _ = try identityStore.loadOrCreate(label: "Call wire test")
        let transport = E2EEV2APITransport(api: api, identityStore: identityStore)
        let service = CallsService(api: api, e2eeTransport: transport)
        let descriptor = try signedDescriptor(epochNumber: 12)
        let served = try json(descriptor)
        var requestCount = 0

        MockURLProtocol.requestHandler = { request in
            requestCount += 1
            XCTAssertEqual(request.url?.path, "/api/calls/initiate")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(
                request.value(forHTTPHeaderField: ClientProtocolContract.protocolVersionHeader),
                "2"
            )
            XCTAssertTrue(
                request.value(forHTTPHeaderField: ClientProtocolContract.capabilitiesHeaderName)?
                    .contains(E2EEV2ActivationPolicy.verifiedCallsCapability) == true
            )
            XCTAssertNotNil(request.value(forHTTPHeaderField: E2EEV2SignedRequest.headerSignature))
            let body = request.httpBody ?? request.httpBodyStream.flatMap { stream in
                stream.open()
                defer { stream.close() }
                var result = Data()
                var buffer = [UInt8](repeating: 0, count: 4_096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    result.append(buffer, count: count)
                }
                return result
            }
            let object = try XCTUnwrap(
                body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            )
            XCTAssertNil(object["epochKey"])
            XCTAssertEqual(object["callId"] as? String, descriptor.descriptor.callId)
            XCTAssertEqual((object["e2eeV2"] as? [String: Any])?["descriptor"] as? String, descriptor.signed.canonical)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data("""
            {"callId": "call_1234567890123456", "roomName": "call-room", "token": "livekit-token-value",
             "wsUrl": "wss://livekit.example.test", "type": "AUDIO", "e2eeV2": \(served)}
            """.utf8))
        }

        let session = try await service.initiate(
            conversationId: "conversation_1234567890123456",
            mode: "audio",
            e2ee: descriptor
        )

        XCTAssertEqual(requestCount, 1, "Une preuve signée ne doit jamais être rejouée automatiquement")
        XCTAssertTrue(session.e2eeRequired)
        XCTAssertEqual(session.e2eeV2, descriptor)

        // Refus du serveur : son code remonte, sans nouvel essai automatique.
        MockURLProtocol.requestHandler = { request in
            requestCount += 1
            return (HTTPURLResponse(url: request.url!, statusCode: 409, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!,
                    Data(#"{"error":"stale","code":"E2EE_EPOCH_STALE"}"#.utf8))
        }
        do {
            _ = try await service.initiate(conversationId: "conversation_1234567890123456", mode: "audio", e2ee: descriptor)
            XCTFail("Refus attendu")
        } catch {
            XCTAssertEqual(error as? CallsServiceError, .refused(code: "E2EE_EPOCH_STALE"))
        }
        XCTAssertEqual(requestCount, 2)

        // Contact bloqué (signalquest#2102) : l'écran d'échec le dit, au lieu d'accuser le chiffrement.
        MockURLProtocol.requestHandler = { request in
            requestCount += 1
            return (HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!,
                    Data(#"{"error":"Vous avez été bloqué par ce contact.","code":"FORBIDDEN","details":{"block":"by_contact"}}"#.utf8))
        }
        do {
            _ = try await service.initiate(conversationId: "conversation_1234567890123456", mode: "audio", e2ee: descriptor)
            XCTFail("Refus attendu")
        } catch {
            XCTAssertEqual(CallManager.failureMessage(for: error), ConversationBlock(byContact: true).message)
        }
        XCTAssertEqual(requestCount, 3)
    }

    func testScreenSharingRemainsDisabledByDefault() {
        XCTAssertFalse(SQFeatures.callScreenSharingEnabled)
    }

    @MainActor
    func testLiveKitE2EEMediaInteropLocalQA() async throws {
        #if DEBUG
        #if canImport(LiveKit)
        let fixture = try LiveKitMediaQAFixture.loadFromRunner()
        var epochKey = fixture.epochKey
        defer { epochKey.resetBytes(in: 0..<epochKey.count) }
        let context = E2EEV2CallFrameKeyContext(
            conversationId: fixture.call.conversationId,
            epochNumber: fixture.e2ee.descriptor.epochNumber,
            callId: fixture.call.callId
        )
        let e2eeSession = try E2EEV2LiveKitSession.make(epochKey: epochKey, context: context)
        let client = LiveKitClient()
        let renderer = LiveKitMediaQACountingRenderer()
        var receivedSequences = Set<Int>()
        var acknowledgedSequences = Set<Int>()
        var unexpectedBadKeyPacket = false
        var publishFailure: String?
        var correctCryptorsVerified = false
        var remoteAudioTrackDecrypted = false

        client.onDataReceived = { [weak client] senderIdentity, data, topic in
            guard senderIdentity == fixture.web.identity,
                  topic == LiveKitMediaQAFixture.topic,
                  let packet = try? JSONDecoder().decode(LiveKitMediaQAPacket.self, from: data),
                  packet.v == 1,
                  packet.runId == fixture.runId,
                  packet.kind == "ping",
                  packet.sender == "web",
                  ["initial", "reconnect", "bad-key"].contains(packet.phase) else { return }
            if packet.phase == "bad-key" {
                unexpectedBadKeyPacket = true
                return
            }
            receivedSequences.insert(packet.sequence)
            let pong = LiveKitMediaQAPacket(
                v: 1,
                runId: fixture.runId,
                kind: "pong",
                phase: packet.phase,
                sender: "ios",
                sequence: packet.sequence
            )
            Task { @MainActor [weak client] in
                do {
                    let encoded = try JSONEncoder().encode(pong)
                    try await client?.publishData(encoded, topic: LiveKitMediaQAFixture.topic)
                    acknowledgedSequences.insert(packet.sequence)
                } catch {
                    publishFailure = error.localizedDescription
                }
            }
        }

        await client.connect(
            url: fixture.liveKitURL,
            token: fixture.ios.token,
            room: fixture.livekit.roomName,
            video: false,
            e2eeSession: e2eeSession,
            mediaSetupMode: .localQADataOnly
        )
        do {
            try await waitForLiveKitMediaQA("room-connected") { client.state == .connected }
            guard client.state == .connected else {
                throw LiveKitMediaQAError.failed("ios-room-not-connected")
            }
            let bootstrap = LiveKitMediaQAPacket(
                v: 1,
                runId: fixture.runId,
                kind: "pong",
                phase: "bootstrap",
                sender: "ios",
                sequence: 0
            )
            try await client.publishData(
                JSONEncoder().encode(bootstrap),
                topic: LiveKitMediaQAFixture.topic
            )
            try await waitForLiveKitMediaQA("remote-web-video") {
                client.remoteVideos.contains { $0.participantID == fixture.web.identity }
            }
            try await waitForLiveKitMediaQA("remote-web-audio") {
                client.remoteAudios.contains { $0.participantID == fixture.web.identity }
            }
            guard let remoteVideo = client.remoteVideos.first(where: {
                $0.participantID == fixture.web.identity && !$0.isScreenShare
            }) else {
                throw LiveKitMediaQAError.failed("remote-web-video-unavailable")
            }
            remoteVideo.track.add(videoRenderer: renderer)
            defer { remoteVideo.track.remove(videoRenderer: renderer) }
            try await waitForLiveKitMediaQA("remote-web-video-frames") { renderer.frameCount > 0 }
            try await waitForLiveKitMediaQA("initial-data") {
                receivedSequences.contains(1) && acknowledgedSequences.contains(1)
            }
            try await waitForLiveKitMediaQA("cryptors-verified") { client.isE2EEVerified }
            correctCryptorsVerified = client.isE2EEVerified
            remoteAudioTrackDecrypted = client.remoteAudios.contains {
                $0.participantID == fixture.web.identity
            }
            try await waitForLiveKitMediaQA("reconnected-data") {
                receivedSequences.contains(2) && acknowledgedSequences.contains(2)
            }
            try await waitForLiveKitMediaQA("wrong-key-decryption-failure") {
                client.e2eeDataDecryptionFailureCount > 0 && !client.isE2EEVerified
            }
            let wrongKeyProbe = LiveKitMediaQAPacket(
                v: 1,
                runId: fixture.runId,
                kind: "pong",
                phase: "bad-key",
                sender: "ios",
                sequence: 3
            )
            try await client.publishData(
                JSONEncoder().encode(wrongKeyProbe),
                topic: LiveKitMediaQAFixture.topic
            )
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertNil(publishFailure)
            XCTAssertFalse(unexpectedBadKeyPacket)

            let publicResult: [String: Any] = [
                "version": 1,
                "runId": fixture.runId,
                "client": "ios",
                "connected": true,
                "correctCryptorsVerified": correctCryptorsVerified,
                "remoteWebVideoFrames": renderer.frameCount,
                "remoteWebAudioTrackDecrypted": remoteAudioTrackDecrypted,
                "bidirectionalDataBeforeReconnect": acknowledgedSequences.contains(1),
                "bidirectionalDataAfterReconnect": acknowledgedSequences.contains(2),
                "wrongKeyDataRejected": !unexpectedBadKeyPacket,
                "wrongKeyDecryptionFailures": client.e2eeDataDecryptionFailureCount,
                "wrongKeyVerificationFailed": !client.isE2EEVerified,
            ]
            let output = try JSONSerialization.data(withJSONObject: publicResult, options: [.sortedKeys])
            print("SQ_LIVEKIT_MEDIA_QA_RESULT_B64=\(output.base64EncodedString())")
            await client.disconnect()
        } catch {
            await client.disconnect()
            throw error
        }
        #else
        throw XCTSkip("LiveKit SDK unavailable in this test build")
        #endif
        #else
        throw XCTSkip("Le bootstrap média LiveKit local est volontairement limité aux builds Debug")
        #endif
    }
}

#if canImport(LiveKit)
private struct LiveKitMediaQAPacket: Codable {
    let v: Int
    let runId: String
    let kind: String
    let phase: String
    let sender: String
    let sequence: Int
}

private enum LiveKitMediaQAError: Error, CustomStringConvertible {
    case failed(String)

    var description: String {
        switch self {
        case .failed(let reason): reason
        }
    }
}

private struct LiveKitMediaQAFixture: Decodable {
    static let topic = "sq_e2ee_call_qa"

    struct Participant: Decodable {
        let identity: String
        let platform: String
        let token: String
    }
    struct LiveKitBlock: Decodable {
        let wsUrl: String
        let roomName: String
        let participants: [Participant]
    }
    struct Descriptor: Decodable {
        let version: Int
        let provider: String
        let epochNumber: Int
        let required: Bool
    }
    struct E2EEBlock: Decodable {
        let descriptor: Descriptor
        let epochKeyB64: String
    }
    struct CallBlock: Decodable {
        let conversationId: String
        let callId: String
    }

    let version: Int
    let runId: String
    let livekit: LiveKitBlock
    let e2ee: E2EEBlock
    let call: CallBlock

    var liveKitURL: URL { URL(string: livekit.wsUrl)! }
    var epochKey: Data { Data(base64Encoded: e2ee.epochKeyB64)! }
    var ios: Participant { participant("ios")! }
    var web: Participant { participant("web")! }

    static func loadFromRunner() throws -> Self {
        let environment = ProcessInfo.processInfo.environment
        let inline = environment["SQ_LIVEKIT_MEDIA_QA_FIXTURE_B64"]
            ?? environment["TEST_RUNNER_SQ_LIVEKIT_MEDIA_QA_FIXTURE_B64"]
        let path = environment["SQ_LIVEKIT_MEDIA_QA_FIXTURE_PATH"]
            ?? environment["TEST_RUNNER_SQ_LIVEKIT_MEDIA_QA_FIXTURE_PATH"]
        guard inline != nil || path != nil else {
            throw XCTSkip("LiveKit media QA fixture not provided")
        }
        guard !(inline != nil && path != nil) else {
            throw LiveKitMediaQAError.failed("ambiguous-media-qa-fixture")
        }
        let data: Data
        if let inline {
            guard inline.utf8.count <= 96 * 1_024, let decoded = Data(base64Encoded: inline) else {
                throw LiveKitMediaQAError.failed("invalid-media-qa-fixture-base64")
            }
            data = decoded
        } else {
            guard let path else { throw LiveKitMediaQAError.failed("missing-media-qa-fixture") }
            data = try Data(contentsOf: URL(fileURLWithPath: path), options: [.mappedIfSafe])
        }
        guard data.count <= 64 * 1_024 else {
            throw LiveKitMediaQAError.failed("media-qa-fixture-too-large")
        }
        let fixture = try JSONDecoder().decode(Self.self, from: data)
        guard fixture.version == 1,
              !fixture.runId.isEmpty, fixture.runId.count <= 96,
              fixture.e2ee.descriptor.version == 1,
              fixture.e2ee.descriptor.provider == "LIVEKIT_FRAME_CRYPTOR_V1",
              fixture.e2ee.descriptor.required,
              fixture.e2ee.descriptor.epochNumber > 0,
              fixture.epochKey.count == 32,
              validOpaqueID(fixture.call.conversationId),
              validOpaqueID(fixture.call.callId),
              strictLoopbackLiveKitURL(fixture.liveKitURL),
              let ios = fixture.participant("ios"),
              let web = fixture.participant("web"),
              ios.identity != web.identity,
              ios.token != web.token else {
            throw LiveKitMediaQAError.failed("invalid-media-qa-fixture")
        }
        return fixture
    }

    private func participant(_ platform: String) -> Participant? {
        let matches = livekit.participants.filter { $0.platform.lowercased() == platform }
        guard matches.count == 1, let value = matches.first,
              !value.identity.isEmpty, value.identity.count <= 160,
              value.token.count >= 16, value.token.count <= 32_768,
              value.token.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        return value
    }

    private static func validOpaqueID(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{15,127}$"#, options: .regularExpression) != nil
    }

    private static func strictLoopbackLiveKitURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["ws", "wss"].contains(components.scheme?.lowercased() ?? ""),
              ["localhost", "127.0.0.1", "::1"].contains(components.host?.lowercased() ?? ""),
              components.port != nil,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else { return false }
        return true
    }
}

private final class LiveKitMediaQACountingRenderer: NSObject, VideoRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var frames = 0

    @MainActor var isAdaptiveStreamEnabled: Bool { true }
    @MainActor var adaptiveStreamSize: CGSize { CGSize(width: 320, height: 240) }

    nonisolated func render(frame: VideoFrame) {
        lock.lock()
        frames += 1
        lock.unlock()
    }

    var frameCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return frames
    }
}

@MainActor
private func waitForLiveKitMediaQA(
    _ label: String,
    attempts: Int = 750,
    predicate: @escaping @MainActor () -> Bool
) async throws {
    for _ in 0..<attempts {
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(100))
    }
    throw LiveKitMediaQAError.failed("media-qa-timeout:\(label)")
}
#endif
