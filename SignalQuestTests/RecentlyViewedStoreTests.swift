import CoreLocation
import XCTest
@testable import SignalQuest

/// Historique de consultation : sites, lieux et profils, local et par compte
/// (plan 3, vague 1).
final class RecentlyViewedStoreTests: XCTestCase {
    private let alice = "user:" + String(repeating: "a", count: 64)
    private let bruno = "user:" + String(repeating: "b", count: 64)
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "RecentlyViewedStoreTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func record(_ item: RecentlyViewedStore.Item, as owner: String? = nil) {
        RecentlyViewedStore.record(item, ownerScopeId: owner ?? alice, defaults: defaults)
    }

    private func items(of owner: String? = nil) -> [RecentlyViewedStore.Item] {
        RecentlyViewedStore.items(ownerScopeId: owner ?? alice, defaults: defaults)
    }

    private func place(_ id: String) -> RecentlyViewedStore.Item {
        .place(PlaceResult(id: id, name: "Lieu \(id)", subtitle: nil, latitude: 45.76, longitude: 4.83))
    }

    func testMostRecentFirstWithoutDuplicates() {
        record(place("lyon"))
        record(.profile(id: "u1", name: "Camille", handle: "camille", avatarURL: nil))
        record(place("lyon"))
        XCTAssertEqual(items().map(\.id), ["place:lyon", "profile:u1"])
    }

    func testKeepsTwentyOfEachKind() {
        for index in 0..<25 { record(place("p\(index)")) }
        record(.profile(id: "u1", name: "Camille", handle: nil, avatarURL: nil))
        for index in 25..<30 { record(place("p\(index)")) }
        let list = items()
        XCTAssertEqual(list.filter { $0.kind == .place }.count, RecentlyViewedStore.maxPerKind)
        XCTAssertEqual(list.first?.targetId, "p29")
        XCTAssertTrue(list.contains { $0.id == "profile:u1" }, "Une série de lieux ne doit pas chasser les profils")
    }

    func testSiteRoundTripReopensTheSameSheet() throws {
        let site = AntennaSite(
            id: "anfr-123", siteId: "37199", anfrCode: "0692123456",
            latitude: 45.75, longitude: 4.84, operators: ["ORANGE", "FREE"],
            technologies: ["4G", "5G"], bands: [700], azimuths: [120],
            sharingType: nil, crozonLeader: nil, address: "40 avenue Leclerc, Lyon",
            height: 30, owner: "Orange"
        )
        record(.site(site, market: "FR"))
        let stored = try XCTUnwrap(items().first)
        XCTAssertEqual(stored.market, "FR")
        let reopened = try XCTUnwrap(stored.antennaSite)
        XCTAssertEqual(reopened.id, site.id)
        XCTAssertEqual(reopened.siteId, "37199")
        XCTAssertEqual(reopened.anfrCode, "0692123456")
        XCTAssertEqual(reopened.address, "40 avenue Leclerc, Lyon")
        XCTAssertEqual(reopened.operators, ["ORANGE", "FREE"])
        XCTAssertEqual(reopened.technologies, site.technologies)
        XCTAssertEqual(reopened.latitude, 45.75)
        XCTAssertNil(stored.placeResult)
    }

    func testSiteWithoutAddressStaysUnnamedForTheScreen() throws {
        let site = AntennaSite(
            id: "s1", siteId: nil, latitude: nil, longitude: nil, operators: [],
            technologies: [], bands: [], azimuths: [], sharingType: nil,
            crozonLeader: nil, address: nil, height: nil, owner: nil
        )
        record(.site(site, market: "FR"))
        let stored = try XCTUnwrap(items().first)
        XCTAssertEqual(stored.title, "")
        XCTAssertNil(stored.antennaSite?.address)
    }

    func testPlaceRoundTrip() throws {
        record(.place(PlaceResult(id: "place-1", name: "Lyon", subtitle: "Rhône, France", latitude: 45.76, longitude: 4.83)))
        let reopened = try XCTUnwrap(items().first?.placeResult)
        XCTAssertEqual(reopened, PlaceResult(id: "place-1", name: "Lyon", subtitle: "Rhône, France", latitude: 45.76, longitude: 4.83))
    }

    func testClearOnlyTouchesTheKindsOfTheScreen() {
        record(place("lyon"))
        record(.profile(id: "u1", name: "Camille", handle: nil, avatarURL: nil))
        RecentlyViewedStore.clear([.site, .place], ownerScopeId: alice, defaults: defaults)
        XCTAssertEqual(items().map(\.id), ["profile:u1"])
        RecentlyViewedStore.remove(.profile, targetId: "u1", ownerScopeId: alice, defaults: defaults)
        XCTAssertTrue(items().isEmpty)
    }

    func testHistoryBelongsToOneAccountAndIsPurgedAtLogout() {
        record(place("lyon"))
        record(place("paris"), as: "guest")
        XCTAssertTrue(items(of: bruno).isEmpty)
        RecentlyViewedStore.purge(ownerScopeId: alice, defaults: defaults)
        XCTAssertTrue(items().isEmpty)
        XCTAssertEqual(items(of: "guest").map(\.targetId), ["paris"], "Un invité garde son historique")
    }

    func testEmptyIdentifierIsIgnoredAndChangesAreAnnounced() {
        record(.profile(id: "", name: "?", handle: nil, avatarURL: nil))
        XCTAssertTrue(items().isEmpty)
        let announced = expectation(forNotification: RecentlyViewedStore.didChange, object: nil)
        record(place("lyon"))
        wait(for: [announced], timeout: 1)
    }
}

