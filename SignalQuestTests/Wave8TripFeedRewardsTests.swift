import XCTest
@testable import SignalQuest

/// Vague 8 : finitions du fil, des trajets, de « Mes identifications » et des quêtes.
/// Aucun test ne dépend de la langue de l'appareil ni de la date du jour.
@MainActor
final class Wave8TripFeedRewardsTests: XCTestCase {
    // MARK: Dates et durées (UI-36)

    func testFirstOfMonthIsWrittenOrdinallyInFrenchOnly() {
        let fr = Locale(identifier: "fr_FR")
        XCTAssertEqual(SignalFormatters.firstOfMonth("1 décembre", day: 1, locale: fr), "1er décembre")
        XCTAssertEqual(SignalFormatters.firstOfMonth("mardi 1\u{00A0}décembre", day: 1, locale: fr), "mardi 1er\u{00A0}décembre")
        XCTAssertEqual(SignalFormatters.firstOfMonth("1 déc. 2025", day: 1, locale: fr), "1er déc. 2025")
        XCTAssertEqual(SignalFormatters.firstOfMonth("11 décembre", day: 11, locale: fr), "11 décembre")
        XCTAssertEqual(SignalFormatters.firstOfMonth("1 décembre", day: 2, locale: fr), "1 décembre", "seul le 1er est touché")
        XCTAssertEqual(SignalFormatters.firstOfMonth("Dec 1", day: 1, locale: Locale(identifier: "en_US")), "Dec 1")
    }

    func testLongDurationsKeepTheSpacesOfTheTripList() {
        XCTAssertEqual(SignalFormatters.duration(23 * 60.0), "23 min")
        XCTAssertEqual(SignalFormatters.duration(3_840), "1 h 04")
    }

    // MARK: Fiche d'un trajet (UI-32)

    func testTripSubtitleDoesNotRepeatTheTitle() {
        let calendar = Calendar.current
        let start = Date(timeIntervalSince1970: 1_798_000_000)
        let end = start.addingTimeInterval(40 * 60)
        let now = start.addingTimeInterval(3_600)
        let same = SessionDetailView.subtitleText(typeLabel: "Couverture", title: "Couverture", start: start, end: end,
                                                  now: now, calendar: calendar)
        XCTAssertFalse(same.contains("Couverture"), same)
        XCTAssertTrue(same.contains("→"), same)
        let named = SessionDetailView.subtitleText(typeLabel: "Couverture", title: "Retour du bureau", start: start, end: end,
                                                   now: now, calendar: calendar)
        XCTAssertTrue(named.hasPrefix("Couverture · "), named)
        XCTAssertEqual(SessionDetailView.subtitleText(typeLabel: "Couverture", title: "Couverture", start: nil, end: nil), "")
        let withoutEnd = SessionDetailView.subtitleText(typeLabel: "Couverture", title: "Couverture", start: start, end: nil,
                                                        now: now, calendar: calendar)
        XCTAssertFalse(withoutEnd.contains("→"), withoutEnd)
    }

    // MARK: Mes identifications (RID-13)

