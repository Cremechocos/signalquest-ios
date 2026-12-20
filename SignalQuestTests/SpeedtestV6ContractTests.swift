import Foundation
import XCTest
import SwiftUI
import SwiftData
@testable import SignalQuest

final class SpeedtestV6ContractTests: XCTestCase {
    private struct Vectors: Decodable { let cases: [Vector] }
    private struct Vector: Decodable {
        let name: String, startMs: Int64, endMs: Int64
        let samples: [SpeedtestMeasurementInterval]
        let averageMbps: Double, maxMbps: Double, p90Mbps: Double, p95Mbps: Double
    }

    func testSharedMeasuredVectors() throws {
        let bundle = Bundle(for: Self.self)
        let url = try XCTUnwrap(bundle.url(forResource: "speedtest-v6-vectors", withExtension: "json")
            ?? bundle.url(forResource: "speedtest-v6-vectors", withExtension: "json", subdirectory: "Fixtures"))
        let vectors = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
        for vector in vectors.cases {
            let average = SpeedtestTraceMath.mbps(bytes: Double(vector.samples.reduce(0) { $0 + $1.bytes }), durationMs: vector.endMs - vector.startMs)
            let windows = SpeedtestTraceMath.windows(vector.samples, windowMs: 1000).map(\.mbps)
            let peak = SpeedtestTraceMath.windows(vector.samples, windowMs: max(1000, Int64(Double(vector.endMs - vector.startMs) * 0.3))).map(\.mbps).max() ?? average
            XCTAssertEqual(average, vector.averageMbps, accuracy: 0.01, vector.name)
            XCTAssertEqual(max(average, peak), vector.maxMbps, accuracy: 0.01, vector.name)
            XCTAssertEqual(try XCTUnwrap(SpeedtestTraceMath.percentile(windows, 0.9)), vector.p90Mbps, accuracy: 0.01, vector.name)
            XCTAssertEqual(try XCTUnwrap(SpeedtestTraceMath.percentile(windows, 0.95)), vector.p95Mbps, accuracy: 0.01, vector.name)
        }
    }
}

extension SpeedtestV6ContractTests {
    func testRecentWindowInterpolatesIrregularBoundaryAndFallsToZero() {
        let sampler = SpeedtestLiveSampler(smoothing: 1)
        _ = sampler.observe(totalBytes: 12_500_000, elapsedMs: 1000)
        _ = sampler.observe(totalBytes: 18_750_000, elapsedMs: 1500)
        // 500 ms of silence: exact [1000,2000] interval is 50 Mbps.
        XCTAssertEqual(sampler.observe(totalBytes: 18_750_000, elapsedMs: 2000), 50, accuracy: 0.001)
        XCTAssertEqual(sampler.observe(totalBytes: 18_750_000, elapsedMs: 2600), 0, accuracy: 0.001)
        sampler.reset()
        XCTAssertEqual(sampler.observe(totalBytes: 137_500_000, elapsedMs: 1000), 1100, accuracy: 0.001)
    }

    func testClosedCountersExcludeLateBytesButTrafficRetainsThem() {
        let counter = SafeCounter()
        counter.add(100)
        let baseline = counter.markMeasurementStart()
        counter.add(250)
        let closed = counter.close()
        counter.add(50)
        XCTAssertEqual(closed.bytes - baseline.bytes, 250)
        XCTAssertEqual(counter.timedSnapshot().bytes, 350)
        XCTAssertEqual(counter.timedSnapshot().timestamp, closed.timestamp)
        XCTAssertEqual(counter.trafficValue, 400)
    }

    func testTraceResultAndPendingSaveSurviveRoundTripWithoutRelabelingArchives() throws {
        let recorder = SpeedtestTraceRecorder()
        recorder.retain(phase: "download", id: "attempt-a", start: recorder.origin,
            baseline: recorder.origin + 1, end: recorder.origin + 3, measuredBytes: 25_000_000,
            totalBytes: 30_000_000, source: "client-received",
            samples: [.init(startMs: 0, endMs: 1000, bytes: 12_500_000), .init(startMs: 1000, endMs: 2000, bytes: 12_500_000)])
        let result = SpeedtestRunResult(id: recorder.runId, label: "v6", downloadMbps: 100,
            downloadAverageMbps: 100, downloadMaxMbps: 100, downloadP90Mbps: 100,
            pingMs: 20, pingMinMs: 10, durationSeconds: 3, connectionType: .wifi,
            measurementTrace: recorder.snapshot(), methodologyVersion: 6, ownerScopeId: "guest")
        let restored = try JSONDecoder().decode(SpeedtestRunResult.self, from: JSONEncoder().encode(result))
        XCTAssertEqual(restored, result)
        XCTAssertEqual(restored.primaryPingMs, 10)
        let pending = PendingSpeedtestSave(id: result.id.uuidString, result: result, streams: 4,
            deviceModel: "test", createdAt: Date(), isVisibleOnMap: false, shareExactLocation: false,
            guestDeleteToken: nil, driveSessionId: nil, ownerScopeId: "guest")
        XCTAssertEqual(try JSONDecoder().decode(PendingSpeedtestSave.self, from: JSONEncoder().encode(pending)), pending)
        let payload = SpeedtestSubmission.iosPayload(from: restored, streams: 4, deviceModel: "test")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        XCTAssertEqual(json["methodologyVersion"] as? Int, 6)
        XCTAssertEqual(json["ping"] as? Double, 10)
        XCTAssertEqual(json["pingAvg"] as? Double, 20)
        XCTAssertNotNil(json["measurementTrace"])
        var legacyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
        legacyJSON.removeValue(forKey: "measurementTrace")
        legacyJSON.removeValue(forKey: "methodologyVersion")
        legacyJSON.removeValue(forKey: "ownerScopeId")
        let legacy = try JSONDecoder().decode(SpeedtestRunResult.self, from: JSONSerialization.data(withJSONObject: legacyJSON))
        XCTAssertNil(legacy.measurementTrace)
        XCTAssertNil(legacy.methodologyVersion)
        XCTAssertEqual(legacy.primaryPingMs, 20)
        XCTAssertEqual(SpeedtestSubmission.iosPayload(from: legacy, streams: 4, deviceModel: "test").methodologyVersion, 5)
    }

    func testConcurrentRetriesUseOneSubmission() async throws {
        actor Count {
            var value = 0
            func increment() { value += 1 }
        }
        let count = Count()
        let coordinator = SpeedtestSubmissionCoordinator()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<10 {
                group.addTask {
                    try await coordinator.submit(id: "same-result") {
                        await count.increment()
                        try await Task.sleep(nanoseconds: 50_000_000)
                    }
                }
            }
            try await group.waitForAll()
        }
        let total = await count.value
        XCTAssertEqual(total, 1)
    }

    func testReplacedAttemptIsSeparateFromRetainedCurve() throws {
        let recorder = SpeedtestTraceRecorder()
        for id in ["old", "new"] {
            recorder.retain(phase: "download", id: id, start: recorder.origin, baseline: recorder.origin,
                end: recorder.origin + 1, measuredBytes: 125, totalBytes: 125, source: "client-received",
                samples: [.init(startMs: 0, endMs: 1000, bytes: 125)])
        }
        let trace = try XCTUnwrap(recorder.snapshot())
        XCTAssertEqual(trace.phases.count, 1)
        XCTAssertEqual(trace.phases.first?.attemptId, "new")
        XCTAssertEqual(trace.abandonedAttempts.first?.attemptId, "old")
        XCTAssertEqual(trace.phases.first?.samples.count, 1)
    }
}

extension SpeedtestV6ContractTests {
    func testConcurrentLegacyStoreUpdatesSurviveReload() async throws {
        let cache = DiskCache(folderName: "SpeedtestV6Test-\(UUID().uuidString)", evicts: false)
        let store = DiskCacheSpeedtestPendingStore(cache: cache, key: "pending")
        let result = SpeedtestRunResult(label: "queued", downloadMbps: 100, downloadAverageMbps: 100,
            downloadMaxMbps: 100, durationSeconds: 10, connectionType: .wifi)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask {
                    try await store.upsert(.init(id: String(index), result: result, streams: 1,
                        deviceModel: "test", createdAt: Date(), isVisibleOnMap: false,
                        shareExactLocation: false, guestDeleteToken: nil, driveSessionId: nil, ownerScopeId: "guest"))
                }
            }
            try await group.waitForAll()
        }
        let reloaded = await DiskCacheSpeedtestPendingStore(cache: cache, key: "pending").loadAll()
        XCTAssertEqual(Set(reloaded.map(\.id)), Set((0..<20).map(String.init)))
        await cache.remove("pending")
    }

    func testSubMillisecondFinalIntervalPreservesByteTotal() {
        let box = SpeedtestSamplesBox()
        box.append(start: 0, end: 1000.1, bytes: 100)
        box.append(start: 1000.1, end: 1000.2, bytes: 5)
        XCTAssertEqual(box.snapshotIntervals(), [.init(startMs: 0, endMs: 1000, bytes: 105)])
    }
}


