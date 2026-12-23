import XCTest
@testable import SignalQuest

/// Vague 4 : fiche d'antenne, pannes, visée, raccourcis. Un test par constat qui se règle sans écran.
@MainActor
final class Wave4AntennaSheetTests: XCTestCase {
    private var savedTimeZone: TimeZone!

    override func setUp() {
        super.setUp()
        savedTimeZone = NSTimeZone.default
    }

    override func tearDown() {
        NSTimeZone.default = savedTimeZone
        super.tearDown()
    }

    // MARK: MPB-1

    /// Le bloc technique que le serveur ajoute au motif n'est jamais montré au membre.
    func testTheRadioContextBlockIsNeverShownAsTheReason() throws {
        func report(_ reason: String) throws -> AntennaReport {
            let data = try JSONSerialization.data(withJSONObject: ["id": "r1", "siteId": "102604", "reportType": "other", "reason": reason])
            return try JSONDecoder.signalQuest.decode(AntennaReport.self, from: data)
        }
        let block = "--- Contexte Radio (auto-capturé) ---\nOpérateur: ORANGE"
        XCTAssertEqual(try report("Antenne démontée\n\n" + block).reason, "Antenne démontée")
        XCTAssertNil(try report("\n\n" + block).reason)
        XCTAssertEqual(try report("Antenne démontée").reason, "Antenne démontée")
    }

