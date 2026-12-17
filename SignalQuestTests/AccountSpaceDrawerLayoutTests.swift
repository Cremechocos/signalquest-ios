import SwiftUI
import XCTest
@testable import SignalQuest

/// « Ton espace » (retour d'Alexandre du 17/12) : tiroir fermé, la page n'est pas découpée, sinon
/// son papier s'arrêtait au bord de la zone sûre (bandes blanches sous l'heure et sous la barre) ;
/// ouvert, la carte de page couvre toute la hauteur de l'écran. Le glissé depuis le bord gauche
/// ouvre le tiroir quand il va assez loin ou assez vite.
final class AccountSpaceDrawerLayoutTests: XCTestCase {
    private let page = CGRect(x: 0, y: 0, width: 402, height: 790)

    func testClosedDrawerClipsNothingAroundThePage() {
        let clip = AccountSpaceDrawer<EmptyView, EmptyView>.pageClip(in: page, radius: 0, top: 62, bottom: 34)
        XCTAssertTrue(clip.contains(CGRect(x: 0, y: -62, width: 402, height: 790 + 62 + 34)),
                      "le papier sous l'heure et sous la barre reste visible")
    }

    func testOpenDrawerCardCoversTheWholeScreenHeight() {
        let clip = AccountSpaceDrawer<EmptyView, EmptyView>.pageClip(in: page, radius: 32, top: 62, bottom: 34)
        XCTAssertEqual(clip.minY, -62)
        XCTAssertEqual(clip.maxY, 790 + 34)
        XCTAssertEqual(clip.minX, 0)
        XCTAssertEqual(clip.width, 402, "ouvert, la carte garde la largeur de la page")
    }

    func testEdgeSwipeOpensWhenFarOrFastEnough() {
        XCTAssertFalse(SQAccountSpaceSwipe.opens(translation: 40, predicted: 80))
        XCTAssertTrue(SQAccountSpaceSwipe.opens(translation: 120, predicted: 140), "assez loin")
        XCTAssertTrue(SQAccountSpaceSwipe.opens(translation: 50, predicted: 300), "lancé assez vite")
    }
}