extension SpeedtestV6ContractTests {
    @MainActor
    func testTimedDetailsRenderAtAccessibleSizesAndExportTraceContract() throws {
        let phase = SpeedtestPhaseTrace(phase: "download", attemptId: "render-attempt", startOffsetMs: 500,
            warmupEndOffsetMs: 1500, measurementEndOffsetMs: 3500, totalEndOffsetMs: 3600,
            measuredBytes: 250_000_000, totalTransferredBytes: 300_000_000,
            byteSource: "client-received", sampleByteSource: "client-received", liveWindowMs: 1000,
            peakWindowMs: 1000, samples: [.init(startMs: 1500, endMs: 2100, bytes: 75_000_000),
                .init(startMs: 2100, endMs: 2800, bytes: 87_500_000), .init(startMs: 2800, endMs: 3500, bytes: 87_500_000)])
        let trace = SpeedtestMeasurementTrace(runId: "render-run", phases: [phase], abandonedAttempts: [])
        try JSONEncoder().encode(trace).write(to: URL(fileURLWithPath: "/tmp/sq-ios-v6-contract-trace.json"))
        let result = SpeedtestRunResult(label: "v6", downloadMbps: 1000, downloadAverageMbps: 1000,
            downloadMaxMbps: 1000, downloadP90Mbps: 1000, pingMs: 20, pingMinMs: 12, durationSeconds: 4,
            connectionType: .wifi, uploadMeasurementSource: "client-written", measurementTrace: trace, methodologyVersion: 6)
        let card = SQShareCardBuilder.model(for: result, theme: .light, locale: Locale(identifier: "fr_FR"))
        XCTAssertEqual(card.download, .init(number: "1,000", unit: "Gb/s"))
        // La courbe part du premier débit mesuré (fin de la 1re fenêtre), pas de l'origine de mesure (blanc du 31/10).
        XCTAssertEqual(card.downloadGraph?.normalizedTimes, [0, 1.0])
        XCTAssertEqual(card.latency?.number, "12")
        // Upload absent: its line disappears instead of showing a dash.
        XCTAssertNil(card.upload)
        XCTAssertNil(card.uploadGraph)
        let share = SQShareCardRenderer.render(card)
        try XCTUnwrap(share.pngData()).write(to: URL(fileURLWithPath: "/tmp/sq-ios-v6-active-share.png"))
        for (name, width, size, theme) in [("phone", 320.0, DynamicTypeSize.accessibility3, ColorScheme.light),
                                         ("tablet", 768.0, DynamicTypeSize.large, ColorScheme.dark)] {
            let view = SpeedtestDetailContent(result: result).frame(width: width)
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, theme)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.uiImage)
            XCTAssertEqual(image.size.width, width, accuracy: 1)
            try XCTUnwrap(image.pngData()).write(to: URL(fileURLWithPath: "/tmp/sq-ios-v6-\(name).png"))
        }
    }
}


extension SpeedtestV6ContractTests {
    func testSenderSlotCounterReleasesCapacity() {
        let outstanding = SafeCounter()
        for _ in 0..<8 { outstanding.add(1) }
        outstanding.add(-1)
        XCTAssertEqual(outstanding.value, 7, "Completed upload blocks must release the next send slot")
        outstanding.add(-20)
        XCTAssertEqual(outstanding.value, 0)
    }

    func testRunTrafficIncludesWarmupAndAbandonedAttempts() throws {
        let recorder = SpeedtestTraceRecorder()
        let first = SafeCounter(onDelta: { recorder.recordTraffic(phase: "download", bytes: $0) })
        first.add(200)
        _ = first.markMeasurementStart()
        first.add(300)
        _ = first.close()
        first.add(50)
        recorder.abandon(phase: "download", id: "failed", start: recorder.origin, reason: "TRANSFER_FAILED")
        let next = SafeCounter(onDelta: { recorder.recordTraffic(phase: "download", bytes: $0) })
        next.add(1000)
        recorder.retain(phase: "download", id: "retained", start: recorder.origin,
            baseline: recorder.origin, end: recorder.origin + 1, measuredBytes: 1000, totalBytes: 1000,
            source: "client-received", samples: [.init(startMs: 0, endMs: 1000, bytes: 1000)])
        XCTAssertEqual(try XCTUnwrap(recorder.snapshot()?.runTransferredBytes).download, 1550)
        XCTAssertEqual(recorder.snapshot()?.phases.first?.measuredBytes, 1000)
    }
}


extension SpeedtestV6ContractTests {
    func testRejectedOrMalformedSubmissionStaysDurableUntilAcknowledged() async throws {
        let previousUser = LocalAccountScope.currentUserId
        LocalAccountScope.deactivate()
        defer { if let previousUser { LocalAccountScope.activate(userId: previousUser) } }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("unit-test-session")
        let cache = DiskCache(folderName: "SpeedtestV6NetworkTest-\(UUID().uuidString)", evicts: false)
        let store = DiskCacheSpeedtestPendingStore(cache: cache, key: "pending")
        let service = SpeedtestService(api: APIClient(config: .test, credentials: credentials, session: URLSession(configuration: config)),
            historyCache: cache, pendingCache: cache, guestReceiptStore: GuestSpeedtestReceiptStore(store: InMemoryTokenStore()), pendingStore: store)
        let result = SpeedtestRunResult(label: "queued", downloadMbps: 100, downloadAverageMbps: 100,
            downloadMaxMbps: 100, downloadP90Mbps: 100, durationSeconds: 10, connectionType: .wifi,
            methodologyVersion: 6, ownerScopeId: LocalAccountScope.currentOwnerScopeId)
        defer { MockURLProtocol.requestHandler = nil }
        for (status, body) in [(500, "{\"success\":true,\"id\":\"server-id\"}"),
                               (200, "{\"success\":false,\"id\":\"server-id\"}"),
                               (200, "{\"success\":true}"),
                               (200, "{\"success\":true,\"id\":\"   \"}")] {
            MockURLProtocol.requestHandler = { request in
                XCTAssertEqual(request.url?.path, "/api/speedtests")
                return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            do {
                try await service.save(result, streams: 4)
                XCTFail("Status \(status) / \(body) must not acknowledge the durable submission")
            } catch { }
            let pending = await store.loadAll()
            XCTAssertEqual(pending.map(\.id), [result.id.uuidString])
            let serverID = await service.serverId(forClientId: result.id)
            XCTAssertNil(serverID)
        }
        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!,
             Data("{\"success\":true,\"id\":\"server-id\"}".utf8))
        }
        try await service.save(result, streams: 4)
        let remaining = await store.loadAll()
        XCTAssertTrue(remaining.isEmpty)
        let savedID = await service.serverId(forClientId: result.id)
        XCTAssertEqual(savedID, "server-id")
    }

    func testLegacyOptOutCannotPrivatizeNewGuestReplayOrCrossAccount() async throws {
        let previousUser = LocalAccountScope.currentUserId
        let oldPreference = UserDefaults.standard.object(forKey: "speedtest_publish_to_map")
        LocalAccountScope.deactivate()
        UserDefaults.standard.set(false, forKey: "speedtest_publish_to_map")
        defer {
            if let oldPreference { UserDefaults.standard.set(oldPreference, forKey: "speedtest_publish_to_map") }
            else { UserDefaults.standard.removeObject(forKey: "speedtest_publish_to_map") }
            if let previousUser { LocalAccountScope.activate(userId: previousUser) }
            else { LocalAccountScope.deactivate() }
            MockURLProtocol.requestHandler = nil
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        let cache = DiskCache(folderName: "SpeedtestV6GuestPublication-\(UUID().uuidString)", evicts: false)
        let store = DiskCacheSpeedtestPendingStore(cache: cache, key: "pending")
        let receipts = GuestSpeedtestReceiptStore(store: InMemoryTokenStore())
        let service = SpeedtestService(api: APIClient(config: .test, credentials: credentials,
            session: URLSession(configuration: config)), historyCache: cache, pendingCache: cache,
            guestReceiptStore: receipts, pendingStore: store, vpnIsActive: { false })
        let result = SpeedtestRunResult(label: "guest", downloadMbps: 100,
            downloadAverageMbps: 100, downloadMaxMbps: 110, durationSeconds: 10,
            connectionType: .cellular, coordinate: Coordinates(latitude: 48.8566, longitude: 2.3522),
            ownerScopeId: "guest")
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/speedtests")
            return (HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil,
                headerFields: nil)!, Data("{}".utf8))
        }
        do { try await service.save(result); XCTFail("The first upload must remain pending") } catch { }
        var pending = await store.loadAll()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.ownerScopeId, "guest")
        XCTAssertEqual(pending.first?.isVisibleOnMap, true)
        XCTAssertEqual(pending.first?.shareExactLocation, true)

        LocalAccountScope.activate(userId: "another-account")
        MockURLProtocol.requestHandler = { _ in XCTFail("Guest replay crossed into account A"); throw APIError.missingAuthToken }
        await service.retryPendingSaves()
        pending = await store.loadAll()
        XCTAssertEqual(pending.count, 1)

        LocalAccountScope.deactivate()
        MockURLProtocol.requestHandler = { request in
            let body: Data
            if let directBody = request.httpBody {
                body = directBody
            } else {
                let stream = try XCTUnwrap(request.httpBodyStream)
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 1024)
                while true {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count < 0 { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
                    if count == 0 { break }
                    data.append(contentsOf: buffer.prefix(count))
                }
                body = data
            }
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(payload["isVisibleOnMap"] as? Bool, true)
            XCTAssertEqual(payload["shareExactLocation"] as? Bool, true)
            let coordinate = try XCTUnwrap(payload["coordinates"] as? [String: Double])
            XCTAssertEqual(try XCTUnwrap(coordinate["latitude"]), 48.8566, accuracy: 0.000001)
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: nil)!, Data(#"{"success":true,"id":"guest-server-id"}"#.utf8))
        }
        await service.retryPendingSaves()
        let remaining = await store.loadAll()
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertNotNil(receipts.all().first(where: { $0.id == "guest-server-id" }))
        await cache.remove("pending")
    }
}


