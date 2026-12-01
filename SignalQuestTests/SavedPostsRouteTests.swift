import XCTest
import os
@testable import SignalQuest

/// Enregistrés (choix d'Alexandre du 01/12) : l'onglet lit /api/social/favorites, le dernier
/// enregistré en tête, comme Android ; le Profil y mène.
final class SavedPostsRouteTests: XCTestCase {

    func testTheSavedTabReadsTheFavoritesRouteInSaveOrderAndPages() async throws {
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("test-token")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let client = APIClient(config: .test, credentials: credentials, session: URLSession(configuration: configuration))
        let seen = OSAllocatedUnfairLock<[String]>(initialState: [])
        MockURLProtocol.requestHandler = { @Sendable request in
            let url = try XCTUnwrap(request.url)
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            let query = (components.queryItems ?? []).map { "\($0.name)=\($0.value ?? "")" }.sorted().joined(separator: "&")
            seen.withLock { $0.append("\(url.path)?\(query)") }
            // Ordre d'enregistrement : le post 2, plus ancien, a été enregistré après le post 9.
            let body = """
            {"items":[{"id":"post-2","kind":"post","sourceType":"post","sourceId":"2","author":{"id":"a"},"text":"ancien, enregistré hier","favoritedByMe":true},
                      {"id":"post-9","kind":"post","sourceType":"post","sourceId":"9","author":{"id":"b"},"text":"récent, enregistré avant","favoritedByMe":true}],
             "nextCursor":"c2","requestId":"r1"}
            """
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        addTeardownBlock { MockURLProtocol.requestHandler = nil }
        let service = SocialFeedService(api: client)

        let first = try await service.loadFeed(cursor: nil, hashtag: nil, tab: .saved)
        XCTAssertEqual(first.items.map(\.id), ["post-2", "post-9"], "l'ordre du serveur, celui de l'enregistrement")
        XCTAssertEqual(first.nextCursor, "c2")
        _ = try await service.loadFeedItems(cursor: "c2", hashtag: nil, tab: .saved)
        _ = try await service.loadFeed(cursor: nil, hashtag: nil, tab: .forYou)

        let paths = seen.withLock { $0 }
        XCTAssertEqual(paths[0], "/api/social/favorites?limit=20")
        XCTAssertEqual(paths[1], "/api/social/favorites?cursor=c2&limit=20", "la page suivante suit le curseur des favoris")
        XCTAssertTrue(paths[2].hasPrefix("/api/social/feed?"), "les autres onglets gardent le fil")
    }
}
