import Foundation
import XCTest
@testable import SignalQuest

/// Vague 5 de l'audit : supprimer un trajet (TRB-6), le séparer par SIM (EXP-2, TRJ-6, TRJ-7), écarter les partages en
/// direct (DEC-3), dire l'échec d'un export (TRJ-5), un trajet d'un point (lisibilité). Aucune date du jour, aucune durée fixe.
@MainActor
final class Wave5TripsTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder.signalQuest.decode(type, from: Data(json.utf8))
    }

    private func session(_ json: String) throws -> CoverageSession { try decode(CoverageSession.self, json) }

    // MARK: DEC-3 — partages en direct

    func testLiveSharesAreNotListedAsTripsAndTheTotalIgnoresThem() async throws {
        let json = """
        {"sessions":[{"id":"t1","source":"drive_test"},
                     {"id":"live1","source":"drive_test","name":"Live share","isLiveShare":true},
                     {"id":"t2","source":"manual","isLiveShare":false}],
         "totals":{"trajets":2,"live":1},"pagination":{"total":3,"hasMore":false}}
        """
        let model = SessionsListViewModel { _, _ in try JSONDecoder.signalQuest.decode(SessionsListResponse.self, from: Data(json.utf8)) }
        await model.reload()
        XCTAssertEqual(model.sessions.map(\.id), ["t1", "t2"])
        XCTAssertEqual(model.total, 2, "le compte du serveur sans les partages en direct")
        XCTAssertFalse(model.hasMore)
    }

    func testAnOldServerWithoutTheFlagKeepsEverythingAndItsTotal() async throws {
        let json = #"{"sessions":[{"id":"t1"}],"pagination":{"total":7,"hasMore":true}}"#
        let model = SessionsListViewModel { _, _ in try JSONDecoder.signalQuest.decode(SessionsListResponse.self, from: Data(json.utf8)) }
        await model.reload()
        XCTAssertEqual(model.sessions.map(\.id), ["t1"])
        XCTAssertEqual(model.total, 7)
        XCTAssertFalse(try session(#"{"id":"x"}"#).isLiveShare)
    }

    func testAPageMadeOfLiveSharesOnlyStillOffersTheNextPage() async throws {
        let json = #"{"sessions":[{"id":"l1","isLiveShare":true}],"pagination":{"hasMore":true}}"#
        let model = SessionsListViewModel { _, _ in try JSONDecoder.signalQuest.decode(SessionsListResponse.self, from: Data(json.utf8)) }
        await model.reload()
        XCTAssertTrue(model.sessions.isEmpty)
        XCTAssertTrue(model.hasMore, "la page suivante reste à lire")
        XCTAssertEqual(model.offset, 1, "le décalage compte les lignes lues, pas celles gardées")
    }

    // MARK: TRB-6 — suppression

    private func listJSON(_ ids: [String]) -> String {
        let rows = ids.map { #"{"id":"\#($0)","source":"drive_test"}"# }.joined(separator: ",")
        return #"{"sessions":[\#(rows)],"totals":{"trajets":\#(ids.count)},"pagination":{"hasMore":false}}"#
    }

    func testDeletingATripRemovesItAndShiftsTheNextPage() async throws {
        let json = listJSON(["t1", "t2", "t3"])
        var deleted: [String] = []
        let model = SessionsListViewModel(
            loadPage: { _, _ in try JSONDecoder.signalQuest.decode(SessionsListResponse.self, from: Data(json.utf8)) },
            deleteSession: { deleted.append($0) })
        await model.reload()
        XCTAssertEqual(model.offset, 3)
        let target = try XCTUnwrap(model.sessions.first { $0.id == "t2" })

        await model.delete(target)

        XCTAssertEqual(deleted, ["t2"])
        XCTAssertEqual(model.sessions.map(\.id), ["t1", "t3"])
        XCTAssertEqual(model.total, 2)
        XCTAssertEqual(model.offset, 2, "la page suivante repart une ligne plus tôt")
        XCTAssertNil(model.deleteError)
        XCTAssertNil(model.deletingId)
    }

    func testARefusedDeletionKeepsTheTripAndSaysSo() async throws {
        let json = listJSON(["t1", "t2"])
        let model = SessionsListViewModel(
            loadPage: { _, _ in try JSONDecoder.signalQuest.decode(SessionsListResponse.self, from: Data(json.utf8)) },
            deleteSession: { _ in throw APIError.http(status: 503, code: nil, message: "", requestId: nil, retryAfter: nil) })
        await model.reload()
        let target = try XCTUnwrap(model.sessions.first)

        await model.delete(target)

        XCTAssertEqual(model.sessions.map(\.id), ["t1", "t2"], "le trajet reste")
        XCTAssertEqual(model.total, 2)
        XCTAssertEqual(model.offset, 2)
        XCTAssertNotNil(model.deleteError, "l'échec est dit")
        XCTAssertNil(model.deletingId)
    }

    func testDeletingAnnouncesItToTheMapAndTheTiles() async throws {
        let json = listJSON(["t1"])
        let model = SessionsListViewModel(
            loadPage: { _, _ in try JSONDecoder.signalQuest.decode(SessionsListResponse.self, from: Data(json.utf8)) },
            deleteSession: { _ in })
        await model.reload()
        let announcements = Wave5Log()
        let token = NotificationCenter.default.addObserver(forName: .sqTripDeleted, object: nil, queue: nil) { note in
            if let id = note.userInfo?["sessionId"] as? String { announcements.record(id) }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        await model.delete(try XCTUnwrap(model.sessions.first))
        XCTAssertEqual(announcements.entries, ["t1"])

        // Un refus n'annonce rien.
        let failing = SessionsListViewModel(
            loadPage: { _, _ in try JSONDecoder.signalQuest.decode(SessionsListResponse.self, from: Data(json.utf8)) },
            deleteSession: { _ in throw APIError.transport("offline") })
        await failing.reload()
        await failing.delete(try XCTUnwrap(failing.sessions.first))
        XCTAssertEqual(announcements.entries, ["t1"])
    }

    func testTheLastTripRecapFollowsTheDeletedTrip() throws {
        let trip = try session("""
        {"id":"ios-drive-1","source":"drive_test","startTime":"2026-12-14T07:12:00.000Z","endTime":"2026-12-14T07:52:00.000Z"}
        """)
        let start = try XCTUnwrap(trip.startTime)
        let end = try XCTUnwrap(trip.endTime)
        func recap(start: Date?, end: Date) -> DriveTestViewModel.SessionRecap {
            DriveTestViewModel.SessionRecap(endedAt: end, distanceMeters: 1_000, testCount: 2, bytes: 10,
                                            stoppedByDataCap: false, vpnActive: false, startedAt: start)
        }
        XCTAssertTrue(TripDeletion.recap(recap(start: start, end: end), matches: trip))
        XCTAssertTrue(TripDeletion.recap(recap(start: nil, end: end.addingTimeInterval(1)), matches: trip), "un ancien récap sans début : la fin suffit")
        XCTAssertFalse(TripDeletion.recap(recap(start: start, end: end.addingTimeInterval(600)), matches: trip), "un autre trajet")
        XCTAssertFalse(TripDeletion.recap(recap(start: start.addingTimeInterval(-3_600), end: end), matches: trip))

        let suite = "wave5.recap.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let other = try session(#"{"id":"x","startTime":"2026-12-01T07:12:00.000Z","endTime":"2026-12-01T07:52:00.000Z"}"#)
        recap(start: start, end: end).save(defaults: defaults)
        XCTAssertFalse(TripDeletion.clearLocalRecap(for: other, defaults: defaults))
        XCTAssertNotNil(DriveTestViewModel.SessionRecap.load(defaults: defaults), "un autre trajet laisse la tuile")
        XCTAssertTrue(TripDeletion.clearLocalRecap(for: trip, defaults: defaults))
        XCTAssertNil(DriveTestViewModel.SessionRecap.load(defaults: defaults), "la tuile « Dernier trajet » ne le montre plus")
    }

    private func makeClient() throws -> APIClient {
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("test-token")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return APIClient(config: .test, credentials: credentials, session: URLSession(configuration: configuration))
    }

    func testTheQueuedSummaryIsDroppedOnlyOnceTheTripIsReallyDeleted() async throws {
        let log = Wave5Log()
        MockURLProtocol.requestHandler = { @Sendable request in
            let url = try XCTUnwrap(request.url)
            let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "sessionId" }?.value ?? ""
            log.record("\(request.httpMethod ?? "") \(url.path) \(id)")
            let status = ["gone": 404, "lost": 404, "boom": 403][id] ?? 200
            let body = id == "gone" ? #"{"error":"Trajet introuvable","code":"SESSION_NOT_FOUND"}"# : #"{"success":true}"#
            return (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        addTeardownBlock { MockURLProtocol.requestHandler = nil }
        let service = SessionsService(api: try makeClient(), discardPendingTrip: { log.record("discard \($0)") })

        try await service.deleteSession(id: "ios-drive-1")
        try await service.deleteSession(id: "gone")
        // Un refus, ou un 404 qui ne parle pas du trajet : l'échec remonte et la file garde son récap.
        for id in ["boom", "lost"] {
            do {
                try await service.deleteSession(id: id)
                XCTFail("\(id) : l'échec doit remonter")
            } catch {}
        }

        XCTAssertEqual(log.entries, [
            "DELETE /api/coverage/sessions ios-drive-1", "discard ios-drive-1",
            "DELETE /api/coverage/sessions gone", "discard gone",
            "DELETE /api/coverage/sessions boom", "DELETE /api/coverage/sessions lost",
        ])
    }

    // MARK: EXP-2 et TRJ-7 — une SIM à la fois

    private static let twoSimDetail = """
    {"session":{"id":"s1","source":"drive_test",
      "points":[
        {"id":"a1","latitude":45.0,"longitude":5.0,"rsrp":-90,"technology":"5G","enb":"100","operatorKey":"FREE","seriesKey":"sim-a","timestamp":"2026-12-14T07:00:00.000Z"},
        {"id":"b1","latitude":45.0,"longitude":5.0,"rsrp":-100,"technology":"4G","enb":"200","operatorKey":"BOUYGUES","seriesKey":"sim-b","timestamp":"2026-12-14T07:00:10.000Z"},
        {"id":"a2","latitude":45.001,"longitude":5.0,"rsrp":-92,"technology":"5G","enb":"100","operatorKey":"FREE","seriesKey":"sim-a","timestamp":"2026-12-14T07:01:00.000Z"},
        {"id":"b2","latitude":45.001,"longitude":5.0,"rsrp":-104,"technology":"4G","enb":"200","operatorKey":"BOUYGUES","seriesKey":"sim-b","timestamp":"2026-12-14T07:01:10.000Z"},
        {"id":"a3","latitude":45.002,"longitude":5.0,"rsrp":-94,"technology":"4G","enb":"100","operatorKey":"FREE","seriesKey":"sim-a","timestamp":"2026-12-14T07:02:00.000Z"}],
      "speedtests":[
        {"id":"st-a","latitude":45.0,"longitude":5.0,"averageSpeed":100,"operatorKey":"FREE"},
        {"id":"st-b","latitude":45.0,"longitude":5.0,"averageSpeed":50,"operatorKey":"bouygues"},
        {"id":"st-none","latitude":45.0,"longitude":5.0,"averageSpeed":10}]},
     "servingAntennas":[
       {"id":"A","ok":true,"result":{"found":true,"antenna":{"latitude":45.0,"longitude":5.0,"enb":"100","operator":"FREE"}}},
       {"id":"B","ok":true,"result":{"found":true,"antenna":{"latitude":45.1,"longitude":5.1,"enb":"200","operator":"BOUYGUES"}}},
       {"id":"C","ok":true,"result":{"found":true,"antenna":{"latitude":45.2,"longitude":5.2,"operator":"FREE"}}}]}
    """

    private func analysis(_ keys: [(key: String, operatorKey: String)]) throws -> SessionAnalysis {
        let rows = keys.map { #"{"seriesKey":"\#($0.key)","operatorKey":"\#($0.operatorKey)"}"# }.joined(separator: ",")
        return try decode(SessionAnalysis.self, #"{"status":"ready","operators":[\#(rows)]}"#)
    }

    private func twoSimModel(order: [(key: String, operatorKey: String)]) throws -> SessionDetailViewModel {
        let detail = try decode(CoverageSessionDetail.self, Self.twoSimDetail)
        let model = SessionDetailViewModel(preloaded: detail, complete: true)
        model.analysis = try analysis(order)
        model.renderVersion = UUID()
        return model
    }

    func testATwoSimTripShowsOneNetworkAtATimeInTheOrderOfTheAnalysis() throws {
        let model = try twoSimModel(order: [("sim-b", "BOUYGUES"), ("sim-a", "FREE")])
        XCTAssertEqual(model.seriesChoices.map(\.key), ["sim-b", "sim-a"])
        XCTAssertEqual(model.shownSeries, "sim-b", "le premier de l'analyse, même avec moins de points")
        let view = model.seriesView
        XCTAssertEqual(view.points.map(\.id), ["b1", "b2"])
        XCTAssertEqual(Set(view.speedtests.map(\.id)), ["st-b", "st-none"], "casse ignorée, test sans réseau gardé")
        XCTAssertEqual(view.antennas.map(\.id).sorted(), ["B", "C"], "l'antenne de l'autre SIM s'en va, celle sans nœud reste")
        XCTAssertEqual(model.speedtestSummary?.count, 2)
        XCTAssertEqual(model.speedtestSummary?.avgDown, 30, "la moyenne de la SIM, pas des deux")
        XCTAssertEqual(model.generationBreakdown.map(\.generation), ["4G"])
        XCTAssertEqual(model.generationBreakdown.first?.count, 2)
        XCTAssertEqual(model.seriesFigures?.count, 2)
        XCTAssertEqual(model.seriesFigures?.average, -102)
        XCTAssertEqual(model.signalSamples.samples.count, 2, "la courbe ne saute pas d'une SIM à l'autre")
        XCTAssertEqual(model.signalSamples.samples.map(\.rsrp), [-100, -104])
    }

    func testTouchingAnotherSimSwitchesEverything() throws {
        let model = try twoSimModel(order: [("sim-b", "BOUYGUES"), ("sim-a", "FREE")])
        model.chooseSeries("sim-a")
        XCTAssertEqual(model.shownSeries, "sim-a")
        XCTAssertEqual(model.seriesView.points.map(\.id), ["a1", "a2", "a3"])
        XCTAssertEqual(Set(model.seriesView.speedtests.map(\.id)), ["st-a", "st-none"])
        XCTAssertEqual(model.generationBreakdown.map(\.generation), ["5G", "4G"])
        XCTAssertEqual(model.signalSamples.samples.count, 3)
        model.chooseSeries("inconnue")
        XCTAssertEqual(model.shownSeries, "sim-a", "une série inconnue ne change rien")
    }

    func testASingleSimTripDoesNotChangeAtAll() throws {
        let detail = try decode(CoverageSessionDetail.self, Self.twoSimDetail)
        let model = SessionDetailViewModel(preloaded: detail, complete: true)
        model.analysis = try analysis([("sim-a", "FREE")])
        model.renderVersion = UUID()
        XCTAssertNil(model.shownSeries)
        XCTAssertTrue(model.seriesChoices.isEmpty)
        XCTAssertEqual(model.seriesView.points.count, 5)
        XCTAssertEqual(model.seriesView.speedtests.count, 3)
        XCTAssertEqual(model.seriesView.antennas.count, 3)
        XCTAssertNil(model.seriesFigures)
    }

    /// Un trajet de couverture n'a jamais d'analyse : ses points suffisent à séparer les SIM.
    func testWithoutAnAnalysisTheSimsAreStillSeparated() throws {
        let detail = try decode(CoverageSessionDetail.self, Self.twoSimDetail)
        let model = SessionDetailViewModel(preloaded: detail, complete: true)
        XCTAssertEqual(model.seriesChoices.map(\.key), ["sim-a", "sim-b"], "le plus de points d'abord")
        XCTAssertEqual(model.shownSeries, "sim-a")
        XCTAssertEqual(model.seriesView.points.map(\.id), ["a1", "a2", "a3"])
        XCTAssertEqual([model.pointCount(of: "sim-a"), model.pointCount(of: "sim-b")], [3, 2])
        // L'analyse arrive après, dans un autre ordre : la SIM déjà montrée ne change pas sous les yeux.
        model.analysis = try analysis([("sim-b", "BOUYGUES"), ("sim-a", "FREE")])
        model.renderVersion = UUID()
        XCTAssertEqual(model.seriesChoices.map(\.key), ["sim-b", "sim-a"])
        XCTAssertEqual(model.shownSeries, "sim-a")
        model.chooseSeries("sim-b")
        XCTAssertEqual(model.seriesView.points.map(\.id), ["b1", "b2"])
    }

    func testMapSpeedtestsFollowTheShownSimButAnUnknownNetworkStaysVisible() throws {
        let detail = try decode(CoverageSessionDetail.self, Self.twoSimDetail)
        let free = MapSessionFocus.Series(key: "sim-a", operatorKey: "FREE", operatorRank: nil)
        XCTAssertEqual(MapSessionFocus.speedtests(detail.speedtests, series: free).map(\.id), ["st-a", "st-none"])
        let unknownNetwork = MapSessionFocus.Series(key: "sim-x", operatorKey: nil, operatorRank: nil)
        XCTAssertEqual(MapSessionFocus.speedtests(detail.speedtests, series: unknownNetwork).count, 3, "réseau de la SIM inconnu : tout reste")
        XCTAssertEqual(MapSessionFocus.speedtests(detail.speedtests, series: nil).count, 3, "une seule SIM : tout reste")
    }

    // MARK: TRJ-6 — export

    private func exportPoint(_ index: Int, series: String?) -> SessionExportPoint {
        SessionExportPoint(id: "p\(index)", latitude: 45, longitude: 5 + Double(index) / 1_000, accuracy: 5,
                           timestamp: Date(timeIntervalSince1970: 1_797_232_320 + Double(index) * 10), seriesKey: series)
    }

    func testSimNumbersFollowThePageOrderThenTheNumberOfPoints() {
        // « x » apparaît d'abord dans le temps mais n'a qu'un point ; « y » en a trois.
        let points = [exportPoint(0, series: "x"), exportPoint(1, series: "y"), exportPoint(2, series: "y"), exportPoint(3, series: "y")]
        XCTAssertEqual(SessionExport.simNumbers(points), ["y": 1, "x": 2], "comme l'analyse : le plus de points d'abord")
        XCTAssertEqual(SessionExport.simNumbers(points, order: ["x", "y"]), ["x": 1, "y": 2], "l'ordre de la page")
        XCTAssertEqual(SessionExport.simNumbers(points, order: ["z", "y"]), ["z": 1, "y": 2, "x": 3], "une SIM absente garde son rang")
        let context = SessionExport.Context(market: "FR", hasRsrp: false, simOrder: ["x", "y"])
        let rows = SessionExport.rows(points, context: context)
        let simColumn = SessionExport.Column.allCases.firstIndex(of: .sim) ?? 0
        XCTAssertEqual(rows.map { SQExportCSV.cell($0[simColumn]) }, ["1", "2", "2", "2"])
    }

    func testPointsWithoutSimAreSaidAndHaveTheirOwnGPXTrack() throws {
        let points = [exportPoint(0, series: "a"), exportPoint(1, series: nil), exportPoint(2, series: "b"), exportPoint(3, series: "a")]
        XCTAssertTrue(SessionExport.hasPointsWithoutSim(points))
        XCTAssertFalse(SessionExport.hasPointsWithoutSim(points.filter { $0.seriesKey != nil }))
        XCTAssertFalse(SessionExport.hasPointsWithoutSim([exportPoint(0, series: nil), exportPoint(1, series: nil)]), "une seule SIM : rien à distinguer")

        let context = SessionExport.Context(market: "FR", hasRsrp: false)
        let gpx = SessionExport.gpx(points, context: context, name: "Boucle", description: "", simLabel: { "SIM \($0)" },
                                    noSimLabel: "Sans SIM", exportedAt: Date(timeIntervalSince1970: 1_797_232_320))
        XCTAssertTrue(gpx.contains("<name>Boucle · SIM 1</name>"))
        XCTAssertTrue(gpx.contains("<name>Boucle · SIM 2</name>"))
        XCTAssertTrue(gpx.contains("<name>Boucle · Sans SIM</name>"), "le point sans SIM n'est plus rangé sous la SIM 1")
        XCTAssertEqual(gpx.components(separatedBy: "<trk>").count - 1, 3)

        let texts = SessionExportFile.Texts.localized
        let file = SessionExportFile.make(sessionId: "s1", name: "Boucle", points: points, hideTripEndpoints: false,
                                          format: .csv, context: context, texts: texts, exportedAt: Date(timeIntervalSince1970: 1_797_232_320))
        XCTAssertTrue(file.contents.contains(texts.noSimNote), "le fichier le dit")
        let clean = SessionExportFile.make(sessionId: "s1", name: "Boucle", points: points.filter { $0.seriesKey != nil }, hideTripEndpoints: false,
                                           format: .csv, context: context, texts: texts, exportedAt: Date(timeIntervalSince1970: 1_797_232_320))
        XCTAssertFalse(clean.contents.contains(texts.noSimNote))
    }

    func testThePointSeriesKeyIsTheOneOfTheMap() {
        XCTAssertEqual(SessionSeriesSelection.key(seriesKey: nil, operatorKey: "FREE"), "operator:FREE")
        XCTAssertEqual(SessionSeriesSelection.key(seriesKey: "sim-a", operatorKey: "FREE"), "sim-a")
        XCTAssertNil(SessionSeriesSelection.key(seriesKey: "", operatorKey: ""))
    }

    // MARK: TRJ-5 — export impossible

    func testAnUnwritableExportIsAFailureOfItsOwn() {
        XCTAssertEqual(SessionExportSheet.failure(pointsFailed: false, complete: true, privacyFailed: false, writeFailed: true), .write)
        XCTAssertEqual(SessionExportSheet.failure(pointsFailed: false, complete: true, privacyFailed: true, writeFailed: true), .privacy)
        XCTAssertEqual(SessionExportSheet.failure(pointsFailed: true, complete: false, privacyFailed: false, writeFailed: true), .points)
        XCTAssertNil(SessionExportSheet.failure(pointsFailed: false, complete: true, privacyFailed: false, writeFailed: false))
    }

    func testWritingInAFolderThatCannotExistThrows() throws {
        let file = SessionExportFile(fileName: "x.csv", contents: "a")
        // Un fichier ordinaire tient la place du dossier : la création échoue, comme sur un iPhone plein.
        let blocker = FileManager.default.temporaryDirectory.appendingPathComponent("wave5-\(UUID().uuidString)")
        try Data("x".utf8).write(to: blocker)
        defer { try? FileManager.default.removeItem(at: blocker) }
        XCTAssertThrowsError(try file.write(in: blocker))
    }

    // MARK: Lisibilité d'un trajet d'un point ou très étiré

    func testATripOfOnePointIsStillDescribed() throws {
        let one = try session(#"{"id":"p1","source":"drive_test","totalPoints":1}"#)
        XCTAssertEqual(SessionRow.headline(one), String(localized: "\(1) points"))
        let withDistance = try session(#"{"id":"p2","source":"manual","totalPoints":1,"distance":2.5}"#)
        XCTAssertEqual(SessionRow.headline(withDistance), SQUnits.distance(kilometers: 2.5))
        let empty = try session(#"{"id":"p3","source":"manual"}"#)
        XCTAssertEqual(SessionRow.headline(empty), String(localized: "Couverture"), "rien de connu : le type")
    }

    func testTwoPointsDaysApartGiveADurationInDays() throws {
        let days = try session(#"{"id":"d1","startTime":"2026-12-10T07:00:00.000Z","endTime":"2026-12-13T11:30:00.000Z"}"#)
        XCTAssertEqual(days.durationLabel, String(localized: "\(3) j \(4) h"))
        let hours = try session(#"{"id":"d2","duration":5400}"#)
        XCTAssertEqual(hours.durationLabel, "1 h 30")
        let minutes = try session(#"{"id":"d3","duration":600}"#)
        XCTAssertEqual(minutes.durationLabel, "10 min")
    }
}

private final class Wave5Log: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func record(_ entry: String) { lock.lock(); stored.append(entry); lock.unlock() }
    var entries: [String] { lock.lock(); defer { lock.unlock() }; return stored }
}
