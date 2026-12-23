import XCTest
@testable import SignalQuest

/// Vague 5 — Sentinelle dit juste : une mesure absente n'est jamais un zéro ni un « tout va bien »,
/// un échec n'est jamais une réponse.
@MainActor
final class Wave5SentinelleTests: XCTestCase {

    // MARK: Outils

    private let base = SQDateParsing.parse("2026-08-01T10:00:00.000Z") ?? Date(timeIntervalSince1970: 0)

    private func iso(minute: Int) -> String {
        String(format: "2026-08-01T%02d:%02d:00.000Z", 10 + minute / 60, minute % 60)
    }

    private func points(_ rows: [String]) throws -> [SentinelleSeriesPoint] {
        try JSONDecoder.signalQuest.decode([SentinelleSeriesPoint].self, from: Data("[\(rows.joined(separator: ","))]".utf8))
    }

    private func point(
        minute: Int, family: String = "v4", loss: Double?, rtt: Double? = 12,
        downSeconds: Int? = nil, unmeasured: Bool = false
    ) -> String {
        let lossField = loss.map { "\($0)" } ?? "null"
        let rttField = rtt.map { "\($0)" } ?? "null"
        let down = downSeconds.map { ",\"downSeconds\":\($0)" } ?? ""
        let flag = unmeasured ? ",\"unmeasured\":true" : ""
        return #"{"at":"\#(iso(minute: minute))","family":"\#(family)","lossPct":\#(lossField),"rttAvgMs":\#(rttField),"jitterMs":1\#(down)\#(flag)}"#
    }

    private func target(status: String = "up", interval: Int? = 300, lastProbeAt: String?, active: Bool = true) throws -> SentinelleTarget {
        let probe = lastProbeAt.map { "\"\($0)\"" } ?? "null"
        let cadence = interval.map { "\($0)" } ?? "null"
        let json = #"{"id":"t1","label":"Maison","status":"\#(status)","isActive":\#(active),"intervalSec":\#(cadence),"lastProbeAt":\#(probe)}"#
        return try JSONDecoder.signalQuest.decode(SentinelleTarget.self, from: Data(json.utf8))
    }

    // MARK: EXP-1 — la perte de la box est une moyenne par famille

    func testBoxLossIsTheBestFamilyAverageNotTheSmallestPoint() throws {
        // IPv4 : 37,5 % en moyenne, avec un seul point à 0. IPv6 : 10 % partout.
        // L'ancien calcul prenait le plus petit point (0) et affichait « 0 % ».
        let rows = [50.0, 50, 50, 0].enumerated().map { point(minute: $0.offset, family: "v4", loss: $0.element) }
            + (0..<4).map { point(minute: $0, family: "v6", loss: 10) }
        let box = try XCTUnwrap(try points(rows).boxMetrics)
        XCTAssertEqual(try XCTUnwrap(box.lossPct), 10, accuracy: 1e-9)
    }

    // MARK: TRB-3 — un trou de la sonde n'est pas une coupure

    func testUnmeasuredCyclesAreLeftOutOfTheBoxAvailability() throws {
        let series = try points([
            point(minute: 0, family: "v4", loss: 0),
            point(minute: 1, family: "v4", loss: nil, rtt: nil, unmeasured: true),
            point(minute: 1, family: "v6", loss: nil, rtt: nil, unmeasured: true),
            point(minute: 2, family: "v4", loss: 0),
        ])
        let box = try XCTUnwrap(series.boxMetrics)
        XCTAssertEqual(box.uptimePct, 100, accuracy: 1e-9, "l'instant non mesuré ne baisse pas la disponibilité")
    }

    func testOnlyUnmeasuredCyclesGiveNoFigure() throws {
        let series = try points([point(minute: 0, loss: nil, rtt: nil, unmeasured: true)])
        XCTAssertNil(series.boxMetrics)
        XCTAssertNil(series.addressMetrics)
        XCTAssertEqual(series.addressState, .unknown)
    }

