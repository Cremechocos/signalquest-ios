import XCTest
@testable import SignalQuest

@MainActor
final class SpeedtestPublicationDefaultsTests: XCTestCase {
    private struct Fixture {
        let service: SpeedtestService
        let store: DiskCacheSpeedtestPendingStore
        let cache: DiskCache
        let credentials: CredentialStore
        let session: URLSession
        let recorder: PublicationRequestRecorder

        func recreatedService() -> SpeedtestService {
            SpeedtestService(api: APIClient(config: .test, credentials: credentials, session: session),
                historyCache: cache, pendingCache: cache,
                guestReceiptStore: GuestSpeedtestReceiptStore(store: InMemoryTokenStore()), pendingStore: store, vpnIsActive: { false })
        }
    }

    private func fixture(user: String? = nil, vpn: Bool = false) throws -> Fixture {
        let previous = LocalAccountScope.currentUserId
        if let user { LocalAccountScope.activate(userId: user) } else { LocalAccountScope.deactivate() }
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        if let user { try credentials.setAccessToken(token(user: user)) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)
        let cache = DiskCache(folderName: "PublicationDefaults-\(UUID())", evicts: false)
        let store = DiskCacheSpeedtestPendingStore(cache: cache, key: "pending")
        let recorder = PublicationRequestRecorder()
        MockURLProtocol.requestHandler = recorder.respond
        let service = SpeedtestService(api: APIClient(config: .test, credentials: credentials, session: session),
            historyCache: cache, pendingCache: cache,
            guestReceiptStore: GuestSpeedtestReceiptStore(store: InMemoryTokenStore()), pendingStore: store, vpnIsActive: { vpn })
        addTeardownBlock {
            session.invalidateAndCancel()
            MockURLProtocol.requestHandler = nil
            if let previous { LocalAccountScope.activate(userId: previous) } else { LocalAccountScope.deactivate() }
            await cache.removeAll(withPrefix: "")
        }
        return Fixture(service: service, store: store, cache: cache, credentials: credentials,
                       session: session, recorder: recorder)
    }

