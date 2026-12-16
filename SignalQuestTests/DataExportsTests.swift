import XCTest
@testable import SignalQuest

/// L34 : les exports (une session en CSV ou GPX, les supports de la vue, « Mes données »), portés du
/// site avec ses vecteurs (`apps/web/lib/exports/*.test.ts`, `trip-endpoint-mask.test.ts`,
/// `coverage-point-quality.test.ts`). Positions synthétiques : aucun lieu réel.
final class DataExportsTests: XCTestCase {
    private static let start = Date(timeIntervalSince1970: 1_797_232_320) // 2026-12-14T07:12:00Z

    /// Un trajet vers l'est, un point toutes les 10 s, 50 m plus loin (18 km/h).
    private static func track(_ count: Int, _ change: (Int, inout SessionExportPoint) -> Void = { _, _ in }) -> [SessionExportPoint] {
        (0..<count).map { index in
            var point = SessionExportPoint(
                id: String(format: "p%03d", index), latitude: 45.0, longitude: 5.0 + Double(index) * 50 / 78_600,
                accuracy: 8, timestamp: start.addingTimeInterval(Double(index) * 10), signalStrength: Double(-90 - index % 10),
                rsrq: -11, snr: 8, technology: "4G", mobileOperator: "SFR", mobileCountryCode: 208, mobileNetworkCode: 10,
                enb: "12345", ci: "3", pci: 201, earfcn: 1850, bands: "B3")
            change(index, &point)
            return point
        }
    }

    private static func lines(_ csv: String) -> [String] {
        csv.replacingOccurrences(of: SQExportCSV.bom, with: "").components(separatedBy: "\r\n").filter { !$0.isEmpty }
    }

    private static let header = Dictionary(uniqueKeysWithValues: SessionExport.Column.allCases.map { ($0, $0.rawValue) })
    private static let france = SessionExport.Context(market: "FR", hasRsrp: true)

    // MARK: Tableur

    func testSpreadsheetConvention() {
        let csv = SQExportCSV.file(notes: ["Source ; licence", "ligne"], header: ["a", "b", "c"], rows: [
            [.number(-94), .text("=HYPERLINK(\"x\")"), .empty],
            [.number(1.5), .text("texte;avec"), .text("-@")],
        ])
        XCTAssertTrue(csv.hasPrefix(SQExportCSV.bom))
        XCTAssertTrue(csv.hasSuffix("\r\n"))
        XCTAssertEqual(Self.lines(csv), [
            "\"# Source ; licence\"",
            "# ligne",
            "a;b;c",
            "-94;\"'=HYPERLINK(\"\"x\"\")\";",
            "1.5;\"texte;avec\";'-@",
        ])
        XCTAssertEqual(SQExportCSV.cell(.text("ligne\nsuivante")), "\"ligne\nsuivante\"")
        XCTAssertEqual(SQExportCSV.cell(.number(.nan)), "")
    }

    func testTimesCoordinatesAndFileNames() throws {
        let iso = ISO8601DateFormatter()
        XCTAssertEqual(SQExportCSV.isoUTC(try XCTUnwrap(iso.date(from: "2026-12-14T08:12:04+01:00"))), "2026-12-14T07:12:04Z")
        XCTAssertEqual(SQExportCSV.isoUTC(Date(timeIntervalSince1970: 1_797_232_324.25)), "2026-12-14T07:12:04.250Z")
        XCTAssertEqual(SQExportCSV.coordinate(45.123456789), 45.123457)
        XCTAssertNil(SQExportCSV.coordinate(.nan))
        XCTAssertEqual(SQExportCSV.number(45.19), "45.19")
        XCTAssertEqual(SQExportCSV.number(-90), "-90")
        let day = try XCTUnwrap(iso.date(from: "2026-12-15T23:30:00Z"))
        XCTAssertEqual(SQExportCSV.sessionFileName(sessionId: "cmq2x9k7z0001abcd", format: .csv, date: day),
                       "signalquest-session-0001abcd-2026-12-15.csv")
        XCTAssertEqual(SQExportCSV.sessionFileName(sessionId: "../é/«Membre»", format: .gpx, date: day),
                       "signalquest-session-membre-2026-12-15.gpx")
        XCTAssertEqual(SQExportCSV.sessionFileName(sessionId: "éé", format: .gpx, date: day), "signalquest-session-trajet-2026-12-15.gpx")
        XCTAssertEqual(SQExportCSV.visibleSitesFileName(date: day), "signalquest-supports-2026-12-15.csv")
        XCTAssertNotNil(SQExportCSV.sessionFileName(sessionId: "a b/c", format: .csv, date: day)
            .range(of: "^[a-z0-9.-]+$", options: .regularExpression))
    }

