import XCTest
@testable import SignalQuest

/// Recherche unique (lot 3 de la refonte, 16/12) : la loupe de l'Accueil, de Tester, de Communauté
/// et du tiroir ouvre la même feuille ; un résultat qui mène à un onglet la referme ; les
/// conversations se trouvent par leur nom, sans les demandes reçues en attente.
@MainActor
final class UnifiedSearchTests: XCTestCase {
    func testOpeningTheSearchClosesTheDrawerAndARouteClosesTheSearch() {
        let router = AppRouter()
        router.openAccountSpace()
        router.openSearch()
        XCTAssertTrue(router.showsSearch)
        XCTAssertFalse(router.showsAccountSpace, "le tiroir se referme sous la recherche")
        router.route(toConversation: "c1", messageId: "m1")
        XCTAssertFalse(router.showsSearch, "ouvrir une conversation referme la recherche")
        XCTAssertEqual(router.selectedTab, .messages)
        XCTAssertEqual(router.openConversationId, "c1")

        router.openSearch()
        router.pendingMapFocus = Coordinates(latitude: 45.0, longitude: 5.0)
        router.selectedTab = .map
        XCTAssertFalse(router.showsSearch, "un lieu ouvre la carte et referme la recherche")
    }

    func testConversationsMatchByNameWithoutAccentsNorPendingRequests() {
        // Les conversations de démonstration de Messages : la liste et les demandes envoyées.
        let demo = [MessageConversation].demo + [MessageConversation].demoSenderRequests
        let me = AuthUser.mock.id
        let hugo = ExploreViewModel.matchingConversations(demo, query: "hugo", currentUserId: me)
        XCTAssertEqual(hugo.count, 1)
        XCTAssertEqual(hugo.first?.displayTitle(excluding: me), "Hugo Lemaire", "le nom ne reprend pas le membre lui-même")
        let accentless = ExploreViewModel.matchingConversations(demo, query: "equipe", currentUserId: nil)
        XCTAssertTrue(accentless.contains { $0.displayTitle(excluding: nil) == "Équipe terrain" },
                      "« equipe » trouve « Équipe terrain »")
        XCTAssertTrue(ExploreViewModel.matchingConversations(demo, query: "   ", currentUserId: nil).isEmpty)
        XCTAssertLessThanOrEqual(ExploreViewModel.matchingConversations(demo, query: "e", currentUserId: nil).count, 4)

        let requests = [MessageConversation].demoRequests
        XCTAssertFalse(requests.isEmpty)
        let names = requests.map { $0.displayTitle(excluding: nil) }
        for name in names where !name.isEmpty {
            XCTAssertTrue(ExploreViewModel.matchingConversations(requests, query: name, currentUserId: nil)
                .allSatisfy { $0.request?.isIncomingPending != true },
                          "une demande reçue en attente ne sort jamais")
        }
    }
}
