import XCTest
import UIKit
@testable import SignalQuest

/// Vague 8, Accueil B « Dernier test en vedette » : disposition par défaut, accueils déjà
/// personnalisés intacts, carte encre lisible, attente à la hauteur de la carte.
final class Wave8HomeTests: XCTestCase {
    private let alice = "user:" + String(repeating: "a", count: 64)
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "Wave8HomeTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testDefaultPutsTheLatestTestInInkAndDropsTheDuplicateTestButton() {
        let layout = HomeLayout.default
        XCTAssertEqual(layout.entries.first, .init(module: .outages, size: .medium))
        XCTAssertEqual(layout.entries[1], .init(module: .latestTest, size: .large))
        XCTAssertTrue(layout.showsInkTest)
        XCTAssertEqual(layout.entries[2], .init(module: .localMap, size: .medium))
        XCTAssertEqual(layout.displayRows(pairingSmall: true).map { $0.map(\.module) }[3], [.operators, .week])
        var without = layout
        without.setSize(.small, for: .latestTest)
        XCTAssertFalse(without.showsInkTest, "Sans la carte encre, la carte réseau garde son bouton Tester")
        without.setSize(.large, for: .latestTest)
        without.remove(.latestTest)
        XCTAssertFalse(without.showsInkTest)
    }

    func testAnAlreadyPersonalizedHomeIsReadBackExactly() throws {
        // L'ancienne disposition par défaut, enregistrée avec un autre choix : elle reste telle quelle.
        let old = #"""
        {"version":4,"hideEmpty":false,"pairSummaries":true,"mapLayers":["outages","news","measures"],
         "hiddenDetails":[],"entries":[
         {"module":"localMap","size":"large"},{"module":"outages","size":"medium"},
         {"module":"evolutions","size":"medium"},{"module":"network","size":"medium"},
         {"module":"latestTest","size":"small"},{"module":"week","size":"small"},
         {"module":"operators","size":"medium"}]}
        """#
        let key = "SignalQuest.HomeLayout.nearby.v1.\(LocalAccountScope.storageNamespace(for: alice))"
        defaults.set(Data(old.utf8), forKey: key)
        let restored = HomeLayoutStore.layout(ownerScopeId: alice, defaults: defaults)
        XCTAssertEqual(restored.entries.map(\.module),
                       [.localMap, .outages, .evolutions, .network, .latestTest, .week, .operators])
        XCTAssertEqual(restored.entries.map(\.size), [.large, .medium, .medium, .medium, .small, .small, .medium])
        XCTAssertFalse(restored.showsInkTest)
        XCTAssertNotEqual(restored, .default)
        // Une disposition jamais enregistrée reçoit la nouvelle.
        let bruno = "user:" + String(repeating: "b", count: 64)
        XCTAssertEqual(HomeLayoutStore.layout(ownerScopeId: bruno, defaults: defaults), .default)
        // Un petit « Dernier test » reste petit : seule la grande taille devient la carte encre.
        var small = HomeLayout.default
        small.setSize(.small, for: .latestTest)
        HomeLayoutStore.save(small, ownerScopeId: alice, defaults: defaults)
        XCTAssertEqual(HomeLayoutStore.layout(ownerScopeId: alice, defaults: defaults), small)
    }

    func testTabletNeverLeavesAHoleNextToALoneRow() {
        let rows = HomeDashboardRow.columns(HomeLayout.default.displayRows(pairingSmall: true))
        XCTAssertTrue(rows.allSatisfy { $0.second != nil || $0.spansBothColumns })
        // La panne en une ligne est suivie d'un grand module : elle prend les deux colonnes.
        XCTAssertEqual(rows.first?.first.map(\.module), [.outages])
        XCTAssertEqual(rows.first?.spansBothColumns, true)
        XCTAssertNil(rows.first?.second)
        // Deux rangées voisines restent côte à côte, sans changer l'ordre.
        let layout = HomeLayout(entries: [.init(module: .network, size: .medium), .init(module: .evolutions, size: .medium)])
        let pair = HomeDashboardRow.columns(layout.rows(pairingSmall: true))
        XCTAssertEqual(pair.count, 1)
        XCTAssertFalse(pair[0].spansBothColumns)
    }

    /// iPhone Duo déplié (choix du 25/12) : le dernier test à côté de la carte, les deux petites tuiles
    /// chacune dans sa colonne. Sur un iPad plein écran, rien ne change.
    func testUnfoldedPhoneShowsTheLatestTestNextToTheMap() {
        let rows = HomeLayout.default.displayRows(pairingSmall: true)
        let short = HomeDashboardRow.columns(rows, isShort: true)
        XCTAssertEqual(short.map { $0.first.map(\.module) + ($0.second ?? []).map(\.module) },
                       [[.outages], [.latestTest, .localMap], [.operators, .week], [.evolutions, .network]])
        XCTAssertEqual(short.map(\.spansBothColumns), [true, false, true, false])
        let tablet = HomeDashboardRow.columns(rows)
        XCTAssertTrue(tablet.contains { $0.first.map(\.module) == [.latestTest] && $0.spansBothColumns })
        // Un grand module seul en fin de page garde toute la largeur.
        XCTAssertEqual(HomeDashboardRow.columns([[.init(module: .operators, size: .large)]], isShort: true).map(\.spansBothColumns), [true])
    }

    @MainActor
    func testTheDefaultMapIsLowerThanTheLargeOne() {
        for regular in [false, true] {
            for size in HomeModuleSize.allCases {
                XCTAssertGreaterThan(HomeLocalMap.height(for: size, regular: regular), 0)
            }
            XCTAssertLessThan(HomeLocalMap.height(for: .medium, regular: regular),
                              HomeLocalMap.height(for: .large, regular: regular),
                              "La carte par défaut est plus basse que l'ancienne grande carte")
        }
    }

    // MARK: Lisibilité de la carte encre

    private func rgb(_ color: UIColor, _ style: UIUserInterfaceStyle) -> (CGFloat, CGFloat, CGFloat) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getRed(&r, green: &g, blue: &b, alpha: &a)
        return (r, g, b)
    }

    private func luminance(_ c: (CGFloat, CGFloat, CGFloat)) -> CGFloat {
        func channel(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(c.0) + 0.7152 * channel(c.1) + 0.0722 * channel(c.2)
    }

    private func ratio(_ a: (CGFloat, CGFloat, CGFloat), _ b: (CGFloat, CGFloat, CGFloat)) -> CGFloat {
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    func testInkCardTextReachesSixToOneInBothAppearances() {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let card = rgb(UIColor(HomeInk.card), style)
            let primary = rgb(UIColor(HomeInk.paper), style)
            let alpha = CGFloat(HomeInk.secondaryOpacity)
            let secondary = (primary.0 * alpha + card.0 * (1 - alpha),
                             primary.1 * alpha + card.1 * (1 - alpha),
                             primary.2 * alpha + card.2 * (1 - alpha))
            XCTAssertGreaterThanOrEqual(ratio(primary, card), 6, "texte principal, \(style.rawValue)")
            XCTAssertGreaterThanOrEqual(ratio(secondary, card), 6, "texte secondaire, \(style.rawValue)")
            // Le bouton « Tester », papier sur la carte dans les deux apparences.
            XCTAssertGreaterThanOrEqual(ratio(rgb(UIColor(HomeInk.onPaper), style), primary), 6, "bouton, \(style.rawValue)")
            // En sombre, la carte reste sombre (elle éblouirait) mais plus claire que le fond et les autres cartes.
            let page = rgb(UIColor(SQColor.bg), style)
            if style == .dark {
                XCTAssertLessThan(luminance(card), 0.05)
                XCTAssertGreaterThan(luminance(card), luminance(rgb(UIColor(SQColor.surface), style)))
                XCTAssertGreaterThan(luminance(card), luminance(page))
            } else {
                XCTAssertGreaterThanOrEqual(ratio(card, page), 6)
            }
        }
    }

    /// L'icône verte du titre « Dernier test » se lit sur la carte encre, dans les quatre thèmes
    /// (clair, sombre, noir intense, mode terrain).
    func testInkCardSuccessIconReachesThreeToOneInTheFourThemes() {
        let defaults = UserDefaults.standard
        let saved = (defaults.object(forKey: SQOledPalette.storageKey), defaults.object(forKey: SQFieldMode.storageKey))
        defer {
            defaults.set(saved.0, forKey: SQOledPalette.storageKey)
            defaults.set(saved.1, forKey: SQFieldMode.storageKey)
        }
        let themes: [(UIUserInterfaceStyle, oled: Bool, field: Bool)] = [
            (.light, false, false), (.dark, false, false), (.dark, true, false), (.light, false, true)
        ]
        for theme in themes {
            defaults.set(theme.oled, forKey: SQOledPalette.storageKey)
            defaults.set(theme.field, forKey: SQFieldMode.storageKey)
            let card = rgb(UIColor(HomeInk.card), theme.0)
            let icon = rgb(UIColor(HomeInk.success), theme.0)
            XCTAssertGreaterThanOrEqual(ratio(icon, card), 3, "icône verte, \(theme)")
        }
    }
}
