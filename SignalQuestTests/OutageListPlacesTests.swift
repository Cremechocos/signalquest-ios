import XCTest
import CoreLocation
@testable import SignalQuest

/// L33 : la liste des pannes filtrée par lieu et par opérateur, et « Surveiller cette zone ».
@MainActor
final class OutageListPlacesTests: XCTestCase {

    // MARK: - Près de moi

    /// Le cadre ne porte qu'une maille de 0,1° (environ 11 km) : deux positions de la même maille
    /// envoient exactement le même cadre, et ce cadre couvre toujours les 10 km autour de chacune.
    func testNearMeFrameHidesThePositionAndStillCoversTenKilometres() throws {
        let frame = try XCTUnwrap(OutageNearMeArea.bounds(latitude: 45.764, longitude: 4.836))
        XCTAssertEqual(frame, MapBounds(north: 45.94, south: 45.66, east: 4.98, west: 4.62))
        XCTAssertEqual(OutageNearMeArea.bounds(latitude: 45.79, longitude: 4.81), frame)

        for (latitude, longitude) in [(45.751, 4.751), (45.849, 4.849), (45.764, 4.836), (45.751, 4.849)] {
            let around = try XCTUnwrap(OutageNearMeArea.bounds(latitude: latitude, longitude: longitude))
            let latitudeDelta = 10_000 / 111_320.0
            let longitudeDelta = 10_000 / (111_320 * cos(latitude * .pi / 180))
            XCTAssertLessThanOrEqual(around.south, latitude - latitudeDelta)
            XCTAssertGreaterThanOrEqual(around.north, latitude + latitudeDelta)
            XCTAssertLessThanOrEqual(around.west, longitude - longitudeDelta)
            XCTAssertGreaterThanOrEqual(around.east, longitude + longitudeDelta)
        }

        XCTAssertNil(OutageNearMeArea.bounds(latitude: .nan, longitude: 4.8))
        XCTAssertNil(OutageNearMeArea.bounds(latitude: 91, longitude: 4.8))

        // Deux décimales dans l'URL, jamais la position elle-même.
        let items = OutageFeedFilter(bounds: frame).queryItems
        XCTAssertEqual(items, [
            URLQueryItem(name: "south", value: "45.66"), URLQueryItem(name: "west", value: "4.62"),
            URLQueryItem(name: "north", value: "45.94"), URLQueryItem(name: "east", value: "4.98"),
        ])
    }

    /// Une clé d'opérateur n'a de sens que dans son marché : elle ne part jamais seule.
    func testOperatorAlwaysTravelsWithItsMarket() {
        XCTAssertEqual(OutageFeedFilter(marketCode: "FR", operatorKey: "SFR").queryItems, [
            URLQueryItem(name: "marketCode", value: "FR"), URLQueryItem(name: "operatorKey", value: "SFR"),
        ])
        XCTAssertTrue(OutageFeedFilter(marketCode: nil, operatorKey: "SFR").queryItems.isEmpty)
        XCTAssertTrue(OutageFeedFilter(marketCode: "FR", operatorKey: "ALL").queryItems.isEmpty)
        XCTAssertTrue(OutageFeedFilter.none.queryItems.isEmpty)
    }

    func testNearMeSendsTheCoarseFrameAndFallsBackWithoutPosition() async throws {
        let feed = RecordingOutageFeed()
        let position = PositionBox(CLLocation(latitude: 45.764, longitude: 4.836))
        let model = CommunityOutagesListViewModel(
            service: feed, markets: EmptyMarkets(), marketCode: "FR", locate: { position.location }
        )
        model.placeFilter = .nearMe
        try await waitUntil { await feed.filters.contains { $0.bounds != nil } }
        let sent = await feed.filters
        XCTAssertEqual(sent.last?.bounds, MapBounds(north: 45.94, south: 45.66, east: 4.98, west: 4.62))

        // Sans position : retour à « Partout », la phrase le dit, et rien n'est demandé comme
        // « proche » sans cadre.
        position.location = nil
        model.placeFilter = .everywhere
        model.placeFilter = .nearMe
        try await waitUntil { model.placeFilter == .everywhere && model.filterNotice != nil }
        try await waitUntil { await feed.filters.last?.bounds == nil }
        XCTAssertNotNil(model.filterNotice)
    }

