import XCTest
@testable import SignalQuest

/// Un graphique dans une page : à la verticale la page défile, à l'horizontale on lit la courbe.
final class ChartScrubTests: XCTestCase {
    func testTheDirectionOfTheFingerDecides() {
        XCTAssertEqual(SQChartScrub.decide(dx: 3, dy: -4), .wait, "Le doigt n'a presque pas bougé")
        XCTAssertEqual(SQChartScrub.decide(dx: 2, dy: -9), .scroll)
        XCTAssertEqual(SQChartScrub.decide(dx: -12, dy: 5), .scrub)
        XCTAssertEqual(SQChartScrub.decide(dx: 20, dy: 20), .scroll, "Dans le doute, la page défile")
    }
}