    private func token(user: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: ["userId": user, "exp": Int(Date().timeIntervalSince1970) + 3600])
        let body = data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "header.\(body).signature"
    }

    private func result(coordinate: Coordinates? = Coordinates(latitude: 45.1876543, longitude: 5.7245678)) -> SpeedtestRunResult {
        SpeedtestRunResult(label: "Synthetic publication", downloadMbps: 100, downloadAverageMbps: 100,
            downloadMaxMbps: 110, durationSeconds: 10, connectionType: .cellular,
            coordinate: coordinate, methodologyVersion: 6, ownerScopeId: LocalAccountScope.currentOwnerScopeId)
    }

    private func requireQueuedFailure(_ operation: () async throws -> Void) async {
        do { try await operation(); XCTFail("The controlled HTTP failure must leave the save queued") }
        catch { guard case APIError.http(status: 500, _, _, _, _) = error else { return XCTFail("Unexpected error: \(error)") } }
    }

    func testNextSaveConfirmsEarlierBurstFailureOnlyAfterServerAcknowledgement() async throws {
        let f = try fixture()
        let first = result()
        await requireQueuedFailure { try await f.service.save(first) }
        let queued = await SpeedtestView.pendingSaves(in: f.service, failedID: first.id)
        XCTAssertEqual(queued.ids, [first.id])
        XCTAssertNil(queued.confirmedID)

        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!,
             Data(#"{"success":true,"id":"accepted"}"#.utf8))
        }
        try await f.service.save(result())
        let replayed = await SpeedtestView.pendingSaves(in: f.service, failedID: first.id)
        XCTAssertTrue(replayed.ids.isEmpty)
        XCTAssertEqual(replayed.confirmedID, first.id)
        let unrelated = await SpeedtestView.pendingSaves(in: f.service, failedID: UUID())
        XCTAssertNil(unrelated.confirmedID)
    }

    func testRankingAfterRetryBelongsOnlyToTheVisibleSingleResult() async throws {
        let f = try fixture(user: "ranking-retry")
        let value = result()
        await requireQueuedFailure { try await f.service.save(value) }
        XCTAssertNil(SpeedtestView.takeRanking(for: value.id, singleResultID: value.id))
        MockURLProtocol.requestHandler = { request in
            let body = #"{"success":true,"id":"accepted","leaderboard":{"period":"week","download":{"rankAfter":7,"rankedValue":100}}}"#
            return (HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!,
                    Data(body.utf8))
        }
        try await f.service.retryPendingSavesReporting()
        let snapshot = await SpeedtestView.pendingSaves(in: f.service, failedID: value.id)
        let saved = try XCTUnwrap(snapshot.confirmedID)
        let receipt = try XCTUnwrap(SpeedtestView.takeRanking(for: saved, singleResultID: value.id))
        XCTAssertEqual(receipt.download?.rankAfter, 7)
        XCTAssertNil(SpeedtestView.takeRanking(for: saved, singleResultID: value.id))

        for selectedID: UUID? in [nil, UUID()] {
            SpeedtestLeaderboardReceiptStore.put(receipt, forClientId: saved.uuidString)
            XCTAssertNil(SpeedtestView.takeRanking(for: saved, singleResultID: selectedID))
            XCTAssertNil(SpeedtestLeaderboardReceiptStore.take(forClientId: saved.uuidString))
        }
    }

    func testRejectedRetryDoesNotAnnounceASuccessWhenTheQueueEmpties() async throws {
        let f = try fixture()
        let value = result()
        await requireQueuedFailure { try await f.service.save(value) }
        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 422, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
        }
        try await f.service.retryPendingSavesReporting()
        let snapshot = await SpeedtestView.pendingSaves(in: f.service, failedID: value.id)
        XCTAssertTrue(snapshot.ids.isEmpty)
        XCTAssertNil(snapshot.confirmedID)
    }

    func testNetworkChangeStopsMeasurementsButKeepsSingleSaveAlive() {
        for phase in [SpeedtestPhase.ping, .download, .upload] {
            XCTAssertTrue(SpeedtestView.shouldAbortForNetworkChange(from: .wifi, to: .cellular,
                                                                    phase: phase, inBurst: false))
        }
        for phase in [SpeedtestPhase.saving, .finished] {
            XCTAssertFalse(SpeedtestView.shouldAbortForNetworkChange(from: .wifi, to: .cellular,
                                                                     phase: phase, inBurst: false))
            XCTAssertTrue(SpeedtestView.shouldAbortForNetworkChange(from: .cellular, to: .wifi,
                                                                    phase: phase, inBurst: true))
        }
    }

    func testNewGuestSaveRequestsPublicationAndExactCoordinatesByDefault() async throws {
        let f = try fixture()
        let value = result()
        await requireQueuedFailure { try await f.service.save(value) }
        let pending = await f.store.loadAll()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.isVisibleOnMap, true)
        XCTAssertEqual(pending.first?.shareExactLocation, true)
        XCTAssertEqual(pending.first?.ownerScopeId, "guest")
        let body = try f.recorder.lastBody()
        XCTAssertEqual(body["isVisibleOnMap"] as? Bool, true)
        XCTAssertEqual(body["shareExactLocation"] as? Bool, true)
        let point = try XCTUnwrap(body["coordinates"] as? [String: Double])
        XCTAssertEqual(point["latitude"], value.coordinate?.latitude)
        XCTAssertEqual(point["longitude"], value.coordinate?.longitude)
    }

    func testNewAccountSaveWithStreamsRequestsPublicationByDefault() async throws {
        let f = try fixture(user: "publication-owner-a")
        await requireQueuedFailure { try await f.service.save(result(), streams: 7) }
        let body = try f.recorder.lastBody()
        XCTAssertEqual(body["isVisibleOnMap"] as? Bool, true)
        XCTAssertEqual(body["shareExactLocation"] as? Bool, true)
        XCTAssertEqual(body["streams"] as? Int, 7)
        let pending = await f.store.loadAll()
        XCTAssertEqual(pending.first?.ownerScopeId, "user:publication-owner-a")
    }

    func testLegacyPrivateQueueKeepsItsChoiceAfterServiceRecreation() async throws {
        let f = try fixture()
        for oldChoice: Bool? in [nil, false] {
            let value = result()
            let pending = PendingSpeedtestSave(id: value.id.uuidString, result: value, streams: 4,
                deviceModel: "Synthetic", createdAt: Date(), isVisibleOnMap: oldChoice,
                shareExactLocation: oldChoice, guestDeleteToken: nil, driveSessionId: nil, ownerScopeId: "guest")
            try await f.store.upsert(pending)
            let baseline = await f.store.loadAll().first { $0.id == pending.id }
            let recreated = f.recreatedService()
            await requireQueuedFailure { try await recreated.save(value, streams: 8) }
            let body = try f.recorder.lastBody()
            XCTAssertEqual(body["isVisibleOnMap"] as? Bool, false)
            XCTAssertEqual(body["shareExactLocation"] as? Bool, false)
            XCTAssertEqual(body["streams"] as? Int, 4, "A retry must preserve the recorded measurement settings")
            let retained = await f.store.loadAll().first { $0.id == pending.id }
            XCTAssertEqual(retained, baseline)
        }
    }

    func testExplicitPrivateSaveDoesNotBecomePublicOnDefaultRetry() async throws {
        let f = try fixture()
        let value = result()
        await requireQueuedFailure { try await f.service.save(value, streams: 4, publishToMap: false, shareExactLocation: false) }
        await requireQueuedFailure { try await f.recreatedService().save(value) }
        let body = try f.recorder.lastBody()
        XCTAssertEqual(body["isVisibleOnMap"] as? Bool, false)
        XCTAssertEqual(body["shareExactLocation"] as? Bool, false)
    }

    func testVPNBlocksNewPublicationEvenWhenTheCallerRequestsIt() async throws {
        let f = try fixture(vpn: true)
        await requireQueuedFailure { try await f.service.save(result(), streams: 4, publishToMap: true, shareExactLocation: true) }
        let body = try f.recorder.lastBody()
        XCTAssertEqual(body["isVisibleOnMap"] as? Bool, false)
        XCTAssertEqual(body["shareExactLocation"] as? Bool, false)
    }

    func testEraseLocalDataRemovesOnlyTheLeavingAccountHistoryAndQueue() async throws {
        let f = try fixture(user: "erase-owner-a")
        let owner = "user:erase-owner-a"
        let namespace = LocalAccountScope.storageNamespace(for: owner)
        await requireQueuedFailure { try await f.service.save(result()) }
        let other = result()
        try await f.store.upsert(PendingSpeedtestSave(id: other.id.uuidString, result: other, streams: 4,
            deviceModel: "Synthetic", createdAt: Date(), isVisibleOnMap: false, shareExactLocation: false,
            guestDeleteToken: nil, driveSessionId: nil, ownerScopeId: "user:erase-owner-b"))
        try await f.cache.write([result()], for: "history-\(namespace)")
        try await f.cache.write("server-id", for: "serverIds-\(namespace)-abc")

        await f.service.eraseLocalData(ownerScopeId: owner)

        let remaining = await f.store.loadAll()
        XCTAssertEqual(remaining.map(\.ownerScopeId), ["user:erase-owner-b"])
        let history = try await f.cache.read([SpeedtestRunResult].self, for: "history-\(namespace)")
        XCTAssertNil(history)
        let serverId = try await f.cache.read(String.self, for: "serverIds-\(namespace)-abc")
        XCTAssertNil(serverId)
    }

    func testResultFromPreviousAccountNeverReachesPublicationTransport() async throws {
        let f = try fixture(user: "publication-owner-a")
        let value = result()
        LocalAccountScope.activate(userId: "publication-owner-b")
        try f.credentials.setAccessToken(token(user: "publication-owner-b"))
        do { try await f.service.save(value); XCTFail("A result crossed accounts") }
        catch { XCTAssertTrue(error.isCancellation) }
        XCTAssertEqual(f.recorder.count, 0)
        let pending = await f.store.loadAll()
        XCTAssertTrue(pending.isEmpty)
    }

    func testPendingPublicationReplaysOnlyForItsOwnerAfterAccountSwitch() async throws {
        let f = try fixture(user: "publication-owner-a")
        let aResult = result(coordinate: Coordinates(latitude: 45.1876543, longitude: 5.7245678))
        await requireQueuedFailure { try await f.service.save(aResult) }
        XCTAssertEqual(f.recorder.count, 1)

        LocalAccountScope.activate(userId: "publication-owner-b")
        try f.credentials.setAccessToken(token(user: "publication-owner-b"))
        try await f.recreatedService().retryPendingSavesReporting()
        XCTAssertEqual(f.recorder.count, 1, "B must not replay A's queued measurement")

        let bResult = result(coordinate: Coordinates(latitude: 48.8566123, longitude: 2.3522456))
        await requireQueuedFailure { try await f.service.save(bResult) }
        let bBody = try f.recorder.lastBody()
        XCTAssertEqual(bBody["clientSubmissionId"] as? String, bResult.id.uuidString)
        XCTAssertEqual((bBody["coordinates"] as? [String: Double])?["latitude"], bResult.coordinate?.latitude)
        XCTAssertEqual(bBody["isVisibleOnMap"] as? Bool, true)
        XCTAssertEqual(bBody["shareExactLocation"] as? Bool, true)

        LocalAccountScope.activate(userId: "publication-owner-a")
        try f.credentials.setAccessToken(token(user: "publication-owner-a"))
        await requireQueuedFailure { try await f.recreatedService().retryPendingSavesReporting() }
        let aBody = try f.recorder.lastBody()
        XCTAssertEqual(aBody["clientSubmissionId"] as? String, aResult.id.uuidString)
        XCTAssertEqual((aBody["coordinates"] as? [String: Double])?["latitude"], aResult.coordinate?.latitude)
        let pending = await f.store.loadAll()
        XCTAssertEqual(Set(pending.compactMap(\.ownerScopeId)), ["user:publication-owner-a", "user:publication-owner-b"])
    }

    func testDriveMetadataSurvivesQueuedRetryWithoutCreatingCoverageAssociation() async throws {
        let f = try fixture(user: "drive-origin-owner")
        let original = result()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        let group = UUID().uuidString.lowercased()
        json["runOrigin"] = "drive_test"
        json["automationId"] = group
        let tagged = try JSONDecoder().decode(SpeedtestRunResult.self, from: JSONSerialization.data(withJSONObject: json))
        await requireQueuedFailure { try await f.service.save(tagged) }
        await requireQueuedFailure { try await f.recreatedService().save(original) }
        let body = try f.recorder.lastBody()
        XCTAssertEqual(body["runOrigin"] as? String, "drive_test")
        XCTAssertEqual(body["automationId"] as? String, group)
        XCTAssertNil(body["sessionId"], "A Drive Test must not recreate a coverage session")
        let history = await f.recreatedService().history()
        let stored = try XCTUnwrap(history.first { $0.id == original.id })
        let storedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(stored)) as? [String: Any])
        XCTAssertEqual(storedJSON["automationId"] as? String, group)
    }

    func testRetryCannotReclassifyAnExistingManualMeasurementAsDriveTest() async throws {
        let f = try fixture(user: "drive-origin-owner")
        let original = result()
        await requireQueuedFailure { try await f.service.save(original) }
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        json["runOrigin"] = "drive_test"
        json["automationId"] = UUID().uuidString.lowercased()
        let changed = try JSONDecoder().decode(SpeedtestRunResult.self, from: JSONSerialization.data(withJSONObject: json))
        await requireQueuedFailure { try await f.recreatedService().save(changed) }
        let body = try f.recorder.lastBody()
        XCTAssertNil(body["runOrigin"])
        XCTAssertNil(body["automationId"])
    }

    /// Test fait en Turquie avec une SIM Free (backend #2292) : la réponse du serveur change le nom
    /// affiché de l'historique local, jamais ce que l'iPhone a mesuré.
    func testRoamingAnswerNamesTheTestInLocalHistory() async throws {
        let f = try fixture(user: "roaming-owner")
        let value = result().withDriveTestContext(runID: UUID())
        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!, Data("""
            {"success":true,"data":{"id":"srv-1","marketCode":"TR","isRoaming":true,"operatorKey":null,"mobileOperator":null,
             "operatorDisplay":{"brand":"Free Mobile","brandSource":"sim-roaming","network":null,"networkKey":null}}}
            """.utf8))
        }
        try await f.service.save(value)
        let history = await f.recreatedService().history()
        XCTAssertEqual(history.map(\.id), [value.id])
        XCTAssertEqual(history.first?.roamsWithoutNetwork, true)
        XCTAssertEqual(history.first?.downloadAverageMbps, value.downloadAverageMbps)
        XCTAssertNil(history.first?.networkOperatorName, "la mesure n'est pas réécrite")
    }

    func testMissingPositionIsNotInventedByAutomaticPublication() async throws {
        let f = try fixture()
        await requireQueuedFailure { try await f.service.save(result(coordinate: nil)) }
        let body = try f.recorder.lastBody()
        XCTAssertNil(body["coordinates"])
    }
}

private final class PublicationRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [Data] = []
    var count: Int { lock.withLock { requests.count } }
    func lastBody() throws -> [String: Any] {
        let data = try XCTUnwrap(lock.withLock { requests.last })
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try XCTUnwrap(request.url)
        guard url.path == "/api/speedtests" else { throw URLError(.unsupportedURL) }
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        lock.withLock { requests.append(data) }
        return (HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!,
                Data("{\"error\":\"synthetic-unavailable\"}".utf8))
    }
}
