import CoreLocation
import XCTest
@testable import SignalQuest

@MainActor
final class HomeNetworkNewsTests: XCTestCase {
    private let lyon = CLLocation(latitude: 45.764, longitude: 4.8357)
    private let montreal = CLLocation(latitude: 45.5019, longitude: -73.5674)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func testMarker(_ id: String, at point: CLLocation, age: TimeInterval? = 120) -> AndroidSpeedtestMarker {
        AndroidSpeedtestMarker(id: id, lat: point.coordinate.latitude, lng: point.coordinate.longitude,
                               downloadMbps: 80, uploadMbps: nil, pingMs: nil, tech: "4G", band: nil,
                               frequency: nil, timestamp: age.map { now.addingTimeInterval(-$0) }, operator: nil)
    }

    func testCanadianOperatorKeyUsesVideotronInNewsAndRankingWithoutChangingTheKey() throws {
        let raw = "Videotron_Freedom"
        let measure = AndroidSpeedtestMarker(id: "mtl", lat: montreal.coordinate.latitude, lng: montreal.coordinate.longitude,
                                            downloadMbps: 80, uploadMbps: nil, pingMs: nil, tech: "4G", band: nil,
                                            frequency: nil, timestamp: now, operator: raw)
        let feed = HomeNetworkNews.items(market: "CA", location: montreal, planned: nil, canadian: [],
                                         measures: [measure], radiusMeters: 5_000, now: now)
        let title = try XCTUnwrap(feed.first?.title)
        XCTAssertTrue(title.hasPrefix("Vidéotron · "), title)
        XCTAssertEqual(measure.operator, raw)
        XCTAssertEqual(MarketRegistryEntry.operatorLabel(raw, in: nil), "Vidéotron")
        let data = Data(#"{"key":"VIDEOTRON_FREEDOM","label":"Videotron/Freedom","shortLabel":"Video/Freedom"}"#.utf8)
        let carrier = try JSONDecoder.signalQuest.decode(MarketRegistryOperator.self, from: data)
        XCTAssertEqual(carrier.displayShortLabel, "Vidéotron")
        XCTAssertEqual(carrier.key, "VIDEOTRON_FREEDOM")
        XCTAssertEqual(carrier.label, "Videotron/Freedom")
        XCTAssertEqual(SQBrand.operatorShortName(raw), "Vidéotron")
        XCTAssertEqual(SQBrand.operatorName("VIDEOTRON_FREEDOM"), "Vidéotron")
        XCTAssertEqual(SQBrand.operatorShortName("Freedom Mobile"), "Freedom Mobile")
        XCTAssertEqual(SQBrand.operatorDisplayLabel("Free Mobile"), "Free Mobile")
        XCTAssertEqual(SQBrand.operatorDisplayLabel("Shaw"), "Shaw")
    }

    private func plannedSites() throws -> [PlannedSiteLive] {
        let json = #"""
        [{"plannedKey":"one","operator":"ORANGE","lat":45.765,"lon":4.837,"technologies":["5G"],"activation":{"status":"declared"}},
         {"plannedKey":"two","operator":"SFR","lat":45.767,"lon":4.838,"activation":{"status":"upgrade_pending","pendingTechnologies":["4G","5G"]}},
         {"plannedKey":"on","lat":45.765,"lon":4.836,"activation":{"status":"active"}},
         {"plannedKey":"far","lat":48.867,"lon":2.37}]
        """#
        return try JSONDecoder().decode([PlannedSiteLive].self, from: Data(json.utf8))
    }

    func testDeclaredSitesAndMostRecentTestShareTheFirstTwoRows() throws {
        let newest = testMarker("new", at: lyon)
        let feed = HomeNetworkNews.items(market: "FR", location: lyon, planned: try plannedSites(), canadian: nil,
                                         measures: [testMarker("old", at: lyon, age: 900), newest, newest], radiusMeters: 5_000, now: now)
        XCTAssertEqual(feed.map(\.id), ["planned-one", "measure-new", "planned-two", "measure-old"])
        XCTAssertTrue(feed[0].title.contains("ANFR"))
        XCTAssertTrue(feed[1].title.contains("4G"))
        XCTAssertTrue(feed[2].title.contains("5G"))
        XCTAssertFalse(feed[2].title.contains(String(localized: "Mise en service")))
    }

    func testFourWeekTileCannotBecomeALeadStoryAnd72HoursIsInclusive() {
        var oldTile = testMarker("tile", at: lyon, age: 28 * 86_400)
        oldTile.hourPrecision = true
        let expired = testMarker("expired", at: lyon, age: 72 * 3_600 + 1)
        let missing = testMarker("unknown", at: lyon, age: nil)
        let old = [oldTile, expired, missing]
        let empty = HomeNetworkNews.items(market: "FR", location: lyon, planned: [], canadian: nil,
                                          measures: old, radiusMeters: 5_000, now: now)
        XCTAssertTrue(empty.isEmpty)
        let edge = testMarker("edge", at: lyon, age: 72 * 3_600)
        let facts = HomeNetworkNews.items(market: "FR", location: lyon, planned: [], canadian: nil,
                                          measures: old + [edge], radiusMeters: 5_000, now: now)
        let preview = HomeNetworkNews.Preview(items: facts, size: .large)
        XCTAssertEqual(preview.facts.map(\.id), ["measure-edge"])
        XCTAssertNil(preview.illustratedID)
    }

    func testAlreadyVisibleMeasurementsLeaveRoomForOtherFactsInEverySize() throws {
        let first = testMarker("first", at: lyon)
        let second = testMarker("second", at: lyon, age: 180)
        let third = testMarker("third", at: lyon, age: 240)
        let feed = HomeNetworkNews.items(market: "FR", location: lyon, planned: try plannedSites(), canadian: nil,
                                         measures: [second, first, third, second], excludingMeasureIDs: [first.id], radiusMeters: 5_000, now: now)
        XCTAssertEqual(feed.map(\.id), ["planned-one", "measure-second", "planned-two", "measure-third"])
        for size in HomeModuleSize.allCases {
            let preview = HomeNetworkNews.Preview(items: feed, size: size)
            XCTAssertEqual(preview.facts.map(\.id), size == .small ? ["planned-one"] : ["planned-one", "measure-second"])
            XCTAssertEqual(preview.illustratedID, size == .large ? "planned-one" : nil)
        }
        let onlyShownElsewhere = HomeNetworkNews.items(market: "FR", location: lyon, planned: [], canadian: nil,
                                                        measures: [first, second], excludingMeasureIDs: [first.id, second.id], radiusMeters: 5_000, now: now)
        XCTAssertTrue(onlyShownElsewhere.isEmpty)
    }

    func testOperatorUpdateIsNotAnActivationDateAndDoesNotExpireAfter72Hours() throws {
        let json = #"""
        [{"plannedKey":"older","lat":45.765,"lon":4.837,"sourceUpdatedAt":"2026-10-10T12:00:00Z"},
         {"plannedKey":"recent","lat":45.766,"lon":4.839,"sourceUpdatedAt":"2026-12-10T12:00:00Z",
          "date5g":"2027-02-01T12:00:00Z","activation":{"status":"declared","lastInServiceDate":"2024-01-01T12:00:00Z"}}]
        """#
        let planned = try JSONDecoder.signalQuest.decode([PlannedSiteLive].self, from: Data(json.utf8))
        let facts = HomeNetworkNews.items(market: "FR", location: lyon, planned: planned,
                                          canadian: nil, measures: [], radiusMeters: 5_000, now: now)
        let first = try XCTUnwrap(facts.first)
        XCTAssertEqual(first.id, "planned-recent")
        XCTAssertTrue(first.subtitle.contains("2026"))
        XCTAssertFalse(first.subtitle.contains("2024"))
        XCTAssertFalse(first.subtitle.contains("2027"))
    }

    func testOpenTargetsTheRelevantLayerAndCoordinates() throws {
        let items = HomeNetworkNews.items(market: "FR", location: lyon, planned: try plannedSites(), canadian: nil,
                                          measures: [testMarker("recent", at: lyon)], radiusMeters: 5_000, now: now)
        let planned = try XCTUnwrap(items.first)
        let measurement = try XCTUnwrap(items.first(where: \.isMeasure))
        let router = AppRouter()
        planned.open(in: router)
        XCTAssertEqual(router.selectedTab, .map)
        XCTAssertEqual(router.pendingMapLayer, .planned)
        XCTAssertEqual(router.pendingMapFocus, Coordinates(latitude: 45.765, longitude: 4.837))
        measurement.open(in: router)
        XCTAssertEqual(router.pendingMapLayer, .speedtest)
        XCTAssertEqual(router.pendingMapFocus, Coordinates(latitude: lyon.coordinate.latitude, longitude: lyon.coordinate.longitude))
    }

    func testCommunityOnlyMarketDoesNotReplayOtherRegistriesOrOutOfAreaTests() throws {
        let madrid = CLLocation(latitude: 40.4168, longitude: -3.7038)
        let outside = CLLocation(latitude: 40.430, longitude: -3.704)
        let incoming = [testMarker("local", at: madrid), testMarker("outside", at: outside),
                        testMarker("expired", at: madrid, age: 31 * 86_400), testMarker("future", at: madrid, age: -900)]
        let feed = HomeNetworkNews.items(market: "ES", location: madrid, planned: try plannedSites(), canadian: nil,
                                         measures: incoming, radiusMeters: 1_000, now: now)
        XCTAssertEqual(feed.map(\.id), ["measure-local"])
        XCTAssertTrue(HomeNetworkNews.items(market: nil, location: madrid, planned: nil, canadian: nil,
                                             measures: incoming, radiusMeters: 1_000, now: now).isEmpty)
        XCTAssertTrue(HomeNetworkNews.items(market: "FR", location: nil, planned: try plannedSites(), canadian: nil,
                                             measures: incoming, radiusMeters: 1_000, now: now).isEmpty)
    }

    func testCanadianDiffUsesOnlyPreviousMonthAndACoarseBoundingBox() throws {
        var dates = ANFRArchiveDates(dates: ["2026-09-01", "2026-11-03", "2026-10-06"], current: "2026-11-03")
        XCTAssertThrowsError(try HomeNetworkNews.canadianEndpoint(dates: dates, location: montreal, radiusMeters: 5_000))
        dates.market = "CA"
        let request = try XCTUnwrap(HomeNetworkNews.canadianEndpoint(dates: dates, location: montreal, radiusMeters: 5_000))
        XCTAssertEqual(request.path, "/api/anfr/map-diff")
        let params = Dictionary(uniqueKeysWithValues: request.query.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(params["from"], "2026-10-06")
        XCTAssertEqual(params["to"], "2026-11-03")
        XCTAssertEqual(params["market"], "CA")
        let box = try XCTUnwrap(params["bbox"]).split(separator: ",").compactMap { Double($0) }
        guard box.count == 4 else { return XCTFail("bbox") }
        XCTAssertTrue((box[0]...box[2]).contains(montreal.coordinate.longitude))
        XCTAssertTrue((box[1]...box[3]).contains(montreal.coordinate.latitude))
        XCTAssertLessThan(box[2] - box[0], 0.2)
        XCTAssertLessThan(box[3] - box[1], 0.2)
        let nearby = CLLocation(latitude: 45.502, longitude: -73.568)
        let other = try XCTUnwrap(HomeNetworkNews.canadianEndpoint(dates: dates, location: nearby, radiusMeters: 5_000))
        XCTAssertEqual(request.query, other.query, "Les positions voisines utilisent le même cadre arrondi.")
        dates = ANFRArchiveDates(dates: ["2026-10-06"], current: "2026-10-06")
        dates.market = "CA"
        XCTAssertNil(try HomeNetworkNews.canadianEndpoint(dates: dates, location: montreal, radiusMeters: 5_000))
    }

    func testISEDIncludesOnlyLocalRegistryChangesAndUsesLTE() throws {
        let json = #"""
        {"meta":{"market":"CA"},"from":"2026-10-06","to":"2026-11-03","sites":[
          {"supId":"added","lat":45.502,"lon":-73.568,"changes":{"added":1},"items":[{"type":"added","technology":"4G","operator":"BELL"}]},
          {"supId":"wrong","lat":45.503,"lon":-73.568,"changes":{"activated":1},"items":[{"type":"activated","technology":"5G","operator":"TELUS"}]},
          {"supId":"far","lat":45.54,"lon":-73.62,"changes":{"added":1},"items":[{"type":"added","technology":"5G","operator":"BELL"}]}
        ]}
        """#
        var diff = try JSONDecoder.signalQuest.decode(ANFRMapDiff.self, from: Data(json.utf8))
        let canada = try HomeNetworkNews.canadianItems(diff, around: montreal, radiusMeters: 5_000)
        XCTAssertEqual(canada.map(\.id), ["ised-added"])
        let first = try XCTUnwrap(canada.first)
        XCTAssertTrue(first.subtitle.contains("Bell"))
        XCTAssertTrue(first.subtitle.contains("2026"))
        XCTAssertTrue(first.title.contains("LTE"))
        XCTAssertTrue(first.subtitle.contains("ISED"))
        let router = AppRouter()
        first.open(in: router)
        XCTAssertEqual(router.pendingMapLayer, .antenna)
        let moved = CLLocation(latitude: 45.51, longitude: -73.56)
        let updated = HomeNetworkNews.items(market: "CA", location: moved, planned: nil, canadian: canada, measures: nil, radiusMeters: 5_000)
        XCTAssertNotEqual(try XCTUnwrap(updated.first).subtitle, first.subtitle)
        let feed = HomeNetworkNews.items(market: "CA", location: montreal, planned: nil, canadian: canada,
                                         measures: [testMarker("recent", at: montreal)], radiusMeters: 5_000, now: now)
        XCTAssertEqual(feed.map(\.source), [.ised, .measure])
        XCTAssertTrue(feed.last?.title.contains("LTE") == true)
        XCTAssertTrue(HomeNetworkNews.items(market: "CA", location: lyon, planned: nil, canadian: canada, measures: nil, radiusMeters: 5_000).isEmpty)
        XCTAssertTrue(HomeNetworkNews.items(market: "ES", location: montreal, planned: nil, canadian: canada, measures: nil, radiusMeters: 5_000).isEmpty)
        diff.market = "FR"
        XCTAssertThrowsError(try HomeNetworkNews.canadianItems(diff, around: montreal, radiusMeters: 5_000))
    }
}

final class HomeAreaTests: XCTestCase {
    /// Choix d'Alexandre du 26/12 : 20 km au départ, et un seul rayon pour tout l'Accueil.
    func testRadiusStartsAtTwentyKilometresAndRejectsUnknownValues() {
        XCTAssertEqual(HomeAreaRadius.fallback, 20)
        XCTAssertEqual(HomeAreaRadius.choices.map(HomeAreaRadius.valid), [1, 5, 10, 20])
        // Valeur jamais écrite (0), ou venue d'une autre version : le départ, jamais un rayon vide.
        XCTAssertEqual([0, 3, 50, -1].map(HomeAreaRadius.valid), [20, 20, 20, 20])
        XCTAssertLessThanOrEqual(HomeAreaRadius.meters(HomeAreaRadius.choices.max() ?? 0), 20_000, "plafond du serveur")
        XCTAssertEqual(ANFRZoneRadius.default, .km20)
    }

    @MainActor
    func testRadiusDecidesWhichFactsReachTheHome() throws {
        let lyon = CLLocation(latitude: 45.764, longitude: 4.8357)
        let site = try JSONDecoder().decode([PlannedSiteLive].self, from: Data(#"""
        [{"plannedKey":"tenKilometres","lat":45.854,"lon":4.8357,"activation":{"status":"declared"}}]
        """#.utf8))
        func ids(_ kilometers: Int) -> [String] {
            HomeNetworkNews.items(market: "FR", location: lyon, planned: site, canadian: nil, measures: [],
                                  radiusMeters: HomeAreaRadius.meters(kilometers)).map(\.id)
        }
        XCTAssertEqual(ids(5), [])
        XCTAssertEqual(ids(20), ["planned-tenKilometres"])
    }

    private func reported(_ id: String, lat: Double, extra: String = "") throws -> CommunityOutage {
        try JSONDecoder.signalQuest.decode(CommunityOutage.self, from: Data("""
        {"id":"\(id)","targetId":"\(id)","marketCode":"FR","operatorKey":"SFR","state":"reported",
         "latitude":\(lat),"longitude":4.8357\(extra)}
        """.utf8))
    }

    private func declared(_ json: String) throws -> MapFeedResult<OutageSiteLive> {
        let response = try JSONDecoder.signalQuest.decode(OutageSitesResponse.self, from: Data(json.utf8))
        return MapFeedResult(sites: response.sites, availability: response.availability)
    }

    /// Retour d'Alexandre du 26/12 : « aucune panne à 5 km de Lyon » à côté de huit pannes déclarées.
    @MainActor
    func testHomeOutagesJoinWhatMembersReportAndWhatOperatorsDeclare() throws {
        let lyon = CLLocation(latitude: 45.764, longitude: 4.8357)
        let feed = try declared(#"""
        {"available":true,"sites":[
          {"sourceId":"free-fr","code_site_op":"F1","operator":"FREE","issueType":"down","lat":45.770,"lon":4.8357,"commune":"LYON"},
          {"sourceId":"sfr-fr","code_site_op":"S1","operator":"SFR","issueType":"degraded","lat":45.784,"lon":4.8357},
          {"sourceId":"sfr-fr","code_site_op":"S2","operator":"SFR","issueType":"maintenance","lat":45.854,"lon":4.8357}]}
        """#)
        // Le second signalement est celui de S1, rattaché à coup sûr : il ne compte pas deux fois.
        let members = [try reported("alone", lat: 45.765),
                       try reported("twin", lat: 45.784, extra: #","operatorIncident":{"key":"sfr-fr:S1","matchConfidence":"near"}"#)]
        func near(_ kilometers: Int) -> [HomeOutage] {
            HomeOutage.nearby(reported: members, declared: feed, market: "FR", around: lyon,
                              radiusMeters: HomeAreaRadius.meters(kilometers)) ?? []
        }
        XCTAssertEqual(near(5).map(\.operatorKey), ["SFR", "FREE", "SFR"], "la plus proche d'abord")
        XCTAssertEqual(near(5).map(\.isConfirmed), [false, true, true])
        XCTAssertEqual(near(5).map(\.severity), [.down, .down, .degraded])
        XCTAssertEqual(near(20).count, 4)
        XCTAssertEqual(near(20).last?.what, String(localized: "maintenance programmée"))
        let router = AppRouter()
        near(5)[1].open(in: router)
        XCTAssertEqual(router.pendingOperatorOutage?.codeSiteOp, "F1")
        XCTAssertEqual(router.pendingOperatorOutage?.match(in: feed.sites)?.siteId, "F1")
        XCTAssertEqual(router.pendingMapLayer, .outage)
    }

    @MainActor
    func testHomeNeverSaysNoOutageWhenASourceIsMissing() throws {
        let lyon = CLLocation(latitude: 45.764, longitude: 4.8357)
        func result(_ reported: [CommunityOutage]?, _ declared: MapFeedResult<OutageSiteLive>?) -> [HomeOutage]? {
            HomeOutage.nearby(reported: reported, declared: declared, market: "FR", around: lyon, radiusMeters: 5_000)
        }
        let quiet = try declared(#"{"available":true,"sites":[]}"#)
        let broken = try declared(#"{"available":true,"sites":[],"sourceErrors":[{"source":{"id":"sfr-fr"}}]}"#)
        let uncovered = try declared(#"{"available":false,"sites":[]}"#)
        XCTAssertEqual(result([], quiet), [])
        XCTAssertEqual(result([], uncovered), [], "un pays sans source publique n'est pas une panne de source")
        XCTAssertNil(result([], broken))
        XCTAssertNil(result([], nil))
        XCTAssertNil(result(nil, quiet))
        XCTAssertEqual(result([try reported("seen", lat: 45.765)], nil)?.count, 1, "ce qui est connu reste affiché")
    }

    func testHomeRankingKeepsTheZoneOrderAndDropsOperatorsWithTooFewTests() {
        let zone = ZoneMetrics(market: "FR", metric: "download", period: "all", radiusKm: 20, weighting: "test", operators: [
            ZoneMetricsOperator(key: "SFR", label: "SFR", sampleCount: 12, median: 131.6),
            ZoneMetricsOperator(key: "ORANGE", label: "Orange", sampleCount: 40, median: 214.2),
            ZoneMetricsOperator(key: "FREE", label: "Free Mobile", sampleCount: 2, median: 900),
            ZoneMetricsOperator(key: "BOUYGUES", label: "Bouygues Telecom", sampleCount: 0, median: nil),
        ])
        XCTAssertEqual(zone.homeRanking, [
            OperatorMetricStat(operatorName: "ORANGE", value: 214, sampleCount: 40, detail: nil),
            OperatorMetricStat(operatorName: "SFR", value: 132, sampleCount: 12, detail: nil),
        ])
    }

    func testCitySwitchChangesSourcesAndNeverAttributesLocalQualityToRemoteCarrier() {
        let local = HomeAreaRequest(layout: .default, market: "FR", plannedAvailable: true, manual: false)
        XCTAssertTrue(local.planned && local.quality && local.outages && local.measures)
        XCTAssertFalse(local.canadian)
        let montreal = HomeAreaRequest(layout: .default, market: "CA", plannedAvailable: true, manual: true)
        XCTAssertTrue(montreal.canadian && montreal.measures && montreal.outages)
        XCTAssertFalse(montreal.planned || montreal.quality)
        let madrid = HomeAreaRequest(layout: .default, market: "ES", plannedAvailable: false, manual: true)
        XCTAssertTrue(madrid.ranking && madrid.measures && madrid.outages)
        XCTAssertFalse(madrid.planned || madrid.canadian || madrid.quality)
        let outside = HomeAreaRequest(layout: .default, market: nil, plannedAvailable: false, manual: false)
        XCTAssertFalse(outside.measures || outside.planned || outside.canadian || outside.outages || outside.ranking || outside.quality)
    }

    func testRemovingBlocksKeepsOnlySelectedMapSources() {
        var layout = HomeLayout(entries: [.init(module: .localMap, size: .medium)], mapLayers: [.outages])
        let first = HomeAreaRequest(layout: layout, market: "CA", plannedAvailable: true, manual: false)
        XCTAssertTrue(first.outages)
        XCTAssertFalse(first.canadian || first.measures || first.ranking || first.quality)
        layout.mapLayers = [.news]
        let second = HomeAreaRequest(layout: layout, market: "CA", plannedAvailable: true, manual: false)
        XCTAssertTrue(second.canadian)
        XCTAssertFalse(second.outages || second.measures)
        layout.remove(.localMap)
        let empty = HomeAreaRequest(layout: layout, market: "CA", plannedAvailable: true, manual: false)
        XCTAssertFalse(empty.canadian || empty.outages || empty.measures)
        layout.add(.evolutions)
        let feed = HomeAreaRequest(layout: layout, market: "CA", plannedAvailable: true, manual: false)
        XCTAssertTrue(feed.canadian && feed.measures)
    }

    @MainActor
    func testOverlappingMarkersKeepSeparateTargetsAndDoNotCoverAttribution() throws {
        let origin = CGPoint(x: 180, y: 116)
        let bounds = CGSize(width: 360, height: 232)
        let pins = HomeLocalMap.positions(points: Array(repeating: origin, count: 3), origin: origin, bounds: bounds)
        XCTAssertEqual(pins.count, 3)
        var targets: [CGRect] = []
        for point in pins {
            let position = try XCTUnwrap(point)
            let target = CGRect(x: position.x - 22, y: position.y - 22, width: 44, height: 44)
            XCTAssertFalse(target.contains(origin))
            XCTAssertLessThanOrEqual(target.maxY, bounds.height - 30)
            XCTAssertFalse(targets.contains(where: { $0.intersects(target) }))
            targets.append(target)
        }
    }

    func testTabletLargeModuleSplitsRowsWithoutReorderingOrLosingSmallPairs() {
        let layout = HomeLayout(entries: [
            .init(module: .week, size: .small), .init(module: .latestTest, size: .small),
            .init(module: .localMap, size: .large), .init(module: .outages, size: .medium),
            .init(module: .network, size: .medium)
        ])
        let rows = HomeDashboardRow.columns(layout.rows(pairingSmall: true))
        XCTAssertEqual(rows.map(\.fullWidth), [false, true, false])
        XCTAssertEqual(rows.flatMap { $0.first + ($0.second ?? []) }, layout.entries)
        XCTAssertEqual(rows.first?.first.count, 2)
        XCTAssertEqual(rows.last?.second?.first?.module, .network)
    }
}