    /// La seule porte du serveur vers l'opérateur d'un signalement est `radioContext.operator`.
    func testReportCarriesTheOperatorOfTheSheet() throws {
        let body = AntennaReportSubmission(
            siteId: "1", reportType: "other", currentValue: nil, suggestedValue: nil, reason: nil,
            sector: nil, sectorAzimuth: nil, radioContext: AntennaReportSubmission.operatorContext("BOUYGUES")
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any])
        let context = try XCTUnwrap(json["radioContext"] as? [String: Any])
        XCTAssertEqual(context["operator"] as? String, "BOUYGUES")
        XCTAssertEqual(Set(context.keys), ["operator"], "Aucune mesure radio : iOS n'en lit pas")
    }

    func testReportOmitsTheOperatorWhenTheSheetShowsAllOfThem() throws {
        XCTAssertNil(AntennaReportSubmission.operatorContext("ALL"))
        XCTAssertNil(AntennaReportSubmission.operatorContext(" all "))
        XCTAssertNil(AntennaReportSubmission.operatorContext("  "))
        XCTAssertNil(AntennaReportSubmission.operatorContext(nil))
        let body = AntennaReportSubmission(
            siteId: "1", reportType: "other", currentValue: nil, suggestedValue: nil, reason: nil,
            sector: nil, sectorAzimuth: nil, radioContext: nil
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any])
        XCTAssertNil(json["radioContext"])
    }

    // MARK: MPB-2

    /// Un jour du registre ne recule pas à l'ouest de Greenwich (Antilles, Guyane, Canada).
    func testDayOnlyDateIsNotShiftedByAWesternTimeZone() throws {
        let martinique = try XCTUnwrap(TimeZone(identifier: "America/Martinique"))
        NSTimeZone.default = martinique
        let shown = try XCTUnwrap(SignalFormatters.date("2019-04-01"))
        let utc = DateFormatter()
        utc.dateStyle = .medium
        utc.timeStyle = .none
        utc.timeZone = TimeZone(secondsFromGMT: 0)
        let expected = utc.string(from: try XCTUnwrap(SQDateParsing.parse("2019-04-01")))
        XCTAssertEqual(shown, expected)
        XCTAssertNotEqual(shown, SignalFormatters.date("2019-03-31"))
    }

    func testDayOnlyDetection() {
        XCTAssertTrue(SignalFormatters.isDayOnly("2019-04-01"))
        XCTAssertTrue(SignalFormatters.isDayOnly(" 2019-04-01 "))
        XCTAssertFalse(SignalFormatters.isDayOnly("2019-04-01T10:00:00Z"))
        XCTAssertFalse(SignalFormatters.isDayOnly("2019-04-0a"))
        XCTAssertFalse(SignalFormatters.isDayOnly("01/04/2019"))
    }

    // MARK: FIC-1

    /// Au Canada, la fiche relit les identifications sous la clé où elle les écrit.
    func testCanadianSheetReadsUnderTheWriteKey() throws {
        let hex = "3f2a9c1e4b5d6f708192a3b4c5d6e7f801234567"
        let canadian = try JSONDecoder().decode(AntennaSite.self, from: Data("""
        { "sup_id": "M1229", "site_key": "\(hex)", "latitude": 45.5, "longitude": -73.6 }
        """.utf8))
        XCTAssertEqual(canadian.readSiteId(market: "CA"), hex)
        XCTAssertEqual(canadian.readSiteId(market: "ca"), hex)
        XCTAssertEqual(canadian.readSiteId(market: "CA"), canadian.writeSiteId)

        let french = try JSONDecoder().decode(AntennaSite.self, from: Data("""
        { "sup_id": "1002637", "latitude": 44.06, "longitude": 5.9 }
        """.utf8))
        XCTAssertEqual(french.readSiteId(market: "FR"), "1002637")
    }

    // MARK: FIC-7

    /// Voter ne relit que la ligne touchée : la liste garde sa place et n'est pas redemandée.
    func testVoteReplacesOnlyTheVotedRow() async throws {
        let feed = VotingFeed(
            rows: [try Self.outage("o1", confirms: 0), try Self.outage("o2", confirms: 1), try Self.outage("o3", confirms: 2)],
            refreshed: try Self.outage("o2", confirms: 2)
        )
        let model = CommunityOutagesListViewModel(service: feed, markets: NoMarkets(), marketCode: "FR")
        await model.reload()
        XCTAssertEqual(model.outages.map(\.id), ["o1", "o2", "o3"])

        await model.vote(outageId: "o2", kind: "confirm")

        XCTAssertEqual(model.outages.map(\.id), ["o1", "o2", "o3"], "L'ordre et la position ne bougent pas")
        XCTAssertEqual(model.outages.map(\.confirmCount), [0, 2, 2])
        let feedCalls = await feed.feedCalls
        XCTAssertEqual(feedCalls, 1, "La liste n'est pas relue depuis le haut")
    }

    /// Un vote qui rétablit ou referme la panne peut la sortir de la liste : le serveur le dit.
    func testVoteThatChangesTheStateReadsTheListAgain() async throws {
        let feed = VotingFeed(
            rows: [try Self.outage("o1", confirms: 0), try Self.outage("o2", confirms: 1)],
            refreshed: try Self.outage("o2", confirms: 2, state: "resolved")
        )
        let model = CommunityOutagesListViewModel(service: feed, markets: NoMarkets(), marketCode: "FR")
        await model.reload()
        await model.vote(outageId: "o2", kind: "repaired")
        let feedCalls = await feed.feedCalls
        XCTAssertEqual(feedCalls, 2)
    }

    func testVoteFallsBackToTheWholeListWhenTheRowCannotBeRead() async throws {
        let feed = VotingFeed(rows: [try Self.outage("o1", confirms: 0), try Self.outage("o2", confirms: 1)], refreshed: nil)
        let model = CommunityOutagesListViewModel(service: feed, markets: NoMarkets(), marketCode: "FR")
        await model.reload()
        await model.vote(outageId: "o2", kind: "confirm")
        let feedCalls = await feed.feedCalls
        XCTAssertEqual(feedCalls, 2)
    }

    // MARK: FIN-5

    /// « Déjà dans tes lieux » : le lieu posé à la position de la panne est retrouvé par son nom.
    func testExistingPlaceIsFoundAtTheOutagePosition() async throws {
        let outage = try Self.outage("o1", confirms: 0)
        let zones = StoredZones(stored: [
            PrivacyZone(id: "z1", name: "Travail", latitude: 48.0, longitude: 2.0),
            PrivacyZone(id: "z2", name: "Maison", latitude: outage.latitude, longitude: outage.longitude),
        ])
        let found = await OutageWatchPlace.existingPlace(for: outage, in: zones)
        XCTAssertEqual(found, OutagePlaceRef(zoneId: "z2", name: "Maison"))

        let none = await OutageWatchPlace.existingPlace(for: outage, in: StoredZones(stored: []))
        XCTAssertNil(none)
    }

    // MARK: FIN-16

    /// 10 km de chaque côté : 100 000 000 / (2 · 4/3 · 6 371 000) ≈ 5,89 m.
    func testEarthBulgeUsesTheStandardRefraction() {
        XCTAssertEqual(AntennaSightGeometry.earthBulgeMeters(d1: 10_000, d2: 10_000), 5.886, accuracy: 0.01)
        XCTAssertEqual(AntennaSightGeometry.earthBulgeMeters(d1: 5_000, d2: 5_000), 1.472, accuracy: 0.01)
        XCTAssertEqual(AntennaSightGeometry.earthBulgeMeters(d1: 15_000, d2: 15_000), 13.24, accuracy: 0.05)
        XCTAssertEqual(AntennaSightGeometry.earthBulgeMeters(d1: 0, d2: 20_000), 0)
        XCTAssertEqual(AntennaSightGeometry.earthBulgeMeters(d1: 20_000, d2: 0), 0)
    }

    func testSightLineDipsByTheBulgeInTheMiddleOnly() throws {
        let profile = AntennaSightGeometry.buildProfile(
            distanceMeters: 20_000, groundElevations: Array(repeating: 0, count: 11),
            clutterHeights: [], antennaHeightMeters: 30, frequencyMhz: 2100
        )
        let first = try XCTUnwrap(profile.first), last = try XCTUnwrap(profile.last)
        XCTAssertEqual(first.sightLineMeters, AntennaSightGeometry.observerHeightMeters, accuracy: 0.001)
        XCTAssertEqual(last.sightLineMeters, 30, accuracy: 0.001)
        let middle = profile[5]
        XCTAssertEqual(middle.sightLineMeters, (1.5 + 30) / 2 - 5.886, accuracy: 0.02)
    }

    /// Une crête de 25 m à 30 km : sous la droite (30,75 m), mais pas sous la droite corrigée de la Terre (17,5 m).
    func testALongSightIsBlockedByARidgeThatTheStraightLineWouldClear() throws {
        var ground: [Double?] = Array(repeating: 0, count: 11)
        ground[5] = 25
        let profile = AntennaSightGeometry.buildProfile(
            distanceMeters: 30_000, groundElevations: ground, clutterHeights: [],
            antennaHeightMeters: 60, frequencyMhz: 2100
        )
        let verdict = try XCTUnwrap(AntennaSightGeometry.verdict(for: profile, includesBuildings: false))
        XCTAssertEqual(verdict.level, .blocked)
    }

    // MARK: AG1-1

    func testAFailedReadIsNeverShownAsNoValidation() async {
        let failing = ValidationsViewModel(siteId: "1", operatorName: nil, service: StubValidations(result: .failure(URLError(.notConnectedToInternet))))
        await failing.load()
        guard case .failed = failing.display else { return XCTFail("attendu : erreur, obtenu \(failing.display)") }

        let empty = ValidationsViewModel(siteId: "1", operatorName: nil, service: StubValidations(result: .success(Self.noValidations())))
        await empty.load()
        XCTAssertEqual(empty.display, .empty)

        let before = ValidationsViewModel(siteId: "1", operatorName: nil, service: StubValidations(result: .success(Self.noValidations())))
        XCTAssertEqual(before.display, .loading)
    }

    // MARK: REL-2

    func testRowSpeechNeverSaysPlannedZeroWhereTheMarketHasNoProjects() {
        let item = ANFRZoneOperator(key: "BELL", active: 12, planned: 77, generations: ANFRZoneGenerations(g2: 0, g3: 1, g4: 3, g5: 4))
        let noProjects = ANFRZoneCapabilities(generations: true, bands: false, planned: false)
        let spoken = ZoneOperatorSpeech.row(name: "Bell", item: item, leads: [], capabilities: noProjects)
        XCTAssertFalse(spoken.contains("77"))
        XCTAssertTrue(spoken.contains("12"))
        XCTAssertTrue(spoken.contains("4G 3"))

        let withProjects = ZoneOperatorSpeech.row(name: "Orange", item: item, leads: [], capabilities: .all)
        XCTAssertTrue(withProjects.contains("77"))
    }

    // MARK: NC1-2

    func testShortcutSubtitleNamesEveryFollowedOperatorAndTheCountry() throws {
        let registryURL = try XCTUnwrap(Bundle.main.url(forResource: "market_registry_fallback", withExtension: "json"))
        let registry = try JSONDecoder.signalQuest.decode(MarketRegistryPayload.self, from: Data(contentsOf: registryURL))
        let bouygues = FavoriteAntenna(siteId: "37199", market: "FR", operator: "BOUYGUES")
        let orange = FavoriteAntenna(siteId: "37199", market: "FR", operator: "ORANGE")
        let country = Locale.current.localizedString(forRegionCode: "FR") ?? "FR"
        let subtitle = FollowedAntennaEntity(bouygues, siblings: [bouygues, orange], registry: registry).subtitle
        XCTAssertTrue(subtitle.hasPrefix("Bouygues"), subtitle)
        XCTAssertTrue(subtitle.contains(", Orange"), subtitle)
        XCTAssertFalse(subtitle.contains("BOUYGUES"), subtitle)
        XCTAssertTrue(subtitle.hasSuffix(" · \(country)"), subtitle)
        // Un autre marché ne se mêle pas au suivi du site.
        let canada = FavoriteAntenna(siteId: "37199", market: "CA", operator: "BELL")
        XCTAssertFalse(FollowedAntennaEntity(bouygues, siblings: [bouygues, canada], registry: registry).subtitle.contains("Bell"))
    }

    // MARK: UI-34

    /// Le serveur envoie le nom complet : « 5G NR 2100 » ne devient pas « 5G 5G NR 2100 ».
    func testPlannedBandsKeepTheServerName() throws {
        let core = try JSONDecoder.signalQuest.decode(AntennaCoreDetails.self, from: Data("""
        {
          "id": "1", "supId": "1", "anfrCode": "0380123", "lat": 45.18, "lng": 5.72,
          "operators": ["SFR"], "technologies": ["4G"], "azimuts": [30], "frequencyBands": ["LTE 700"],
          "technologiesInProject": {"lte": ["LTE 800"], "5g": ["5G NR 2100"]},
          "siteInfo": {"supportType": "Pylône"}
        }
        """.utf8))
        XCTAssertEqual(core.technologiesInProject, ["5G NR 2100", "LTE 800"])
    }

    // MARK: UI-4

    func testPlaceNamesAreWrittenLikeTheAddress() {
        XCTAssertEqual(OutageDetailSheet.placeName("ST-ETIENNE-SUR-CHALARONNE"), "St-Etienne-sur-Chalaronne")
        XCTAssertEqual(OutageDetailSheet.placeName("St-Etienne-Sur-Chalaronne"), "St-Etienne-sur-Chalaronne")
        XCTAssertEqual(OutageDetailSheet.placeName("AUVERGNE-RHONE-ALPES"), "Auvergne-Rhone-Alpes")
        XCTAssertNil(OutageDetailSheet.placeName("  "))
        XCTAssertNil(OutageDetailSheet.placeName(nil))
        XCTAssertEqual(
            OutageDetailSheet.placeSuffix(department: "AIN", region: "AUVERGNE-RHONE-ALPES"),
            " · Ain · Auvergne-Rhone-Alpes"
        )
        XCTAssertEqual(OutageDetailSheet.placeSuffix(department: nil, region: ""), "")
    }

    // MARK: Outils

    private static func outage(_ id: String, confirms: Int, state: String = "reported") throws -> CommunityOutage {
        let json = #"{"id":"\#(id)","targetKind":"anfr","targetId":"900001","marketCode":"FR","operatorKey":"SFR","latitude":45.7,"longitude":4.8,"state":"\#(state)","severity":"down","confirmCount":\#(confirms)}"#
        return try JSONDecoder.signalQuest.decode(CommunityOutage.self, from: Data(json.utf8))
    }

    private static func noValidations() -> SiteValidations {
        // Les listes absentes se lisent vides.
        try! JSONDecoder.signalQuest.decode(SiteValidations.self, from: Data("{}".utf8))
    }
}