    func testPointColumnsUnitsTechnologyByCountryAndEmptyCells() {
        let france = SessionExport.rows(Self.track(1), context: Self.france)[0]
        XCTAssertEqual(france, [.text("2026-12-14T07:12:00Z"), .number(45), .number(5), .number(8), .text("4G"), .number(-90),
                                .number(-11), .number(8), .empty, .text("SFR"), .number(208), .number(10), .text("12345"),
                                .text("3"), .number(201), .number(1850), .text("B3"), .empty])
        // Un réseau canadien (MCC 302) dit « LTE » ; un RSRP de 0 (sentinelle iOS) n'est jamais écrit.
        let canada = SessionExport.rows(Self.track(1) { _, p in p.mobileCountryCode = 302; p.signalStrength = 0 },
                                        context: .init(market: nil, hasRsrp: true))[0]
        XCTAssertEqual(canada[4], .text("LTE"))
        XCTAssertEqual(canada[5], .empty)
        // Une session sans mesure radio : RSRP, RSRQ, SINR et RSSI vides.
        let ios = SessionExport.rows(Self.track(1) { _, p in p.signalStrength = 0; p.rssi = -70 },
                                     context: .init(market: "FR", hasRsrp: false))[0]
        XCTAssertEqual(Array(ios[5...8]), [.empty, .empty, .empty, .empty])
    }

    func testDualSimNumbersNeverTheRawSeriesKey() {
        let points = Self.track(4) { index, p in p.seriesKey = index % 2 == 0 ? "sub-8934012345678" : "sub-8934099999999" }
        XCTAssertEqual(SessionExport.rows(points, context: Self.france).map(\.last), [.number(1), .number(2), .number(1), .number(2)])
        XCTAssertFalse(SessionExport.csv(points, context: Self.france, notes: [], header: Self.header).contains("8934"))
    }

    func testEndpointsRemovedExactlyAsForOtherReaders() {
        // Deux premiers points imprécis, un saut impossible au milieu : la page du propriétaire ne reçoit
        // que les points utilisables ; un autre lecteur reçoit ceux-là, moins les disques de 500 m.
        let full = Self.track(60) { index, p in
            if index < 2 { p.accuracy = 300 }
            if index == 30 { p.latitude = 46.5 }
        }
        let reasons = CoveragePointQuality.annotate(full)
        let usable = zip(full, reasons).filter { $0.1 == nil }.map(\.0)
        XCTAssertLessThan(usable.count, full.count)
        let masked = TripEndpointMask.maskedIDs(full, endpoints: TripEndpointMask.endpoints(full))
        let publicIDs = usable.map(\.id).filter { !masked.contains($0) }.sorted()

        let exported = SessionExport.exportablePoints(usable, hideTripEndpoints: true)
        XCTAssertTrue(exported.trimmed)
        XCTAssertEqual(exported.points.map(\.id).sorted(), publicIDs)
        XCTAssertLessThan(publicIDs.count, usable.count)

        // Réglage coupé : tout part, dans l'ordre des heures.
        let all = SessionExport.exportablePoints(Array(usable.reversed()), hideTripEndpoints: false)
        XCTAssertFalse(all.trimmed)
        XCTAssertEqual(all.points.map(\.id), usable.map(\.id))
    }

