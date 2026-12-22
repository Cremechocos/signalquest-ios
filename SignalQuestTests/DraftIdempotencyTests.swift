import XCTest
import UIKit
@testable import SignalQuest

/// Clé anti-doublon des brouillons : commentaire, message de discussion d'un site, story,
/// réponse à un signalement d'antenne. Un renvoi du même contenu rejoue la même clé.
final class DraftIdempotencyTests: XCTestCase {
    private final class Captured: @unchecked Sendable {
        private let lock = NSLock()
        private var keys: [String] = []
        private var paths: [String] = []
        func record(_ request: URLRequest) {
            lock.lock(); defer { lock.unlock() }
            keys.append(request.value(forHTTPHeaderField: "Idempotency-Key") ?? "<none>")
            paths.append(request.url?.path ?? "")
        }
        var allKeys: [String] { lock.lock(); defer { lock.unlock() }; return keys }
        var allPaths: [String] { lock.lock(); defer { lock.unlock() }; return paths }
    }

    private static func client() -> APIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return APIClient(
            config: .test, credentials: CredentialStore(tokenStore: InMemoryTokenStore()),
            session: URLSession(configuration: configuration)
        )
    }

    private static func respond(_ request: URLRequest, _ status: Int, _ body: String) -> (HTTPURLResponse, Data) {
        (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                         headerFields: ["Content-Type": "application/json"])!, Data(body.utf8))
    }

    override func tearDown() {
        MockURLProtocol.requestHandler = nil
        super.tearDown()
    }

    // MARK: - La clé elle-même

    func testKeyIsStableForSameContentAndChangesWithContent() {
        var draft = DraftIdempotencyKey()
        let first = draft.key(prefix: "comment", parts: ["post", "", "Bonjour"])
        XCTAssertEqual(draft.key(prefix: "comment", parts: ["post", "", "Bonjour"]), first)
        XCTAssertNotEqual(draft.key(prefix: "comment", parts: ["post", "", "Bonjour à tous"]), first)
    }

    func testKeyChangesAfterSuccess() {
        var draft = DraftIdempotencyKey()
        let first = draft.key(prefix: "story", parts: ["a"])
        draft.clear()
        XCTAssertNotEqual(draft.key(prefix: "story", parts: ["a"]), first)
    }

    func testKeyMatchesServerAlphabet() {
        var draft = DraftIdempotencyKey()
        let key = draft.key(prefix: "site-comment", parts: ["x"])
        let pattern = #"^[A-Za-z0-9][A-Za-z0-9._:~=+/@-]{7,254}$"#
        XCTAssertNotNil(key.range(of: pattern, options: .regularExpression))
    }

    // MARK: - Services

    func testPostCommentSendsGivenKeyOnRetry() async throws {
        let captured = Captured()
        MockURLProtocol.requestHandler = { request in
            captured.record(request)
            return Self.respond(request, 500, #"{"error":"x"}"#)
        }
        let service = CommentsService(api: Self.client())
        var draft = DraftIdempotencyKey()
        for _ in 0..<2 {
            let key = draft.key(prefix: "comment", parts: ["p1", "", "Salut"])
            _ = try? await service.add(postId: "p1", text: "Salut", parentId: nil, idempotencyKey: key)
        }
        XCTAssertEqual(Set(captured.allKeys).count, 1, "Un renvoi du même texte rejoue la même clé")
        XCTAssertFalse(captured.allKeys.contains("<none>"))
    }

    func testSiteCommentSendsGivenKey() async throws {
        let captured = Captured()
        MockURLProtocol.requestHandler = { request in
            captured.record(request)
            return Self.respond(request, 500, #"{"error":"x"}"#)
        }
        let service = SiteCommentsService(api: Self.client())
        _ = try? await service.add(
            market: "FR", operatorKey: "orange", siteId: "s1", kind: .comment, text: "Coupure",
            radio: nil, parentId: nil, idempotencyKey: "site-comment-fixed-key-1"
        )
        XCTAssertEqual(Set(captured.allKeys), ["site-comment-fixed-key-1"])
    }

    func testStoryCreateSendsGivenKey() async throws {
        let captured = Captured()
        MockURLProtocol.requestHandler = { request in
            captured.record(request)
            return Self.respond(request, 500, #"{"error":"x"}"#)
        }
        let service = StoriesService(api: Self.client())
        _ = try? await service.create(
            text: "Hello", mediaUrl: nil, thumbnailUrl: nil, mediaKind: nil, displayDurationSeconds: 10,
            visibility: "friends", ttlHours: 24, hiddenUserIds: [], background: nil, attachRadio: false,
            metadata: nil, idempotencyKey: "story-fixed-key-1"
        )
        XCTAssertEqual(Set(captured.allKeys), ["story-fixed-key-1"])
    }

    // MARK: - Réponse à un signalement d'antenne

    /// Une panne (500) rejoue la même clé ; un refus définitif (413) en prend une neuve.
    @MainActor
    func testReportReplyRetryKeepsItsKeyAfterAnOutage() async throws {
        let sent = try await replyKeys(firstStatus: 500)
        XCTAssertEqual(Set(sent).count, 1, "Le renvoi rejoue la clé de la réponse")
    }

    @MainActor
    func testReportReplyRetryTakesAFreshKeyAfterAFinalRefusal() async throws {
        let sent = try await replyKeys(firstStatus: 413)
        XCTAssertEqual(Set(sent).count, 2, "Sous la même clé, le serveur rejouerait le refus")
    }

    @MainActor
    private func replyKeys(firstStatus status: Int) async throws -> [String] {
        let captured = Captured()
        let attempts = Captured()
        MockURLProtocol.requestHandler = { request in
            captured.record(request)
            attempts.record(request)
            if attempts.allKeys.count == 1 {
                return Self.respond(request, status, #"{"error":"Image trop lourde.","code":"PAYLOAD_TOO_LARGE"}"#)
            }
            return Self.respond(request, 200, #"{"comment":{"id":"c1","content":"Merci"}}"#)
        }
        let model = AntennaReportThreadViewModel(
            service: AntennaReportsService(api: Self.client()), report: nil, reportId: "r1"
        )
        model.draft = "Merci"
        await model.send()
        let failed = try XCTUnwrap(model.outgoing.first)
        XCTAssertTrue(failed.failed)
        XCTAssertNotNil(failed.failureMessage, "La raison de l'échec est gardée")
        await model.retry(failed.id)
        XCTAssertTrue(model.outgoing.isEmpty)
        let sent = captured.allKeys.filter { $0 != "<none>" }
        XCTAssertEqual(sent.count, 2)
        XCTAssertTrue(try XCTUnwrap(sent.first).hasPrefix("antenna-report-comment-r1-"))
        return sent
    }

    // MARK: - Story : le média déjà envoyé est réutilisé

    @MainActor
    func testStoryRetryReusesUploadedMediaAndKey() async throws {
        final class FakeStories: StoriesServicing, @unchecked Sendable {
            private let lock = NSLock()
            private(set) var uploads = 0
            private(set) var keys: [String?] = []
            private var failNext = true
            func list() async throws -> [SocialStory] { [] }
            func create(text: String?, mediaUrl: URL?, thumbnailUrl: URL?, mediaKind: String?, displayDurationSeconds: Int,
                        visibility: String, ttlHours: Int, hiddenUserIds: [String], background: String?, attachRadio: Bool,
                        metadata: [String: JSONValue]?) async throws -> SocialStory? { nil }
            func create(text: String?, mediaUrl: URL?, thumbnailUrl: URL?, mediaKind: String?, displayDurationSeconds: Int,
                        visibility: String, ttlHours: Int, hiddenUserIds: [String], background: String?, attachRadio: Bool,
                        metadata: [String: JSONValue]?, idempotencyKey: String?) async throws -> SocialStory? {
                let shouldFail: Bool = lock.withLock { keys.append(idempotencyKey); defer { failNext = false }; return failNext }
                if shouldFail { throw URLError(.networkConnectionLost) }
                return nil
            }
            func uploadMedia(data: Data) async throws -> StoryUpload {
                lock.withLock { uploads += 1 }
                return try JSONDecoder().decode(StoryUpload.self, from: Data(#"{"url":"https://signalquest.test/m.jpg"}"#.utf8))
            }
            func markViewed(_ storyId: String) async throws {}
            func delete(_ storyId: String) async throws {}
            func viewers(storyId: String) async throws -> [StoryViewerEntry] { [] }
            func closeFriends() async throws -> [CloseFriend] { [] }
            func setCloseFriends(userIds: [String]) async throws -> [String] { [] }
        }
        let fake = FakeStories()
        let model = StoryComposerViewModel(service: fake, friendsService: FriendsService(api: Self.client()))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        model.loadCapturedPhoto(try XCTUnwrap(image.jpegData(compressionQuality: 0.9)))
        await model.publish()
        XCTAssertFalse(model.didPublish)
        await model.publish()
        XCTAssertTrue(model.didPublish)
        XCTAssertEqual(fake.uploads, 1, "La photo déjà envoyée n'est pas renvoyée à l'essai suivant")
        XCTAssertEqual(fake.keys.count, 2)
        XCTAssertNotNil(fake.keys[0])
        XCTAssertEqual(fake.keys[0], fake.keys[1])
    }

    // MARK: - Refus définitif : la clé est relâchée

    func testKeyIsReleasedOnlyAfterAFinalRefusal() {
        func http(_ status: Int, _ code: String? = nil) -> Error {
            APIError.http(status: status, code: code, message: "x", requestId: nil, retryAfter: nil)
        }
        let cases: [(Error, Bool)] = [
            (http(403), true), (http(400), true), (http(422, "IDEMPOTENCY_KEY_REUSED"), true),
            (http(409, "IDEMPOTENCY_IN_PROGRESS"), false), (http(500), false), (http(401), false),
            (http(408), false), (http(425), false), (http(429), false), (URLError(.networkConnectionLost), false),
        ]
        for (error, released) in cases {
            var draft = DraftIdempotencyKey()
            let first = draft.key(prefix: "comment", parts: ["p", "texte"])
            XCTAssertEqual(draft.release(after: error), released, "\(error)")
            let second = draft.key(prefix: "comment", parts: ["p", "texte"])
            XCTAssertEqual(first == second, !released, "\(error)")
        }
    }

    @MainActor
    func testCommentAfterFinalRefusalGetsAFreshKeyAndAfterOutageKeepsIt() async throws {
        let captured = Captured()
        let statuses = Captured()
        MockURLProtocol.requestHandler = { request in
            captured.record(request)
            statuses.record(request)
            switch statuses.allKeys.count {
            case 1: return Self.respond(request, 403, #"{"error":"Non","code":"FORBIDDEN"}"#)
            // 500 : jamais rejoué par le client réseau, donc une requête par envoi.
            default: return Self.respond(request, 500, #"{"error":"x"}"#)
            }
        }
        let model = CommentsViewModel(service: CommentsService(api: Self.client()), postId: "p1")
        model.draft = "Salut"
        await model.send()
        await model.send()
        await model.send()
        let keys = captured.allKeys
        XCTAssertEqual(keys.count, 3)
        XCTAssertNotEqual(keys[0], keys[1], "Refus 403 : clé neuve")
        XCTAssertEqual(keys[1], keys[2], "Après une panne : même clé")
    }

    // MARK: - Commentaire d'une photo

    func testPhotoCommentSendsGivenKey() async throws {
        let captured = Captured()
        MockURLProtocol.requestHandler = { request in
            captured.record(request)
            return Self.respond(request, 500, #"{"error":"x"}"#)
        }
        let service = PhotoService(api: Self.client())
        _ = try? await service.addComment(photoId: "ph1", content: "Belle vue", idempotencyKey: "photo-comment-fixed-1")
        XCTAssertEqual(Set(captured.allKeys), ["photo-comment-fixed-1"])
    }
}
