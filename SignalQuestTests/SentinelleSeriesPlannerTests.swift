import XCTest
@testable import SignalQuest

/// TRB-4 et AG5-3 : Sentinelle relit moins, sans perdre un point.
final class SentinelleSeriesPlannerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func point(_ offset: TimeInterval, family: String = "v4", rtt: Double = 12) throws -> SentinelleSeriesPoint {
        let at = t0.addingTimeInterval(offset).timeIntervalSince1970
        let json = #"{"at":\#(at),"family":"\#(family)","lossPct":0,"rttAvgMs":\#(rtt),"jitterMs":1}"#
        return try JSONDecoder.signalQuest.decode(SentinelleSeriesPoint.self, from: Data(json.utf8))
    }

    func testFirstReadIsTheFullDayThenTheLastHourUntilTheNextFullRead() {
        var planner = SentinelleSeriesPlanner()
        XCTAssertEqual(planner.window(for: "box", now: t0), .h24)
        planner.recordRead(targetId: "box", window: .h24, at: t0)
        XCTAssertEqual(planner.window(for: "box", now: t0.addingTimeInterval(20)), .h1)
        planner.recordRead(targetId: "box", window: .h1, at: t0.addingTimeInterval(20))
        XCTAssertEqual(planner.window(for: "box", now: t0.addingTimeInterval(SentinelleSeriesPlanner.fullReadInterval - 1)), .h1)
        XCTAssertEqual(planner.window(for: "box", now: t0.addingTimeInterval(SentinelleSeriesPlanner.fullReadInterval)), .h24)
    }

    func testAUserTriggeredLoadAndAnotherBoxAreReadInFull() {
        var planner = SentinelleSeriesPlanner()
        planner.recordRead(targetId: "a", window: .h24, at: t0)
        XCTAssertEqual(planner.window(for: "a", now: t0.addingTimeInterval(20), forceFull: true), .h24)
        XCTAssertEqual(planner.window(for: "b", now: t0.addingTimeInterval(20)), .h24, "une box jamais lue")
    }

    func testALongGapSinceTheLastReadFallsBackToTheFullDay() {
        var planner = SentinelleSeriesPlanner()
        planner.recordRead(targetId: "a", window: .h24, at: t0)
        // Lectures d'une heure ratées : la dernière heure ne couvrirait plus ce qui a été manqué.
        planner.recordRead(targetId: "a", window: .h1, at: t0.addingTimeInterval(10))
        XCTAssertEqual(planner.window(for: "a", now: t0.addingTimeInterval(SentinelleSeriesPlanner.maxIncrementalGap + 10)), .h24)
    }

    func testMergeGivesTheSameSeriesAsAFullRead() throws {
        // 100 minutes de points toutes les 10 min, deux familles.
        func serie(_ range: ClosedRange<Int>) throws -> [SentinelleSeriesPoint] {
            try range.flatMap { try [point(Double($0) * 600), point(Double($0) * 600, family: "v6")] }
        }
        let previous = try serie(0...10)
        let recent = try serie(8...12)
        let merged = SentinelleSeriesPlanner.merged(previous: previous, recent: recent)
        XCTAssertEqual(merged.map(\.id), try serie(0...12).map(\.id), "aucun point perdu ni doublé, ordre gardé")
    }

    func testMergeReplacesOverlapAndDropsWhatLeftTheDay() throws {
        let old = try point(0, rtt: 1)
        let overlap = try point(86_400 - 600, rtt: 2)
        let fresh = try point(86_400 - 600, rtt: 3)
        let latest = try point(86_400 + 600)
        let merged = SentinelleSeriesPlanner.merged(previous: [old, overlap], recent: [fresh, latest])
        XCTAssertEqual(merged.count, 2, "le point de 24 h 10 min plus tôt sort de la fenêtre")
        XCTAssertEqual(merged.first?.rttAvgMs, 3, "le point relu remplace celui de la lecture précédente")
    }

    func testEmptyRecentKeepsEverything() throws {
        let previous = [try point(0), try point(60)]
        XCTAssertEqual(SentinelleSeriesPlanner.merged(previous: previous, recent: []).count, 2)
    }

    func testFreshDataMeansNoReloadAndOldDataMeansReloadNow() {
        XCTAssertEqual(SentinelleRefreshPolicy.delayBeforeNextLoad(lastRefresh: nil, now: t0, interval: 20), 0)
        XCTAssertEqual(SentinelleRefreshPolicy.delayBeforeNextLoad(lastRefresh: t0, now: t0.addingTimeInterval(5), interval: 20), 15)
        XCTAssertEqual(SentinelleRefreshPolicy.delayBeforeNextLoad(lastRefresh: t0, now: t0.addingTimeInterval(20), interval: 20), 0)
        XCTAssertEqual(SentinelleRefreshPolicy.delayBeforeNextLoad(lastRefresh: t0, now: t0.addingTimeInterval(600), interval: 20), 0)
    }

    func testShareLinkIsHandedOverOnlyOnce() {
        var once = SentinelleOneShot()
        XCTAssertEqual(once.take("slug_partage_0001"), "slug_partage_0001")
        XCTAssertNil(once.take("slug_partage_0001"), "un retour au premier plan ne le rend plus")
    }

    func testChartSeriesAreComputedOncePerSetOfPoints() throws {
        let cache = SentinelleFamilySeriesCache()
        let points = try (0..<5).map { try point(Double($0) * 60) }
        _ = cache.series(for: points)
        _ = cache.series(for: points)
        _ = cache.series(for: points)
        XCTAssertEqual(cache.computations, 1, "le glissé du doigt relit sans recalculer")
        _ = cache.series(for: points + [try point(600)])
        XCTAssertEqual(cache.computations, 2)
    }
}
