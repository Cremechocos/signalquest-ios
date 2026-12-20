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
                                         measures: [measure], now: now)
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
                                         measures: [testMarker("old", at: lyon, age: 900), newest, newest], now: now)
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
                                          measures: old, now: now)
        XCTAssertTrue(empty.isEmpty)
        let edge = testMarker("edge", at: lyon, age: 72 * 3_600)
        let facts = HomeNetworkNews.items(market: "FR", location: lyon, planned: [], canadian: nil,
                                          measures: old + [edge], now: now)
        let preview = HomeNetworkNews.Preview(items: facts, size: .large)
        XCTAssertEqual(preview.facts.map(\.id), ["measure-edge"])
        XCTAssertNil(preview.illustratedID)
    }

    func testAlreadyVisibleMeasurementsLeaveRoomForOtherFactsInEverySize() throws {
        let first = testMarker("first", at: lyon)
        let second = testMarker("second", at: lyon, age: 180)
        let third = testMarker("third", at: lyon, age: 240)
        let feed = HomeNetworkNews.items(market: "FR", location: lyon, planned: try plannedSites(), canadian: nil,
                                         measures: [second, first, third, second], excludingMeasureIDs: [first.id], now: now)
        XCTAssertEqual(feed.map(\.id), ["planned-one", "measure-second", "planned-two", "measure-third"])
        for size in HomeModuleSize.allCases {
            let preview = HomeNetworkNews.Preview(items: feed, size: size)
            XCTAssertEqual(preview.facts.map(\.id), size == .small ? ["planned-one"] : ["planned-one", "measure-second"])
            XCTAssertEqual(preview.illustratedID, size == .large ? "planned-one" : nil)
        }
        let onlyShownElsewhere = HomeNetworkNews.items(market: "FR", location: lyon, planned: [], canadian: nil,
                                                        measures: [first, second], excludingMeasureIDs: [first.id, second.id], now: now)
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
                                          canadian: nil, measures: [], now: now)
        let first = try XCTUnwrap(facts.first)
        XCTAssertEqual(first.id, "planned-recent")
        XCTAssertTrue(first.subtitle.contains("2026"))
        XCTAssertFalse(first.subtitle.contains("2024"))
        XCTAssertFalse(first.subtitle.contains("2027"))
    }

    func testOpenTargetsTheRelevantLayerAndCoordinates() throws {
        let items = HomeNetworkNews.items(market: "FR", location: lyon, planned: try plannedSites(), canadian: nil,
                                          measures: [testMarker("recent", at: lyon)], now: now)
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
                                         measures: incoming, now: now)
        XCTAssertEqual(feed.map(\.id), ["measure-local"])
        XCTAssertTrue(HomeNetworkNews.items(market: nil, location: madrid, planned: nil, canadian: nil,
                                             measures: incoming, now: now).isEmpty)
        XCTAssertTrue(HomeNetworkNews.items(market: "FR", location: nil, planned: try plannedSites(), canadian: nil,
                                             measures: incoming, now: now).isEmpty)
    }

    func testCanadianDiffUsesOnlyPreviousMonthAndACoarseBoundingBox() throws {
        var dates = ANFRArchiveDates(dates: ["2026-09-01", "2026-11-03", "2026-10-06"], current: "2026-11-03")
        XCTAssertThrowsError(try HomeNetworkNews.canadianEndpoint(dates: dates, location: montreal))
        dates.market = "CA"
        let request = try XCTUnwrap(HomeNetworkNews.canadianEndpoint(dates: dates, location: montreal))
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
        let other = try XCTUnwrap(HomeNetworkNews.canadianEndpoint(dates: dates, location: nearby))
        XCTAssertEqual(request.query, other.query, "Les positions voisines utilisent le même cadre arrondi.")
        dates = ANFRArchiveDates(dates: ["2026-10-06"], current: "2026-10-06")
        dates.market = "CA"
        XCTAssertNil(try HomeNetworkNews.canadianEndpoint(dates: dates, location: montreal))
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
        let canada = try HomeNetworkNews.canadianItems(diff, around: montreal)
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
        let updated = HomeNetworkNews.items(market: "CA", location: moved, planned: nil, canadian: canada, measures: nil)
        XCTAssertNotEqual(try XCTUnwrap(updated.first).subtitle, first.subtitle)
        let feed = HomeNetworkNews.items(market: "CA", location: montreal, planned: nil, canadian: canada,
                                         measures: [testMarker("recent", at: montreal)], now: now)
        XCTAssertEqual(feed.map(\.source), [.ised, .measure])
        XCTAssertTrue(feed.last?.title.contains("LTE") == true)
        XCTAssertTrue(HomeNetworkNews.items(market: "CA", location: lyon, planned: nil, canadian: canada, measures: nil).isEmpty)
        XCTAssertTrue(HomeNetworkNews.items(market: "ES", location: montreal, planned: nil, canadian: canada, measures: nil).isEmpty)
        diff.market = "FR"
        XCTAssertThrowsError(try HomeNetworkNews.canadianItems(diff, around: montreal))
    }
}

final class HomeAreaTests: XCTestCase {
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