    func testGPXTrack() throws {
        let gaps = Self.track(6) { index, p in
            p.timestamp = Self.start.addingTimeInterval(Double(index) * 10 + (index >= 3 ? 121 : 0))
        }
        let exportedAt = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-15T21:40:00Z"))
        let gpx = SessionExport.gpx(gaps, context: Self.france, name: "Trajet <A & B>", description: "Notes",
                                    simLabel: { "SIM \($0)" }, exportedAt: exportedAt)
        XCTAssertTrue(gpx.hasPrefix("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"SignalQuest\" xmlns=\"http://www.topografix.com/GPX/1/1\""))
        XCTAssertTrue(gpx.contains("xmlns:sq=\"\(SessionExport.gpxNamespace)\""))
        XCTAssertTrue(gpx.contains("xsi:schemaLocation=\"http://www.topografix.com/GPX/1/1 http://www.topografix.com/GPX/1/1/gpx.xsd\""))
        XCTAssertTrue(gpx.contains("<metadata><name>Trajet &lt;A &amp; B&gt;</name><desc>Notes</desc><time>2026-12-15T21:40:00Z</time></metadata>"))
        XCTAssertEqual(gpx.components(separatedBy: "<trkseg>").count - 1, 2)
        XCTAssertTrue(gpx.contains("<trkpt lat=\"45\" lon=\"5\"><time>2026-12-14T07:12:00Z</time><extensions><sq:technology>4G</sq:technology><sq:rsrp>-90</sq:rsrp>"))
        XCTAssertTrue(gpx.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("</gpx>"))
        XCTAssertTrue(XMLParser(data: Data(gpx.utf8)).parse())

        let dual = SessionExport.gpx(Self.track(4) { index, p in p.seriesKey = index % 2 == 0 ? "a" : "b" }, context: Self.france,
                                     name: "Boucle", description: "", simLabel: { "SIM \($0)" }, exportedAt: exportedAt)
        XCTAssertTrue(dual.contains("<trk>\n    <name>Boucle · SIM 1</name>"))
        XCTAssertTrue(dual.contains("<trk>\n    <name>Boucle · SIM 2</name>"))
        XCTAssertEqual(SessionExport.escapeXML("a\"b'c"), "a&quot;b&apos;c")
    }

    func testFullSpreadsheet() {
        let csv = SessionExport.csv(Self.track(3), context: Self.france, notes: ["SignalQuest · session", "Heures en UTC"], header: Self.header)
        let rows = Self.lines(csv)
        XCTAssertEqual(rows.count, 2 + 1 + 3)
        XCTAssertEqual(rows[2], SessionExport.Column.allCases.map(\.rawValue).joined(separator: ";"))
        XCTAssertEqual(rows[3], "2026-12-14T07:12:00Z;45;5;8;4G;-90;-11;8;;SFR;208;10;12345;3;201;1850;B3;")
    }

    func testSessionFileTellsTrimmedOnlyWhenTheSettingApplies() {
        var texts = SessionExportFile.Texts.localized
        texts.notes = { name, date, trimmed in ["\(name) \(date)", trimmed ? "rogné" : "entier"] }
        let points = Self.track(150)
        let hidden = SessionExportFile.make(sessionId: "cmq2x9k7z0001abcd", name: "Trajet", points: points, hideTripEndpoints: true,
                                            format: .csv, context: Self.france, texts: texts, exportedAt: Self.start)
        XCTAssertTrue(hidden.contents.contains("# rogné"))
        XCTAssertEqual(hidden.fileName, "signalquest-session-0001abcd-2026-12-14.csv")
        XCTAssertFalse(hidden.contents.contains("p000"))
        let shown = SessionExportFile.make(sessionId: "x", name: "Trajet", points: points, hideTripEndpoints: false,
                                           format: .gpx, context: Self.france, texts: texts, exportedAt: Self.start)
        XCTAssertTrue(shown.fileName.hasSuffix(".gpx"))
        XCTAssertEqual(shown.contents.components(separatedBy: "<trkpt ").count - 1, 150)
    }

