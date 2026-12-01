import XCTest
@testable import SignalQuest

/// Sessions actives (Réglages > Compte), comme le Web `settings.sessions`.
final class ActiveSessionsTests: XCTestCase {

    func testSessionsAreReadLineByLineWithoutTheirAddress() throws {
        let json = """
        { "sessions": [
          { "id": "s2", "current": false, "platform": "web", "deviceLabel": "Safari · macOS", "ip": "203.0.113.7",
            "location": "Lyon, France", "createdAt": "2026-11-20T10:00:00Z", "lastSeenAt": "2026-11-30T21:00:00Z" },
          { "id": "s1", "current": true, "platform": "ios", "deviceLabel": null, "location": null },
          { "current": false, "platform": "android" } ],
          "currentSessionId": "s1" }
        """
        let sessions = try JSONDecoder.signalQuest.decode(ActiveSessionsResponse.self, from: Data(json.utf8)).sessions
        XCTAssertEqual(sessions.map(\.id), ["s2", "s1"], "une session sans id est ignorée, pas la liste")
        XCTAssertEqual(sessions.map(\.current), [false, true])
        XCTAssertEqual(ActiveSessionText.title(sessions[0]), "Safari · macOS")
        XCTAssertEqual(ActiveSessionText.title(sessions[1]), "iPhone", "sans nom servi : la plateforme")
        XCTAssertTrue(ActiveSessionText.meta(sessions[0]).hasPrefix("Lyon, France · Dernière activité "))
        XCTAssertEqual(ActiveSessionText.meta(sessions[1]), String(localized: "Origine inconnue"))
        XCTAssertEqual(ActiveSessionText.title(ActiveSession(id: "x", current: false, platform: "tv")), "Appareil inconnu")
    }

    /// IOS-107 : le serveur sert l'identifiant matériel envoyé par l'app (« iPhone17,1 · iOS 27.0 ») ;
    /// la ligne montre le nom commercial, « iPhone » ou « iPad » si le modèle est inconnu.
    func testHardwareIdentifiersReadAsModelNames() {
        func title(_ label: String) -> String {
            ActiveSessionText.title(ActiveSession(id: "s", current: false, platform: "ios", deviceLabel: label))
        }
        XCTAssertEqual(title("iPhone17,1 · iOS 27.0"), "iPhone 16 Pro · iOS 27.0")
        XCTAssertEqual(title("iPhone99,9 · iOS 28.0"), "iPhone · iOS 28.0", "modèle inconnu : jamais l'identifiant")
        XCTAssertEqual(title("iPad16,3 · iPadOS 27.0"), "iPad · iPadOS 27.0")
        XCTAssertEqual(title("Pixel 8 · Android 15"), "Pixel 8 · Android 15")
    }

    /// IOS-110 : le serveur écrit « Navigateur sur iPhone », « Application iOS » en français ; la
    /// ligne les dit dans la langue de l'app, sans toucher au nom du navigateur ni de l'appareil.
    func testServerWordsFollowTheAppLanguage() {
        func title(_ label: String) -> String {
            ActiveSessionText.title(ActiveSession(id: "s", current: false, platform: "web", deviceLabel: label))
        }
        let english = Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true
        XCTAssertEqual(title("Safari sur iPhone"), english ? "Safari on iPhone" : "Safari sur iPhone")
        XCTAssertEqual(title("Navigateur sur iPhone"), english ? "Browser on iPhone" : "Navigateur sur iPhone")
        XCTAssertEqual(title("Navigateur web"), english ? "Web browser" : "Navigateur web")
        XCTAssertEqual(title("Application iOS · iOS 27.0"), english ? "iOS app · iOS 27.0" : "Application iOS · iOS 27.0")
        XCTAssertEqual(title("Safari · macOS"), "Safari · macOS", "un libellé sans mot français reste tel quel")
    }

    @MainActor
    func testThisDeviceComesFirstAndOnlyOthersAreSignedOut() async {
        let service = SessionsStub()
        service.lists = [[.init(id: "a", current: false), .init(id: "me", current: true), .init(id: "b", current: false)],
                         [.init(id: "me", current: true), .init(id: "b", current: false)]]
        service.revocations = [true]
        let model = ActiveSessionsViewModel(service: service)
        await model.load()
        XCTAssertEqual(model.sessions.map(\.id), ["me", "a", "b"], "cet appareil en tête, puis l'ordre du serveur")
        XCTAssertTrue(model.hasOthers)

        await model.revoke(model.sessions[0])
        XCTAssertEqual(service.revoked, [], "la session courante ne se déconnecte pas d'ici")

        await model.revoke(model.sessions[1])
        XCTAssertEqual(service.revoked, ["a"])
        XCTAssertEqual(model.notice, "Session déconnectée.")
        XCTAssertEqual(model.sessions.map(\.id), ["me", "b"], "la liste est relue")
    }