    func testUnmeasuredCyclesDoNotCountAsAnsweredOnTheAddress() throws {
        let series = try points([
            point(minute: 0, loss: 0),
            point(minute: 1, loss: nil, rtt: nil, unmeasured: true),
            point(minute: 2, loss: 100, rtt: nil),
            point(minute: 3, loss: nil, rtt: nil, unmeasured: true),
        ])
        let metrics = try XCTUnwrap(series.addressMetrics)
        XCTAssertEqual(metrics.uptimePct, 50, accuracy: 1e-9, "1 répondu sur 2 mesurés, les 2 trous sortent du calcul")
    }

    func testAnUnmeasuredGapIsGreyNotARedOutage() throws {
        let series = SentinelleLatencySeries(points: try points([
            point(minute: 0, loss: 0),
            point(minute: 1, loss: nil, rtt: nil, unmeasured: true),
            point(minute: 2, loss: nil, rtt: nil, unmeasured: true),
            point(minute: 3, loss: 0),
        ]), family: .v4)
        XCTAssertTrue(series.outages.isEmpty, "pas de bande rouge")
        XCTAssertEqual(series.lostCount, 0)
        XCTAssertEqual(series.unmeasured.count, 1, "une seule plage grise, deux cycles de suite")
        XCTAssertEqual(Set(series.samples.map(\.segment)).count, 2, "le trait ne traverse pas le trou")
    }

    func testAnInstantMeasuredByOneFamilyIsNotGrey() throws {
        let series = try points([
            point(minute: 0, family: "v4", loss: 0), point(minute: 0, family: "v6", loss: 0),
            point(minute: 1, family: "v4", loss: 0), point(minute: 1, family: "v6", loss: nil, rtt: nil, unmeasured: true),
        ])
        XCTAssertTrue(SentinelleLatencySeries.unmeasuredSpans(in: series).isEmpty)
    }

    // MARK: EXP-6 — les secondes de coupure du serveur comptent

    func testAggregatedBucketsCountTheServedDownSeconds() throws {
        // 24 seaux de 5 min ; trois à 60 % de perte avec 180 s de coupure chacun.
        let rows = (0..<24).map { index in
            index < 3
                ? point(minute: index * 5, loss: 60, downSeconds: 180)
                : point(minute: index * 5, loss: 0, downSeconds: 0)
        }
        let series = try points(rows)
        // Avant : seuls les seaux à 100 % étaient perdus, donc 100 %.
        XCTAssertEqual(try XCTUnwrap(series.addressMetrics).uptimePct, 100, accuracy: 1e-9)
        let metrics = try XCTUnwrap(series.addressMetrics(bucketSeconds: 300))
        XCTAssertEqual(metrics.uptimePct, 100 - 540.0 * 100 / (24 * 300), accuracy: 1e-9)
    }

    func testAFullyLostBucketStaysDownWhateverTheBoxSays() throws {
        // IPv6 morte pendant que la box répond : downSeconds vaut 0, la famille est bien tombée.
        let series = try points((0..<4).map { point(minute: $0 * 5, family: "v6", loss: 100, rtt: nil, downSeconds: 0) })
        XCTAssertEqual(try XCTUnwrap(series.addressMetrics(bucketSeconds: 300)).uptimePct, 0, accuracy: 1e-9)
    }

    func testRawPointsKeepTheBurstRule() throws {
        let series = try points([point(minute: 0, loss: 0), point(minute: 1, loss: 100, rtt: nil)])
        XCTAssertEqual(try XCTUnwrap(series.addressMetrics(bucketSeconds: nil)).uptimePct, 50, accuracy: 1e-9)
    }

