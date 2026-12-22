import XCTest
@testable import SignalQuest

/// Historique des appels : sens, issue, conversation et page suivante (audit du 21/12).
@MainActor
final class CallHistoryOutcomeTests: XCTestCase {
    private let decoder = JSONDecoder.signalQuest

    private func decode(_ json: String) throws -> CallSession {
        try decoder.decode(CallSession.self, from: Data(json.utf8))
    }

    func testConversationIdIsReadFromTheNestedConversation() throws {
        let call = try decode(#"""
        {"id":"c1","type":"AUDIO","status":"ENDED","isOutgoing":true,
         "caller":{"id":"me","name":"Moi","handle":"moi"},
         "conversation":{"id":"conv-7","title":null,"isGroup":false},
         "startedAt":"2026-07-10T10:00:00.000Z"}
        """#)
        XCTAssertEqual(call.conversationId, "conv-7")
        // Un `conversationId` à plat reste prioritaire.
        let flat = try decode(#"{"id":"c2","conversationId":"flat","conversation":{"id":"nested"}}"#)
        XCTAssertEqual(flat.conversationId, "flat")
    }

    func testOutgoingCallShowsTheOtherPersonNotTheCaller() throws {
        let call = try decode(#"""
        {"id":"c1","type":"AUDIO","status":"ENDED","isOutgoing":true,
         "caller":{"id":"me","name":"Alexandre","handle":"alex"},
         "otherParticipants":[{"id":"u2","name":"Yanis","handle":"yanis","status":"accepted"}],
         "conversation":{"id":"conv-7","title":null,"isGroup":false},
         "myStatus":"caller"}
        """#)
        XCTAssertEqual(call.displayName, "Yanis")
        let incoming = try decode(#"""
        {"id":"c3","type":"AUDIO","status":"ENDED","isOutgoing":false,
         "caller":{"id":"u2","name":"Yanis","handle":"yanis"},
         "otherParticipants":[{"id":"me","name":"Alexandre","handle":"alex","status":"accepted"}],
         "myStatus":"accepted"}
        """#)
        XCTAssertEqual(incoming.displayName, "Yanis")
    }

    func testCancelledIncomingCallIsMissedButOutgoingIsNot() throws {
        let incoming = try decode(#"{"id":"a","status":"CANCELLED","isOutgoing":false,"myStatus":"ringing"}"#)
        XCTAssertEqual(incoming.historyOutcome, .missed)
        let outgoing = try decode(#"{"id":"b","status":"CANCELLED","isOutgoing":true,"myStatus":"caller"}"#)
        XCTAssertEqual(outgoing.historyOutcome, .other)
        let rejected = try decode(#"{"id":"c","status":"REJECTED","isOutgoing":false,"myStatus":"rejected"}"#)
        XCTAssertEqual(rejected.historyOutcome, .rejected)
        let answered = try decode(#"{"id":"d","status":"ENDED","isOutgoing":false,"myStatus":"accepted"}"#)
        XCTAssertEqual(answered.historyOutcome, .other)
    }

    func testDirectionSurvivesTheDiskCache() throws {
        let call = try decode(#"{"id":"a","status":"CANCELLED","isOutgoing":false,"myStatus":"MISSED"}"#)
        let cached = try JSONDecoder().decode(CachedCallSession.self, from: JSONEncoder().encode(CachedCallSession(call)))
        XCTAssertEqual(cached.session.isOutgoing, false)
        XCTAssertEqual(cached.session.historyOutcome, .missed)
        let legacy = try JSONDecoder().decode(CachedCallSession.self, from: Data(#"{"id":"h","isGroup":false}"#.utf8))
        XCTAssertNil(legacy.session.isOutgoing)
    }

    func testFailedNextPageIsExposedAndRetried() async {
        let service = PagedCallsStub()
        let model = CallHistoryViewModel(service: service)
        await model.load()
        XCTAssertEqual(model.calls.count, 20)
        XCTAssertFalse(model.loadMoreFailed)

        service.failPage2 = true
        await model.loadMore()
        XCTAssertTrue(model.loadMoreFailed)
        XCTAssertEqual(model.calls.count, 20)

        service.failPage2 = false
        await model.loadMore()
        XCTAssertFalse(model.loadMoreFailed)
        XCTAssertEqual(model.calls.count, 21)
    }
}

private final class PagedCallsStub: CallsServicing, @unchecked Sendable {
    private let lock = NSLock()
    private var failing = false
    var failPage2: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }

    private func call(_ n: Int) -> CallSession {
        CallSession(id: "c\(n)", mode: "audio", conversationId: "conv", createdAt: nil, endedAt: nil,
                    participants: nil, liveKitToken: nil, liveKitUrl: nil, liveKitRoom: nil, status: "ended")
    }

    func history(page: Int, limit: Int) async throws -> [CallSession] {
        if page == 2 {
            if failPage2 { throw URLError(.notConnectedToInternet) }
            return [call(100)]
        }
        return (0..<20).map(call)
    }

    func history() async throws -> [CallSession] { try await history(page: 1, limit: 20) }
    func cachedHistory() async -> [CallSession] { [] }
    func initiate(conversationId: String, mode: String, e2ee: E2EEV2SignedCallDescriptor?) async throws -> CallSession { throw URLError(.badURL) }
    func answer(callId: String, e2ee: Bool) async throws -> CallSession { throw URLError(.badURL) }
    func reject(callId: String) async throws {}
    func end(callId: String) async throws {}
    func pending() async throws -> [CallSession] { [] }
    func clearHistory() async throws {}
    func deleteEntry(callId: String) async throws {}
}