    @MainActor
    func testAlreadyClosedFailuresAndSigningOutElsewhereAreSaid() async {
        let service = SessionsStub()
        service.lists = [[.init(id: "me", current: true), .init(id: "a", current: false)],
                         [.init(id: "me", current: true), .init(id: "a", current: false)],
                         [.init(id: "me", current: true)]]
        service.revocations = [false]
        service.othersCount = 1
        let model = ActiveSessionsViewModel(service: service)
        await model.load()
        await model.revoke(model.sessions[1])
        XCTAssertEqual(model.notice, "Cette session était déjà déconnectée.", "404 : déjà fermée")

        service.failsNextRevoke = true
        await model.revoke(model.sessions[1])
        XCTAssertEqual(model.notice, "Impossible de déconnecter cette session.")

        await model.revokeOthers()
        XCTAssertEqual(model.notice, ActiveSessionText.othersRevoked(1))
        XCTAssertFalse(model.hasOthers)
        XCTAssertEqual(ActiveSessionText.othersRevoked(0), "Aucune autre session à déconnecter.")
    }

    @MainActor
    func testAFailedFirstLoadIsShownAndALaterOneKeepsTheList() async {
        let service = SessionsStub()
        service.lists = []
        let model = ActiveSessionsViewModel(service: service)
        await model.load()
        guard case .failed = model.phase else { return XCTFail("échec attendu au premier chargement") }

        service.lists = [[.init(id: "me", current: true)]]
        await model.load()
        XCTAssertEqual(model.phase, .loaded)
        service.lists = []
        await model.load()
        XCTAssertEqual(model.phase, .loaded, "un échec de relecture garde la liste")
        XCTAssertEqual(model.sessions.map(\.id), ["me"])
        XCTAssertNotNil(model.notice)
    }
}

extension ActiveSessionsTests {
    /// Les trois routes du Web, avec la session ; un 404 sur DELETE se lit « déjà déconnectée ».
    func testServiceUsesTheWebRoutesAndReadsA404AsAlreadyClosed() async throws {
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("test-token")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let client = APIClient(config: .test, credentials: credentials, session: URLSession(configuration: configuration))
        let seen = SessionsRequestLog()
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            seen.record("\(request.httpMethod ?? "") \(url.path)")
            let (status, body): (Int, String)
            switch (request.httpMethod, url.path) {
            case ("GET", "/api/auth/sessions"):
                (status, body) = (200, #"{"sessions":[{"id":"s1","current":true,"platform":"ios"},{"id":"s2","platform":"web"}]}"#)
            case ("DELETE", "/api/auth/sessions/s2"): (status, body) = (200, #"{"ok":true}"#)
            case ("DELETE", "/api/auth/sessions/gone"): (status, body) = (404, #"{"error":"Session not found"}"#)
            case ("POST", "/api/auth/sessions/revoke-others"): (status, body) = (200, #"{"ok":true,"revokedCount":2}"#)
            default: (status, body) = (500, "{}")
            }
            return (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        addTeardownBlock { MockURLProtocol.requestHandler = nil }
        let service = ActiveSessionsService(api: client)

        let sessions = try await service.sessions()
        XCTAssertEqual(sessions.map(\.id), ["s1", "s2"])
        let revoked = try await service.revoke(id: "s2")
        let gone = try await service.revoke(id: "gone")
        let others = try await service.revokeOthers()
        XCTAssertTrue(revoked)
        XCTAssertFalse(gone, "404 : la session était déjà fermée")
        XCTAssertEqual(others, 2)
        XCTAssertEqual(seen.entries, ["GET /api/auth/sessions", "DELETE /api/auth/sessions/s2",
                                      "DELETE /api/auth/sessions/gone", "POST /api/auth/sessions/revoke-others"])
    }
}

private final class SessionsRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func record(_ entry: String) { lock.lock(); stored.append(entry); lock.unlock() }
    var entries: [String] { lock.lock(); defer { lock.unlock() }; return stored }
}

private final class SessionsStub: ActiveSessionsServicing, @unchecked Sendable {
    var lists: [[ActiveSession]] = []
    var revocations: [Bool] = []
    var othersCount = 0
    var failsNextRevoke = false
    private(set) var revoked: [String] = []

    func sessions() async throws -> [ActiveSession] {
        guard !lists.isEmpty else { throw APIError.transport("offline") }
        return lists.count == 1 ? lists[0] : lists.removeFirst()
    }

    func revoke(id: String) async throws -> Bool {
        if failsNextRevoke { failsNextRevoke = false; throw APIError.transport("offline") }
        revoked.append(id)
        return revocations.isEmpty ? true : revocations.removeFirst()
    }

    func revokeOthers() async throws -> Int { othersCount }
}
