import XCTest
import os
@testable import SignalQuest

/// Recherche de publications par pertinence (choix d'Alexandre du 01/12) : /api/social/search,
/// avec Explorer en repli quand la route échoue.
final class SocialSearchTests: XCTestCase {

    func testOnlyAPlainQueryOfTwoCharactersUsesTheRankedSearch() {
        XCTAssertTrue(SocialSearchQuery.usesRankedSearch("antennes"))
        XCTAssertTrue(SocialSearchQuery.usesRankedSearch("  5g "))
        XCTAssertFalse(SocialSearchQuery.usesRankedSearch("a"), "le serveur cherche à partir de 2 caractères")
        XCTAssertFalse(SocialSearchQuery.usesRankedSearch("@lea"), "un pseudo garde la recherche d'Explorer")
        XCTAssertFalse(SocialSearchQuery.usesRankedSearch("#5g"), "un hashtag aussi")
    }

    func testAHitReadsItsAuthorAndAResultWithoutIdIsSkipped() throws {
        let response = try JSONDecoder.signalQuest.decode(SocialSearchResponse.self, from: Data("""
        {"results":[{"id":"cm9","text":"Citation du jour","createdAt":"2026-11-30T18:00:00.000Z","authorId":"u1",
                     "authorName":null,"authorHandle":"lea","authorAvatarUrl":null,"rank":0.42},
                    {"text":"sans id"}],
         "query":"citations","requestId":"r1"}
        """.utf8))
        XCTAssertEqual(response.results.map(\.id), ["cm9"])
        let hit = try XCTUnwrap(response.results.first)
        XCTAssertEqual(hit.authorDisplayName, "@lea", "sans nom : le pseudo, jamais l'e-mail")
        XCTAssertNotNil(hit.createdAt)
        XCTAssertEqual(SocialSearchHitRow.accessibilityLabel(hit), SQAddress.appIsFrench ? "Publication de @lea : Citation du jour" : "Post by @lea: Citation du jour")
    }

    @MainActor
    func testExplorerShowsRankedPostsAndFallsBackToItsCardsWhenTheRouteFails() async throws {
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("test-token")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let client = APIClient(config: .test, credentials: credentials, session: URLSession(configuration: configuration))
        let searchFails = OSAllocatedUnfairLock(initialState: false)
        let calls = OSAllocatedUnfairLock<[String]>(initialState: [])
        MockURLProtocol.requestHandler = { @Sendable request in
            let url = try XCTUnwrap(request.url)
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            let q = components.queryItems?.first { $0.name == "q" }?.value ?? ""
            calls.withLock { $0.append("\(url.path)?q=\(q)") }
            let ok = { (body: String) in (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8)) }
            switch url.path {
            case "/api/social/explore":
                return ok(#"{"posts":[{"id":"post-1","kind":"post","sourceType":"post","sourceId":"1","author":{"id":"a"},"text":"citations récentes"}],"people":[],"hashtags":[]}"#)
            case "/api/social/search":
                if searchFails.withLock({ $0 }) {
                    return (HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
                }
                return ok(#"{"results":[{"id":"9","text":"Citation","authorName":"Léa"},{"id":"1","text":"citations récentes","authorName":"Karim"}],"query":"citations"}"#)
            default:
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
            }
        }
        addTeardownBlock { MockURLProtocol.requestHandler = nil }
        let model = ExploreViewModel(service: SocialFeedService(api: client))

        func waitUntil(_ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(8)
            while !condition() {
                if Date() > deadline { return XCTFail("délai dépassé") }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
        }

        model.searchText = "citations"
        model.scheduleSearch()
        try await waitUntil { model.searchHits != nil && !model.isSearching }
        XCTAssertEqual(model.searchHits?.map(\.id), ["9", "1"], "l'ordre de pertinence du serveur")
        XCTAssertTrue(model.hasPostResults)

        searchFails.withLock { $0 = true }
        model.searchText = "antennes"
        model.scheduleSearch()
        try await waitUntil { model.searchHits == nil && !model.isSearching && calls.withLock { $0.count } >= 4 }
        XCTAssertEqual(model.searchPosts.map(\.id), ["post-1"], "la route échoue : les cartes d'Explorer")
        XCTAssertTrue(model.hasPostResults)

        model.searchText = "@lea"
        model.scheduleSearch()
        try await waitUntil { calls.withLock { $0.count } >= 5 && !model.isSearching }
        let sent = calls.withLock { $0 }
        XCTAssertEqual(sent.filter { $0.hasPrefix("/api/social/search") }, ["/api/social/search?q=citations", "/api/social/search?q=antennes"],
                       "un pseudo n'interroge pas la recherche classée")
        XCTAssertNil(model.searchHits)
    }

    /// IOS-117 : la touche « Rechercher », touchée après la frappe, relançait la même recherche ;
    /// chaque requête partait deux fois. Après un échec, le même texte relance bien la recherche.
    @MainActor
    func testTheSameQuerySubmittedAgainIsNotSentTwice() async throws {
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("test-token")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let client = APIClient(config: .test, credentials: credentials, session: URLSession(configuration: configuration))
        let exploreFails = OSAllocatedUnfairLock(initialState: false)
        let calls = OSAllocatedUnfairLock<[String]>(initialState: [])
        MockURLProtocol.requestHandler = { @Sendable request in
            let url = try XCTUnwrap(request.url)
            calls.withLock { $0.append(url.path) }
            let ok = { (body: String) in (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8)) }
            switch url.path {
            case "/api/social/explore":
                if exploreFails.withLock({ $0 }) {
                    return (HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
                }
                return ok(#"{"posts":[],"people":[],"hashtags":[]}"#)
            case "/api/social/search":
                return ok(#"{"results":[{"id":"9","text":"Citation","authorName":"Léa"}],"query":"citations"}"#)
            default:
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
            }
        }
        addTeardownBlock { MockURLProtocol.requestHandler = nil }
        let model = ExploreViewModel(service: SocialFeedService(api: client))
        func explores() -> Int { calls.withLock { $0.filter { $0 == "/api/social/explore" }.count } }
        func searches() -> Int { calls.withLock { $0.filter { $0 == "/api/social/search" }.count } }
        func waitUntil(_ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(8)
            while !condition() {
                if Date() > deadline { return XCTFail("délai dépassé") }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
        }

        model.searchText = "citations"
        model.scheduleSearch()            // la frappe
        try await waitUntil { explores() == 1 && searches() == 1 && !model.isSearching && model.searchHits != nil }
        model.scheduleSearch()            // puis la touche « Rechercher »
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(explores(), 1, "même texte : pas de seconde requête")
        XCTAssertEqual(searches(), 1)

        exploreFails.withLock { $0 = true }
        model.searchText = "antennes"
        model.scheduleSearch()
        try await waitUntil { explores() == 2 && !model.isSearching && model.searchError != nil }
        exploreFails.withLock { $0 = false }
        model.scheduleSearch()            // « Réessayer » sur le même texte
        try await waitUntil { explores() == 3 && !model.isSearching }
        XCTAssertNil(model.searchError, "après un échec, le même texte relance la recherche")
    }
}
