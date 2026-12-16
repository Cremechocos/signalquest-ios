import XCTest
import CoreGraphics
@testable import SignalQuest

/// Fondu des bords d'une piste segmentée qui défile (lot 1e, fiche antenne) : un bord
/// s'estompe seulement s'il reste des onglets de ce côté.
final class MapSegmentedEdgesTests: XCTestCase {
    private let viewport: CGFloat = 370

    func testATrackThatFitsFadesNoEdge() {
        let edges = MapSegmentedEdges.fading(track: CGRect(x: 0, y: 0, width: 360, height: 52), viewportWidth: viewport)
        XCTAssertEqual(edges, MapSegmentedEdges())
    }

    func testAtTheStartOnlyTheTrailingEdgeFades() {
        let edges = MapSegmentedEdges.fading(track: CGRect(x: 0, y: 0, width: 520, height: 52), viewportWidth: viewport)
        XCTAssertEqual(edges, MapSegmentedEdges(leading: false, trailing: true))
    }

    func testInTheMiddleBothEdgesFade() {
        let edges = MapSegmentedEdges.fading(track: CGRect(x: -80, y: 0, width: 520, height: 52), viewportWidth: viewport)
        XCTAssertEqual(edges, MapSegmentedEdges(leading: true, trailing: true))
    }

    func testAtTheEndOnlyTheLeadingEdgeFades() {
        let edges = MapSegmentedEdges.fading(track: CGRect(x: -150, y: 0, width: 520, height: 52), viewportWidth: viewport)
        XCTAssertEqual(edges, MapSegmentedEdges(leading: true, trailing: false))
    }

    func testRoundingWithinAPointFadesNothingAndAnUnmeasuredViewportNeither() {
        XCTAssertEqual(MapSegmentedEdges.fading(track: CGRect(x: -0.5, y: 0, width: 520, height: 52), viewportWidth: viewport),
                       MapSegmentedEdges(leading: false, trailing: true))
        XCTAssertEqual(MapSegmentedEdges.fading(track: CGRect(x: -150.4, y: 0, width: 520.6, height: 52), viewportWidth: viewport),
                       MapSegmentedEdges(leading: true, trailing: false))
        XCTAssertEqual(MapSegmentedEdges.fading(track: CGRect(x: 0, y: 0, width: 520, height: 52), viewportWidth: 0),
                       MapSegmentedEdges())
    }
}