extension SpeedtestV6ContractTests {
    /// 20/12 : un envoi iPerf3 figé part vide, pas à 0 Mb/s. Cas réels : Rogers 5G SA vers GoCo
    /// Montréal (un seul bloc de 128 Kio remis à TCP en 10 s) et 7 envois vers Toulouse BBR ; le
    /// serveur stocke le P90 comme débit d'envoi et, depuis #2086, un P90 nul comme envoi absent.
    func testStalledUploadIsAbsentLikeOnTheServer() {
        // Relevés toutes les 150 ms pendant 10 s, comme la boucle de mesure iPerf3.
        let ticks = stride(from: 0.0, to: 10_000, by: 150).map { ($0, $0 + 150) }
        let stalled = SpeedtestSamplesBox()
        for (index, tick) in ticks.enumerated() {
            stalled.append(start: tick.0, end: tick.1, bytes: index == 0 ? 131_072 : 0)
        }
        let stalledStats = stalled.publicStats(windowMs: 1_000, graceMs: 0, endMs: 10_000)
        XCTAssertEqual(stalledStats.p90, 0, "un seul bloc dès le départ, puis plus rien : P90 nul, comme le stocke le serveur")
        XCTAssertTrue(iperf3UploadStalled(p90Mbps: stalledStats.p90), "P90 nul : envoi absent")

        let slow = SpeedtestSamplesBox()
        for tick in ticks {
            slow.append(start: tick.0, end: tick.1, bytes: 18_750)
        }
        let slowStats = slow.publicStats(windowMs: 1_000, graceMs: 0, endMs: 10_000)
        XCTAssertEqual(slowStats.p90 ?? 0, 1, accuracy: 0.01)
        XCTAssertFalse(iperf3UploadStalled(p90Mbps: slowStats.p90), "un envoi lent mais régulier reste une mesure")
        XCTAssertFalse(iperf3UploadStalled(p90Mbps: nil), "sans P90, seul le relevé du serveur existe : autre règle")
        XCTAssertTrue(SpeedtestFailure.codes.contains("UPLOAD_UNVERIFIED"), "code du contrat SPEEDTEST-FAIL-1")
    }

    /// #2088 : un flux est bloqué après au moins 1 s sans remise de bloc à TCP, des données en attente
    /// dans son tampon à chaque relevé (availableSendBuffer > 0 : octets en attente, mesuré en boucle
    /// locale le 20/12). Un flux sain et saturé a aussi un tampon plein : il n'est pas bloqué.
    func testStallDetectorCountsOnlyFrozenStreamsWithAFullBuffer() {
        var detector = SpeedtestStallDetector(streams: 3, start: 10)
        var time = 10.0
        while time < 15 {
            time += 0.15
            detector.progress(stream: 0, at: time - 0.05)           // sain : un bloc à chaque relevé
            if time < 11 { detector.progress(stream: 1, at: time - 0.05) } // figé vers 10,85 s
            detector.sample(at: time, availableSendBuffers: [4_194_304, 4_194_304, 0]) // flux 2 : rien en attente
        }
        let stall = detector.summary { Int64((($0 - 10) * 1_000).rounded()) + 500 }
        XCTAssertEqual(stall?.streams, 3)
        XCTAssertEqual(stall?.stalledStreams, 1, "seul le flux figé avec des données en attente compte")
        XCTAssertEqual(stall?.pathStayedViable, true)
        XCTAssertEqual(stall?.firstStallOffsetMs, 1_350, "dernière progression du flux figé")
        XCTAssertNil(SpeedtestStallDetector(streams: 2, start: 0).summary { _ in 0 }, "sans blocage : pas de stall")
    }

    func testStallViabilityCountsOnlyALossDuringTheStall() {
        var detector = SpeedtestStallDetector(streams: 1, start: 0)
        detector.viability(stream: 0, false)
        detector.viability(stream: 0, true) // perte rétablie avant le blocage : ne compte pas
        for tick in 1...14 { detector.sample(at: Double(tick) * 0.15, availableSendBuffers: [4_194_304]) }
        XCTAssertEqual(detector.summary { Int64($0 * 1_000) }?.firstStallOffsetMs, 0, "figé depuis le début de la mesure")
        XCTAssertEqual(detector.summary { Int64($0 * 1_000) }?.pathStayedViable, true)
        detector.viability(stream: 0, false)
        XCTAssertEqual(detector.summary { Int64($0 * 1_000) }?.pathStayedViable, false, "perte pendant le blocage")
    }