/// Accueil modulable : préréglages, retouches et mémoire par compte.
final class HomeLayoutTests: XCTestCase {
    private let alice = "user:" + String(repeating: "a", count: 64)
    private let bruno = "user:" + String(repeating: "b", count: 64)
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "HomeLayoutTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testDefaultLeadsWithLocalEventsAndPairsPersonalStats() {
        let layout = HomeLayout.default
        XCTAssertEqual(layout.matchingPreset, .nearby)
        XCTAssertEqual(layout.entries.map(\.module), [.localMap, .outages, .evolutions, .network, .latestTest, .week, .operators])
        XCTAssertEqual(layout.entries.map(\.size), [.large, .medium, .medium, .medium, .small, .small, .medium])
        let rows = layout.rows(pairingSmall: true)
        XCTAssertTrue(rows.contains { $0.map(\.module) == [.latestTest, .week] })
        XCTAssertTrue(layout.rows(pairingSmall: false).allSatisfy { $0.count == 1 },
                      "Aux grandes tailles de texte, chaque module prend la pleine largeur")
    }

    @MainActor
    func testChartEndsAtTheDisplayedResultAndNeverAttachesToANewerAccountTest() throws {
        let now = Date()
        let history = try SpeedtestDemoHistory.tests(now: now).map { test in
            SpeedtestAccountHistory.runResult(from: try XCTUnwrap(SpeedtestDemoHistory.detail(id: test.id, now: now)))
        }
        let last = try XCTUnwrap(history.first)
        func displayed(_ date: Date) -> SignalQuestHomeView.DisplayedMeasurement {
            .init(date: date, downloadMbps: last.downloadAverageMbps, uploadMbps: nil,
                  latencyMs: nil, technology: nil, operatorName: nil)
        }
        let values = HomeLatestTest.downloads(history: history, endingAt: displayed(last.createdAt))
        XCTAssertEqual(values, history.reversed().map(\.downloadAverageMbps))
        XCTAssertEqual(values.last, last.downloadAverageMbps)
        XCTAssertTrue(HomeLatestTest.downloads(history: history, endingAt: displayed(now)).isEmpty)
    }

    func testGalleryOffersFourDistinctStartingLayouts() {
        XCTAssertEqual(HomeLayout.Preset.allCases, [.nearby, .essential, .field, .community])
        let essential = HomeLayout.preset(.essential)
        XCTAssertEqual(essential.entries.map(\.module), [.network, .outages, .latestTest])
        XCTAssertEqual(essential.entries.map(\.size), [.medium, .medium, .large])

        let expert = HomeLayout.preset(.field)
        XCTAssertEqual(expert.entries.map(\.module), [
            .operators, .nearbyMeasures, .followedSites, .localMap, .network, .outages, .evolutions,
        ])
        XCTAssertEqual(expert.entries.map(\.size), [.large, .medium, .medium, .medium, .medium, .medium, .medium])

        let community = HomeLayout.preset(.community)
        XCTAssertEqual(community.entries.map(\.module), [
            .community, .liveFriends, .week, .latestTest, .evolutions, .followedSites,
        ])
        XCTAssertEqual(community.entries.map(\.size), [.large, .medium, .small, .small, .medium, .medium])
    }

    func testPresetChangesOnlyArrangementAndUndoRestoresTheWholeDraft() {
        var custom = HomeLayout.default
        custom.remove(.evolutions)
        custom.mapLayers = [.outages]
        custom.hideEmpty = false
        custom.pairSummaries = false
        custom.setDetails(false, for: .operators)
        custom.setDetails(false, for: .network)
        var draft = HomeLayoutDraft(custom)
        XCTAssertNil(draft.layout.matchingPreset)

        draft.apply { $0.applyPreset(.essential) }
        XCTAssertEqual(draft.layout.matchingPreset, .essential)
        XCTAssertEqual(draft.layout.entries, HomeLayout.preset(.essential).entries)
        XCTAssertEqual(draft.layout.mapLayers, [.outages])
        XCTAssertFalse(draft.layout.hideEmpty)
        XCTAssertFalse(draft.layout.pairSummaries)
        XCTAssertFalse(draft.layout.showsDetails(.operators))
        XCTAssertFalse(draft.layout.showsDetails(.network))
        XCTAssertTrue(draft.layout.showsDetails(.outages))
        draft.undo()
        XCTAssertEqual(draft.layout, custom)

        draft.apply { $0.applyPreset(.field) }
        XCTAssertFalse(draft.layout.showsDetails(.operators))
        draft.apply { $0.setDetails(true, for: .network) }
        XCTAssertTrue(draft.layout.showsDetails(.network))
        XCTAssertEqual(draft.layout.hiddenDetails, [.operators])
        draft.apply { $0 = .default }
        XCTAssertTrue(draft.layout.hiddenDetails.isEmpty)
        XCTAssertEqual(draft.layout.mapLayers, Set(HomeMapLayer.allCases))
        XCTAssertTrue(draft.layout.hideEmpty && draft.layout.pairSummaries)
    }

    func testExisting209LayoutAndDetailsPersistUnderTheSameAccountKey() {
        let key = "SignalQuest.HomeLayout.nearby.v1.\(LocalAccountScope.storageNamespace(for: alice))"
        let old = #"{"version":3,"entries":[{"module":"network","size":"small"}],"mapLayers":["measures"],"hideEmpty":false,"pairSummaries":false}"#
        defaults.set(Data(old.utf8), forKey: key)
        var layout = HomeLayoutStore.layout(ownerScopeId: alice, defaults: defaults)
        XCTAssertEqual(layout.entries, [.init(module: .network, size: .small)])
        XCTAssertEqual(layout.mapLayers, [.measures])
        XCTAssertFalse(layout.hideEmpty)
        XCTAssertFalse(layout.pairSummaries)
        XCTAssertTrue(layout.showsDetails(.network))
        layout.setDetails(false, for: .network)
        layout.applyPreset(.community)
        HomeLayoutStore.save(layout, ownerScopeId: alice, defaults: defaults)
        var restored = HomeLayoutStore.layout(ownerScopeId: alice, defaults: defaults)
        XCTAssertEqual(restored, layout)
        restored.add(.network)
        XCTAssertFalse(restored.showsDetails(.network))
        XCTAssertTrue(HomeLayoutStore.layout(ownerScopeId: bruno, defaults: defaults).showsDetails(.network))
        HomeLayoutStore.save(.default, ownerScopeId: alice, defaults: defaults)
        XCTAssertNil(defaults.data(forKey: key))
    }

    func testUnknownDetailPreferencesDoNotClearTheLayout() throws {
        let json = #"{"version":5,"entries":[{"module":"outages","size":"medium"}],"hiddenDetails":["future","outages",null,42,"outages","week"]}"#
        let layout = try JSONDecoder().decode(HomeLayout.self, from: Data(json.utf8))
        XCTAssertEqual(layout.entries, [.init(module: .outages, size: .medium)])
        XCTAssertEqual(layout.hiddenDetails, [.outages, .week])
        XCTAssertTrue(layout.showsDetails(.network))
        let encoded = try JSONEncoder().encode(layout)
        XCTAssertEqual(try JSONDecoder().decode(HomeLayout.self, from: encoded), layout)
    }

    /// Seuls les chiffres collés à un « G » comptent comme génération.
    @MainActor
    func testHighestGenerationReadsOnlyDigitsAttachedToG() {
        XCTAssertEqual(SignalQuestHomeView.highestGeneration(["4G", "5G"]), "5G")
        XCTAssertEqual(SignalQuestHomeView.highestGeneration(["5G 3500"]), "5G")
        XCTAssertEqual(SignalQuestHomeView.highestGeneration(["2G/3G"]), "3G")
        XCTAssertEqual(SignalQuestHomeView.highestGeneration(["4g+5g"]), "5G")
        XCTAssertNil(SignalQuestHomeView.highestGeneration(["LTE", "3500"]))
        XCTAssertNil(SignalQuestHomeView.highestGeneration([]))
    }

    func testLoneSmallTakesTheFullRow() {
        var layout = HomeLayout.default
        layout.remove(.week)
        XCTAssertTrue(layout.rows(pairingSmall: true).allSatisfy { $0.count == 1 })
    }

    func testDisplayPairsIsolatedStatsWithoutRewritingTheElevenModuleLayout() {
        let modules: [HomeModule] = [.network, .outages, .latestTest, .operators, .week, .evolutions,
                                     .community, .followedSites, .liveFriends, .nearbyMeasures, .shortcuts]
        var layout = HomeLayout(entries: modules.map { .init(module: $0, size: .large) })
        layout.setSize(.small, for: .latestTest)
        layout.setSize(.small, for: .week)
        let displayed = layout.displayRows(pairingSmall: true)
        XCTAssertEqual(displayed.map { $0.map(\.module) }, [
            [.network], [.outages], [.latestTest, .week], [.operators], [.evolutions], [.community],
            [.followedSites], [.liveFriends], [.nearbyMeasures], [.shortcuts],
        ])
        XCTAssertEqual(layout.rows(pairingSmall: true).map { $0.map(\.module) }, modules.map { [$0] })
        XCTAssertEqual(layout.displayRows(pairingSmall: false).map { $0.map(\.module) }, modules.map { [$0] })
        HomeLayoutStore.save(layout, ownerScopeId: alice, defaults: defaults)
        XCTAssertEqual(HomeLayoutStore.layout(ownerScopeId: alice, defaults: defaults).entries.map(\.module), modules)
    }

    func testDisplayUsesFirstRemainingPositionAfterFilteringAndReordering() {
        var layout = HomeLayout(entries: [
            .init(module: .week, size: .small), .init(module: .community, size: .small),
            .init(module: .operators, size: .medium), .init(module: .latestTest, size: .small),
        ])
        XCTAssertEqual(layout.displayRows(pairingSmall: true), layout.rows(pairingSmall: true),
                       "La semaine partage déjà sa ligne avec la communauté")
        var visible = layout
        visible.remove(.community)
        XCTAssertEqual(visible.displayRows(pairingSmall: true).map { $0.map(\.module) }, [
            [.week, .latestTest], [.operators],
        ])
        layout.move(.latestTest, by: -3)
        XCTAssertEqual(layout.displayRows(pairingSmall: true).map { $0.map(\.module) }, [
            [.latestTest, .week], [.community], [.operators],
        ])
        visible = layout
        visible.remove(.week)
        XCTAssertEqual(visible.displayRows(pairingSmall: true).map { $0.map(\.module) }, [
            [.latestTest, .community], [.operators],
        ])
        visible.setSize(.medium, for: .community)
        visible.add(.week)
        visible.setSize(.large, for: .week)
        XCTAssertEqual(visible.displayRows(pairingSmall: true), visible.rows(pairingSmall: true))
    }

    func testReorderingDisplayedSummariesSeparatesThemUntilUndone() throws {
        let saved = HomeLayout(entries: [
            .init(module: .latestTest, size: .small), .init(module: .operators, size: .large),
            .init(module: .week, size: .small), .init(module: .community, size: .medium),
        ])
        var draft = HomeLayoutDraft(saved)
        XCTAssertEqual(saved.displayRows(pairingSmall: true).first?.map(\.module), [.latestTest, .week])
        draft.apply { $0.moveDisplayed(.week, by: 1, pairingSmall: true) }
        XCTAssertFalse(draft.layout.pairSummaries)
        let restored = try JSONDecoder().decode(HomeLayout.self, from: JSONEncoder().encode(draft.layout))
        XCTAssertEqual(restored.displayRows(pairingSmall: true).map { $0.map(\.module) },
                       [[.latestTest], [.operators], [.week], [.community]])
        draft.undo()
        XCTAssertEqual(draft.layout, saved)
    }

    func testGripTargetsAcrossUnequalRowsAndResizeDeadZone() {
        let frames: [HomeModule: CGRect] = [
            .localMap: CGRect(x: 0, y: 0, width: 360, height: 216),
            .latestTest: CGRect(x: 0, y: 235, width: 170, height: 125),
            .week: CGRect(x: 190, y: 235, width: 170, height: 125),
        ]
        XCTAssertEqual(HomeTileTarget.closest(to: CGPoint(x: 210, y: 220), frames: frames), .localMap)
        XCTAssertEqual(HomeTileTarget.closest(to: CGPoint(x: 202, y: 346), frames: frames), .week)
        XCTAssertEqual(HomeTileTarget.resized(.medium, by: CGSize(width: 6, height: -8)), .medium)
        XCTAssertEqual(HomeTileTarget.resized(.large, by: CGSize(width: -55, height: -60)), .medium)
        XCTAssertEqual(HomeTileTarget.resized(.large, by: CGSize(width: -115, height: 5)), .small)
        XCTAssertEqual(HomeTileTarget.resized(.small, by: CGSize(width: 130, height: 1)), .large)
    }

    func testEditingKeepsEveryModuleOnceAndInASupportedSize() {
        var layout = HomeLayout.preset(.essential)
        layout.add(.week)
        layout.add(.week)
        XCTAssertEqual(layout.entries.filter { $0.module == .week }.count, 1)
        layout.setSize(.large, for: .week)
        XCTAssertEqual(layout.entries.last?.size, .large)
        layout.setSize(.small, for: .outages)
        XCTAssertEqual(layout.entries[1].size, .small)
        layout.move(.week, by: -10)
        XCTAssertEqual(layout.entries.first?.module, .week)
        layout.move(.week, by: 1)
        XCTAssertEqual(layout.entries.map(\.module), [.network, .week, .outages, .latestTest])
        layout.move(fromOffsets: IndexSet(integer: 0), toOffset: 4)
        XCTAssertEqual(layout.entries.map(\.module), [.week, .outages, .latestTest, .network])
        layout.remove(.network)
        XCTAssertTrue(layout.available.contains(.network), "Un module retiré revient dans « À ajouter »")
        XCTAssertNil(layout.matchingPreset)
    }

    func testUpgradeStartsEveryoneOnNearbyOnceAndKeepsLaterChoices() throws {
        let v1 = #"{"version":1,"entries":[{"module":"network","size":"large"}]}"#
        let v2 = #"{"version":2,"entries":[],"mapLayers":[]}"#
        for (account, old) in [(alice, v1), (bruno, v2)] {
            let key = "SignalQuest.HomeLayout.v1.\(LocalAccountScope.storageNamespace(for: account))"
            defaults.set(Data(old.utf8), forKey: key)
            let initial = HomeLayoutStore.layout(ownerScopeId: account, defaults: defaults)
            XCTAssertEqual(initial, .preset(.nearby))
            XCTAssertEqual(initial.entries.first?.module, .localMap)
            XCTAssertEqual(initial.mapLayers, Set(HomeMapLayer.allCases))
            XCTAssertEqual(defaults.data(forKey: key), Data(old.utf8))
        }

        var edited = HomeLayout.default
        edited.remove(.localMap)
        edited.setSize(.large, for: .week)
        edited.hideEmpty = false
        edited.mapLayers = [.news]
        HomeLayoutStore.save(edited, ownerScopeId: alice, defaults: defaults)
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        XCTAssertEqual(HomeLayoutStore.layout(ownerScopeId: alice, defaults: reopened), edited)
        XCTAssertEqual(HomeLayoutStore.layout(ownerScopeId: bruno, defaults: reopened), .default)
        HomeLayoutStore.save(.default, ownerScopeId: alice, defaults: reopened)
        XCTAssertEqual(HomeLayoutStore.layout(ownerScopeId: alice, defaults: reopened), .default)
    }

    func testEmptyModulePreferenceMigratesFromV2AndSurvivesEditsPerAccount() throws {
        let json = #"{"version":2,"entries":[{"module":"network","size":"medium"}],"mapLayers":["measures"]}"#
        var layout = try JSONDecoder().decode(HomeLayout.self, from: Data(json.utf8))
        XCTAssertTrue(layout.hideEmpty)
        XCTAssertEqual(layout.mapLayers, [.measures])
        layout.hideEmpty = false
        layout.add(.community)
        layout.move(.community, by: -1)
        HomeLayoutStore.save(layout, ownerScopeId: alice, defaults: defaults)
        let restored = HomeLayoutStore.layout(ownerScopeId: alice, defaults: defaults)
        XCTAssertEqual(restored, layout)
        XCTAssertFalse(restored.hideEmpty)
        XCTAssertTrue(HomeLayoutStore.layout(ownerScopeId: bruno, defaults: defaults).hideEmpty)
        HomeLayoutStore.save(.default, ownerScopeId: alice, defaults: defaults)
        XCTAssertTrue(HomeLayoutStore.layout(ownerScopeId: alice, defaults: defaults).hideEmpty)
    }

    func testEmptyVersionOneLayoutIsPreservedAndEveryModuleCanBeAddedAndResized() throws {
        let data = Data(#"{"version":1,"entries":[]}"#.utf8)
        var layout = try JSONDecoder().decode(HomeLayout.self, from: data)
        XCTAssertTrue(layout.entries.isEmpty)
        XCTAssertEqual(layout.available.count, 12)
        for module in HomeModule.allCases {
            layout.add(module)
            for size in [HomeModuleSize.small, .medium, .large] {
                layout.setSize(size, for: module)
                let stored = try JSONEncoder().encode(layout)
                let restored = try JSONDecoder().decode(HomeLayout.self, from: stored)
                XCTAssertEqual(restored.entries.last, .init(module: module, size: size))
            }
        }
        XCTAssertTrue(layout.available.isEmpty)
        for module in HomeModule.allCases { layout.remove(module) }
        HomeLayoutStore.save(layout, ownerScopeId: alice, defaults: defaults)
        XCTAssertTrue(HomeLayoutStore.layout(ownerScopeId: alice, defaults: defaults).entries.isEmpty)
    }

    func testMapLayersCanBeEmptyAndStayIndependentOfModules() throws {
        var layout = HomeLayout.default
        layout.mapLayers = []
        layout.remove(.localMap)
        HomeLayoutStore.save(layout, ownerScopeId: alice, defaults: defaults)
        var restored = HomeLayoutStore.layout(ownerScopeId: alice, defaults: defaults)
        restored.add(.localMap)
        XCTAssertTrue(restored.mapLayers.isEmpty)
        XCTAssertTrue(restored.entries.contains { $0.module == .outages })
        let future = #"{"version":5,"entries":[{"module":"localMap","size":"medium"}],"mapLayers":["measures","future"]}"#
        let compatible = try JSONDecoder().decode(HomeLayout.self, from: Data(future.utf8))
        XCTAssertEqual(compatible.mapLayers, [.measures])
    }

    func testUndoAfterResetRestoresDraftWithoutWritingStorage() {
        var draft = HomeLayoutDraft(.default)
        draft.apply { $0.remove(.network) }
        draft.apply { $0.move(.evolutions, by: -1) }
        draft.apply { $0.mapLayers = [.measures] }
        draft.apply { $0.hideEmpty = false }
        let edited = draft.layout
        draft.apply { $0 = .default }
        draft.apply { $0 = .default }
        XCTAssertTrue(draft.layout.hideEmpty)
        draft.undo()
        XCTAssertEqual(draft.layout, edited, "Une action sans effet ne doit pas consommer une annulation")
        XCTAssertFalse(draft.layout.hideEmpty)
        XCTAssertEqual(HomeLayoutStore.layout(ownerScopeId: alice, defaults: defaults), .default)
        draft.undo()
        XCTAssertTrue(draft.layout.hideEmpty)
        draft.undo()
        XCTAssertEqual(draft.layout.mapLayers, [.outages, .news, .measures])
        draft.undo()
        draft.undo()
        XCTAssertEqual(draft.layout, .default)
        XCTAssertFalse(draft.canUndo)
    }

    func testEachAccountKeepsItsOwnHome() {
        HomeLayoutStore.save(.preset(.field), ownerScopeId: alice, defaults: defaults)
        XCTAssertEqual(HomeLayoutStore.layout(ownerScopeId: alice, defaults: defaults), .preset(.field))
        XCTAssertEqual(HomeLayoutStore.layout(ownerScopeId: bruno, defaults: defaults), .default)
        HomeLayoutStore.save(.default, ownerScopeId: alice, defaults: defaults)
        XCTAssertEqual(HomeLayoutStore.layout(ownerScopeId: alice, defaults: defaults), .default)
    }

    func testUnknownOrDuplicatedModulesAreDroppedNotTheWholeHome() throws {
        let json = #"{"version":2,"entries":[{"module":"radar","size":"large"},{"module":"week","size":"small"},{"module":"outages","size":"small"},{"module":"week","size":"large"}]}"#
        let layout = try JSONDecoder().decode(HomeLayout.self, from: Data(json.utf8))
        XCTAssertEqual(layout.entries, [
            HomeModuleEntry(module: .week, size: .small),
            HomeModuleEntry(module: .outages, size: .small),
        ])
        let roundTrip = try JSONDecoder().decode(HomeLayout.self, from: JSONEncoder().encode(layout))
        XCTAssertEqual(roundTrip, layout)
    }
}

