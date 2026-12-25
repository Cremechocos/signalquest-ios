import XCTest
@testable import SignalQuest

/// Audit du 21/12, vague 2, lot messages : liste, rattrapage, recherche locale, histoires.
final class MessagesWave2Tests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.requestHandler = nil
        super.tearDown()
    }

    // MARK: DEC-1 : le résumé de la liste ne sert que `sender.id`

    func testListSummaryReadsTheAuthorFromTheSenderObject() throws {
        let json = """
        {"id":"c1","isGroup":false,"participants":[],
         "lastMessageAt":"2026-12-20T10:00:00.000Z","lastReadAt":"2026-12-20T09:00:00.000Z",
         "lastMessage":{"id":"m1","kind":"TEXT","content":"ok","createdAt":"2026-12-20T10:00:00.000Z",
                        "sender":{"id":"me","name":"Moi","email":"moi@example.com"}}}
        """
        let conversation = try JSONDecoder.signalQuest.decode(MessageConversation.self, from: Data(json.utf8))
        XCTAssertEqual(conversation.lastMessage?.senderId, "me")
        XCTAssertFalse(conversation.isUnread(currentUserId: "me"), "Son propre dernier message ne rend pas la conversation non lue")
        XCTAssertFalse(conversation.canMarkUnread(currentUserId: "me"))
        XCTAssertTrue(conversation.isUnread(currentUserId: "other"))
    }

    func testFlatSenderIdStillWins() throws {
        let json = #"{"id":"m1","senderId":"flat","sender":{"id":"nested","email":""}}"#
        let item = try JSONDecoder.signalQuest.decode(MessageItem.self, from: Data(json.utf8))
        XCTAssertEqual(item.senderId, "flat")
    }

    // MARK: MSB-1 : l'autre a supprimé la conversation

    func testDirectConversationWithoutPeerNeverShowsTheMemberOwnIdentity() {
        let me = ConversationParticipant(
            userId: "me", role: nil, joinedAt: nil, lastReadAt: nil,
            user: MessageUser(id: "me", name: "Alexandre Test", email: "", avatarUrl: URL(string: "https://example.com/moi.jpg")),
            presence: nil
        )
        let conversation = MessageConversation(
            id: "c1", title: nil, isGroup: false, e2eeEnabled: false, groupPhotoUrl: nil, createdAt: nil,
            updatedAt: nil, lastMessageAt: nil, lastReadAt: nil, pinnedAt: nil, participants: [me], lastMessage: nil,
            directPeerUserId: "peer"
        )
        let title = conversation.displayTitle(excluding: "me")
        XCTAssertFalse(title.isEmpty)
        XCTAssertFalse(title.contains("Alexandre Test"))
        XCTAssertNil(conversation.displayAvatarURL(excluding: "me"))
        // Sans compte courant connu, l'ancien repli reste : rien n'est exclu.
        XCTAssertEqual(conversation.displayTitle(excluding: nil), "Alexandre Test")
    }

    /// Règle commune avec Android (25/12) : la couleur suit le statut, et un statut réglé la veille ne vaut rien.
    func testPresenceFollowsTheStatusAndForgetsAnOldOne() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func shown(_ status: String?, online: Bool?, seen seconds: TimeInterval? = nil) -> SocialPresenceStatus? {
            SocialPresence(status: status, customStatus: nil, lastSeenAt: seconds.map { now.addingTimeInterval(-$0) }, isOnline: online)
                .shownStatus(now: now)
        }
        XCTAssertEqual(shown("online", online: true), .online)
        XCTAssertEqual(shown("away", online: true), .away)
        XCTAssertEqual(shown("DND", online: true), .dnd)
        XCTAssertEqual(shown(nil, online: true), .online)
        XCTAssertNil(shown("online", online: false))
        XCTAssertNil(shown("offline", online: true, seen: 5), "parti à l'instant : le serveur le dit encore en ligne")
        XCTAssertNil(shown("invisible", online: true))
        // Liste d'amis : `isOnline` n'y est vrai que pour « en ligne ».
        XCTAssertEqual(shown("away", online: false, seen: 60), .away)
        XCTAssertNil(shown("away", online: false, seen: 121))
        XCTAssertNil(shown("dnd", online: false), "dernière connexion non partagée")
    }

    // MARK: MSB-24 : la pastille « en ligne » ne compte pas le compte courant

    func testTheOnlineDotIgnoresOneselfAndADirectConversationIsRecognised() {
        func member(_ id: String, online: Bool?) -> ConversationParticipant {
            ConversationParticipant(
                userId: id, role: nil, joinedAt: nil, lastReadAt: nil,
                user: MessageUser(id: id, name: id, email: "", avatarUrl: nil),
                presence: online.map { SocialPresence(status: nil, customStatus: nil, lastSeenAt: nil, isOnline: $0) }
            )
        }
        func conversation(_ members: [ConversationParticipant], group: Bool = false, peer: String? = nil) -> MessageConversation {
            MessageConversation(
                id: "c1", title: nil, isGroup: group, e2eeEnabled: false, groupPhotoUrl: nil, createdAt: nil,
                updatedAt: nil, lastMessageAt: nil, lastReadAt: nil, pinnedAt: nil, participants: members, lastMessage: nil,
                directPeerUserId: peer
            )
        }
        let me = member("me", online: true)
        XCTAssertNil(conversation([me, member("a", online: false)]).otherPresence(excluding: "me"))
        XCTAssertNil(conversation([me], peer: "a").otherPresence(excluding: "me"), "Ancien membre")
        XCTAssertEqual(conversation([me, member("a", online: true)]).otherPresence(excluding: "me"), .online)
        XCTAssertEqual(conversation([me, member("a", online: nil), member("b", online: true)], group: true)
            .otherPresence(excluding: "me"), .online)
        XCTAssertNil(conversation([me]).otherPresence(excluding: nil), "Compte inconnu : rien d'affirmé")

        XCTAssertTrue(conversation([me, member("a", online: nil)]).isDirect(with: "a"))
        XCTAssertTrue(conversation([me], peer: "a").isDirect(with: "a"))
        XCTAssertFalse(conversation([me, member("a", online: nil)], group: true).isDirect(with: "a"))
        XCTAssertFalse(conversation([me, member("b", online: nil)], peer: "b").isDirect(with: "a"))
    }

    // MARK: MSB-14 : le rattrapage lit tous les lots

    func testDeltaFollowsHasMoreAndMovesSinceForward() async throws {
        func message(_ id: String, _ createdAt: String) -> String {
            #"{"id":"\#(id)","conversationId":"c1","senderId":"u1","kind":"TEXT","content":"x","createdAt":"\#(createdAt)"}"#
        }
        var sinceValues: [String] = []
        MockURLProtocol.requestHandler = { request in
            let since = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "since" }?.value ?? ""
            sinceValues.append(since)
            let body = sinceValues.count == 1
                ? #"{"hasMore":true,"messages":[\#(message("m1", "2026-12-20T10:00:01.000Z")),\#(message("m2", "2026-12-20T10:00:05.500Z"))]}"#
                : #"{"hasMore":false,"messages":[\#(message("m2", "2026-12-20T10:00:05.500Z")),\#(message("m3", "2026-12-20T10:00:09.000Z"))]}"#
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                    headerFields: ["Content-Type": "application/json"])!, Data(body.utf8))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("delta-access-token")
        let service = MessagesService(api: APIClient(config: .test, credentials: credentials, session: URLSession(configuration: configuration)))

        let start = Date(timeIntervalSince1970: 1_766_000_000)
        let items = try await service.messagesDelta(conversationId: "c1", since: start)

        XCTAssertEqual(items.map(\.id), ["m1", "m2", "m3"], "Le doublon de recouvrement n'apparaît qu'une fois")
        XCTAssertEqual(sinceValues.count, 2)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let second = try XCTUnwrap(formatter.date(from: sinceValues[1]))
        let lastCreatedAt = try XCTUnwrap(items[1].createdAt)
        XCTAssertLessThan(second, lastCreatedAt, "La reprise recouvre la dernière création lue")
        XCTAssertGreaterThan(second, lastCreatedAt.addingTimeInterval(-0.01))
    }

    // MARK: BUG-2 : un second événement n'est jamais perdu

    func testSecondServerEventInTheWindowIsReplayedNotLost() {
        let clock = ContinuousClock()
        let t0 = clock.now
        let previous = (trigger: SyncTrigger.serverEvent, at: t0)

        XCTAssertEqual(MessageSyncEngine.coalescing(.serverEvent, previous: nil, now: t0), .deliver)
        XCTAssertEqual(
            MessageSyncEngine.coalescing(.serverEvent, previous: previous, now: t0.advanced(by: .milliseconds(100))),
            .replay(after: MessageSyncEngine.coalescingWindow - .milliseconds(100))
        )
        XCTAssertEqual(
            MessageSyncEngine.coalescing(.serverEvent, previous: previous, now: t0.advanced(by: MessageSyncEngine.coalescingWindow)),
            .deliver
        )
        // Un autre déclencheur passe tout de suite ; la frappe répétée n'a rien à rattraper.
        XCTAssertEqual(MessageSyncEngine.coalescing(.stateEvent, previous: previous, now: t0.advanced(by: .milliseconds(10))), .deliver)
        let typing = (trigger: SyncTrigger.typingEvent(userIds: ["u"]), at: t0)
        XCTAssertEqual(MessageSyncEngine.coalescing(.typingEvent(userIds: ["u"]), previous: typing, now: t0.advanced(by: .milliseconds(10))), .drop)
    }

    // MARK: BUG-3 : un élément mal formé ne vide plus la liste

    func testOneMalformedViewerKeepsTheOthers() throws {
        let json = """
        {"viewers":[
            {"user":{"id":"u1","name":"Un"},"viewedAt":"2026-12-20T10:00:00.000Z"},
            {"user":{"id":"u2","isFriend":"oui"},"viewedAt":null},
            {"user":{"id":"u3","name":"Trois"},"viewedAt":null}
        ]}
        """
        let response = try JSONDecoder.signalQuest.decode(StoryViewsResponse.self, from: Data(json.utf8))
        XCTAssertEqual(response.viewers.map(\.id), ["u1", "u3"])
    }

    func testOneMalformedCloseFriendKeepsTheOthers() throws {
        let json = #"{"closeFriends":[{"id":"a","avatarUrl":{"url":"x"}},{"name":"sans identifiant"},{"id":"b","name":"B"}]}"#
        let response = try JSONDecoder.signalQuest.decode(CloseFriendsResponse.self, from: Data(json.utf8))
        XCTAssertEqual(response.closeFriends.map(\.id), ["a", "b"])
        XCTAssertNil(response.closeFriends.first?.avatarUrl)
    }

    // MARK: BUL-5 : seule une réponse négative du serveur est définitive

    func testOnlyAnAnswerFromTheServerEndsTheRetries() {
        func http(_ status: Int) -> APIError {
            .http(status: status, code: nil, message: "", requestId: nil, retryAfter: nil)
        }
        XCTAssertTrue(SharedPostStore.isDefinitiveFailure(http(404)))
        XCTAssertTrue(SharedPostStore.isDefinitiveFailure(http(403)))
        XCTAssertFalse(SharedPostStore.isDefinitiveFailure(http(503)))
        XCTAssertFalse(SharedPostStore.isDefinitiveFailure(APIError.transport("offline")))
        XCTAssertFalse(SharedPostStore.isDefinitiveFailure(URLError(.notConnectedToInternet)))
    }

    // MARK: APL-11 : une carte restée affichée sous une app en arrière-plan n'est pas ouverte

    func testMapOpenOnlyStopsWhenTheSceneLeavesTheForeground() {
        XCTAssertTrue(LivePresenceService.publishesLocation(shareLocation: true, mode: .mapOpenOnly, mapVisible: true, sceneIsForeground: true))
        XCTAssertFalse(LivePresenceService.publishesLocation(shareLocation: true, mode: .mapOpenOnly, mapVisible: true, sceneIsForeground: false))
        XCTAssertFalse(LivePresenceService.publishesLocation(shareLocation: true, mode: .mapOpenOnly, mapVisible: false, sceneIsForeground: true))
        XCTAssertTrue(LivePresenceService.publishesLocation(shareLocation: true, mode: .foregroundLive, mapVisible: false, sceneIsForeground: false))
        XCTAssertFalse(LivePresenceService.publishesLocation(shareLocation: false, mode: .foregroundLive, mapVisible: true, sceneIsForeground: true))
    }

    // MARK: MSB-6 : la recherche lit le magasin local, pas seulement le fil affiché

    private func stored(_ ref: String, sequence: Int64, text: String?, deleted: Bool = false, kind: String = "TEXT") -> E2EEV2MessageStoreV2.Stored {
        E2EEV2MessageStoreV2.Stored(
            messageRef: ref, envelopeId: "envelope_\(sequence)", sequence: sequence, senderUserId: "u1",
            senderDeviceId: "device_u1", clientRequestId: "message_\(sequence)", epochNumber: 1,
            serverTimeMs: 1_790_000_000_000 + sequence * 1_000, serverTagB64: "", keyId: "key", frankTagB64: "",
            kind: kind, targetRef: nil, replyToRef: nil, sentAtMs: 0, expiresAtMs: nil, payloadB64: nil, fkB64: nil,
            text: text, editedAtMs: nil, deleted: deleted
        )
    }

    func testStoredCorpusKeepsReadableMessagesOnly() {
        let snapshot = E2EEV2MessageStoreV2.Snapshot(
            cursor: 4,
            messages: [
                stored("ref_1", sequence: 1, text: "il y a trois semaines"),
                stored("ref_2", sequence: 2, text: "supprimé", deleted: true),
                stored("ref_3", sequence: 3, text: nil),
                stored("ref_4", sequence: 4, text: "récent")
            ],
            equivocalRefs: []
        )
        let corpus = MessageSearchView.corpus(of: snapshot, conversationId: "c1", members: [:])
        XCTAssertEqual(corpus.map(\.message.id), ["ref_1", "ref_4"])
        XCTAssertEqual(corpus.map(\.text), ["il y a trois semaines", "récent"])
    }

    func testMergedCorpusPrefersTheScreenAndStaysChronological() {
        let snapshot = E2EEV2MessageStoreV2.Snapshot(
            cursor: 3,
            messages: [stored("ref_1", sequence: 1, text: "ancien"), stored("ref_2", sequence: 2, text: "milieu"),
                       stored("ref_3", sequence: 3, text: "stocké")],
            equivocalRefs: []
        )
        let all = MessageSearchView.corpus(of: snapshot, conversationId: "c1", members: [:])
        let screen = [all[2]].map { (message: $0.message, text: "affiché") }
        let merged = MessageSearchView.mergedCorpus(screen: screen, stored: all)
        XCTAssertEqual(merged.map(\.message.id), ["ref_1", "ref_2", "ref_3"])
        XCTAssertEqual(merged.last?.text, "affiché")
    }

    // MARK: PRF-1 : le serveur compte les conversations non lues

    func testListCarriesTheServerUnreadCountOnlyWhenItIsReadable() throws {
        func unread(_ summary: String) throws -> Int? {
            let json = #"{"conversations":[]\#(summary)}"#
            return try JSONDecoder.signalQuest.decode(ConversationsResponse.self, from: Data(json.utf8)).unreadCount
        }
        XCTAssertEqual(try unread(#","listSummary":{"count":12,"unreadCount":3}"#), 3)
        XCTAssertEqual(try unread(#","listSummary":{"count":12,"unreadCount":0}"#), 0)
        // Page suivante, ancien serveur ou valeur illisible : l'app compte elle-même, jamais 0 à tort.
        XCTAssertNil(try unread(""))
        XCTAssertNil(try unread(#","listSummary":{"count":12}"#))
        XCTAssertNil(try unread(#","listSummary":{"unreadCount":-1}"#))
    }

    // MARK: MSB-20 : lire une page n'annonce pas « Lu »

    func testReadingAPageNeverMarksTheConversationRead() async throws {
        var queries: [[URLQueryItem]] = []
        MockURLProtocol.requestHandler = { request in
            queries.append(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                    headerFields: ["Content-Type": "application/json"])!, Data(#"{"messages":[]}"#.utf8))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("page-access-token")
        let service = MessagesService(api: APIClient(config: .test, credentials: credentials, session: URLSession(configuration: configuration)))

        _ = try await service.messages(conversationId: "c1", cursor: nil)
        _ = try await service.messages(conversationId: "c1", cursor: "m1")

        XCTAssertEqual(queries.count, 2)
        for query in queries { XCTAssertEqual(query.first { $0.name == "markRead" }?.value, "0") }
    }

    func testServedFaceIDSettingProtectsAndReleasesAConversation() throws {
        let suite = "sq.tests.served.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let shared = try XCTUnwrap(UserDefaults(suiteName: suite + ".shared"))
        defer {
            defaults.removePersistentDomain(forName: suite)
            shared.removePersistentDomain(forName: suite + ".shared")
        }
        func serve(_ values: [String: Bool], requestedAt: Date = Date().addingTimeInterval(60)) {
            ConversationSecretPolicyCache.applyServed(
                values, requestedAt: requestedAt, ownerScopeId: "user:a", defaults: defaults, protectedList: shared
            )
        }
        func policy(_ id: String) -> ConversationSecretPolicy? {
            ConversationSecretPolicyCache.policy(conversationId: id, ownerScopeId: "user:a", defaults: defaults)
        }
        ConversationSecretPolicyCache.store(
            ConversationSecretPolicy(blockScreenshots: true), conversationId: "c2", ownerScopeId: "user:a",
            defaults: defaults, protectedList: shared
        )

        serve(["c1": true, "c2": false, "c3": false])
        XCTAssertEqual(policy("c1")?.requireBiometric, true, "Protégée depuis un autre appareil, jamais ouverte ici")
        XCTAssertTrue(ProtectedConversationList.contains("c1", defaults: shared))
        XCTAssertTrue(ProtectedConversationList.contains("c2", defaults: shared), "Capture bloquée : toujours protégée")
        XCTAssertNil(policy("c3"), "Rien n'est inventé pour une conversation ordinaire")

        serve(["c1": false])
        XCTAssertEqual(policy("c1")?.requireBiometric, false)
        XCTAssertFalse(ProtectedConversationList.contains("c1", defaults: shared))

        // Protégée ici pendant qu'une liste demandée plus tôt revient : le réglage fait ici tient.
        let before = Date().addingTimeInterval(-5)
        ConversationSecretPolicyCache.store(
            ConversationSecretPolicy(requireBiometric: true), conversationId: "c1", ownerScopeId: "user:a",
            defaults: defaults, protectedList: shared
        )
        serve(["c1": false], requestedAt: before)
        XCTAssertEqual(policy("c1")?.requireBiometric, true)
        XCTAssertTrue(ProtectedConversationList.contains("c1", defaults: shared))
        ConversationSecretPolicyCache.purge(ownerScopeId: "user:a", defaults: defaults, protectedList: shared)
        XCTAssertFalse(ProtectedConversationList.contains("c1", defaults: shared), "Tout part avec le compte")
    }

    func testProtectionChangedOnAnotherDeviceIsItsOwnTrigger() {
        XCTAssertEqual(SyncTrigger.from(event: "feature_sync", data: #"{"type":"feature_sync","feature":"secret_policy"}"#), .secretPolicyEvent)
        XCTAssertEqual(SyncTrigger.from(event: "update", data: #"{"type":"feature_sync","feature":"secret_policy"}"#), .secretPolicyEvent)
        XCTAssertEqual(SyncTrigger.from(event: "feature_sync", data: #"{"type":"feature_sync","feature":"folders"}"#), .serverEvent)
    }
}