    /// Schéma strict côté serveur : quatre champs exactement, et aucune clé `stall` sans blocage.
    func testStallEncodesTheFourContractFieldsAndFollowsAnAbandonedUpload() throws {
        let stall = SpeedtestStall(streams: 16, stalledStreams: 16, pathStayedViable: true, firstStallOffsetMs: 5_400)
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(stall)) as? [String: Any]).keys
        XCTAssertEqual(Set(keys), ["streams", "stalledStreams", "pathStayedViable", "firstStallOffsetMs"])
        let plain = SpeedtestAbandonedAttempt(phase: "upload", attemptId: "a", startOffsetMs: 0, endOffsetMs: 1, reason: "TRANSFER_FAILED")
        let plainKeys = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any]).keys
        XCTAssertFalse(plainKeys.contains("stall"))

        let recorder = SpeedtestTraceRecorder()
        let now = ProcessInfo.processInfo.systemUptime
        recorder.retain(phase: "download", id: "d", start: now, baseline: now + 1, end: now + 3,
                        measuredBytes: 10_000_000, totalBytes: 12_000_000, source: "client-received",
                        samples: [.init(startMs: 0, endMs: 2_000, bytes: 10_000_000)])
        recorder.retain(phase: "upload", id: "u", start: now + 3, baseline: now + 4, end: now + 6,
                        measuredBytes: 131_072, totalBytes: 2_000_000, source: "client-written",
                        samples: [.init(startMs: 0, endMs: 2_000, bytes: 0)], stall: stall)
        let kept = try XCTUnwrap(recorder.snapshot(retainingUpload: true))
        XCTAssertEqual(kept.phases.first { $0.phase == "upload" }?.stall, stall)
        XCTAssertNil(kept.phases.first { $0.phase == "download" }?.stall)
        let dropped = try XCTUnwrap(recorder.snapshot(retainingUpload: false))
        XCTAssertEqual(dropped.abandonedAttempts.first { $0.reason == "INSUFFICIENT_DATA" }?.stall, stall,
                       "un envoi figé quitte phases avec son relevé")
        XCTAssertTrue(SQFeatures.speedtestStallTrace, "ouvert depuis le SERVI de #2088 (b8dfdb0ff)")
    }

    func testIPerfServerReceiptUsesItsOwnDurationAndPreservesZero() throws {
        let data = Data("{\"streams\":[{\"bytes\":80000000,\"start_time\":0,\"end_time\":10}]}".utf8)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let server = try XCTUnwrap(iperf3ExtractServerMeasurement(from: json))
        let result = iperf3SelectMeasurement(clientBytes: 100_000_000, clientDuration: 8, wallDuration: 11, isDownload: false, server: server)
        XCTAssertEqual(result.averageMbps, 64, accuracy: 0.001)
        XCTAssertEqual(result.measuredDuration, 10)
        XCTAssertEqual(result.clientDuration, 8)
        XCTAssertTrue(result.serverBytesUsed)
        XCTAssertNil(result.finalServerMeasurement?.maxMbps)
        let zero = iperf3SelectMeasurement(clientBytes: 100_000_000, clientDuration: 8, wallDuration: 11,
            isDownload: false, server: .init(bytes: 0, duration: 10))
        XCTAssertEqual(zero.measuredBytes, 0)
        XCTAssertEqual(zero.averageMbps, 0)
        XCTAssertTrue(zero.serverBytesUsed, "Confirmed zero must not silently become positive client bytes labeled server-received")
        let incomplete = iperf3ExtractServerMeasurement(from: ["streams": [["bytes": 80_000_000]]])
        XCTAssertNil(incomplete)
        let fallback = iperf3SelectMeasurement(clientBytes: 100_000_000, clientDuration: 8, wallDuration: 11, isDownload: false, server: incomplete)
        XCTAssertFalse(fallback.serverBytesUsed)
        XCTAssertEqual(fallback.averageMbps, 100, accuracy: 0.001)
        let legacy = iperf3ExtractServerMeasurement(from: ["end": ["sum_received": ["bytes": 80_000_000, "seconds": 10.0]]])
        XCTAssertEqual(legacy, server)
        XCTAssertNil(iperf3ExtractServerMeasurement(from: ["end": ["sum_received": ["bytes": 80_000_000, "seconds": Double.infinity]]]))
    }

    func testUnreadableJSONQueueIsNotOverwrittenByNextSaveOrRemoval() async throws {
        let cache = DiskCache(folderName: "SpeedtestV6Corrupt-\(UUID().uuidString)", evicts: false)
        let key = "pending"
        try await cache.write("unreadable-queue", for: key)
        let store = DiskCacheSpeedtestPendingStore(cache: cache, key: key)
        let result = SpeedtestRunResult(label: "new", downloadMbps: 10,
            downloadAverageMbps: 10, downloadMaxMbps: 10, durationSeconds: 10,
            connectionType: .wifi, ownerScopeId: "guest")
        let pending = PendingSpeedtestSave(id: result.id.uuidString, result: result,
            streams: 1, deviceModel: "QA", createdAt: Date(), isVisibleOnMap: true,
            shareExactLocation: true, guestDeleteToken: nil, driveSessionId: nil,
            ownerScopeId: "guest")
        do { try await store.upsert(pending); XCTFail("Corrupt queue was overwritten") } catch { }
        let afterUpsert = try await cache.read(String.self, for: key)
        XCTAssertEqual(afterUpsert, "unreadable-queue")
        do { try await store.removeValidated(id: pending.id); XCTFail("Corrupt queue was deleted") } catch { }
        let afterRemove = try await cache.read(String.self, for: key)
        XCTAssertEqual(afterRemove, "unreadable-queue")
        do { _ = try await store.loadAllValidated(); XCTFail("Corrupt queue appeared empty") } catch { }
        await cache.remove(key)
    }

    func testCorruptPrimaryUsesOwnerScopedRescueForNewMeasurement() async throws {
        let previousUser = LocalAccountScope.currentUserId
        LocalAccountScope.deactivate()
        defer {
            MockURLProtocol.requestHandler = nil
            if let previousUser { LocalAccountScope.activate(userId: previousUser) }
        }
        let cache = DiskCache(folderName: "SpeedtestV6Rescue-\(UUID().uuidString)", evicts: false)
        try await cache.write("unreadable-queue", for: "pending")
        let primary = DiskCacheSpeedtestPendingStore(cache: cache, key: "pending")
        let rescue = DiskCacheSpeedtestPendingStore(cache: cache, key: "rescue")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let api = APIClient(config: .test,
            credentials: CredentialStore(tokenStore: InMemoryTokenStore()),
            session: URLSession(configuration: config))
        let service = SpeedtestService(api: api, historyCache: cache, pendingCache: cache,
            guestReceiptStore: GuestSpeedtestReceiptStore(store: InMemoryTokenStore()),
            pendingStore: primary, rescueStore: rescue, vpnIsActive: { false })
        let result = SpeedtestRunResult(label: "rescue", downloadMbps: 10,
            downloadAverageMbps: 10, downloadMaxMbps: 10, durationSeconds: 10,
            connectionType: .wifi, ownerScopeId: "guest")
        var requests = 0
        MockURLProtocol.requestHandler = { request in
            requests += 1
            let first = requests == 1
            let response = HTTPURLResponse(url: request.url!, statusCode: first ? 503 : 201,
                httpVersion: nil, headerFields: nil)!
            return (response, Data((first ? "{}" : #"{"success":true,"id":"rescue-server-id"}"#).utf8))
        }
        do { try await service.save(result); XCTFail("The first network attempt must remain queued") } catch { }
        XCTAssertEqual(requests, 1)
        let staged = try await rescue.loadAllValidated()
        XCTAssertEqual(staged.map(\.id), [result.id.uuidString])
        let original = try await cache.read(String.self, for: "pending")
        XCTAssertEqual(original, "unreadable-queue")

        LocalAccountScope.activate(userId: "unrelated-account")
        do { try await service.retryPendingSavesReporting(); XCTFail("Corruption must remain visible") } catch { }
        XCTAssertEqual(requests, 1, "Guest rescue must not be sent as account A")
        LocalAccountScope.deactivate()
        do { try await service.retryPendingSavesReporting(); XCTFail("Old corrupt file must remain reported") } catch { }
        XCTAssertEqual(requests, 2)
        let remaining = try await rescue.loadAllValidated()
        XCTAssertTrue(remaining.isEmpty)
        let serverID = await service.serverId(forClientId: result.id)
        XCTAssertEqual(serverID, "rescue-server-id")
        let retained = try await cache.read(String.self, for: "pending")
        XCTAssertEqual(retained, "unreadable-queue")
        await cache.remove("pending")
        await cache.remove("rescue")
    }

    /// TRX-29 : la base ne s'ouvre qu'au premier accès, puis se comporte comme avant.
    func testDeferredPendingStoreOpensOnFirstUseAndKeepsTheQueue() async throws {
        guard #available(iOS 17, *) else { throw XCTSkip("SwiftData requires iOS 17") }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpeedtestV6DeferredStore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("pending.store")
        let cache = DiskCache(folderName: "SpeedtestV6Deferred-\(UUID().uuidString)", evicts: false)
        let store = DeferredSpeedtestPendingStore(durableCache: cache, key: "none", storeURL: url)
        let openedAtCreation = await store.isOpened
        XCTAssertFalse(openedAtCreation)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "Rien n'est ouvert avant le premier accès")

        let result = SpeedtestRunResult(label: "deferred", downloadMbps: 10,
            downloadAverageMbps: 10, downloadMaxMbps: 10, durationSeconds: 10,
            connectionType: .wifi, ownerScopeId: "guest")
        let pending = PendingSpeedtestSave(id: result.id.uuidString, result: result,
            streams: 1, deviceModel: "QA", createdAt: Date(), isVisibleOnMap: true,
            shareExactLocation: true, guestDeleteToken: nil, driveSessionId: nil,
            ownerScopeId: "guest")
        try await store.upsert(pending)
        let openedAfterUse = await store.isOpened
        XCTAssertTrue(openedAfterUse)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "La mesure vit dans la base SwiftData")
        let reloaded = try await DeferredSpeedtestPendingStore(durableCache: cache, key: "none", storeURL: url)
            .loadAllValidated()
        XCTAssertEqual(reloaded.map(\.id), [pending.id])
    }

    func testUnreadableSwiftDataRowIsQuarantinedWithoutBlockingTheQueue() async throws {
        guard #available(iOS 17, *) else { throw XCTSkip("SwiftData requires iOS 17") }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpeedtestV6CorruptSwiftData-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("pending.store")
        let quarantine = SpeedtestPendingQuarantine(directory: directory.appendingPathComponent("quarantine"))
        let brokenPayload = Data("not a pending save".utf8)
        do {
            let container = try ModelContainer(for: SpeedtestPendingEntity.self,
                configurations: ModelConfiguration(url: url))
            let context = ModelContext(container)
            context.insert(SpeedtestPendingEntity(saveId: "broken", createdAtMs: 0, payload: brokenPayload))
            try context.save()
        }
        let store = try XCTUnwrap(SwiftDataSpeedtestPendingStore(storeURL: url, legacyKey: "none",
            quarantine: quarantine))
        let initial = try await store.loadAllValidated()
        XCTAssertTrue(initial.isEmpty)
        let result = SpeedtestRunResult(label: "new", downloadMbps: 10,
            downloadAverageMbps: 10, downloadMaxMbps: 10, durationSeconds: 10,
            connectionType: .wifi, ownerScopeId: "guest")
        let pending = PendingSpeedtestSave(id: result.id.uuidString, result: result,
            streams: 1, deviceModel: "QA", createdAt: Date(), isVisibleOnMap: true,
            shareExactLocation: true, guestDeleteToken: nil, driveSessionId: nil,
            ownerScopeId: "guest")
        try await store.upsert(pending)
        let reloaded = try await store.loadAllValidated()
        XCTAssertEqual(reloaded.map(\.id), [pending.id], "Une ligne illisible ne bloque plus les autres mesures")
        let copies = quarantine.files()
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(copies.first)), brokenPayload,
            "La ligne illisible est conservée telle quelle avant d'être retirée")
    }

    func testUnreadableJSONEntryIsQuarantinedAndOthersStayReadable() async throws {
        let cache = DiskCache(folderName: "SpeedtestV6Lossy-\(UUID().uuidString)", evicts: false)
        let quarantineDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpeedtestV6Quarantine-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: quarantineDirectory) }
        let quarantine = SpeedtestPendingQuarantine(directory: quarantineDirectory)
        let result = SpeedtestRunResult(label: "valid", downloadMbps: 10,
            downloadAverageMbps: 10, downloadMaxMbps: 10, durationSeconds: 10,
            connectionType: .wifi, ownerScopeId: "guest")
        let valid = PendingSpeedtestSave(id: result.id.uuidString, result: result,
            streams: 1, deviceModel: "QA", createdAt: Date(), isVisibleOnMap: false,
            shareExactLocation: false, guestDeleteToken: nil, driveSessionId: nil,
            ownerScopeId: "guest")
        let validJSON = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder.signalQuest.encode(valid))
        let broken = JSONValue.object(["id": .string("broken"), "streams": .string("not a number")])
        try await cache.write([validJSON, broken], for: "pending")
        let store = DiskCacheSpeedtestPendingStore(cache: cache, key: "pending", quarantine: quarantine)

        let readable = try await store.loadAllValidated()
        XCTAssertEqual(readable.map(\.id), [valid.id], "L'entrée valide reste lisible malgré sa voisine abîmée")
        XCTAssertTrue(quarantine.files().isEmpty, "Une lecture ne modifie rien")

        try await store.removeValidated(id: valid.id)
        let remaining = try await store.loadAllValidated()
        XCTAssertTrue(remaining.isEmpty)
        let copies = quarantine.files()
        XCTAssertEqual(copies.count, 1)
        let copied = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: XCTUnwrap(copies.first)))
        XCTAssertEqual(copied, broken, "L'entrée illisible est copiée avant de quitter la file")
        await cache.remove("pending")
    }

    func testDefinitiveRejectionOrExpiryAbandonsPendingSave() {
        let result = SpeedtestRunResult(label: "old", downloadMbps: 10,
            downloadAverageMbps: 10, downloadMaxMbps: 10, durationSeconds: 10,
            connectionType: .wifi, ownerScopeId: "guest")
        let now = Date()
        func save(ageDays: Double) -> PendingSpeedtestSave {
            PendingSpeedtestSave(id: UUID().uuidString, result: result, streams: 1, deviceModel: "QA",
                createdAt: now.addingTimeInterval(-ageDays * 86_400), isVisibleOnMap: false,
                shareExactLocation: false, guestDeleteToken: nil, driveSessionId: nil, ownerScopeId: "guest")
        }
        func http(_ status: Int) -> APIError {
            .http(status: status, code: nil, message: "", requestId: nil, retryAfter: nil)
        }
        let fresh = save(ageDays: 1)
        let expired = save(ageDays: 31)
        for status in [400, 409, 413, 422] {
            XCTAssertTrue(SpeedtestService.shouldAbandonPending(fresh, after: http(status), now: now), "\(status)")
        }
        for status in [401, 404, 429, 500, 503] {
            XCTAssertFalse(SpeedtestService.shouldAbandonPending(fresh, after: http(status), now: now), "\(status)")
        }
        XCTAssertTrue(SpeedtestService.shouldAbandonPending(expired, after: http(503), now: now))
        XCTAssertTrue(SpeedtestService.shouldAbandonPending(expired, after: http(404), now: now))
        XCTAssertFalse(SpeedtestService.shouldAbandonPending(expired, after: http(401), now: now))
        XCTAssertFalse(SpeedtestService.shouldAbandonPending(expired, after: http(429), now: now))
        XCTAssertFalse(SpeedtestService.shouldAbandonPending(expired, after: URLError(.notConnectedToInternet), now: now),
            "Hors ligne, une vieille mesure attend encore le réseau")
        XCTAssertFalse(SpeedtestService.shouldAbandonPending(expired, after: CancellationError(), now: now))
    }

    func testRateLimitKeepsPendingSaveAndDefersReplayAcrossServiceRecreation() async throws {
        let previousUser = LocalAccountScope.currentUserId
        LocalAccountScope.deactivate()
        defer {
            MockURLProtocol.requestHandler = nil
            if let previousUser { LocalAccountScope.activate(userId: previousUser) }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let cache = DiskCache(folderName: "SpeedtestV6RetryAfter-\(UUID().uuidString)", evicts: false)
        let store = DiskCacheSpeedtestPendingStore(cache: cache, key: "pending")
        let api = APIClient(config: .test, credentials: CredentialStore(tokenStore: InMemoryTokenStore()),
            session: URLSession(configuration: config))
        func service() -> SpeedtestService {
            SpeedtestService(api: api, historyCache: cache, pendingCache: cache,
                guestReceiptStore: GuestSpeedtestReceiptStore(store: InMemoryTokenStore()),
                pendingStore: store, vpnIsActive: { false })
        }
        var requests = 0
        MockURLProtocol.requestHandler = { request in
            requests += 1
            let rejected = requests == 1
            let response = HTTPURLResponse(url: request.url!, statusCode: rejected ? 429 : 201,
                httpVersion: nil, headerFields: rejected ? ["Retry-After": "1"] : nil)!
            return (response, Data((rejected ? "{}" : #"{"success":true,"id":"retry-server-id"}"#).utf8))
        }
        let result = SpeedtestRunResult(label: "queued", downloadMbps: 10,
            downloadAverageMbps: 10, downloadMaxMbps: 10, durationSeconds: 10,
            connectionType: .wifi, ownerScopeId: "guest")
        do { try await service().save(result); XCTFail("429 accepted as a save") } catch { }
        XCTAssertEqual(requests, 1)
        let queued = await store.loadAll()
        XCTAssertEqual(queued.map(\.id), [result.id.uuidString])
        let retryKey = SpeedtestService.retryAfterKey(for: "guest")
        let notBefore = try await cache.read(Date.self, for: retryKey)
        XCTAssertNotNil(notBefore)
        do { try await service().retryPendingSavesReporting(); XCTFail("Retry-After ignored") } catch { }
        XCTAssertEqual(requests, 1, "Relancer l'app ne doit pas harceler un serveur en 429")
        try await Task.sleep(for: .milliseconds(1_100))
        let reopened = service()
        try await reopened.retryPendingSavesReporting()
        XCTAssertEqual(requests, 2)
        let remaining = await store.loadAll()
        XCTAssertTrue(remaining.isEmpty)
        let savedID = await reopened.serverId(forClientId: result.id)
        XCTAssertEqual(savedID, "retry-server-id")
        await cache.remove("pending")
        await cache.remove(retryKey)
    }

    func testMigrationFailureKeepsJSONAndRollsBackThenRetries() async throws {
        guard #available(iOS 17, *) else { throw XCTSkip("SwiftData requires iOS 17") }
        enum Injected: Error { case diskFull }
        let cache = DiskCache(folderName: "SpeedtestV6Migration-\(UUID().uuidString)", evicts: false)
        let key = "legacy"
        let timestamp = Date(timeIntervalSince1970: 1_780_000_000)
        let result = SpeedtestRunResult(label: "legacy", downloadMbps: 100, downloadAverageMbps: 100,
            downloadMaxMbps: 100, durationSeconds: 10, connectionType: .wifi, createdAt: timestamp)
        let pending = PendingSpeedtestSave(id: result.id.uuidString, result: result, streams: 1,
            deviceModel: "test", createdAt: timestamp, isVisibleOnMap: false, shareExactLocation: false,
            guestDeleteToken: nil, driveSessionId: nil, ownerScopeId: nil)
        try await cache.write([pending], for: key)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SpeedtestV6Migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("pending.store")
        let failing = try XCTUnwrap(SwiftDataSpeedtestPendingStore(storeURL: url, legacyCache: cache, legacyKey: key,
            beforeMigrationSave: { throw Injected.diskFull }))
        let failed = await failing.loadAll()
        XCTAssertTrue(failed.isEmpty, "Rolled-back rows cannot appear durable")
        do {
            _ = try await failing.loadAllValidated()
            XCTFail("Failed migration appeared as an empty queue")
        } catch SpeedtestPendingStoreError.migrationIncomplete { }
        let source = try await cache.read([PendingSpeedtestSave].self, for: key)
        XCTAssertEqual(source, [pending], "Failed migration must preserve its recoverable source")
        let recovering = try XCTUnwrap(SwiftDataSpeedtestPendingStore(storeURL: url, legacyCache: cache, legacyKey: key))
        let recovered = await recovering.loadAll()
        XCTAssertEqual(recovered, [pending])
        let removed = try await cache.read([PendingSpeedtestSave].self, for: key)
        XCTAssertNil(removed)
        let repeated = await recovering.loadAll()
        XCTAssertEqual(repeated.count, 1)
        XCTAssertNil(repeated.first?.ownerScopeId)
    }

    private func testToken(user: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: ["userId": user, "exp": Int(Date().timeIntervalSince1970) + 3600])
        let payload = data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "header.\(payload).signature"
    }

    func testOwnerTokenMismatchNeverReachesPostAndPrivateDetailsUseCapturedOwner() async throws {
        let previousUser = LocalAccountScope.currentUserId
        LocalAccountScope.activate(userId: "v6-owner-a")
        defer {
            MockURLProtocol.requestHandler = nil
            if let previousUser { LocalAccountScope.activate(userId: previousUser) } else { LocalAccountScope.deactivate() }
        }
        let tokenA = try testToken(user: "v6-owner-a")
        let tokenB = try testToken(user: "v6-owner-b")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken(tokenB) // Login installed B's token before activate(B).
        let cache = DiskCache(folderName: "SpeedtestV6Owner-\(UUID().uuidString)", evicts: false)
        let store = DiskCacheSpeedtestPendingStore(cache: cache, key: "pending")
        let service = SpeedtestService(api: APIClient(config: .test, credentials: credentials, session: URLSession(configuration: config)),
            historyCache: cache, pendingCache: cache, guestReceiptStore: GuestSpeedtestReceiptStore(store: InMemoryTokenStore()), pendingStore: store)
        let result = SpeedtestRunResult(label: "owner-a", downloadMbps: 100, downloadAverageMbps: 100,
            downloadMaxMbps: 100, durationSeconds: 10, connectionType: .wifi, ownerScopeId: "user:v6-owner-a")
        MockURLProtocol.requestHandler = { _ in
            XCTFail("Mismatched token must not reach the transport")
            throw APIError.missingAuthToken
        }
        do { try await service.save(result); XCTFail("Mismatched token accepted") } catch { }
        let pending = await store.loadAll()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.ownerScopeId, "user:v6-owner-a")
        try credentials.setAccessToken(tokenA)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "auth_token=\(tokenA)")
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data("{\"id\":\"private-test\",\"isVisibleOnMap\":false}".utf8))
        }
        let detail = try await service.details(id: "private-test")
        XCTAssertEqual(detail.id, "private-test")
        MockURLProtocol.requestHandler = { request in
            try credentials.setAccessToken(tokenB)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data("{\"id\":\"private-test\"}".utf8))
        }
        do { _ = try await service.details(id: "private-test"); XCTFail("Response survived token owner change") } catch { }
    }
}