private actor VotingFeed: CommunityOutageServicing {
    let rows: [CommunityOutage]
    let refreshed: CommunityOutage?
    private(set) var feedCalls = 0
    init(rows: [CommunityOutage], refreshed: CommunityOutage?) {
        self.rows = rows
        self.refreshed = refreshed
    }
    func outages(forSiteId siteId: String, targetKind: String, marketCode: String, operatorKey: String?) async throws -> [CommunityOutage] { [] }
    func outages(in bounds: MapBounds, marketCode: String, operatorKey: String?) async throws -> [CommunityOutage] { [] }
    func feed(scope: OutageFeedScope, filter: OutageFeedFilter, offset: Int, limit: Int) async throws -> (outages: [CommunityOutage], hasMore: Bool) {
        feedCalls += 1
        return (rows, false)
    }
    func detail(outageId: String) async throws -> CommunityOutage {
        guard let refreshed else { throw URLError(.notConnectedToInternet) }
        return refreshed
    }
    func report(_ request: OutageReportRequest) async throws -> OutageWriteResponse { throw URLError(.badURL) }
    func vote(outageId: String, kind: String, latitude: Double?, longitude: Double?, accuracyMeters: Double?) async throws -> OutageWriteResponse {
        try JSONDecoder.signalQuest.decode(OutageWriteResponse.self, from: Data("{}".utf8))
    }
    func close(outageId: String) async throws -> OutageWriteResponse { throw URLError(.badURL) }
}