    func testOperatorFilterTravelsWithTheMapMarket() async throws {
        let feed = RecordingOutageFeed()
        let model = CommunityOutagesListViewModel(service: feed, markets: EmptyMarkets(), marketCode: "FR")
        model.operatorFilter = "SFR"
        try await waitUntil { await feed.filters.last?.operatorKey == "SFR" }
        let last = await feed.filters.last
        XCTAssertEqual(last?.marketCode, "FR")
        XCTAssertNil(last?.bounds)
    }

    // MARK: - Mes lieux (places-v1, servi le 15/12)

    /// Un lieu part par son identifiant seul : ni cadre ni position dans l'URL, et jamais les
    /// deux formes ensemble (le serveur les refuse en 400).
    func testAPlaceFilterSendsOnlyItsIdentifier() throws {
        let frame = try XCTUnwrap(OutageNearMeArea.bounds(latitude: 45.764, longitude: 4.836))
        XCTAssertEqual(OutageFeedFilter(bounds: frame, placeId: "z1").queryItems, [URLQueryItem(name: "place", value: "z1")])
        XCTAssertEqual(OutageFeedFilter(bounds: frame, allMyPlaces: true).queryItems, [URLQueryItem(name: "places", value: "mine")])
        XCTAssertEqual(OutageFeedFilter(marketCode: "FR", operatorKey: "SFR", allMyPlaces: true, placeId: "z1").queryItems, [
            URLQueryItem(name: "place", value: "z1"),
            URLQueryItem(name: "marketCode", value: "FR"), URLQueryItem(name: "operatorKey", value: "SFR"),
        ])
    }

    /// Seuls les lieux qui préviennent sont proposés : un autre rendrait une liste vide.
    func testOnlyPlacesThatAlertAreOfferedAndAskedByIdentifier() async throws {
        let feed = RecordingOutageFeed()
        let zones = ZoneRecorder(outcome: .success(created: true), stored: [
            PrivacyZone(id: "z1", name: "Travail", servesAlerts: true),
            PrivacyZone(id: "z2", name: "Suggestion", servesAlerts: false),
            PrivacyZone(id: "z3", name: "Serveur ancien"),
            PrivacyZone(id: "z4", name: "Inactif", isActive: false, servesAlerts: true),
        ])
        let model = CommunityOutagesListViewModel(
            service: feed, markets: EmptyMarkets(), zones: zones, marketCode: "FR", hasAccount: { true }
        )
        await model.reload()
        XCTAssertEqual(model.alertPlaces, [OutagePlaceRef(zoneId: "z1", name: "Travail")])

        model.placeFilter = .place(OutagePlaceRef(zoneId: "z1", name: "Travail"))
        try await waitUntil { await feed.filters.last?.placeId == "z1" }
        let placeBounds = await feed.filters.last?.bounds
        XCTAssertNil(placeBounds)
        model.placeFilter = .allMyPlaces
        try await waitUntil { await feed.filters.last?.allMyPlaces == true }

        let guest = CommunityOutagesListViewModel(
            service: RecordingOutageFeed(), markets: EmptyMarkets(), zones: zones, marketCode: "FR", hasAccount: { false }
        )
        await guest.reload()
        XCTAssertTrue(guest.alertPlaces.isEmpty)
    }

    // MARK: - Nom du lieu surveillé

    func testCityIsReadAfterTheFrenchPostalCode() {
        XCTAssertEqual(OutageWatchPlace.city(in: "1 rue de la République, 69001 Lyon"), "Lyon")
        XCTAssertEqual(OutageWatchPlace.city(in: "3 place du Marché, 69002 Lyon, France"), "Lyon")
        XCTAssertEqual(OutageWatchPlace.city(in: "Route de la Plage, 97100 Basse-Terre"), "Basse-Terre")
        XCTAssertEqual(OutageWatchPlace.city(in: "69001 Lyon"), "Lyon")
        XCTAssertNil(OutageWatchPlace.city(in: "Route des Crêtes"))
        XCTAssertNil(OutageWatchPlace.city(in: nil))
    }