extension SpeedtestV6ContractTests {
    func testUploadWarmupIsNotDisplayedAndUsefulWindowStartsWithoutWarmupBytes() {
        let sampler = SpeedtestPhaseLiveSampler(showsWarmupRate: false)
        let trafficBefore = SpeedtestDataMeter.shared.bytes
        for tick in 1...20 {
            XCTAssertEqual(sampler.observeWarmup(totalBytes: tick * 5_943_750, elapsedMs: Double(tick) * 150), 0)
        }
        // 317 Mbps of local warmup writes must not pollute the first useful 62 Mbps.
        XCTAssertEqual(sampler.observeUseful(totalBytes: 1_162_500, elapsedMs: 150), 62, accuracy: 0.001)
        XCTAssertEqual(sampler.observeUseful(totalBytes: 7_750_000, elapsedMs: 1000), 62, accuracy: 0.001)
        XCTAssertEqual(SpeedtestDataMeter.shared.bytes - trafficBefore, 118_875_000 + 7_750_000)
    }

    func testDownloadWarmupCanDisplayRateButNeverEntersUsefulWindow() {
        let sampler = SpeedtestPhaseLiveSampler(showsWarmupRate: true)
        XCTAssertEqual(sampler.observeWarmup(totalBytes: 39_625_000, elapsedMs: 1000), 317, accuracy: 0.001)
        XCTAssertEqual(sampler.observeUseful(totalBytes: 1_162_500, elapsedMs: 150), 62, accuracy: 0.001)
        sampler.reset()
        XCTAssertEqual(sampler.observeWarmup(totalBytes: 125_000_000, elapsedMs: 1000), 1000, accuracy: 0.001)
        XCTAssertEqual(sampler.observeUseful(totalBytes: 468_750, elapsedMs: 150), 25, accuracy: 0.001)
    }