/// Module Communauté de l'Accueil : les derniers posts des autres membres,
/// chacun résumé par le titre de sa carte du fil et une ligne de texte.
final class HomeFeedPreviewTests: XCTestCase {
    private func item(_ id: String, kind: String = "post", text: String = "Bonjour", mine: Bool? = nil) -> UnifiedSocialFeedItem {
        let isMine = mine.map { #","isMine":\#($0)"# } ?? ""
        let raw = #"{"id":"\#(id)","kind":"\#(kind)","author":{"id":"a-\#(id)","name":"Camille"},"text":"\#(text)"\#(isMine)}"#
        return try! JSONDecoder.signalQuest.decode(UnifiedSocialFeedItem.self, from: Data(raw.utf8))
    }

    func testRowReadsLikeTheFeedCard() {
        let speedtest = HomeFeedPreview(item: item("1", kind: "speedtest", text: "412 Mb/s à Paris"))
        XCTAssertEqual(speedtest.symbol, "speedometer")
        XCTAssertEqual(speedtest.header, "Camille · \(String(localized: "Test de débit"))")
        XCTAssertEqual(speedtest.line, "412 Mb/s à Paris")

        let photo = HomeFeedPreview(item: item("2", kind: "antenna_photo"))
        XCTAssertEqual(photo.symbol, "camera")
        XCTAssertEqual(photo.header, "Camille · \(String(localized: "Photo d’un support"))")

        // Une publication ordinaire n'a pas de type ; son texte tient sur une ligne.
        let post = HomeFeedPreview(item: item("3", text: "Premi\\u00e8re ligne\\nseconde"))
        XCTAssertEqual(post.header, "Camille")
        XCTAssertEqual(post.line, "Première ligne seconde")
        XCTAssertNil(HomeFeedPreview(item: item("4", text: "  ")).line)
    }

    func testOnlyOtherMembersPostsAreShownThreeAtMost() {
        let items = [item("mine", mine: true), item("a"), item("b", mine: false), item("c"), item("d")]
        XCTAssertEqual(HomeFeedPreview.others(in: items).map(\.id), ["a", "b", "c"])
    }
}

/// E3 (audit du 21/11) : l'Accueil demande les sites prévus d'un cadre qui couvre ses 5 km, à une
/// adresse stable d'une position voisine à l'autre, au lieu de la liste du marché entier.
final class HomeEvolutionsBoundsTests: XCTestCase {
    @MainActor
    func testEvolutionsAskForABoxCoveringFiveKilometresAtAStableAddress() {
        let roanne = CLLocationCoordinate2D(latitude: 46.0368, longitude: 4.0726)
        let box = SignalQuestHomeView.evolutionBounds(around: roanne)
        let metresPerDegree = 111_320.0, cosLat = cos(roanne.latitude * .pi / 180)
        XCTAssertGreaterThanOrEqual((box.north - roanne.latitude) * metresPerDegree, 5_000)
        XCTAssertGreaterThanOrEqual((roanne.latitude - box.south) * metresPerDegree, 5_000)
        XCTAssertGreaterThanOrEqual((box.east - roanne.longitude) * metresPerDegree * cosLat, 5_000)
        XCTAssertGreaterThanOrEqual((roanne.longitude - box.west) * metresPerDegree * cosLat, 5_000)
        XCTAssertLessThan((box.north - box.south) * metresPerDegree, 14_000, "un cadre, pas le marché")
        // 300 m plus loin, dans le même centième de degré : même cadre, donc même cache.
        XCTAssertEqual(SignalQuestHomeView.evolutionBounds(around: CLLocationCoordinate2D(latitude: 46.0395, longitude: 4.0741)), box)
        XCTAssertEqual(box.north, (box.north * 10_000).rounded() / 10_000)
    }