    func testTheBucketLengthComesFromTheServedGranularity() throws {
        func response(_ granularity: String) throws -> SentinelleSeriesResponse {
            try JSONDecoder.signalQuest.decode(
                SentinelleSeriesResponse.self,
                from: Data(#"{"family":null,"granularity":"\#(granularity)","points":[]}"#.utf8)
            )
        }
        XCTAssertEqual(try response("5m").bucketSeconds, 300)
        XCTAssertEqual(try response("1h").bucketSeconds, 3600)
        XCTAssertNil(try response("raw").bucketSeconds)
    }

    // MARK: TRB-7 — le nombre de coupures est celui du serveur

    func testTheOutageCountIsTheServerCounterNotThePageSize() throws {
        let incidents = (0..<50).map { index in
            #"{"id":"i\#(index)","kind":"outage","startedAt":"\#(iso(minute: index))"}"#
        }
        let json = #"{"target":{"id":"t1","label":"Maison","status":"up"},"incidents":[\#(incidents.joined(separator: ","))],"outageCount":60}"#
        let detail = try JSONDecoder.signalQuest.decode(SentinelleDetailResponse.self, from: Data(json.utf8))
        XCTAssertEqual(detail.incidents.count, 50)
        XCTAssertEqual(detail.outageCount, 60)
        XCTAssertEqual(SentinelleOutagesLine.count(total: detail.outageCount, incidents: detail.incidents), 60)
        // Un serveur plus ancien ne sert pas de compteur : on compte ce qu'on a.
        XCTAssertEqual(SentinelleOutagesLine.count(total: nil, incidents: detail.incidents), 50)
    }

    // MARK: TRB-11 — pas de mesure récente

    func testASilentProbeIsNotReadAsNormal() throws {
        let now = base.addingTimeInterval(3600)
        // Cadence 5 min : seuil 15 min. 27 minutes sans mesure.
        let silent = try target(lastProbeAt: iso(minute: 33))
        XCTAssertEqual(silent.displayStatus(now: now), "stale")
        XCTAssertNotEqual(SentinelleWording.verdict(silent, now: now), SentinelleWording.verdict(try target(lastProbeAt: iso(minute: 59)), now: now))
        // Quatre minutes seulement : dans la marge.
        XCTAssertEqual(try target(lastProbeAt: iso(minute: 56)).displayStatus(now: now), "up")
    }

    func testTheThresholdFollowsTheServedCadence() throws {
        let now = base.addingTimeInterval(3600)
        // Cadence 60 s : seuil 3 min. Quatre minutes suffisent.
        XCTAssertEqual(try target(interval: 60, lastProbeAt: iso(minute: 56)).displayStatus(now: now), "stale")
        // Cadence 10 s : le plancher de deux minutes évite de crier au loup.
        XCTAssertEqual(try target(interval: 10, lastProbeAt: iso(minute: 59)).displayStatus(now: now), "up")
    }

    func testPausedAndUnknownProbesKeepTheirOwnReading() throws {
        let now = base.addingTimeInterval(3600)
        XCTAssertEqual(try target(lastProbeAt: iso(minute: 0), active: false).displayStatus(now: now), "paused")
        XCTAssertEqual(try target(lastProbeAt: nil).displayStatus(now: now), "up", "sans date, on n'invente pas de silence")
        XCTAssertEqual(try target(status: "unknown", lastProbeAt: iso(minute: 0)).displayStatus(now: now), "unknown")
    }

    func testAStaleSilentTargetSortsAsUnknownNotAsHealthy() throws {
        XCTAssertEqual(try target(lastProbeAt: "2026-01-01T00:00:00.000Z").orderStatus, "unknown")
    }

    func testAnAddressWithOldMeasuresIsStaleNotUp() throws {
        let series = try points((0..<3).map { point(minute: $0, loss: 0) })
        let now = base.addingTimeInterval(30 * 60)
        XCTAssertEqual(series.currentState(now: now, staleAfter: 15 * 60), .stale)
        XCTAssertEqual(series.currentState(now: now, staleAfter: 60 * 60), .up)
        XCTAssertEqual(series.addressState, .up, "sans délai de péremption, la lecture reste celle d'avant")
        // Aucun point sur la période : « en attente » seulement si la box n'a jamais été mesurée.
        let none: [SentinelleSeriesPoint] = []
        XCTAssertEqual(none.currentState(staleAfter: 60), .unknown)
        XCTAssertEqual(none.currentState(staleAfter: 60, probeIsStale: true), .stale)
    }

    func testTheChartBoundsAreTheMeasuresAndTheAxisAddsNow() throws {
        let series = SentinelleLatencySeries(points: try points((0..<4).map { point(minute: $0, loss: 0) }), family: .v4)
        let bounds = try XCTUnwrap(series.bounds)
        XCTAssertEqual(bounds.upperBound, base.addingTimeInterval(3 * 60), "les bornes sont celles des mesures ; l'axe ajoute « maintenant »")
    }

    // MARK: TRB-2 — la fin du lien de partage

    private func isoNow(_ offset: TimeInterval, now: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: now.addingTimeInterval(offset))
    }

