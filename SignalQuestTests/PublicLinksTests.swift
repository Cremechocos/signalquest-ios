import XCTest
@testable import SignalQuest

/// L32 « Mes liens publics » : la liste de `GET /api/me/shares` lue sans confiance, et la coupure
/// choisie d'après `kind`, jamais d'après un chemin reçu du serveur.
final class PublicLinksTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.requestHandler = nil
        super.tearDown()
    }

    // MARK: - Lecture

    func testMalformedEntriesAreDroppedAndTheRestIsKept() throws {
        let page = try JSONDecoder().decode(PublicLinksPage.self, from: Data(#"""
        {"truncated":true,"shares":[
          {"kind":"coverage-session","id":"cs_1","title":"  ","showOnMap":true,"createdAt":"2026-12-10T08:00:00.000Z",
           "expiresAt":null,"expired":false,"viewCount":null,"url":"https://signalquest.fr/sessions/cs_1"},
          {"kind":"session","id":"code-2","title":"Essai","createdAt":"2026-11-01T08:00:00Z","expiresAt":"2026-11-08T08:00:00.000Z",
           "expired":true,"viewCount":3.7,"url":"https://signalquest.fr/sessions/shared/code-2"},
          {"kind":"web-speedtest","id":"ws_3","title":null,"createdAt":"2026-12-01T08:00:00.000Z","expiresAt":null,
           "expired":false,"viewCount":-1,"url":"https://signalquest.fr/speedtest/r/abc"},
          {"kind":"sentinelle","id":"box_4","title":"Maison","ownerLabel":"Parents","ownerEmoji":"🏠",
           "createdAt":"2026-09-01T08:00:00.000Z","expiresAt":"2027-01-01T00:00:00.000Z","expired":false,"viewCount":null,
           "url":"https://signalquest.fr/sentinelle/p/xyz"},
          {"kind":"live-share","id":"x","createdAt":"2026-12-01T08:00:00.000Z","url":"https://signalquest.fr/a"},
          {"kind":"session","id":"../admin","createdAt":"2026-12-01T08:00:00.000Z","url":"https://signalquest.fr/a"},
          {"kind":"session","id":"ok_1","createdAt":"2026-12-01T08:00:00.000Z","url":"javascript:alert(1)"},
          {"kind":"session","id":"ok_2","createdAt":"2026-12-01T08:00:00.000Z","url":"/sessions/shared/ok_2"},
          {"kind":"session","id":"ok_3","createdAt":"hier","url":"https://signalquest.fr/sessions/shared/ok_3"},
          {"kind":"session","id":42,"createdAt":"2026-12-01T08:00:00.000Z","url":"https://signalquest.fr/b"},
          "pas un objet"
        ]}
        """#.utf8))

        XCTAssertTrue(page.truncated)
        XCTAssertEqual(page.links.map(\.id), ["coverage-session:cs_1", "session:code-2", "web-speedtest:ws_3", "sentinelle:box_4"],
                       "Sorte inconnue, id hors de son segment, adresse non http(s), date illisible : écartés, un à un")
        let session = page.links[0]
        XCTAssertNil(session.title, "Un titre blanc vaut absent")
        XCTAssertTrue(session.showOnMap)
        XCTAssertTrue(session.staysOpenAfterCut)
        XCTAssertEqual(page.links[1].viewCount, 3)
        XCTAssertTrue(page.links[1].expired)
        XCTAssertNotNil(page.links[1].expiresAt)
        XCTAssertNil(page.links[2].viewCount, "Un compteur négatif n'est pas un compteur")
        XCTAssertFalse(page.links[2].staysOpenAfterCut)
        XCTAssertEqual(page.links[3].ownerLabel, "Parents")
        XCTAssertEqual(page.links[3].ownerEmoji, "🏠")
    }

    func testAnUnreadableBodyIsAnEmptyList() throws {
        let page = try JSONDecoder().decode(PublicLinksPage.self, from: Data(#"{"shares":"non","truncated":"oui"}"#.utf8))
        XCTAssertEqual(page.links, [])
        XCTAssertFalse(page.truncated)
    }

    func testExpiredLinksComeLastInTheServerOrder() {
        let links = [link(.session, "a", expired: true), link(.webSpeedtest, "b"), link(.session, "c", expired: true), link(.sentinelle, "d")]
        XCTAssertEqual(PublicLinksModel.ordered(links).map(\.serverId), ["b", "d", "a", "c"])
    }

    // MARK: - Coupure

    func testEachKindIsCutByItsOwnRoute() async throws {
        let recorder = RequestRecorder()
        MockURLProtocol.requestHandler = { request in
            recorder.append(request)
            return (Self.response(request, status: 200), Data(#"{"success":true}"#.utf8))
        }
        let service = PublicLinksService(api: try Self.client())

        try await service.cut(link(.coverageSession, "cs_1"))
        try await service.cut(link(.session, "code-2"))
        try await service.cut(link(.webSpeedtest, "ws_3"))
        try await service.cut(link(.sentinelle, "box_4"))

        let calls = recorder.calls
        XCTAssertEqual(calls.map(\.method), ["PATCH", "DELETE", "DELETE", "PATCH"])
        XCTAssertEqual(calls.map(\.path), ["/api/coverage/sessions", "/api/sessions/share/code-2",
                                           "/api/me/web-speedtests/ws_3/share", "/api/sentinelle/targets/box_4"])
        XCTAssertEqual(calls[0].json as NSDictionary?, ["sessionId": "cs_1", "linkShared": false],
                       "Couper le lien ne touche pas à la carte publique")
        XCTAssertNil(calls[1].json)
        XCTAssertNil(calls[2].json)
        XCTAssertEqual(calls[3].json as NSDictionary?, ["isPublic": false])
    }

    func testALinkAlreadyGoneCountsAsCut() async throws {
        MockURLProtocol.requestHandler = { request in
            (Self.response(request, status: 404), Data(#"{"error":"Session non trouvée","code":"NOT_FOUND"}"#.utf8))
        }
        let service = PublicLinksService(api: try Self.client())
        try await service.cut(link(.session, "code-2"))
        try await service.cut(link(.webSpeedtest, "ws_3"))
    }

    func testARefusalIsReportedWithItsReason() async throws {
        MockURLProtocol.requestHandler = { request in
            (Self.response(request, status: 403),
             Data(#"{"error":"Sentinelle nécessite un abonnement Premium","code":"FORBIDDEN"}"#.utf8))
        }
        let service = PublicLinksService(api: try Self.client())
        do {
            try await service.cut(link(.sentinelle, "box_4"))
            XCTFail("Un 403 n'est pas une coupure")
        } catch {
            let message = PublicLinksModel.failedMessage(.cut, error: error)
            XCTAssertNotEqual(message, PublicLinksModel.failedMessage(.cut, error: URLError(.badServerResponse)),
                              "Le refus du serveur est dit, pas « Réessaie »")
        }
    }

    func testRemovingFromTheMapSendsOnlyThatFieldAndCutAndRemoveSendsBoth() async throws {
        let recorder = RequestRecorder()
        MockURLProtocol.requestHandler = { request in
            recorder.append(request)
            return (Self.response(request, status: 200), Data(#"{"success":true}"#.utf8))
        }
        let service = PublicLinksService(api: try Self.client())
        let onMap = link(.coverageSession, "cs_1", showOnMap: true)

        try await service.removeFromPublicMap(onMap)
        try await service.cutAndRemoveFromMap(onMap)

        let calls = recorder.calls
        XCTAssertEqual(calls.map(\.path), ["/api/coverage/sessions", "/api/coverage/sessions"])
        XCTAssertEqual(calls[0].json as NSDictionary?, ["sessionId": "cs_1", "showOnMap": false])
        XCTAssertEqual(calls[1].json as NSDictionary?, ["sessionId": "cs_1", "showOnMap": false, "linkShared": false],
                       "Une seule écriture : la session ne reste pas un instant publique sans lien")
    }

    func testAnIdOutsideItsSegmentNeverLeaves() async throws {
        let recorder = RequestRecorder()
        MockURLProtocol.requestHandler = { request in
            recorder.append(request)
            return (Self.response(request, status: 200), Data("{}".utf8))
        }
        let service = PublicLinksService(api: try Self.client())
        do {
            try await service.cut(link(.session, "../me/shares"))
            XCTFail("Un id hors de son segment ne part pas")
        } catch {}
        XCTAssertTrue(recorder.calls.isEmpty)
    }

    // MARK: - Page

    @MainActor
    func testCuttingRemovesTheRowAndAFailureKeepsIt() async {
        let service = FakePublicLinksService(links: [link(.session, "a"), link(.sentinelle, "b"), link(.coverageSession, "c", showOnMap: true)])
        let model = PublicLinksModel(service: service)
        await model.load()
        XCTAssertEqual(model.state, .ready)
        XCTAssertEqual(model.activeCount, 3)

        await model.perform(.cut, on: model.links[0])
        XCTAssertEqual(model.links.map(\.serverId), ["b", "c"])
        XCTAssertEqual(model.notice?.isError, false)

        service.failure = APIError.http(status: 403, code: "FORBIDDEN", message: "Sentinelle nécessite un abonnement Premium",
                                        requestId: nil, retryAfter: nil)
        await model.perform(.cut, on: model.links[0])
        XCTAssertEqual(model.links.map(\.serverId), ["b", "c"], "Un refus laisse la ligne")
        XCTAssertEqual(model.notice?.isError, true)

        service.failure = nil
        await model.perform(.removeFromMap, on: model.links[1])
        XCTAssertEqual(model.links.map(\.serverId), ["b", "c"], "Retirer de la carte garde le lien")
        XCTAssertFalse(model.links[1].showOnMap)
        XCTAssertFalse(model.links[1].staysOpenAfterCut)
        XCTAssertEqual(service.calls, ["cut:session:a", "cut:sentinelle:b", "map:coverage-session:c"])
    }

    @MainActor
    func testTheListShowsTenRowsFirst() async {
        let service = FakePublicLinksService(links: (0..<13).map { link(.webSpeedtest, "w\($0)") })
        let model = PublicLinksModel(service: service)
        await model.load()
        XCTAssertEqual(model.shown.count, 10)
        XCTAssertEqual(model.hiddenCount, 3)
        model.showsAll = true
        XCTAssertEqual(model.shown.count, 13)
    }

    func testFrenchTextsFollowTheWeb() throws {
        try XCTSkipUnless(Bundle.main.preferredLocalizations.first == "fr", "Textes français : passe française seulement")
        let created = Date(timeIntervalSince1970: 1_765_800_000)
        let expires = created.addingTimeInterval(7 * 86_400)
        let day = PublicLinkText.day(created)
        let expiresDay = PublicLinkText.day(expires)

        let session = link(.session, "code", title: "Essai", createdAt: created, expiresAt: expires, viewCount: 3)
        XCTAssertEqual(PublicLinkText.meta(session), "Créé le \(day) · expire le \(expiresDay) · ouvert 3 fois, toi compris")
        XCTAssertEqual(PublicLinkText.opened(0), "jamais ouvert")
        XCTAssertEqual(PublicLinkText.opened(1), "ouvert une fois, toi compris")
        XCTAssertEqual(PublicLinkText.activeCount(0), "Aucun lien actif")
        XCTAssertEqual(PublicLinkText.activeCount(1), "1 lien actif")
        XCTAssertEqual(PublicLinkText.activeCount(4), "4 liens actifs")

        let expired = link(.session, "old", createdAt: created, expiresAt: expires, expired: true, viewCount: 0)
        XCTAssertEqual(PublicLinkText.meta(expired), "Expiré le \(expiresDay) · jamais ouvert")
        XCTAssertEqual(PublicLinkText.title(expired), "Session du \(day)")

        let onMap = link(.coverageSession, "cs", title: "Trajet", showOnMap: true)
        XCTAssertEqual(PublicLinkText.meta(onMap), "Ouverte à qui a le lien · aussi sur la carte publique")
        XCTAssertTrue(PublicLinkText.confirmBody(onMap).contains("ne la rend pas privée"),
                      "Une session sur la carte : la confirmation ne promet pas « il ne s'ouvre plus »")
        XCTAssertFalse(PublicLinkText.confirmBody(onMap).contains("ne pourront plus"))

        let box = link(.sentinelle, "box", title: "Maison", expiresAt: nil)
        XCTAssertEqual(PublicLinkText.title(box), "Box « Maison »")
        XCTAssertEqual(PublicLinkText.name(box), "Maison")
        XCTAssertEqual(PublicLinkText.meta(box), "Publique, sans date de fin")
        XCTAssertEqual(PublicLinkText.title(link(.sentinelle, "box2")), "Box Sentinelle")

        XCTAssertEqual(PublicLinkText.shortURL(URL(string: "https://signalquest.fr/sessions/shared/AbCdEfGh123")!), "/sessions/shared/AbCd…")
        XCTAssertEqual(PublicLinkText.shortURL(URL(string: "https://signalquest.fr/sentinelle/p/abc")!), "/sentinelle/p/abc")
    }

    // MARK: - Aides

    private func link(_ kind: PublicLinkKind, _ id: String, title: String? = nil, createdAt: Date = Date(timeIntervalSince1970: 1_765_800_000),
                      expiresAt: Date? = nil, expired: Bool = false, viewCount: Int? = nil, showOnMap: Bool = false) -> PublicLink {
        PublicLink(kind: kind, serverId: id, title: title, ownerLabel: nil, ownerEmoji: nil, createdAt: createdAt,
                   expiresAt: expiresAt, expired: expired, viewCount: viewCount,
                   url: URL(string: "https://signalquest.fr/l/\(id.replacingOccurrences(of: "/", with: "_"))")!, showOnMap: showOnMap)
    }

    private static func client() throws -> APIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("public-links-access-token")
        return APIClient(config: .test, credentials: credentials, session: URLSession(configuration: configuration))
    }

    private static func response(_ request: URLRequest, status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
    }
}

/// Requêtes reçues par `MockURLProtocol`, appelé hors du fil du test.
private final class RequestRecorder: @unchecked Sendable {
    struct Call {
        let method: String?
        let path: String?
        let json: [String: Any]?
    }

    private let lock = NSLock()
    private var stored: [Call] = []

    var calls: [Call] { lock.withLock { stored } }

    func append(_ request: URLRequest) {
        let body = Self.body(request)
        let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        lock.withLock { stored.append(Call(method: request.httpMethod, path: request.url?.path, json: json)) }
    }

    private static func body(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            result.append(buffer, count: count)
        }
        return result.isEmpty ? nil : result
    }
}

private final class FakePublicLinksService: PublicLinksServicing, @unchecked Sendable {
    let stored: [PublicLink]
    var failure: Error?
    private(set) var calls: [String] = []

    init(links: [PublicLink]) { stored = links }

    func links() async throws -> PublicLinksPage { PublicLinksPage(links: stored, truncated: false) }

    func cut(_ link: PublicLink) async throws {
        calls.append("cut:\(link.id)")
        if let failure { throw failure }
    }

    func cutAndRemoveFromMap(_ link: PublicLink) async throws {
        calls.append("cutmap:\(link.id)")
        if let failure { throw failure }
    }

    func removeFromPublicMap(_ link: PublicLink) async throws {
        calls.append("map:\(link.id)")
        if let failure { throw failure }
    }
}
