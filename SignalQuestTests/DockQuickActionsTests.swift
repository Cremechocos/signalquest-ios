import XCTest
@testable import SignalQuest

/// Lot 2 de la refonte de la navigation (16/12) : la pilule d'action montrée pendant un glissé
/// sur la barre, et l'appui long sur une icône (récents de l'onglet, puis « Nouveau… »).
@MainActor
final class DockQuickActionsTests: XCTestCase {
    func testScrubPreviewShowsTheActionOfTheHoveredTabOnlyWhenItHasOne() {
        let member = MainTabView.tabQuickActions(signedIn: true)
        XCTAssertEqual(Set(member.keys), [.home, .community, .messages], "ni la Carte ni Tester en Débit")
        XCTAssertEqual(member[.messages]?.systemImage, "square.and.pencil")
        let guest = MainTabView.tabQuickActions(signedIn: false)
        XCTAssertEqual(Set(guest.keys), [.home], "un invité n'a ni « Publier » ni « Nouveau message »")

        let scroll = SQDockScroll()
        scroll.setScrubbing(true, icon: "person.2", tab: .community)
        XCTAssertEqual(scroll.scrubTab, .community)
        scroll.setScrubbing(true, icon: "bubble.left.and.bubble.right", tab: .messages)
        XCTAssertEqual(scroll.scrubTab, .messages)
    }

    func testMessagesLongPressListsRecentConversationsThenNewMessage() {
        let router = AppRouter()
        let conversations = [
            AppServices.RecentConversation(id: "c1", title: "Léo", isGroup: false),
            AppServices.RecentConversation(id: "c2", title: "Chasseurs d'antennes", isGroup: true)
        ]
        let content = MainTabView.dockQuickActions(for: .messages, signedIn: true, conversations: conversations,
                                                   recentlyViewed: [], router: router)
        XCTAssertEqual(content.recents.map(\.title), ["Léo", "Chasseurs d'antennes"])
        XCTAssertEqual(content.recents.map(\.systemImage), ["person", "person.2"])
        XCTAssertEqual(content.actions.map(\.id), ["newMessage"])

        content.recents[1].perform()
        XCTAssertEqual(router.selectedTab, .messages)
        XCTAssertEqual(router.openConversationId, "c2")

        let guest = MainTabView.dockQuickActions(for: .messages, signedIn: false, conversations: conversations,
                                                 recentlyViewed: [], router: AppRouter())
        XCTAssertTrue(guest.isEmpty, "un invité n'a rien à proposer : pas de feuille")
    }

    func testMapLongPressListsRecentSitesAndPlacesThenSearch() {
        let site = RecentlyViewedStore.Item(kind: .site, targetId: "site-1", title: "", subtitle: "Orange · 4G",
                                            market: "FR", siteNumber: "123456", viewedAt: Date())
        let place = RecentlyViewedStore.Item(kind: .place, targetId: "place-1", title: "Gare", latitude: 45.0,
                                             longitude: 5.0, viewedAt: Date())
        let profile = RecentlyViewedStore.Item(kind: .profile, targetId: "user-1", title: "Camille", viewedAt: Date())
        let router = AppRouter()
        let content = MainTabView.dockQuickActions(for: .map, signedIn: false, conversations: [],
                                                   recentlyViewed: [site, place, profile], router: router)
        XCTAssertEqual(content.recents.map(\.title), ["123456", "Gare"], "un site sans adresse se nomme par son numéro ; pas de membre")
        XCTAssertEqual(content.actions.map(\.id), ["searchMap"])

        content.recents[1].perform()
        XCTAssertEqual(router.selectedTab, .map)
        XCTAssertEqual(router.pendingMapFocus?.latitude, 45.0)
    }

    func testTestTabLongPressStartsInAppWithoutTheExternalConfirmation() {
        let router = AppRouter()
        let content = MainTabView.dockQuickActions(for: .speed, signedIn: false, conversations: [],
                                                   recentlyViewed: [], router: router)
        XCTAssertEqual(content.actions.map(\.id), ["runTest", "driveTest"])
        content.actions[0].perform()
        XCTAssertTrue(router.pendingSpeedtestStartInApp)
        XCTAssertFalse(router.pendingSpeedtestStart)
    }
}