    // MARK: Masque des extrémités (TRIP-ENDPOINT-MASK v1)

    /// 0,0009° de latitude ≈ 100,07 m : un pas de 5 tombe à 500,4 m, hors du disque sans ambiguïté.
    private static let step = 0.0009

    private static func northTrip(_ steps: [Int]) -> [SessionExportPoint] {
        steps.enumerated().map { index, value in
            SessionExportPoint(id: "p\(index)", latitude: 45 + Double(value) * step, longitude: 5, accuracy: 5,
                               timestamp: start.addingTimeInterval(Double(index) * 10))
        }
    }

    func testMaskRemovesA500MetreDiskAtBothEnds() {
        let trimmed = TripEndpointMask.trim(Self.northTrip(Array(0...50)))
        XCTAssertEqual(trimmed.endpoints, .init(start: .init(latitude: 45, longitude: 5), end: .init(latitude: 45 + 50 * Self.step, longitude: 5)))
        XCTAssertEqual(trimmed.points.map(\.id), (5...45).map { "p\($0)" })
        XCTAssertEqual(trimmed.maskedIDs.count, 10)
    }

    func testMaskAlsoHidesAPassNearTheStartMidTrip() {
        let steps = Array(0...30) + Array((2...29).reversed()) + Array(2...50)
        let rows = Self.northTrip(steps)
        let trimmed = TripEndpointMask.trim(rows)
        let kept = Set(trimmed.points.map(\.id))
        let hiddenMiddle = rows[31..<(31 + 28)].filter { !kept.contains($0.id) }
        XCTAssertEqual(hiddenMiddle.map { Int(CoveragePointQuality.haversineMeters($0.latitude, $0.longitude, 45, 5).rounded()) }, [400, 300, 200])
        XCTAssertFalse(trimmed.points.isEmpty)
    }

    func testTripThatNeverLeavesTheDisksIsServedEmpty() {
        let rows = Self.northTrip([0, 1, 2, 3, 4, 3, 2, 1, 0])
        let trimmed = TripEndpointMask.trim(rows)
        XCTAssertNotNil(trimmed.endpoints)
        XCTAssertEqual(trimmed.points, [])
        XCTAssertEqual(trimmed.maskedIDs.count, rows.count)
    }

    func testEndpointsAreUsablePointsAndALogicalPointGoesWhole() {
        var rows = Self.northTrip(Array(0...20))
        // Le premier relevé, imprécis (300 m), n'est pas le départ : D est le 2e.
        rows[0].latitude = 45 - 0.05
        rows[0].accuracy = 300
        // Ligne 5G NSA du 7e point (500,4 m de D), même point logique qu'une ligne à 400 m de D.
        rows[6].pointGroupId = "g"
        var nr = rows[5]
        nr.id = "nr"
        nr.pointGroupId = "g"
        nr.latitude = 45 + 5 * Self.step
        rows.append(nr)
        rows[5].pointGroupId = "g"
        let trimmed = TripEndpointMask.trim(rows)
        XCTAssertEqual(trimmed.endpoints?.start, .init(latitude: 45 + Self.step, longitude: 5))
        XCTAssertTrue(trimmed.maskedIDs.isSuperset(of: ["p5", "p6", "nr"]))
        XCTAssertFalse(trimmed.points.contains { $0.pointGroupId == "g" })
        XCTAssertTrue(trimmed.points.contains { $0.id == "p0" })
    }

    func testNothingIsTrimmedWithoutAUsablePoint() {
        let rows = Self.northTrip([0, 1, 2]).map { point -> SessionExportPoint in
            var point = point
            point.accuracy = 500
            return point
        }
        let trimmed = TripEndpointMask.trim(rows)
        XCTAssertNil(trimmed.endpoints)
        XCTAssertEqual(trimmed.points.count, 3)
        XCTAssertTrue(trimmed.maskedIDs.isEmpty)
        let endpoints = TripEndpointMask.Endpoints(start: .init(latitude: 45, longitude: 5), end: .init(latitude: 45, longitude: 5))
        XCTAssertFalse(TripEndpointMask.isNear(endpoints, latitude: .nan, longitude: 5))
        XCTAssertTrue(TripEndpointMask.isNear(endpoints, latitude: 45, longitude: 5))
        XCTAssertFalse(TripEndpointMask.isNear(nil, latitude: 45, longitude: 5))
    }