    func testSegmentCountsFollowTheReviewTab() throws {
        func line(_ json: String) throws -> MyIdentification {
            try JSONDecoder.signalQuest.decode(MyIdentification.self, from: Data(json.utf8))
        }
        let items = [
            try line(#"{"id":"a","siteId":"S1","type":"enb","enb":"1","tech":"4G","operator":"FREE","reviewedAt":null,"conflict":true,"conflictSiteId":"S9"}"#),
            try line(#"{"id":"b","siteId":"S2","type":"enb","enb":"2","tech":"4G","operator":"FREE","reviewedAt":null}"#),
            try line(#"{"id":"c","siteId":"S3","type":"gnb","gnb":"3","tech":"5G","operator":"FREE","reviewedAt":null,"conflict":true,"conflictSiteId":"S9"}"#),
        ]
        let reviewed = IdentificationReview.review(IdentifiedNodeGroup.group(items), items: items, flags: [])
        let all = MyIdentificationsViewModel.tabCounts(items: items, reviewed: reviewed, reviewFilter: .all)
        XCTAssertEqual(all[.all], 3)
        XCTAssertEqual(all[.lte], 2)
        XCTAssertEqual(all[.nr], 1)
        let priority = MyIdentificationsViewModel.tabCounts(items: items, reviewed: reviewed, reviewFilter: .priority)
        XCTAssertEqual(priority[.all], 2)
        XCTAssertEqual(priority[.lte], 1)
        XCTAssertEqual(priority[.nr], 1)
        let verified = MyIdentificationsViewModel.tabCounts(items: items, reviewed: reviewed, reviewFilter: .verified)
        XCTAssertEqual(verified[.all], 0)
    }

    // MARK: Quêtes d'une période passée

    private func quest(_ key: String, cadence: String?, scope: String?, status: String) -> GamificationV2Quest {
        GamificationV2Quest(key: key, scopeKey: scope, title: key, description: nil, cadence: cadence,
                            progressValue: 1, targetValue: 5, status: status, rewardXp: 10)
    }

    private func season(_ code: String) throws -> GamificationV2Season {
        try JSONDecoder().decode(GamificationV2Season.self, from: Data(#"{"code":"\#(code)","name":"x"}"#.utf8))
    }

    func testScopeKeysFollowTheServerRules() {
        // 2026-12-23T12:00:00Z : le 1er janvier 2026 était un jeudi, 356e jour (indice) -> semaine 52.
        let now = Date(timeIntervalSince1970: 1_798_027_200)
        XCTAssertEqual(GamificationQuestPeriod.currentScopeKey(cadence: "daily", seasonCode: nil, now: now), "daily:2026-12-23")
        XCTAssertEqual(GamificationQuestPeriod.currentScopeKey(cadence: "weekly", seasonCode: nil, now: now), "weekly:2026-52")
        XCTAssertEqual(GamificationQuestPeriod.currentScopeKey(cadence: "local", seasonCode: nil, now: now), "local:nearby")
        XCTAssertNil(GamificationQuestPeriod.currentScopeKey(cadence: "inconnue", seasonCode: nil, now: now))
        XCTAssertEqual(GamificationQuestPeriod.currentScopeKey(cadence: "seasonal", seasonCode: "2027-s1-horizon", now: now),
                       "season:2027-s1-horizon", "le code servi l'emporte")
    }

    func testTheSeasonChangesOnJanuaryFirstAtMidnightInParis() {
        // 2027-01-01T00:00:00 à Paris = 2026-12-31T23:00:00Z.
        let before = Date(timeIntervalSince1970: 1_798_757_999)
        let after = Date(timeIntervalSince1970: 1_798_758_000)
        XCTAssertEqual(GamificationQuestPeriod.seasonCode(at: before), "2026-s1-reseau-exploration")
        XCTAssertEqual(GamificationQuestPeriod.seasonCode(at: after), "2027-s1-horizon")
        XCTAssertEqual(GamificationQuestPeriod.currentScopeKey(cadence: "event", seasonCode: nil, now: after), "season:2027-s1-horizon")
        XCTAssertEqual(GamificationQuestPeriod.currentScopeKey(cadence: "seasonal", seasonCode: "", now: before),
                       "season:2026-s1-reseau-exploration")
    }

    func testPastPeriodQuestsStayOnlyWhileTheirRewardIsToClaim() throws {
        let now = Date(timeIntervalSince1970: 1_798_761_600)  // 2027-01-01T00:00:00Z
        let quests = [
            quest("daily", cadence: "daily", scope: "daily:2026-12-30", status: "active"),
            quest("daily", cadence: "daily", scope: "daily:2027-01-01", status: "active"),
            quest("season_old", cadence: "seasonal", scope: "season:2026-s1-reseau-exploration", status: "active"),
            quest("season_old_done", cadence: "seasonal", scope: "season:2026-s1-reseau-exploration", status: "completed"),
            quest("season_old_claimed", cadence: "seasonal", scope: "season:2026-s1-reseau-exploration", status: "claimed"),
            quest("season_new", cadence: "seasonal", scope: "season:2027-s1-horizon", status: "active"),
            quest("sans_cle", cadence: "daily", scope: nil, status: "active"),
            quest("inconnue", cadence: "mensuelle", scope: "month:2026-12", status: "active"),
        ]
        let served = GamificationV2Home(season: try season("2027-s1-horizon"), quests: quests, radar: [])
        XCTAssertEqual(served.displayQuests(now: now).map(\.id), [
            "daily#daily:2027-01-01", "season_old_done#season:2026-s1-reseau-exploration",
            "season_new#season:2027-s1-horizon", "sans_cle#", "inconnue#month:2026-12",
        ])
        // Sans saison servie, la saison se calcule à partir de la date.
        let withoutSeason = GamificationV2Home(season: nil, quests: quests, radar: [])
        XCTAssertEqual(withoutSeason.displayQuests(now: now).map(\.id), served.displayQuests(now: now).map(\.id))
        // Une seconde avant le changement de saison, la quête de l'ancienne saison est encore la courante.
        let eve = Date(timeIntervalSince1970: 1_798_757_999)
        let oldSeason = GamificationV2Home(season: nil, quests: [quests[2], quests[5]], radar: [])
        XCTAssertEqual(oldSeason.displayQuests(now: eve).map(\.key), ["season_old"])
    }

    /// Le lendemain d'une journée active : `quests` ne porte que les lignes d'hier, celles du jour sont dans `radar`.
    func testTodaysUntouchedQuestsComeFromTheRadar() {
        let now = Date(timeIntervalSince1970: 1_798_761_600)
        let yesterday = [quest("hier", cadence: "daily", scope: "daily:2026-12-31", status: "active")]
        let radar = [quest("a", cadence: "daily", scope: "daily:2027-01-01", status: "active"),
                     quest("b", cadence: "daily", scope: "daily:2027-01-01", status: "active")]
        XCTAssertEqual(GamificationV2Home(season: nil, quests: yesterday, radar: radar).displayQuests(now: now).map(\.key), ["a", "b"])
        XCTAssertEqual(GamificationV2Home(season: nil, quests: yesterday + [radar[0]], radar: radar)
            .displayQuests(now: now).map(\.key), ["a", "b"], "Une quête présente des deux côtés n'apparaît qu'une fois")
    }

    func testRadarIsTheFallbackAndIsFilteredToo() {
        let now = Date(timeIntervalSince1970: 1_798_761_600)
        let radar = [quest("a", cadence: "daily", scope: "daily:2026-12-30", status: "active"),
                     quest("b", cadence: "daily", scope: "daily:2027-01-01", status: "active")]
        XCTAssertEqual(GamificationV2Home(season: nil, quests: [], radar: radar).displayQuests(now: now).map(\.key), ["b"])
    }
}
