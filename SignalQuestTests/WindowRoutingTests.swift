import SwiftUI
import XCTest
@testable import SignalQuest

/// Lot 4i : un routeur par fenêtre iPad (TRX-08).
@MainActor
final class WindowRoutingTests: XCTestCase {
    /// La première fenêtre reprend le routeur initial, où une notification
    /// touchée app fermée a pu déposer sa route avant qu'elle n'existe.
    func testFirstWindowKeepsARouteDepositedBeforeItExisted() {
        let initial = AppRouter()
        let routing = WindowRouting(initial: initial)
        routing.active.route(toPost: "post-1")

        let first = routing.claimWindowRouter()

        XCTAssertTrue(first === initial)
        XCTAssertEqual(first.openPostId, "post-1")
    }

    /// Deux fenêtres, deux routeurs : changer d'onglet dans l'une ne change
    /// plus l'autre.
    func testSecondWindowNoLongerMirrorsTheFirst() {
        let routing = WindowRouting(initial: AppRouter())
        let first = routing.claimWindowRouter()
        let second = routing.claimWindowRouter()

        second.selectedTab = .map

        XCTAssertFalse(first === second)
        XCTAssertEqual(first.selectedTab, .home)
    }

    /// Siri, une notification ou Plans visent la fenêtre passée au premier plan.
    func testExternalRoutesGoToTheActiveWindow() {
        let services = AppServices(config: .test)
        let first = services.routing.claimWindowRouter()
        let second = services.routing.claimWindowRouter()

        services.routing.activate(second)
        services.router.requestSpeedtestStart()

        XCTAssertTrue(second.pendingSpeedtestStart)
        XCTAssertFalse(first.pendingSpeedtestStart)
    }

    /// Réévaluée, une fenêtre garde le même routeur au lieu d'en réclamer un autre.
    func testAWindowClaimsItsRouterOnce() {
        let routing = WindowRouting(initial: AppRouter())
        let store = WindowRouterStore()

        let claimed = store.router(claimingFrom: routing)

        XCTAssertTrue(store.router(claimingFrom: routing) === claimed)
        XCTAssertFalse(routing.claimWindowRouter() === claimed)
    }

    /// Retoucher l'onglet affiché le signale (le fil remonte et s'actualise) ;
    /// toucher un autre onglet en change seulement, et une route du code ne
    /// signale rien.
    func testTouchingTheShownTabSignalsAReselection() {
        let router = AppRouter()

        router.tabBarSelection = .community
        XCTAssertEqual(router.selectedTab, .community)
        XCTAssertNil(router.tabReselection)

        router.tabBarSelection = .community
        let first = router.tabReselection
        XCTAssertEqual(first?.tab, .community)
        XCTAssertEqual(router.selectedTab, .community)

        router.tabBarSelection = .community
        XCTAssertNotEqual(router.tabReselection, first)
        let second = router.tabReselection

        router.selectedTab = .community
        router.selectedTab = .map
        XCTAssertEqual(router.tabReselection, second)
    }

    /// Refonte de la navigation (16/12) : le Profil n'est plus un onglet. Ses routes ouvrent
    /// « ton espace » par-dessus l'onglet affiché ; les conversations ouvrent l'onglet Messages.
    func testProfileRoutesOpenTheAccountSpaceAndConversationsTheMessagesTab() {
        let profile = AppRouter()
        profile.selectedTab = .map
        profile.route(toProfileScreen: .settings)
        XCTAssertEqual(profile.selectedTab, .map, "l'onglet affiché ne change pas")
        XCTAssertTrue(profile.showsAccountSpace)
        XCTAssertEqual(profile.openProfileScreen, .settings)

        let guest = AppRouter()
        guest.selectedTab = .speed
        guest.openAccountSpace()
        XCTAssertEqual(guest.selectedTab, .speed)
        XCTAssertTrue(guest.showsAccountSpace)

        let message = AppRouter()
        message.openAccountSpace()
        message.route(toConversation: "conv-synthetic")
        XCTAssertEqual(message.selectedTab, .messages)
        XCTAssertEqual(message.openConversationId, "conv-synthetic")
        XCTAssertFalse(message.showsAccountSpace, "une route vers un onglet referme le tiroir")

        XCTAssertEqual(SQDock.items.map(\.tab), [.home, .map, .speed, .community, .messages])
    }

    /// Le tiroir laisse voir 64 pt de la page (au plus 420 de large, sur iPad), et le doigt
    /// qui le referme ne pousse jamais la page au-delà de sa place ni hors de l'écran à gauche.
    func testAccountSpaceDrawerGeometry() {
        XCTAssertEqual(AccountSpaceDrawer<EmptyView, EmptyView>.drawerWidth(for: 402), 338)
        XCTAssertEqual(AccountSpaceDrawer<EmptyView, EmptyView>.drawerWidth(for: 1024), 420)
        XCTAssertEqual(AccountSpaceDrawer<EmptyView, EmptyView>.drawerWidth(for: 40), 0)
        XCTAssertEqual(AccountSpaceDrawer<EmptyView, EmptyView>.pageOffset(shown: 338, drag: 0), 338)
        XCTAssertEqual(AccountSpaceDrawer<EmptyView, EmptyView>.pageOffset(shown: 338, drag: -100), 238)
        XCTAssertEqual(AccountSpaceDrawer<EmptyView, EmptyView>.pageOffset(shown: 338, drag: 80), 338,
                       "un glissé vers la droite n'ouvre pas plus")
        XCTAssertEqual(AccountSpaceDrawer<EmptyView, EmptyView>.pageOffset(shown: 338, drag: -500), 0)
    }

    /// La capsule « Lancer un test » de l'Accueil (refonte du 16/12) : Tester mesure sans la
    /// confirmation réservée aux demandes extérieures (Siri, raccourci, Centre de contrôle).
    func testHomeCapsuleStartsTheTestWithoutTheExternalConfirmation() {
        let router = AppRouter()
        router.requestSpeedtestStartInApp()
        XCTAssertEqual(router.selectedTab, .speed)
        XCTAssertTrue(router.pendingSpeedtestStartInApp)
        XCTAssertFalse(router.pendingSpeedtestStart, "pas la confirmation des demandes extérieures")
        XCTAssertTrue(router.hasPendingContentRoute)

        let external = AppRouter()
        external.requestSpeedtestStart()
        XCTAssertTrue(external.pendingSpeedtestStart)
        XCTAssertFalse(external.pendingSpeedtestStartInApp)
    }
}