    // MARK: Filtre qualité

    func testQualityFiltersALowAccuracyOutlier() {
        let base = Date(timeIntervalSince1970: 1_778_863_973.247)
        let points = [
            SessionExportPoint(id: "before", latitude: 45.296258, longitude: 5.105599, accuracy: 4, timestamp: base),
            SessionExportPoint(id: "outlier", latitude: 45.365131, longitude: 5.275963, accuracy: 400, timestamp: base.addingTimeInterval(4.798)),
            SessionExportPoint(id: "after", latitude: 45.2963, longitude: 5.105543, accuracy: 4, timestamp: base.addingTimeInterval(5.007)),
        ]
        XCTAssertEqual(CoveragePointQuality.annotate(points), [nil, .lowAccuracy, nil])
    }

    func testQualityFlagsAnIsolatedMediumConfidenceTeleport() {
        let base = Date(timeIntervalSince1970: 1_778_861_614.961)
        let points = [
            SessionExportPoint(id: "before", latitude: 45.2961495, longitude: 5.1034297, accuracy: 4.5, timestamp: base),
            SessionExportPoint(id: "isolated", latitude: 45.2953695, longitude: 5.1019388, accuracy: 92.9, timestamp: base.addingTimeInterval(0.945)),
            SessionExportPoint(id: "after", latitude: 45.2961265, longitude: 5.1033405, accuracy: 4, timestamp: base.addingTimeInterval(4.992)),
        ]
        XCTAssertEqual(CoveragePointQuality.annotate(points), [nil, .impossibleJump, nil])
    }

    func testAContinuous300KmhTrainIsNotASpike() {
        let trip = (0..<8).map { index in
            SessionExportPoint(id: "t\(index)", latitude: 48 + Double(index) * 0.0015, longitude: 2, accuracy: 12,
                               timestamp: Date(timeIntervalSince1970: 100 + Double(index) * 2))
        }
        XCTAssertEqual(CoveragePointQuality.annotate(trip).compactMap { $0 }, [])
    }

    // MARK: Supports de la vue

    private static let sites: [VisibleSitesExport.Site] = [
        .init(latitude: 45.188901234, longitude: 5.7174, meters: 119.6, address: "1 rue de l’Exemple", operators: ["SFR", "Orange"],
              technology: "5G", height: 32, source: .anfr, id: "1234567"),
        .init(latitude: 45.2, longitude: 5.7, meters: 1_140.2, address: "Saisie d’un membre", operators: ["Free Mobile"],
              technology: nil, height: 12, source: .community, id: "custom-qa"),
    ]

    func testVisibleSiteRowsAndCommunityMeasureOnly() {
        XCTAssertEqual(VisibleSitesExport.rows(Self.sites, sourceLabel: VisibleSitesExport.localizedSourceLabel)[0],
                       [.text("1 rue de l’Exemple"), .number(45.188901), .number(5.7174), .text("SFR, Orange"), .text("5G"),
                        .number(32), .number(120), .text("ANFR"), .text("1234567")])
        let header = Dictionary(uniqueKeysWithValues: VisibleSitesExport.Column.allCases.map { ($0, $0.rawValue) })
        let csv = VisibleSitesExport.csv([Self.sites[1]], notes: [], header: header, sourceLabel: { _ in "community" })
        XCTAssertFalse(csv.contains("Saisie"))
        XCTAssertFalse(csv.contains("custom-qa"))
        XCTAssertFalse(csv.contains(";12;"))
        XCTAssertTrue(csv.hasSuffix(";45.2;5.7;Free Mobile;;;1140;community;\r\n"))
    }