    func testAShareEndWithMillisecondsIsRead() {
        let now = base
        XCTAssertEqual(SentinelleShareDuration.current(for: isoNow(24 * 3600, now: now), now: now), .day)
        XCTAssertEqual(SentinelleShareDuration.current(for: isoNow(7 * 24 * 3600, now: now), now: now), .week)
        XCTAssertEqual(SentinelleShareDuration.current(for: isoNow(30 * 24 * 3600, now: now), now: now), .month)
        let soon = isoNow(24 * 3600, now: Date())
        XCTAssertTrue(SentinelleShareDuration.day.matches(soon), "« .000Z » se lit")
    }

    func testAnEndStillRunningDoesNotFallBackToUnlimited() {
        let now = base
        // 24 h choisies il y a dix heures : il en reste quatorze, la durée choisie reste « 24 h ».
        XCTAssertEqual(SentinelleShareDuration.current(for: isoNow(14 * 3600, now: now), now: now), .day)
        XCTAssertEqual(SentinelleShareDuration.current(for: isoNow(3 * 24 * 3600, now: now), now: now), .week)
    }

    func testUnlimitedOnlyWhenTheServerSendsNoEnd() {
        XCTAssertEqual(SentinelleShareDuration.current(for: nil), .unlimited)
        XCTAssertEqual(SentinelleShareDuration.current(for: ""), .unlimited)
        XCTAssertNil(SentinelleShareDuration.current(for: "pas une date"), "illisible : rien n'est surligné")
    }

    // MARK: EXP-9 — un réglage refusé est abandonné

    private let saved = SentinellePreferences(notifyDown: true, notifyUp: false, downThresholdSec: 30, webhookUrl: nil)

    func testARefusedSettingIsDroppedAndTheNextOnesStay() {
        var queue = SentinellePreferenceEditQueue(saved)
        queue.enqueue(SentinellePreferencesPatch(webhookUrl: .some("https://example.org/refuse")))
        queue.enqueue(SentinellePreferencesPatch(notifyUp: true))
        XCTAssertEqual(queue.draft.webhookUrl, "https://example.org/refuse")

        queue.abandonNext()

        XCTAssertNil(queue.draft.webhookUrl, "l'écran revient à la valeur enregistrée")
        XCTAssertTrue(queue.draft.notifyUp, "le réglage suivant reste appliqué")
        XCTAssertNotNil(queue.next, "…et part")
        XCTAssertNil(queue.next?.webhookUrl)
        XCTAssertEqual(queue.next?.notifyUp, true)
    }

    func testAbandoningTheLastSettingEmptiesTheQueue() {
        var queue = SentinellePreferenceEditQueue(saved)
        queue.enqueue(SentinellePreferencesPatch(downThresholdSec: 7))
        queue.abandonNext()
        XCTAssertNil(queue.next)
        XCTAssertEqual(queue.draft.downThresholdSec, 30)
    }

    func testOnlyAServerRefusalIsDefinitive() {
        func http(_ status: Int) -> Error {
            APIError.http(status: status, code: nil, message: "", requestId: nil, retryAfter: nil)
        }
        for status in [400, 403, 404, 409, 422] {
            XCTAssertTrue(SentinelleAlertSettingsSheet.isDefinitiveRefusal(http(status)), "\(status)")
        }
        for status in [401, 408, 429, 500, 503] {
            XCTAssertFalse(SentinelleAlertSettingsSheet.isDefinitiveRefusal(http(status)), "\(status)")
        }
        XCTAssertTrue(SentinelleAlertSettingsSheet.isDefinitiveRefusal(SentinelleAccessDenied()))
        XCTAssertFalse(SentinelleAlertSettingsSheet.isDefinitiveRefusal(APIError.transport("offline")))
    }
}