    /// Un lieu de SUIVI : 500 m au point de la panne, qui ne masque aucun speedtest.
    func testWatchRequestIsAFollowPlaceThatHidesNothing() throws {
        let outage = try Self.outage(address: "1 rue de la République, 69001 Lyon")
        let request = OutageWatchPlace.request(for: outage)
        XCTAssertEqual(request.type, "custom")
        XCTAssertEqual(request.radius, 500)
        XCTAssertFalse(request.hideSpeedtestsOnMap)
        XCTAssertEqual(request.latitude, 45.7)
        XCTAssertEqual(request.longitude, 4.8)
        XCTAssertTrue(request.name.hasSuffix("Lyon"))

        guard Bundle.main.preferredLocalizations.first == "fr" else { return }
        XCTAssertEqual(request.name, "Autour de Lyon")
        XCTAssertEqual(OutageWatchPlace.name(for: try Self.outage(address: "2 rue Haute, 49000 Angers")), "Autour d’Angers")
        XCTAssertEqual(OutageWatchPlace.name(for: try Self.outage(address: nil)), "Autour de la panne")
    }

    // MARK: - inMyPlaces

    func testServedPlaceIsReadAndNeverLosesTheOutage() throws {
        let served = try Self.outage(extra: #","inMyPlaces":{"zoneId":"z1","name":"Travail"}"#)
        XCTAssertEqual(served.inMyPlaces, OutagePlaceRef(zoneId: "z1", name: "Travail"))
        XCTAssertNil(try Self.outage(extra: #","inMyPlaces":null"#).inMyPlaces)
        let broken = try Self.outage(extra: #","inMyPlaces":{"zoneId":"","name":"Travail"}"#)
        XCTAssertNil(broken.inMyPlaces)
        XCTAssertEqual(broken.id, "o1")
        XCTAssertNil(try Self.outage().inMyPlaces)
    }

    // MARK: - Surveiller cette zone

    func testWatchCreatesAFollowPlaceAndUndoRemovesIt() async throws {
        let zones = ZoneRecorder(outcome: .success(created: true))
        let model = Self.model(zones: zones)
        let outage = try Self.outage(address: "1 rue de la République, 69001 Lyon")

        let outcome = await model.watch(outage)
        guard case .created(let place)? = outcome else { return XCTFail("attendu : créé, reçu \(String(describing: outcome))") }
        XCTAssertEqual(place.zoneId, "z9")
        XCTAssertEqual(model.placeRef(for: outage), place)
        let sent = await zones.created
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.radius, 500)
        XCTAssertEqual(sent.first?.hideSpeedtestsOnMap, false)

        // Le lieu existe : un second appui ne crée pas de doublon.
        let secondTap = await model.watch(outage)
        XCTAssertNil(secondTap)
        let afterSecondTap = await zones.created
        XCTAssertEqual(afterSecondTap.count, 1)

        let undoFailure = await model.undoWatch(outageId: outage.id, place: place)
        XCTAssertNil(undoFailure)
        let deleted = await zones.deleted
        XCTAssertEqual(deleted, ["z9"])
        XCTAssertNil(model.placeRef(for: outage))
    }

    /// `action: "updated"` : le serveur a confirmé une suggestion qui existait déjà. « Annuler »
    /// la supprimerait : l'issue n'en propose donc pas.
    func testAConfirmedSuggestionIsNotOfferedForUndo() async throws {
        let model = Self.model(zones: ZoneRecorder(outcome: .success(created: false)))
        guard case .confirmed? = await model.watch(try Self.outage()) else { return XCTFail("attendu : confirmé") }
        let silent = Self.model(zones: ZoneRecorder(outcome: .success(created: nil)))
        guard case .added? = await silent.watch(try Self.outage()) else { return XCTFail("attendu : ajouté sans annulation") }
    }

    func testServerRefusalsAreNamed() async throws {
        let existing = Self.model(zones: ZoneRecorder(outcome: .failure("ZONE_ALREADY_EXISTS")))
        let already = await existing.watch(try Self.outage())
        XCTAssertEqual(already, .alreadyThere)
        let full = Self.model(zones: ZoneRecorder(outcome: .failure("ZONE_LIMIT_REACHED")))
        let limit = await full.watch(try Self.outage())
        XCTAssertEqual(limit, .limitReached)
        let other = Self.model(zones: ZoneRecorder(outcome: .failure("INTERNAL_ERROR")))
        guard case .failed? = await other.watch(try Self.outage()) else { return XCTFail("attendu : échec") }
    }

    func testAGuestOrAServedPlaceHasNoWatchButton() async throws {
        let zones = ZoneRecorder(outcome: .success(created: true))
        let guest = CommunityOutagesListViewModel(
            service: RecordingOutageFeed(), markets: EmptyMarkets(), zones: zones, marketCode: "FR", hasAccount: { false }
        )
        XCTAssertFalse(guest.canWatch)
        let guestOutcome = await guest.watch(try Self.outage())
        XCTAssertNil(guestOutcome)

        let member = Self.model(zones: zones)
        let served = try Self.outage(extra: #","inMyPlaces":{"zoneId":"z1","name":"Travail"}"#)
        XCTAssertEqual(member.placeRef(for: served)?.name, "Travail")
        let servedOutcome = await member.watch(served)
        XCTAssertNil(servedOutcome)
        let created = await zones.created
        XCTAssertTrue(created.isEmpty)
    }

    // MARK: - Geste partagé par la liste et la feuille

    /// La feuille d'une panne et la liste lisent la même issue : seul un lieu CRÉÉ s'annule.
    func testTheSharedWatchOnlyUndoesACreation() async throws {
        let place = OutagePlaceRef(zoneId: "z9", name: "Autour de Lyon")
        XCTAssertTrue(OutageWatchOutcome.created(place).canUndo)
        XCTAssertNotNil(OutageWatchOutcome.created(place).title)
        for outcome in [OutageWatchOutcome.confirmed(place), .added(place), .alreadyThere, .limitReached, .failed("x")] {
            XCTAssertFalse(outcome.canUndo, "\(outcome)")
            XCTAssertNil(outcome.title, "\(outcome)")
        }
        XCTAssertEqual(OutageWatchOutcome.confirmed(place).place, place)
        XCTAssertNil(OutageWatchOutcome.limitReached.place)
        XCTAssertEqual(OutageWatchOutcome.limitReached.variant, .warning)
        XCTAssertEqual(OutageWatchOutcome.failed("x").message, "x")

        let zones = ZoneRecorder(outcome: .success(created: true))
        let created = await OutageWatchPlace.create(for: try Self.outage(), in: zones)
        XCTAssertEqual(created?.canUndo, true)
        let undoFailure = await OutageWatchPlace.undo(place, in: zones)
        XCTAssertNil(undoFailure)
        let deleted = await zones.deleted
        XCTAssertEqual(deleted, ["z9"])
        let confirmed = await OutageWatchPlace.create(for: try Self.outage(), in: ZoneRecorder(outcome: .success(created: false)))
        XCTAssertEqual(confirmed?.canUndo, false)
        let full = await OutageWatchPlace.create(for: try Self.outage(), in: ZoneRecorder(outcome: .failure("ZONE_LIMIT_REACHED")))
        XCTAssertEqual(full, .limitReached)

        guard Bundle.main.preferredLocalizations.first == "fr" else { return }
        XCTAssertEqual(OutageWatchOutcome.created(place).title, "« Autour de Lyon » ajouté à tes lieux")
        XCTAssertEqual(OutageWatchOutcome.alreadyThere.message, "Déjà dans tes lieux.")
    }

    // MARK: - Règle des alertes (15/12, « Proposer de les allumer »)

    /// On ne promet l'alerte que si la lecture a répondu ET que tout est allumé.
    func testAlertsArePromisedOnlyWhenEverythingIsOn() async {
        func check(_ down: Bool, _ degraded: Bool, push: Bool?, fails: Bool = false) -> OutageAlertCheck {
            OutageAlertCheck(
                switches: { if fails { throw URLError(.notConnectedToInternet) }; return (down, degraded) },
                accountPush: { push },
                turnOn: {}
            )
        }
        let on = await check(true, true, push: true).readiness()
        XCTAssertEqual(on, .on)
        let unknownPush = await check(true, true, push: nil).readiness()
        XCTAssertEqual(unknownPush, .on)
        let degradedOff = await check(true, false, push: true).readiness()
        XCTAssertEqual(degradedOff, .zoneAlertsOff)
        let downOff = await check(false, true, push: true).readiness()
        XCTAssertEqual(downOff, .zoneAlertsOff)
        // Le compte coupe tout : allumer les alertes des lieux n'y changerait rien.
        let pushOff = await check(false, false, push: false).readiness()
        XCTAssertEqual(pushOff, .accountNotificationsOff)
        let failed = await check(true, true, push: true, fails: true).readiness()
        XCTAssertEqual(failed, .unknown)
        XCTAssertFalse(OutageAlertReadiness.unknown.isWarning)

        let place = OutagePlaceRef(zoneId: "z9", name: "Autour de Lyon")
        XCTAssertNotEqual(OutageWatchOutcome.created(place).sentence(alerts: .on), OutageWatchOutcome.created(place).sentence(alerts: .zoneAlertsOff))
        XCTAssertEqual(OutageWatchOutcome.created(place).sentence(alerts: .unknown), OutageWatchOutcome.created(place).message)
        guard Bundle.main.preferredLocalizations.first == "fr" else { return }
        XCTAssertEqual(OutageWatchOutcome.created(place).sentence(alerts: .on), "On te préviendra des pannes signalées près de ce lieu.")
        XCTAssertEqual(OutageWatchOutcome.created(place).sentence(alerts: .zoneAlertsOff), "Il apparaît dans Mes lieux.")
    }

    /// « Activer les alertes » n'écrit QUE les deux interrupteurs de pannes.
    func testTurningTheAlertsOnWritesOnlyTheOutageSwitches() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let body = String(data: try encoder.encode(OutageAlertsOnRequest()), encoding: .utf8)
        XCTAssertEqual(body, #"{"notifyAntennaDown":true,"notifyDegraded":true}"#)
    }

    func testAWatchOffersToTurnTheAlertsOnUntilTheServerAccepts() async throws {
        let calls = AlertCalls()
        let alerts = OutageAlertCheck(
            switches: { (true, false) },
            accountPush: { true },
            turnOn: { try await calls.turnOn() }
        )
        let model = CommunityOutagesListViewModel(
            service: RecordingOutageFeed(), markets: EmptyMarkets(), zones: ZoneRecorder(outcome: .success(created: true)),
            alerts: alerts, marketCode: "FR", hasAccount: { true }
        )
        let outage = try Self.outage()
        guard case .created(let place)? = await model.watch(outage) else { return XCTFail("attendu : créé") }
        XCTAssertEqual(model.lastWatchAlerts, .zoneAlertsOff)
        XCTAssertEqual(model.alertWarning, .zoneAlertsOff)

        await calls.failNext()
        let failure = await model.enableAlerts()
        XCTAssertNotNil(failure)
        XCTAssertEqual(model.alertWarning, .zoneAlertsOff, "l'avertissement reste après un refus")

        let success = await model.enableAlerts()
        XCTAssertNil(success)
        XCTAssertNil(model.alertWarning)
        XCTAssertEqual(model.lastWatchAlerts, .on)
        let count = await calls.count
        XCTAssertEqual(count, 2)

        // Annuler le lieu ne recoupe pas les alertes : aucun nouvel appel.
        _ = await model.undoWatch(outageId: outage.id, place: place)
        XCTAssertNil(model.alertWarning)
        let countAfterUndo = await calls.count
        XCTAssertEqual(countAfterUndo, 2)
    }

    // MARK: - Outils

    private static func model(zones: ZoneRecorder) -> CommunityOutagesListViewModel {
        CommunityOutagesListViewModel(
            service: RecordingOutageFeed(), markets: EmptyMarkets(), zones: zones, marketCode: "FR", hasAccount: { true }
        )
    }

    private static func outage(address: String? = "1 rue de la République, 69001 Lyon", extra: String = "") throws -> CommunityOutage {
        let addressField = address.map { #","address":"\#($0)""# } ?? ""
        let json = #"{"id":"o1","targetKind":"anfr","targetId":"900001","marketCode":"FR","operatorKey":"SFR","latitude":45.7,"longitude":4.8,"state":"reported","severity":"down""#
            + addressField + extra + "}"
        return try JSONDecoder().decode(CommunityOutage.self, from: Data(json.utf8))
    }

    private func waitUntil(timeout: TimeInterval = 3, _ condition: @MainActor () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("condition jamais atteinte")
    }
}

private actor AlertCalls {
    private(set) var count = 0
    private var failing = false
    func failNext() { failing = true }
    func turnOn() throws {
        count += 1
        if failing {
            failing = false
            throw APIError.http(status: 500, code: "INTERNAL_ERROR", message: "refus", requestId: nil, retryAfter: nil)
        }
    }
}

@MainActor
private final class PositionBox {
    var location: CLLocation?
    init(_ location: CLLocation?) { self.location = location }
}

private actor RecordingOutageFeed: CommunityOutageServicing {
    private(set) var filters: [OutageFeedFilter] = []
    func outages(forSiteId siteId: String, targetKind: String, marketCode: String, operatorKey: String?) async throws -> [CommunityOutage] { [] }
    func outages(in bounds: MapBounds, marketCode: String, operatorKey: String?) async throws -> [CommunityOutage] { [] }
    func feed(scope: OutageFeedScope, filter: OutageFeedFilter, offset: Int, limit: Int) async throws -> (outages: [CommunityOutage], hasMore: Bool) {
        filters.append(filter)
        return ([], false)
    }
    func detail(outageId: String) async throws -> CommunityOutage { throw URLError(.badURL) }
    func report(_ request: OutageReportRequest) async throws -> OutageWriteResponse { throw URLError(.badURL) }
    func vote(outageId: String, kind: String, latitude: Double?, longitude: Double?, accuracyMeters: Double?) async throws -> OutageWriteResponse { throw URLError(.badURL) }
    func close(outageId: String) async throws -> OutageWriteResponse { throw URLError(.badURL) }
}

private struct EmptyMarkets: MarketRegistryServicing {
    func registry() async -> MarketRegistryPayload { .empty }
    func market(forCode code: String?) async -> MarketRegistryEntry? { nil }
    func marketForLocation(latitude: Double, longitude: Double) async -> MarketRegistryEntry? { nil }
    func marketAreaContainsLocation(marketCode: String?, latitude: Double, longitude: Double) -> Bool { false }
    func franceHysteresisContains(latitude: Double, longitude: Double) -> Bool { false }
}

private actor ZoneRecorder: PrivacyServicing {
    enum Outcome: Sendable {
        case success(created: Bool?)
        case failure(String)
    }
    let outcome: Outcome
    let stored: [PrivacyZone]
    private(set) var created: [CreatePrivacyZoneRequest] = []
    private(set) var deleted: [String] = []
    init(outcome: Outcome, stored: [PrivacyZone] = []) {
        self.outcome = outcome
        self.stored = stored
    }

    nonisolated func scoped(to session: LocalAccountSession) -> any PrivacyServicing { self }
    func get() async throws -> SocialPrivacy { throw URLError(.badURL) }
    func update(_ patch: UpdatePrivacyRequest) async throws -> SocialPrivacy { throw URLError(.badURL) }
    func preferences() async throws -> UserPreferences { throw URLError(.badURL) }
    func updatePreferences(_ patch: UserPreferencesPatch) async throws -> UserPreferences { throw URLError(.badURL) }
    func zones() async throws -> [PrivacyZone] { stored }
    func createZone(_ request: CreatePrivacyZoneRequest) async throws -> PrivacyZone {
        try await createZoneReportingCreation(request).zone
    }
    func createZoneReportingCreation(_ request: CreatePrivacyZoneRequest) async throws -> (zone: PrivacyZone, created: Bool?) {
        switch outcome {
        case .success(let wasCreated):
            created.append(request)
            let zone = PrivacyZone(id: "z9", name: request.name, latitude: request.latitude, longitude: request.longitude,
                                   radius: request.radius, hideSpeedtestsOnMap: request.hideSpeedtestsOnMap)
            return (zone, wasCreated)
        case .failure(let code):
            throw APIError.http(status: code == "INTERNAL_ERROR" ? 500 : 409, code: code, message: "refus", requestId: nil, retryAfter: nil)
        }
    }
    func updateZone(_ patch: UpdatePrivacyZoneRequest) async throws -> PrivacyZone { throw URLError(.badURL) }
    func deleteZone(id: String) async throws { deleted.append(id) }
}