private struct NoMarkets: MarketRegistryServicing {
    func registry() async -> MarketRegistryPayload { .empty }
    func market(forCode code: String?) async -> MarketRegistryEntry? { nil }
    func marketForLocation(latitude: Double, longitude: Double) async -> MarketRegistryEntry? { nil }
    func marketAreaContainsLocation(marketCode: String?, latitude: Double, longitude: Double) -> Bool { false }
    func franceHysteresisContains(latitude: Double, longitude: Double) -> Bool { false }
}

private struct StoredZones: PrivacyServicing {
    let stored: [PrivacyZone]
    func scoped(to session: LocalAccountSession) -> any PrivacyServicing { self }
    func get() async throws -> SocialPrivacy { throw URLError(.badURL) }
    func update(_ patch: UpdatePrivacyRequest) async throws -> SocialPrivacy { throw URLError(.badURL) }
    func preferences() async throws -> UserPreferences { throw URLError(.badURL) }
    func updatePreferences(_ patch: UserPreferencesPatch) async throws -> UserPreferences { throw URLError(.badURL) }
    func zones() async throws -> [PrivacyZone] { stored }
    func createZone(_ request: CreatePrivacyZoneRequest) async throws -> PrivacyZone { throw URLError(.badURL) }
    func updateZone(_ patch: UpdatePrivacyZoneRequest) async throws -> PrivacyZone { throw URLError(.badURL) }
    func deleteZone(id: String) async throws {}
}

private struct StubValidations: ValidationsServicing {
    let result: Result<SiteValidations, Error>
    func validations(siteId: String) async throws -> SiteValidations { try result.get() }
    func vote(siteId: String, type: String, value: String, operatorName: String?, tech: String?, action: String) async throws {}
}