    func testUsefulLiveRemainsRecentThroughputAfterWarmup() {
        let sampler = SpeedtestPhaseLiveSampler(showsWarmupRate: false, smoothing: 1)
        _ = sampler.observeWarmup(totalBytes: 100_000_000, elapsedMs: 1000)
        _ = sampler.observeUseful(totalBytes: 7_750_000, elapsedMs: 1000)
        // The second useful second is 100 Mbps, though the cumulative mean is 81.
        XCTAssertEqual(sampler.observeUseful(totalBytes: 20_250_000, elapsedMs: 2000), 100, accuracy: 0.001)
        XCTAssertEqual(sampler.observeUseful(totalBytes: 20_250_000, elapsedMs: 3000), 0, accuracy: 0.001)
    }
}


extension SpeedtestV6ContractTests {
    @MainActor
    func testReceivedTCPAcknowledgedTraceDecodesAndHasFrenchEnglishLabels() throws {
        let json = #"""
        {"id":"remote-ack-test","methodologyVersion":6,"uploadMeasurementSource":"tcp-acknowledged","measurementTrace":{
          "schemaVersion":1,"methodologyVersion":6,"runId":"remote-ack-run","abandonedAttempts":[],
          "phases":[{"phase":"upload","attemptId":"upload-1","startOffsetMs":0,
            "warmupEndOffsetMs":0,"measurementEndOffsetMs":1000,"totalEndOffsetMs":1000,
            "measuredBytes":131072,"totalTransferredBytes":131072,"byteSource":"client-written",
            "sampleByteSource":"tcp-acknowledged","liveWindowMs":1000,"peakWindowMs":1000,
            "samples":[{"startMs":0,"endMs":1000,"bytes":102400}],
            "finalMeasurement":{"bytes":102400,"durationMs":1000,"source":"tcp-acknowledged",
              "averageMbps":0.8192,"maxMbps":null,"peakWindowMs":1000,"samples":[]}}]}}
        """#
        let detail = try JSONDecoder().decode(SpeedtestDetail.self, from: Data(json.utf8))
        let phase = try XCTUnwrap(detail.measurementTrace?.phases.first)
        XCTAssertEqual(detail.uploadMeasurementSource, "tcp-acknowledged")
        XCTAssertEqual(phase.byteSource, "client-written")
        XCTAssertEqual(phase.finalMeasurement?.source, "tcp-acknowledged")
        XCTAssertEqual(SpeedtestDetailContent.resultByteSource(phase, fallback: "client-written"), "tcp-acknowledged")
        XCTAssertEqual(SpeedtestDetailContent.maxByteSource(phase), "tcp-acknowledged")
        var serverReceipt = phase
        serverReceipt.finalMeasurement = .init(bytes: 102400, durationMs: 1000, source: "server-received",
            averageMbps: 0.8192, maxMbps: nil, peakWindowMs: 1000, samples: [])
        XCTAssertEqual(SpeedtestDetailContent.resultByteSource(serverReceipt, fallback: nil), "server-received")
        XCTAssertEqual(SpeedtestDetailContent.maxByteSource(serverReceipt), "tcp-acknowledged")
        XCTAssertEqual(phase.sampleByteSource, "tcp-acknowledged")
        XCTAssertEqual(phase.measuredBytes, 131072)
        for (language, expected) in [("fr", "Acquittés TCP (en-têtes inclus)"), ("en", "TCP acknowledged (headers included)")] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            XCTAssertEqual(SpeedtestDetailContent.byteSourceLabel(try XCTUnwrap(phase.finalMeasurement?.source), bundle: bundle), expected)
        }
    }
}


extension SpeedtestV6ContractTests {
    private func receivedTCPPhase(finalSource: String, finalMax: Double?) -> SpeedtestPhaseTrace {
        SpeedtestPhaseTrace(phase: "upload", attemptId: "received-upload", startOffsetMs: 0,
            warmupEndOffsetMs: 0, measurementEndOffsetMs: 3000, totalEndOffsetMs: 3000,
            measuredBytes: 37_500_000, totalTransferredBytes: 37_500_000, byteSource: "client-written",
            sampleByteSource: "tcp-acknowledged", liveWindowMs: 1000, peakWindowMs: 1000,
            samples: [.init(startMs: 0, endMs: 3000, bytes: 37_500_000)],
            finalMeasurement: .init(bytes: 37_500_000, durationMs: 3000, source: finalSource,
                averageMbps: 100, maxMbps: finalMax, peakWindowMs: 1000, samples: []))
    }

    private func localizationBundle(_ language: String) throws -> Bundle {
        let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try XCTUnwrap(Bundle(path: path))
    }

    @MainActor
    func testVPSCurveTCPAndConfirmedServerMaxHaveSeparateLabels() throws {
        var phase = receivedTCPPhase(finalSource: "server-received", finalMax: 80)
        phase.finalMeasurement = .init(bytes: 37_500_000, durationMs: 10000, source: "server-received",
            averageMbps: 30, maxMbps: 80, peakWindowMs: 3000, samples: [])
        XCTAssertEqual(SpeedtestDetailContent.maxWindowMs(phase), 3000)
        XCTAssertEqual(SpeedtestDetailContent.throughputSourceLabels(phase, bundle: try localizationBundle("fr")),
            ["Courbe : Acquittés TCP (en-têtes inclus)", "MAX : Reçus côté serveur"])
        XCTAssertEqual(SpeedtestDetailContent.throughputSourceLabels(phase, bundle: try localizationBundle("en")),
            ["Curve: TCP acknowledged (headers included)", "MAX: Received by the server"])
    }

    @MainActor
    func testIPerfCurveTCPAndFallbackMaxTCPHaveOneLabel() throws {
        let phase = receivedTCPPhase(finalSource: "server-received", finalMax: nil)
        XCTAssertEqual(SpeedtestDetailContent.maxWindowMs(phase), phase.peakWindowMs)
        XCTAssertEqual(SpeedtestDetailContent.throughputSourceLabels(phase, bundle: try localizationBundle("fr")),
            ["Courbe et MAX : Acquittés TCP (en-têtes inclus)"])
        XCTAssertEqual(SpeedtestDetailContent.throughputSourceLabels(phase, bundle: try localizationBundle("en")),
            ["Curve and MAX: TCP acknowledged (headers included)"])
    }

    @MainActor
    func testCloudflareTCPFinalAndTCPMaxHaveOneLabel() throws {
        let phase = receivedTCPPhase(finalSource: "tcp-acknowledged", finalMax: 100)
        XCTAssertEqual(SpeedtestDetailContent.resultByteSource(phase, fallback: "client-written"), "tcp-acknowledged")
        XCTAssertEqual(SpeedtestDetailContent.throughputSourceLabels(phase, bundle: try localizationBundle("fr")),
            ["Courbe et MAX : Acquittés TCP (en-têtes inclus)"])
        XCTAssertEqual(SpeedtestDetailContent.throughputSourceLabels(phase, bundle: try localizationBundle("en")),
            ["Curve and MAX: TCP acknowledged (headers included)"])
    }
}


extension SpeedtestV6ContractTests {
    @MainActor
    func testOffsetSampleBoundsDriveCurvesWithoutChangingFinalReceipt() throws {
        let json = #"""
        {"phase":"upload","attemptId":"offset-samples","startOffsetMs":0,
         "warmupEndOffsetMs":1000,"measurementEndOffsetMs":13000,"totalEndOffsetMs":14000,
         "sampleStartOffsetMs":1500,"sampleEndOffsetMs":11500,
         "measuredBytes":150000000,"totalTransferredBytes":160000000,
         "byteSource":"client-written","sampleByteSource":"tcp-acknowledged",
         "liveWindowMs":1000,"peakWindowMs":3000,
         "samples":[{"startMs":1500,"endMs":2500,"bytes":12500000},
                    {"startMs":2500,"endMs":11500,"bytes":112500000}],
         "finalMeasurement":{"bytes":100000000,"durationMs":8000,"source":"server-received",
             "averageMbps":100,"maxMbps":null,"peakWindowMs":2400,"samples":[]}}
        """#
        let phase = try JSONDecoder().decode(SpeedtestPhaseTrace.self, from: Data(json.utf8))
        XCTAssertEqual(phase.sampleStartOffsetMs, 1500)
        XCTAssertEqual(phase.sampleEndOffsetMs, 11500)
        XCTAssertEqual(phase.usefulDurationMs, 12000)
        XCTAssertEqual(phase.sampleDurationMs, 10000)
        XCTAssertEqual(phase.finalMeasurement?.durationMs, 8000)
        XCTAssertEqual(phase.finalMeasurement?.source, "server-received")
        XCTAssertEqual(SpeedtestDetailContent.maxWindowMs(phase), 3000)
        for point in phase.averageSeries { XCTAssertEqual(point.mbps, 100, accuracy: 0.001) }
        for point in phase.recentSeries { XCTAssertEqual(point.mbps, 100, accuracy: 0.001) }
        let trace = SpeedtestMeasurementTrace(runId: "received-offset-run", phases: [phase], abandonedAttempts: [])
        let result = SpeedtestRunResult(label: "received", downloadMbps: 100, downloadAverageMbps: 100,
            downloadMaxMbps: 100, uploadAverageMbps: 100, uploadMaxMbps: 100, durationSeconds: 14,
            connectionType: .wifi, measurementTrace: trace, methodologyVersion: 6)
        let graph = try XCTUnwrap(SQShareCardBuilder.model(for: result, theme: .light).uploadGraph)
        XCTAssertEqual(graph.durationSeconds, 10)
        XCTAssertEqual(try XCTUnwrap(graph.normalizedTimes?.first), 0, accuracy: 0.00001)
        XCTAssertEqual(try XCTUnwrap(graph.normalizedTimes?.last), 1, accuracy: 0.00001)
    }

    func testLegacyBoundsFallbackAndLocalIOSTraceDoesNotEmitSampleBounds() throws {
        let recorder = SpeedtestTraceRecorder()
        recorder.retain(phase: "upload", id: "local-ios", start: recorder.origin, baseline: recorder.origin + 1,
            end: recorder.origin + 4, measuredBytes: 37_500_000, totalBytes: 40_000_000,
            source: "client-written", samples: [.init(startMs: 0, endMs: 1000, bytes: 12_500_000),
                .init(startMs: 1000, endMs: 3000, bytes: 25_000_000)])
        let encoded = try JSONEncoder().encode(try XCTUnwrap(recorder.snapshot()))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let rawPhase = try XCTUnwrap((object["phases"] as? [[String: Any]])?.first)
        XCTAssertNil(rawPhase["sampleStartOffsetMs"])
        XCTAssertNil(rawPhase["sampleEndOffsetMs"])
        let decoded = try JSONDecoder().decode(SpeedtestMeasurementTrace.self, from: encoded)
        let phase = try XCTUnwrap(decoded.phases.first)
        XCTAssertNil(phase.sampleStartOffsetMs)
        XCTAssertNil(phase.sampleEndOffsetMs)
        XCTAssertEqual(phase.sampleStartMs, phase.warmupEndOffsetMs)
        XCTAssertEqual(phase.sampleEndMs, phase.measurementEndOffsetMs)
        XCTAssertEqual(phase.sampleDurationMs, phase.usefulDurationMs)
        XCTAssertEqual(phase.sampleDurationMs, 3000)
        XCTAssertEqual(try XCTUnwrap(phase.averageSeries.last).mbps, 100, accuracy: 0.001)
    }
}

/// QA-063 : médiane de débit et courbe du détail, découpées comme Android (cas repris de
/// SpeedtestResultPresentationTest, ad325893e et sa suite : reçu serveur, chevauchement).
extension SpeedtestV6ContractTests {
    @MainActor
    func testThroughputMedianAndCurveSegmentsFollowTheAndroidRule() throws {
        func interval(_ start: Int64, _ end: Int64, _ bytes: Int64) -> SpeedtestMeasurementInterval {
            .init(startMs: start, endMs: end, bytes: bytes)
        }
        func intervals(_ times: Int64...) -> [SpeedtestMeasurementInterval] {
            zip(times, times.dropFirst()).map { interval($0, $1, ($1 - $0) * 1000) }
        }
        func phase(_ samples: [SpeedtestMeasurementInterval], receipt: SpeedtestFinalMeasurement? = nil) -> SpeedtestPhaseTrace {
            let bytes = samples.reduce(Int64(0)) { $0 + $1.bytes }
            return SpeedtestPhaseTrace(phase: "download", attemptId: "attempt", startOffsetMs: 0, warmupEndOffsetMs: 0,
                measurementEndOffsetMs: samples.last?.endMs ?? 4000, totalEndOffsetMs: samples.last?.endMs ?? 4000,
                measuredBytes: bytes, totalTransferredBytes: bytes, byteSource: "client-received",
                sampleByteSource: "client-received", liveWindowMs: 1000, peakWindowMs: 1000,
                samples: samples, finalMeasurement: receipt)
        }
        func receipt(_ samples: [SpeedtestMeasurementInterval]) -> SpeedtestFinalMeasurement {
            SpeedtestFinalMeasurement(bytes: 10_000_000, durationMs: 4000, source: "server-received",
                averageMbps: 20, maxMbps: nil, peakWindowMs: 1200, samples: samples)
        }

        // La médiane des secondes de la courbe, distincte de la moyenne (octets ÷ durée utile).
        let curve = phase([interval(0, 1000, 1_000_000), interval(1000, 2000, 2_000_000),
                           interval(2000, 3000, 3_000_000), interval(3000, 4000, 10_000_000)])
        XCTAssertEqual(curve.curveSegments.map { $0.map(\.mbps) }, [[8, 16, 24, 80]])
        XCTAssertEqual(try XCTUnwrap(curve.throughputMedianMbps), 20, accuracy: 1e-9)
        // Une trace iOS est contiguë : la courbe découpée reste `recentSeries`, en un segment.
        XCTAssertEqual(curve.curveSegments, [curve.recentSeries])
        XCTAssertEqual(SpeedtestDetailContent.segmentStarts(curve.curveSegments), [])

        // Les trous d'Android : deux segments de deux fenêtres à 8 Mb/s.
        let androidGaps = phase(intervals(0, 1000, 2000) + intervals(4000, 5000, 6000))
        XCTAssertEqual(try XCTUnwrap(androidGaps.throughputMedianMbps), 8, accuracy: 1e-9)
        // Un trou qui ne tombe pas sur une seconde : aucune fenêtre ne le traverse. Sans la
        // coupure, la fenêtre 2000→3000 compterait le trou pour zéro (16 Mb/s, médiane 16).
        let gap = phase(intervals(0, 1000, 2000)
            + [interval(2500, 3000, 2_000_000), interval(3000, 3500, 2_000_000), interval(3500, 4000, 2_000_000)])
        XCTAssertEqual(gap.curveSegments.map { $0.map(\.elapsedMs) }, [[1000, 2000], [3500, 4000]])
        XCTAssertEqual(gap.curveSegments.map { $0.map(\.mbps) }, [[8, 8], [32, 32]])
        XCTAssertEqual(try XCTUnwrap(gap.throughputMedianMbps), 20, accuracy: 1e-9)
        // Le graphique coupe la courbe au même endroit.
        XCTAssertEqual(SpeedtestDetailContent.segmentStarts(gap.curveSegments), [2])
        XCTAssertEqual(SpeedtestShareGraph.pieces(count: 4, starts: [2]), [0..<2, 2..<4])
        XCTAssertEqual(SpeedtestShareGraph.pieces(count: 4, starts: []), [0..<4])
        XCTAssertEqual(SpeedtestShareGraph.pieces(count: 0, starts: []), [0..<0])

        // Une seule fenêtre ne fait pas de courbe, donc pas de médiane.
        XCTAssertNil(phase(intervals(0, 1000)).throughputMedianMbps)

        // Un reçu serveur qui a ses intervalles l'emporte, sur son axe : 20, la courbe du
        // téléphone restant à 8.
        let served = [interval(0, 1000, 2_000_000), interval(1000, 2000, 2_000_000),
                      interval(2000, 3000, 3_000_000), interval(3000, 4000, 3_000_000)]
        let phone = phase(intervals(0, 1000, 2000, 3000, 4000), receipt: receipt(served))
        XCTAssertEqual(phone.curveSegments.map { $0.map(\.mbps) }, [[8, 8, 8, 8]])
        XCTAssertEqual(try XCTUnwrap(phone.throughputMedianMbps), 20, accuracy: 1e-9)
        // Les mêmes règles sur le reçu : un intervalle hors du reçu et un chevauchement sont écartés.
        let noisy = phase(intervals(0, 1000, 2000, 3000, 4000),
                          receipt: receipt(served + [interval(3500, 4500, 9_000_000), interval(2500, 3200, 9_000_000)]))
        XCTAssertEqual(try XCTUnwrap(noisy.throughputMedianMbps), 20, accuracy: 1e-9)
        // Un reçu sans intervalles laisse la médiane à la courbe.
        let bare = phase(intervals(0, 1000, 2000, 3000, 4000), receipt: receipt([]))
        XCTAssertEqual(try XCTUnwrap(bare.throughputMedianMbps), 8, accuracy: 1e-9)

        // La dernière phase de chaque nom, comme Android et le site.
        let trace = SpeedtestMeasurementTrace(runId: "run", phases: [phase(intervals(0, 1000, 2000)), curve], abandonedAttempts: [])
        XCTAssertEqual(SpeedtestDetailContent.phaseTrace(trace, "download"), curve)
        XCTAssertNil(SpeedtestDetailContent.phaseTrace(trace, "upload"))
        XCTAssertNil(SpeedtestDetailContent.phaseTrace(nil, "download"))
    }
}
