import XCTest
@testable import SignalQuest

/// Lot 2 de la refonte de la navigation (16/12) : la pilule d'action montrée pendant un glissé
/// sur la barre, et l'appui long sur une icône (récents de l'onglet, puis « Nouveau… »).
@MainActor
final class DockQuickActionsTests: XCTestCase {
    /// Mesure la valeur complète du TabView, sans rendre les écrans ni accéder
    /// à leurs services. Les copies intermédiaires se cumulent sur la pile du
    /// thread principal pendant la construction du tiroir (crash TestFlight 205).
    func testMainTabsKeepScreenStateOutOfTheTabContainer() {
        func stride<T>(_ make: () -> T) -> Int { MemoryLayout<T>.stride }
        let root = MainTabView(user: nil)
        let dock = stride { root.dockTabView }
        print("SQTabLayout dock=\(dock)")
        XCTAssertLessThan(dock, 16 * 1024, "Ne pas stocker les écrans complets dans la valeur du dock")
        if #available(iOS 26.0, *) {
            let native = stride { root.glassTabView }
            print("SQTabLayout native=\(native)")
            XCTAssertLessThan(native, 16 * 1024, "Même contrainte avec la barre native")
        }
    }

    func testScrubPreviewShowsTheActionOfTheHoveredTabOnlyWhenItHasOne() {
        let registry = SQTabActionRegistry()
        XCTAssertTrue(registry.previews.isEmpty)
        let entry = SQTabActionRegistry.Entry(title: "Publier", systemImage: "square.and.pencil",
                                              identifier: "publish", action: {})
        registry.show(entry, for: .community)
        registry.hide(entry.owner, for: .community, leaving: true)
        XCTAssertNil(registry.entries[.community])
        XCTAssertEqual(registry.previews[.community]?.systemImage, entry.systemImage)
        registry.hide(entry.owner, for: .community)
        XCTAssertNil(registry.previews[.community])
        registry.show(entry, for: .community)
        registry.reset()
        XCTAssertTrue(registry.previews.isEmpty)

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

    /// La carte suit l'onglet survolé : en changer efface l'action mise en avant ; la refermer
    /// rend la page ; elle reste dans l'écran au bord gauche comme au bord droit.
    func testQuickMenuFollowsTheHoveredTabAndClosesCleanly() {
        let content = SQDockQuickActions(actions: [.init(id: "a", title: "A", systemImage: "plus") {}])
        let scroll = SQDockScroll()
        scroll.setScrubbing(true, icon: "house", tab: .home)
        scroll.showMenu(.init(tab: .home, content: content, anchorX: 40))
        scroll.highlightedItemId = "a"
        scroll.showMenu(.init(tab: .home, content: content, anchorX: 40))
        XCTAssertEqual(scroll.highlightedItemId, "a", "même onglet : l'action reste en avant")
        scroll.showMenu(.init(tab: .messages, content: content, anchorX: 300))
        XCTAssertNil(scroll.highlightedItemId, "autre onglet : plus d'action en avant")
        XCTAssertEqual(scroll.menu?.tab, .messages)
        XCTAssertEqual(content.item(id: "a")?.title, "A")
        scroll.menuRowFrames = ["a": CGRect(x: 0, y: 0, width: 10, height: 10)]
        scroll.closeMenu()
        XCTAssertNil(scroll.menu)
        XCTAssertFalse(scroll.isScrubbing, "la page revient")
        XCTAssertTrue(scroll.menuRowFrames.isEmpty)

        let width = SQDockQuickMenu.width(in: 400)
        XCTAssertEqual(SQDockQuickMenu.leading(anchorX: 10, containerWidth: 400), SQSpace.lg)
        XCTAssertEqual(SQDockQuickMenu.leading(anchorX: 395, containerWidth: 400), 400 - SQSpace.lg - width)
        XCTAssertEqual(SQDockQuickMenu.leading(anchorX: 200, containerWidth: 400), 200 - width / 2)
        // Barre verticale : le bas de la carte suit l'icône, sans descendre sous la page.
        let slot = SQDock.sideContentLength / 5
        XCTAssertEqual(SQDockQuickMenu.bottom(anchorY: 400, containerMaxY: 640), 640 - 400 - slot / 2)
        XCTAssertEqual(SQDockQuickMenu.bottom(anchorY: 630, containerMaxY: 640), SQSpace.sm)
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
