import MapKit
import UIKit
import XCTest
@testable import SignalQuest

/// MPA-4 et MPA-7 : reconstruction des couches de la carte regroupée, overlay redessiné en place.
final class MapRenderCoalescerTests: XCTestCase {
    func testFirstResponseRendersNowAndTheNextOnesWaitForOneRebuild() {
        var gate = MapRenderCoalescer()
        XCTAssertEqual(gate.request(.annotations), .annotations, "le premier résultat n'attend pas")
        XCTAssertNil(gate.request(.annotations), "incidents opérateur : dans la fenêtre")
        XCTAssertNil(gate.request(.coverage), "pannes communautaires : dans la fenêtre")
        XCTAssertEqual(gate.windowElapsed(), [.annotations, .coverage], "une seule reconstruction, les couches touchées")
        XCTAssertNil(gate.windowElapsed(), "rien de plus à faire : la fenêtre se ferme")
        XCTAssertEqual(gate.request(.speedtests), .speedtests, "fenêtre fermée : de nouveau immédiat")
    }

    func testFourResponsesCostTwoRebuildsInsteadOfFour() {
        var gate = MapRenderCoalescer()
        var rebuilds = 0
        for _ in 0..<4 {
            if gate.request(.annotations) != nil { rebuilds += 1 }
        }
        if gate.windowElapsed() != nil { rebuilds += 1 }
        XCTAssertEqual(rebuilds, 2)
    }

    func testEmptyRequestDoesNotOpenAWindow() {
        var gate = MapRenderCoalescer()
        XCTAssertNil(gate.request([]))
        XCTAssertFalse(gate.isWindowOpen)
    }

    func testDotsOverlayKeepsItsIdentityWhenPointsChange() throws {
        let red = UIColor.red.cgColor
        let overlay = SQMapKitDotsOverlay(dots: [.init(point: MKMapPoint(x: 10, y: 10), color: red)])
        XCTAssertEqual(overlay.dots.count, 1)
        // Des points loin des premiers restent dans l'emprise : sinon la couche n'afficherait rien.
        let far = MKMapPoint(x: MKMapSize.world.width - 5, y: MKMapSize.world.height - 5)
        overlay.replace(dots: [.init(point: far, color: red), .init(point: MKMapPoint(x: 1, y: 1), color: red)])
        XCTAssertEqual(overlay.dots.count, 2)
        XCTAssertTrue(overlay.boundingMapRect.contains(far))
    }
}
