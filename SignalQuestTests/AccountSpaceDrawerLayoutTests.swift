import SwiftUI
import XCTest
@testable import SignalQuest

/// « Ton espace » (retour d'Alexandre du 17/12) : tiroir fermé, la page n'est pas découpée, sinon
/// son papier s'arrêtait au bord de la zone sûre (bandes blanches sous l'heure et sous la barre) ;
/// ouvert, la carte de page couvre toute la hauteur de l'écran. Le glissé depuis le bord gauche
/// ouvre le tiroir quand il va assez loin ou assez vite.
final class AccountSpaceDrawerLayoutTests: XCTestCase {
    private let page = CGRect(x: 0, y: 0, width: 402, height: 790)
    private let insets = EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0)

    func testClosedDrawerClipsNothingAroundThePage() {
        let clip = AccountSpaceDrawer<EmptyView, EmptyView>.pageClip(in: page, radius: 0, insets: insets)
        XCTAssertTrue(clip.contains(CGRect(x: 0, y: -62, width: 402, height: 790 + 62 + 34)),
                      "le papier sous l'heure et sous la barre reste visible")
    }

    func testOpenDrawerCardCoversTheWholeScreenHeight() {
        let clip = AccountSpaceDrawer<EmptyView, EmptyView>.pageClip(in: page, radius: 32, insets: insets)
        XCTAssertEqual(clip.minY, -62)
        XCTAssertEqual(clip.maxY, 790 + 34)
        XCTAssertEqual(clip.minX, 0)
        XCTAssertEqual(clip.width, 402, "ouvert, la carte garde la largeur de la page")
    }

    /// iPhone Duo : l'heure est sur le côté droit, sans marge en haut. La carte de page va jusqu'au bord.
    func testOpenDrawerCardReachesTheEdgeUnderASideClock() {
        let side = EdgeInsets(top: 0, leading: 0, bottom: 21, trailing: 62)
        let clip = AccountSpaceDrawer<EmptyView, EmptyView>.pageClip(in: page, radius: 32, insets: side)
        XCTAssertEqual(clip.minX, 0)
        XCTAssertEqual(clip.maxX, 402 + 62)
        XCTAssertEqual(clip.minY, 0)
    }

    /// Les écrans ouverts depuis « ton espace » n'ont pas de dock sous eux : ils ne lui gardent pas
    /// de place (relecture du 17/12 : ~78 pt de vide en bas, messages passagers qui flottaient).
    func testScreensOfTheDrawerReserveNoDockSpace() {
        XCTAssertEqual(SQDock.floatingContentInset(hasDock: false), SQSpace.lg)
        XCTAssertEqual(SQDock.floatingOverlayInset(SQSpace.lg, hasDock: false), SQSpace.lg)
        XCTAssertEqual(SQDock.floatingContentInset(subtracting: SQSpace.md, hasDock: false), SQSpace.lg - SQSpace.md)
        XCTAssertEqual(SQDock.floatingContentInset(hasDock: true), SQDock.floatingContentInset,
                       "sous un onglet, rien ne change")
        XCTAssertEqual(SQDock.floatingOverlayInset(SQSpace.lg, hasDock: true), SQDock.floatingOverlayInset(SQSpace.lg))
    }

    /// Le pied de « ton espace » se centre sur les icônes du dock (avis d'un utilisateur sur iPhone 8,
    /// 17/12) : ses boutons de 44 pt tombaient 4 pt plus bas, à 4 pt du bord sans indicateur d'accueil.
    func testDrawerFooterControlsShareTheDockRowCenter() {
        let dockRowCenter = SQDock.rowBottomPadding + SQDock.rowHeight / 2
        XCTAssertEqual(SQDock.alignedBottomPadding(controlHeight: 44, lift: 0) + 22, dockRowCenter)
        XCTAssertEqual(SQDock.alignedBottomPadding(controlHeight: 44, lift: 0), 8,
                       "à 8 pt du bord d'un iPhone 8, comme la pastille du dock")

        // Liquid Glass sans indicateur d'accueil : la capsule à 12 pt du bas, comme sur les côtés, et
        // le pied la suit.
        let lift = SQDock.bottomLift(usesGlass: true, screenBottomInset: 0)
        XCTAssertEqual(SQDock.rowBottomPadding + lift, SQSpace.md)
        XCTAssertEqual(SQDock.alignedBottomPadding(controlHeight: 44, lift: lift) + 22, dockRowCenter + lift)

        XCTAssertEqual(SQDock.bottomLift(usesGlass: false, screenBottomInset: 0), 0, "Halo : la barre reste à ras")
        XCTAssertEqual(SQDock.bottomLift(usesGlass: true, screenBottomInset: 34), 0,
                       "l'indicateur d'accueil laisse déjà de l'air")
        XCTAssertEqual(SQDock.bottomLift(usesGlass: true, screenBottomInset: nil), 0, "rien avant la mesure")
    }

    /// Les pages d'un onglet gardent la place du dock ET de son fondu : le dernier élément reste entier
    /// au bout du défilement (« Modifier l'accueil » restait sous la barre, 17/12).
    func testTabPagesReserveTheDockAndItsFade() {
        XCTAssertEqual(SQDock.reservedHeight(usesGlass: false, screenBottomInset: 34), SQDock.clearance + 28)
        XCTAssertEqual(SQDock.reservedHeight(usesGlass: false, screenBottomInset: 0), SQDock.clearance + 28,
                       "Halo : rien de plus sans indicateur d'accueil")
        XCTAssertEqual(SQDock.reservedHeight(usesGlass: true, screenBottomInset: 34), SQDock.clearance + 44)
        XCTAssertEqual(SQDock.reservedHeight(usesGlass: true, screenBottomInset: 0), SQDock.clearance + 44 + 8,
                       "la capsule de verre remontée garde sa place")
    }

    /// iPhone Duo : la barre passe dans la bande de l'heure, la page récupère le bas de l'écran.
    func testSideBarGivesTheBottomBackToThePage() {
        for edge in [HorizontalEdge.leading, .trailing] {
            for glass in [true, false] {
                XCTAssertLessThan(SQDock.reservedHeight(usesGlass: glass, screenBottomInset: 34, edge: edge), SQSpace.xxl)
            }
        }
        // Une activité en direct descend l'heure jusqu'à 236 pt (plié, 678 de haut) et 192 pt (déplié, 669).
        let top = SQSideAction.bottom + SQSideAction.size
        XCTAssertGreaterThan(678 - top, 236 + 44, "place pour une seconde activité")
        XCTAssertGreaterThan(669 - top, 192 + 44)
        XCTAssertGreaterThanOrEqual(SQDock.sideContentLength / CGFloat(SQDock.items.count), 44, "cibles tactiles")
    }

    /// Ouvert, la page passe sous un voile de la couleur du papier qui suit le doigt, comme dans Claude,
    /// fort (17/12 : le premier voile, à 20-25 % de noir, ne se voyait pas).
    func testPageVeilFollowsTheFinger() {
        typealias Drawer = AccountSpaceDrawer<EmptyView, EmptyView>
        XCTAssertEqual(Drawer.veilProgress(pageOffset: 0, drawerWidth: 311), 0, "fermé, pas de voile")
        XCTAssertEqual(Drawer.veilProgress(pageOffset: 155.5, drawerWidth: 311), 0.5, accuracy: 0.001)
        XCTAssertEqual(Drawer.veilProgress(pageOffset: 311, drawerWidth: 311), 1)
        XCTAssertEqual(Drawer.veilProgress(pageOffset: 402, drawerWidth: 311), 1, "jamais plus que le voile plein")
        XCTAssertEqual(Drawer.veilProgress(pageOffset: 100, drawerWidth: 0), 0)
        XCTAssertEqual(Drawer.veilOpacity(progress: 1, dark: false), 0.6, accuracy: 0.001, "60 % en clair")
        XCTAssertEqual(Drawer.veilOpacity(progress: 1, dark: true), 0.7, accuracy: 0.001, "70 % en sombre")
        XCTAssertEqual(Drawer.veilOpacity(progress: 0.5, dark: true), 0.35, accuracy: 0.001, "il suit le doigt")
    }

    /// Balayer vers la gauche referme le tiroir au-delà de 80 pt, ou sur un geste rapide.
    func testLeftSwipeClosesWhenFarOrFastEnough() {
        typealias Drawer = AccountSpaceDrawer<EmptyView, EmptyView>
        XCTAssertFalse(Drawer.closes(translation: -40, predicted: -90))
        XCTAssertTrue(Drawer.closes(translation: -120, predicted: -130), "assez loin")
        XCTAssertTrue(Drawer.closes(translation: -50, predicted: -300), "lancé assez vite")
        XCTAssertFalse(Drawer.closes(translation: 60, predicted: 200), "vers la droite, il reste ouvert")
    }

    func testEdgeSwipeOpensWhenFarOrFastEnough() {
        XCTAssertFalse(SQAccountSpaceSwipe.opens(translation: 40, predicted: 80))
        XCTAssertTrue(SQAccountSpaceSwipe.opens(translation: 120, predicted: 140), "assez loin")
        XCTAssertTrue(SQAccountSpaceSwipe.opens(translation: 50, predicted: 300), "lancé assez vite")
    }
}