    func testVisibleSitesOrderSourcesAndNotes() {
        XCTAssertEqual(VisibleSitesExport.ordered(Self.sites.reversed()).map(\.meters), [119.6, 1_140.2])
        XCTAssertEqual(VisibleSitesExport.officialSource(market: "DROM", authority: nil), .anfr)
        XCTAssertEqual(VisibleSitesExport.officialSource(market: "CA", authority: "ISED Canada"), .ised)
        XCTAssertEqual(VisibleSitesExport.officialSource(market: "CH", authority: "OFCOM"), .official(authority: "OFCOM"))
        XCTAssertNil(VisibleSitesExport.officialSource(market: "LU", authority: " "))
        let notes = VisibleSitesExport.localizedNotes(count: 2, exportedAt: Self.start, sources: [.anfr, .community], grouped: 3)
        XCTAssertEqual(notes.count, 5)
        XCTAssertTrue(notes[2].contains("ANFR") && notes[2].contains("Licence Ouverte 2.0"))
        XCTAssertTrue(notes[4].contains("3"))
        XCTAssertFalse(VisibleSitesExport.localizedNotes(count: 1, exportedAt: Self.start, sources: [.ised], grouped: 0)
            .joined().contains("ANFR"))
        XCTAssertTrue(VisibleSitesExport.localizedNotes(count: 1, exportedAt: Self.start, sources: [.ised], grouped: 0)[2]
            .contains("Canada"))
    }

    // MARK: Mes données

    func testPointsSizeIsAnOrderOfMagnitude() {
        XCTAssertNil(SettingsViewModel.estimatedPointsSize(points: nil))
        XCTAssertNil(SettingsViewModel.estimatedPointsSize(points: 0))
        XCTAssertEqual(SettingsViewModel.estimatedPointsSize(points: 100), String(localized: "moins de 1 Mo"))
        let large = try? XCTUnwrap(SettingsViewModel.estimatedPointsSize(points: 1_778_780))
        XCTAssertTrue(large?.hasPrefix("600") == true, large ?? "nil")
        let huge = try? XCTUnwrap(SettingsViewModel.estimatedPointsSize(points: 5_000_000))
        XCTAssertTrue(huge?.hasPrefix("2") == true, huge ?? "nil")
    }

    func testRateLimitSaysTheRuleAndTheDelay() {
        let limited = APIError.http(status: 429, code: "RATE_LIMITED", message: "Too many", requestId: nil, retryAfter: 125)
        let message = SettingsViewModel.exportFailureMessage(limited)
        XCTAssertTrue(message.contains("6"), message)
        XCTAssertTrue(message.contains("3 min"), message)
        XCTAssertTrue(SettingsViewModel.exportFailureMessage(APIError.http(status: 429, code: nil, message: "", requestId: nil, retryAfter: nil))
            .contains("60 min"))
    }

