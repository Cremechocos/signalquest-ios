import XCTest
@testable import SignalQuest

/// Vague 4, lot ANFR : bandes d'un opérateur, « Avec projeté » sur les régions,
/// relevé incomplet, « Réessayer » de la carte du Canada, dates sans fuseau.
@MainActor
final class Wave4ANFRTests: XCTestCase {
    private var savedTimeZone: TimeZone!

    override func setUp() {
        super.setUp()
        savedTimeZone = NSTimeZone.default
    }

    override func tearDown() {
        NSTimeZone.default = savedTimeZone
        super.tearDown()
    }

    private final class Stub: ANFRServicing, @unchecked Sendable {
        private let lock = NSLock()
        private var datesAvailable = false
        private var recorded: [String] = []
        var diff: ANFRMapDiff?
        var diffCalls: [String] { lock.withLock { recorded } }
        func makeDatesAvailable() { lock.withLock { datesAvailable = true } }

        func current() async throws -> ANFRDataset { throw URLError(.unsupportedURL) }
        func archives() async throws -> [ANFRDataset] { throw URLError(.unsupportedURL) }
        func search(query: String) async throws -> [AntennaSite] { throw URLError(.unsupportedURL) }
        func siteHistory(supId: String) async throws -> ANFRSiteHistory { throw URLError(.unsupportedURL) }
        func stats() async throws -> ANFRStats { throw URLError(.unsupportedURL) }
        func bandStats(weeks: Int?, generation: String?, operatorKey: String?) async throws -> ANFRBandStats {
            throw URLError(.unsupportedURL)
        }
        func mapSnapshot(date: String?) async throws -> ANFRMapSnapshot { throw URLError(.unsupportedURL) }
        func archiveDates() async throws -> ANFRArchiveDates { throw URLError(.unsupportedURL) }
        func archiveDates(market: ANFRMapMarket) async throws -> ANFRArchiveDates {
            guard lock.withLock({ datesAvailable }) else { throw URLError(.notConnectedToInternet) }
            return ANFRArchiveDates(dates: ["2026-10-06", "2026-09-01"], current: "2026-10-06")
        }
        func mapDiff(from: String, to: String?, market: ANFRMapMarket) async throws -> ANFRMapDiff {
            lock.withLock { recorded.append("\(market.rawValue)|\(from)|\(to ?? "current")") }
            guard let diff else { throw URLError(.unsupportedURL) }
            return diff
        }
    }

    // MARK: Statistiques

    private func latest(_ band: String, operational: Int, total: Int) -> ANFRStatsLatest {
        ANFRStatsLatest(date: "2026-10-22", operatorKey: ANFROperator.orange.apiKey, operatorLabel: "Orange", band: band,
                        bandLabel: "libellé serveur \(band)", technology: "4G", operational: operational, projected: total - operational,
                        total: total, deltaOperational: 0, deltaTotal: 0)
    }

    private func territory(_ key: String, operational: Int, total: Int) -> ANFRTerritoryMetric {
        ANFRTerritoryMetric(key: key, label: key, operatorKey: ANFROperator.orange.apiKey, band: "4g", technology: "4G",
                            operational: operational, total: total)
    }

    private func model(latest: [ANFRStatsLatest] = [], regions: [ANFRTerritoryMetric] = []) -> ANFRStatsViewModel {
        let model = ANFRStatsViewModel(service: Stub())
        model.stats = ANFRStats(latestDate: "2026-10-22", series: [], latest: latest, regions: regions, market: "FR")
        return model
    }

    /// La carte « Bandes » liste toutes les bandes de l'opérateur, pas seulement celle du filtre.
    func testBandCardListsEveryBandOfTheOperator() {
        let model = model(latest: [
            latest("4g", operational: 1_000, total: 1_100),
            latest("n78", operational: 500, total: 900),
            latest("n1", operational: 0, total: 0),
            latest("n28", operational: 700, total: 700),
            latest("all", operational: 9_000, total: 9_000)
        ])
        XCTAssertEqual(model.selectedFilter.key, "4g")
        XCTAssertEqual(model.bandBreakdown.map(\.band), ["4g", "n28", "n78"], "plus fournie d'abord, sans ligne à zéro")
        model.showProjected = true
        XCTAssertEqual(model.bandBreakdown.map(\.band), ["4g", "n78", "n28"], "le même décompte que le reste de l'écran")
        XCTAssertEqual(model.bandName(latest("n78", operational: 1, total: 1)), ANFRFilterType.france[1].label,
                       "le nom de la pastille, pas le libellé du serveur")
    }

    /// « Avec projeté » change aussi le classement des régions.
    func testProjectedAlsoRanksTheRegions() {
        let model = model(regions: [territory("A", operational: 100, total: 100), territory("B", operational: 80, total: 300)])
        XCTAssertEqual(model.topTerritories.map(\.key), ["A", "B"])
        model.showProjected = true
        XCTAssertEqual(model.topTerritories.map(\.key), ["B", "A"])
        XCTAssertEqual(model.topTerritories.first?.count(projected: true), 300)
    }

    private func decode(meta: [String: Any]) throws -> ANFRStats {
        let object: [String: Any] = ["meta": meta, "national": ["series": [], "latest": []]]
        return try JSONDecoder().decode(ANFRStats.self, from: JSONSerialization.data(withJSONObject: object))
    }

    func testPartialStatsAreFlagged() throws {
        XCTAssertTrue(try decode(meta: ["latestDate": "2026-10-22", "partial": true]).isPartial)
        XCTAssertFalse(try decode(meta: ["latestDate": "2026-10-22", "partial": false]).isPartial)
        XCTAssertFalse(try decode(meta: ["latestDate": "2026-10-22"]).isPartial)
    }

    // MARK: Carte du Canada

    /// Un seul « Réessayer » suffit quand la liste des dates avait manqué.
    func testRetryReadsTheDatesBeforeTheCanadianMonth() async throws {
        let diff = try JSONDecoder.signalQuest.decode(ANFRMapDiff.self, from: Data(ISEDChangesMapTests.fixture.utf8))
        let service = Stub()
        service.diff = diff
        let model = ANFRMapViewModel(service: service, market: .ca)
        await model.load()
        XCTAssertNotNil(model.errorMessage, "sans dates, pas d'extrait précédent")
        XCTAssertTrue(service.diffCalls.isEmpty)

        service.makeDatesAvailable()
        await model.reload()
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(service.diffCalls, ["CA|2026-09-01|current"])
        XCTAssertEqual(model.filteredSites.count, 5)
    }

    // MARK: Dates sans fuseau

    /// Un jour du relevé reste ce jour-là sur un appareil à l'ouest de Greenwich.
    func testSurveyDatesDoNotDependOnTheDeviceTimeZone() throws {
        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "America/Martinique"))
        let date = try XCTUnwrap(ANFRDateParser.date(from: "2019-04-01"))
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let parts = utc.dateComponents([.year, .month, .day], from: date)
        XCTAssertEqual([parts.year, parts.month, parts.day], [2019, 4, 1])

        let said = try XCTUnwrap(ANFRText.date("2019-04-01"))
        XCTAssertFalse(said.contains("31"), said)
        XCTAssertTrue(said.contains("2019"), said)
        XCTAssertEqual(try XCTUnwrap(ANFRText.date("2019-04-01T00:00:00Z")), said, "l'heure éventuelle est ignorée")
    }
}
