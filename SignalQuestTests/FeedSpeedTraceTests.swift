import XCTest
@testable import SignalQuest

@MainActor
final class FeedSpeedTraceTests: XCTestCase {
    private func post(kind: String = "speedtest", visibility: String = "public", status: String = "active",
                      precision: String = "city", metadata: String = #""speedtestId":"net-123""#,
                      target: String = "", flags: String = "", rate: Int = 412) throws -> UnifiedSocialFeedItem {
        let data = Data("""
        {"id":"post-777","sourceType":"post","sourceId":"777","author":{"id":"a","name":"Camille"},
         "kind":"\(kind)","text":"","visibility":"\(visibility)","status":"\(status)",
         "locationPrecision":"\(precision)","metadata":{\(metadata)}\(target),
         "signal":{"type":"speedtest","downloadMbps":\(rate)\(flags)}}
        """.utf8)
        return try JSONDecoder.signalQuest.decode(UnifiedSocialFeedItem.self, from: data)
    }

    private func trace(_ intervals: [(Int64, Int64, Int64)], phase: String = "download") -> SpeedtestMeasurementTrace {
        let samples = intervals.map {
            SpeedtestMeasurementInterval(startMs: $0.0, endMs: $0.1, bytes: $0.2)
        }
        let total = samples.reduce(Int64.zero) { $0 + $1.bytes }
        let entry = SpeedtestPhaseTrace(
            phase: phase, attemptId: "a", startOffsetMs: 0, warmupEndOffsetMs: 0,
            measurementEndOffsetMs: 8000, totalEndOffsetMs: 8000,
            measuredBytes: total, totalTransferredBytes: total, byteSource: "client",
            sampleByteSource: "client", liveWindowMs: 250, peakWindowMs: 1000, samples: samples)
        return SpeedtestMeasurementTrace(runId: "test", phases: [entry], abandonedAttempts: [])
    }

    func testResolvesOnlyAnExplicitTestReference() throws {
        XCTAssertEqual(try post().inlineSpeedtestID, "net-123")
        XCTAssertEqual(try post(metadata: #""speedtest_id":"speed_1""#).inlineSpeedtestID, "speed_1")
        XCTAssertEqual(try post(metadata: #""referenceId":"r-1""#).inlineSpeedtestID, "r-1")
        XCTAssertNil(try post(kind: "validation", metadata: #""refId":"site-1""#).inlineSpeedtestID)
        let linked = try post(kind: "validation", metadata: "",
                              target: #","targetType":"speedtest","targetId":"site-22""#)
        XCTAssertEqual(linked.inlineSpeedtestID, "site-22")
        XCTAssertNil(try post(metadata: "").linkedSpeedtestID)
        XCTAssertNil(try post(metadata: "", target: #","targetType":"site","targetId":"123""#).linkedSpeedtestID)
        XCTAssertNil(try post(kind: "rating").inlineSpeedtestID)
        for id in ["", " ", "../other", "abc?ref=123", "a#frag", "%2F", String(repeating: "a", count: 129)] {
            XCTAssertNil(try post(metadata: "\"speedtestId\":\"\(id)\"").linkedSpeedtestID)
        }
    }

    func testNeverLoadsTheDetailOfRestrictedOrMissingMeasurementsInTheFeed() throws {
        for item in [
            try post(visibility: "friends"), try post(visibility: "private"), try post(status: "removed"),
            try post(precision: "none"), try post(flags: #","detailsHidden":true"#),
            try post(flags: #","testPublicOnMap":false"#), try post(rate: 0),
            try post(metadata: #""speedtestId":"net-123","authorOnlyReason":"private_zone""#)
        ] {
            XCTAssertNil(item.inlineSpeedtestID)
        }
    }

    func testCurveFollowsElapsedTimeAndBytesAndPreservesBreaks() throws {
        // Deux fenêtres à 8 puis 16 Mb/s. Après interruption, 24 puis 32 Mb/s.
        let series = trace([(0, 1000, 1_000_000), (1000, 2000, 2_000_000),
                            (5000, 6000, 3_000_000), (6000, 7000, 4_000_000)])
        let curve = try XCTUnwrap(FeedSpeedTrace(series))
        XCTAssertEqual(curve.segments.map(\.count), [2, 2])
        XCTAssertEqual(curve.segments[0][0], CGPoint(x: 0, y: 0.75))
        XCTAssertEqual(curve.segments[0][1].x, 1.0 / 6, accuracy: 1e-6)
        XCTAssertEqual(curve.segments[1][0].x, 5.0 / 6, accuracy: 1e-6)
        XCTAssertEqual(curve.segments[1][1], CGPoint(x: 1, y: 0))
    }

    func testNoSyntheticSeriesAndNoNoiseOnAStableTest() throws {
        XCTAssertNil(FeedSpeedTrace(trace([])))
        XCTAssertNil(FeedSpeedTrace(trace([(0, 1000, 1_000_000)])))
        XCTAssertNil(FeedSpeedTrace(trace([(0, 1000, 0), (1000, 2000, 0)])))
        let steady = trace([(0, 1000, 1_000), (1000, 2000, 1_000), (2000, 3000, 1_000)])
        XCTAssertEqual(try XCTUnwrap(FeedSpeedTrace(steady)).segments[0].map(\.y), [0, 0, 0])
        XCTAssertNil(FeedSpeedTrace(trace([(0, 1000, 1_000), (1000, 2000, 2_000)], phase: "upload")))
    }

    func testUnavailableTraceAndCancellationFallBackToTheSummary() async throws {
        let request = try XCTUnwrap(FeedSpeedTraceReader.Request("t-1"))
        var seen = [String]()
        let reader = FeedSpeedTraceReader { id in
            seen.append(id)
            throw URLError(.notConnectedToInternet)
        }
        let result = await reader.read(request)
        XCTAssertNil(result)
        let task = Task { await reader.read(request) }
        task.cancel()
        let cancelled = await task.value
        XCTAssertNil(cancelled)
        XCTAssertEqual(seen, ["t-1"])
    }

    func testReadLimitAndIsolationBetweenCards() async throws {
        let first = trace([(0, 1000, 1_000), (1000, 2000, 2_000)])
        let second = trace([(0, 1000, 2_000), (1000, 2000, 1_000)])
        var active = 0
        var peak = 0
        var releases = [CheckedContinuation<Void, Never>]()
        let gate = expectation(description: "Deux demandes de détail")
        gate.expectedFulfillmentCount = 2
        let reader = FeedSpeedTraceReader { id in
            active += 1
            peak = max(peak, active)
            if id != "third" {
                await withCheckedContinuation { pending in
                    releases.append(pending)
                    gate.fulfill()
                }
            }
            active -= 1
            return id == "second" ? second : first
        }
        let one = try XCTUnwrap(FeedSpeedTraceReader.Request("first"))
        let two = try XCTUnwrap(FeedSpeedTraceReader.Request("second"))
        let three = try XCTUnwrap(FeedSpeedTraceReader.Request("third"))
        let a = Task { await reader.read(one) }
        let b = Task { await reader.read(two) }
        await fulfillment(of: [gate], timeout: 3)
        let c = Task { await reader.read(three) }
        await Task.yield()
        for release in releases { release.resume() }
        let results = await [a.value, b.value, c.value]
        XCTAssertEqual(peak, 2)
        XCTAssertEqual(results, [FeedSpeedTrace(first), FeedSpeedTrace(second), FeedSpeedTrace(first)])
    }
}