    func testDownloadWritesToDiskAndRefusesALimitOrAnHTMLPage() async throws {
        let client = try Self.client()
        let service = UserService(api: client)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sq-l34-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory); MockURLProtocol.requestHandler = nil }
        let body = Data("\u{FEFF}id;latitude\n1;45\n".utf8)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/export/my-data/coverage-points.csv")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "auth_token=l34-access-token")
            return (Self.response(request, status: 200, type: "text/csv; charset=utf-8"), body)
        }
        let file = directory.appendingPathComponent("points.csv")
        try await service.downloadPersonalData(.coveragePoints, to: file, progress: nil)
        XCTAssertEqual(try Data(contentsOf: file), body)

        // La limite : le JSON du limiteur, rien d'écrit.
        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil,
                             headerFields: ["Content-Type": "application/json", "Retry-After": "600"])!,
             Data("{\"error\":\"Trop de requêtes\",\"code\":\"RATE_LIMITED\"}".utf8))
        }
        let limited = directory.appendingPathComponent("limited.csv")
        do {
            try await service.downloadPersonalData(.coveragePoints, to: limited, progress: nil)
            XCTFail("429 attendu")
        } catch let APIError.http(status, _, _, _, retryAfter) {
            XCTAssertEqual(status, 429)
            XCTAssertEqual(retryAfter, 600)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: limited.path))

        // Une page HTML servie en 200 n'est jamais enregistrée comme le fichier.
        MockURLProtocol.requestHandler = { request in
            (Self.response(request, status: 200, type: "text/html; charset=utf-8"), Data("<!doctype html><p>Limite</p>".utf8))
        }
        let html = directory.appendingPathComponent("page.csv")
        do {
            try await service.downloadPersonalData(.coveragePoints, to: html, progress: nil)
            XCTFail("page HTML acceptée")
        } catch APIError.decoding {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: html.path))
    }

    func testPointCountComesFromTheSummary() async throws {
        let service = UserService(api: try Self.client())
        defer { MockURLProtocol.requestHandler = nil }
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.query, "summary=1")
            return (Self.response(request, status: 200, type: "application/json"),
                    Data("{\"statistics\":{\"totalCoveragePoints\":1778780},\"summary\":true}".utf8))
        }
        let count = try await service.personalDataPointCount()
        XCTAssertEqual(count, 1_778_780)
    }

    func testPrivacyReadFailsClosed() async throws {
        let reader = SessionExportPrivacyReader(api: try Self.client())
        defer { MockURLProtocol.requestHandler = nil }
        for (json, expected) in [("{\"settings\":{\"hideTripEndpoints\":true}}", true as Bool?),
                                 ("{\"settings\":{\"hideTripEndpoints\":false}}", false),
                                 ("{\"settings\":{\"hideTripEndpoints\":\"true\"}}", nil),
                                 ("{\"settings\":{}}", nil)] {
            MockURLProtocol.requestHandler = { request in
                XCTAssertEqual(request.url?.query, "include=trips")
                return (Self.response(request, status: 200, type: "application/json"), Data(json.utf8))
            }
            let value = await reader.hideTripEndpoints()
            XCTAssertEqual(value, expected, json)
        }
        MockURLProtocol.requestHandler = { request in (Self.response(request, status: 500, type: "application/json"), Data("{}".utf8)) }
        let failed = await reader.hideTripEndpoints()
        XCTAssertNil(failed)
    }

    func testDetailPointKeepsTheFieldsOnlyTheExportReads() throws {
        let json = """
        {"id":"p1","latitude":45,"longitude":5,"signalStrength":-95,"rssi":-70,"ci":"123456","cellId":"1","earfcn":1850,
         "nrarfcn":null,"arfcn":null,"bands":"[3, 7]","mobileOperator":"SFR","mobileCountryCode":208,"mobileNetworkCode":10,
         "technology":"4G","pci":201,"timestamp":"2026-12-14T07:12:00.000Z"}
        """
        let point = try JSONDecoder.signalQuest.decode(CoverageSessionPoint.self, from: Data(json.utf8))
        let export = SessionExportPoint(point)
        XCTAssertEqual(export.rssi, -70)
        XCTAssertEqual(export.ci, "123456")
        XCTAssertEqual(export.earfcn, 1850)
        XCTAssertEqual(export.bands, "[3, 7]")
        XCTAssertEqual(export.mobileCountryCode, 208)
        XCTAssertEqual(export.mobileNetworkCode, 10)
        XCTAssertEqual(export.pci, 201)
        XCTAssertEqual(SessionExport.rows([export], context: Self.france)[0][13], .text("123456"))
    }

    func testExportSheetSaysWhyNothingLeft() {
        XCTAssertEqual(SessionExportSheet.failure(pointsFailed: true, complete: false, privacyFailed: true), .points)
        XCTAssertEqual(SessionExportSheet.failure(pointsFailed: true, complete: true, privacyFailed: true), .privacy)
        XCTAssertNil(SessionExportSheet.failure(pointsFailed: false, complete: false, privacyFailed: false))
    }

    // MARK: Outils

    private static func client() throws -> APIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("l34-access-token")
        return APIClient(config: .test, credentials: credentials, session: URLSession(configuration: configuration))
    }

    private static func response(_ request: URLRequest, status: Int, type: String) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": type])!
    }
}
