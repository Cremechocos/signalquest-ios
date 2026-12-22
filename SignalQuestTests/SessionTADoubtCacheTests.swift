import XCTest
@testable import SignalQuest

/// EXP-13 : les TA écartés d'un trajet ne sont pas recalculés à chaque toucher.
@MainActor
final class SessionTADoubtCacheTests: XCTestCase {
    private func detail() throws -> CoverageSessionDetail {
        let json = """
        {"session":{"id":"s9","name":"Trajet","source":"android","points":[
          {"id":"p1","latitude":45.1700,"longitude":5.7,"enb":"1","timingAdvance":10,"accuracy":8,"timestamp":0},
          {"id":"p2","latitude":45.1750,"longitude":5.7,"enb":"1","timingAdvance":10,"accuracy":9,"timestamp":10},
          {"id":"p3","latitude":45.1760,"longitude":5.7,"enb":"1","timingAdvance":11,"accuracy":45,"timestamp":15}
        ]},"servingAntennas":[]}
        """
        return try JSONDecoder().decode(CoverageSessionDetail.self, from: Data(json.utf8))
    }

    func testDoubtsAreKeptUntilTheTraceChanges() throws {
        let detail = try detail()
        let model = SessionDetailViewModel(preloaded: detail, complete: true)
        XCTAssertEqual(model.taDoubts, SessionTADoubt.reasons(in: detail.points))
        XCTAssertEqual(model.taDoubts["p2"], .frozen)
        XCTAssertEqual(model.taDoubts["p3"], .imprecise)

        // Sans nouveau lot de points (`renderVersion` inchangé), le résultat gardé est servi.
        model.detail?.points.removeAll()
        XCTAssertEqual(model.taDoubts.count, 2, "le toucher d'un point ne relance pas la passe sur tous les points")

        model.renderVersion = UUID()
        XCTAssertTrue(model.taDoubts.isEmpty, "un nouveau lot de points la refait")
    }

    func testRingsUseTheDoubtsGivenInsteadOfRecomputingThem() throws {
        let points = try detail().points
        let computed = SessionTraceHighlight.taRings(nodeKeys: ["1"], in: points, emphasizing: nil)
        XCTAssertEqual(computed.count, 1, "p2 figé et p3 imprécis ne tracent rien")
        let given = SessionTraceHighlight.taRings(nodeKeys: ["1"], in: points, emphasizing: nil, doubts: [:])
        XCTAssertEqual(given.count, 3, "la liste fournie fait foi")
    }
}