    func testPlannedSitesOfABoxSendTheFourBoundsTogether() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let seen = PlannedSitesQueries()
        defer { MockURLProtocol.requestHandler = nil }
        MockURLProtocol.requestHandler = { request in
            seen.append(request.url!)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(#"{"sites":[]}"#.utf8))
        }
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("unit-test-session")
        let service = MapSnapshotService(api: APIClient(config: .test, credentials: credentials, session: URLSession(configuration: config)),
                                         cache: DiskCache(folderName: "PlannedBox-\(UUID().uuidString)", evicts: false))
        let box = MapBounds(north: 46.09, south: 45.98, east: 4.15, west: 3.99)
        _ = try await service.plannedSitesLayer(market: "FR", operatorName: "ALL", near: box)
        _ = try await service.plannedSitesLayer(market: "FR", operatorName: "ALL", near: box)
        let urls = seen.urls
        XCTAssertEqual(urls.count, 1, "le second appel lit le cache de 5 min")
        let items = URLComponents(url: try XCTUnwrap(urls.first), resolvingAgainstBaseURL: false)?.queryItems ?? []
        let values = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(urls.first?.path, "/api/map/planned-sites")
        XCTAssertEqual(values["market"], "FR")
        XCTAssertEqual(values["operator"], "ALL")
        XCTAssertEqual(values["north"], "46.09")
        XCTAssertEqual(values["south"], "45.98")
        XCTAssertEqual(values["east"], "4.15")
        XCTAssertEqual(values["west"], "3.99")
    }
}

private final class PlannedSitesQueries: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL] = []
    var urls: [URL] { lock.withLock { stored } }
    func append(_ url: URL) { lock.withLock { stored.append(url) } }
}
