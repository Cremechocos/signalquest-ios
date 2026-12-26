import XCTest
import SwiftUI
import Combine
@testable import SignalQuest

/// Anciennes préférences basemap : aucun chemin ne doit réactiver CARTO.
final class MapBackdropMigrationTests: XCTestCase {
    func testLegacyCartoResolvesToNativeAppleEvenBeforeMigration() {
        XCTAssertEqual(MapBackdrop.resolve("carto"), .applePlan)
        XCTAssertEqual(MapBackdrop.carto.mapKitKind, .applePlan)
        XCTAssertFalse(MapBackdrop.carto.usesThirdPartyTiles)
        XCTAssertEqual(MapBackdrop.carto.label, MapBackdrop.applePlan.label)
    }

    func testOnlySupportedChoicesAreOfferedAndUnknownValuesAreSafe() {
        XCTAssertEqual(MapBackdrop.allCases, [.applePlan, .osm, .topo, .satellite])
        XCTAssertEqual(MapBackdrop.resolve(nil), .applePlan)
        XCTAssertEqual(MapBackdrop.resolve("future-provider"), .applePlan)
        for choice in MapBackdrop.allCases {
            XCTAssertEqual(MapBackdrop.resolve(choice.rawValue), choice)
        }
    }

    func testMigrationIsIdempotentAndPreservesUnrelatedPreferences() throws {
        let suite = "SignalQuest.MapBackdropTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("carto", forKey: MapBackdrop.storageKey)
        defaults.set("sentinel", forKey: "unrelated-setting")
        MapBackdrop.migrateLegacyPreference(in: defaults)
        MapBackdrop.migrateLegacyPreference(in: defaults)
        XCTAssertEqual(defaults.string(forKey: MapBackdrop.storageKey), "applePlan")
        XCTAssertEqual(MapBackdrop.current(in: defaults), .applePlan)
        XCTAssertEqual(defaults.string(forKey: "unrelated-setting"), "sentinel")
    }

    func testMigrationDoesNotOverwriteAnExplicitSupportedChoice() throws {
        let suite = "SignalQuest.MapBackdropTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for choice in MapBackdrop.allCases {
            defaults.set(choice.rawValue, forKey: MapBackdrop.storageKey)
            MapBackdrop.migrateLegacyPreference(in: defaults)
            XCTAssertEqual(defaults.string(forKey: MapBackdrop.storageKey), choice.rawValue)
        }
    }
}

/// Réglages d'affichage de la carte : croisement des bandes et style d'azimut.
/// Tous deux persistent entre deux lancements, et leur valeur par défaut doit
/// reproduire le comportement d'avant — sinon la carte changerait toute seule
/// pour les utilisateurs existants.
final class MapDisplayPreferencesTests: XCTestCase {

    override func setUp() {
        super.setUp()
        MapBandMatchStore.reset()
        MapAzimuthStyleStore.reset()
    }

    override func tearDown() {
        MapBandMatchStore.reset()
        MapAzimuthStyleStore.reset()
        super.tearDown()
    }

    // MARK: Croisement des bandes

    func testBandMatchDefaultsToTheHistoricalBehaviour() {
        XCTAssertEqual(MapBandMatchStore.last(), .any)
    }

    func testBandMatchRoundTrips() {
        for mode in BandMatchMode.allCases {
            MapBandMatchStore.save(mode)
            XCTAssertEqual(MapBandMatchStore.last(), mode)
        }
    }

    /// La valeur brute part telle quelle en `?bandMatch=` : la changer casserait
    /// le contrat avec le backend, qui attend ces trois jetons exacts.
    func testBandMatchRawValuesMatchTheApiContract() {
        XCTAssertEqual(BandMatchMode.any.rawValue, "any")
        XCTAssertEqual(BandMatchMode.all.rawValue, "all")
        XCTAssertEqual(BandMatchMode.only.rawValue, "only")
    }

    /// Une valeur écrite par une version future (ou corrompue) ne doit pas
    /// planter ni bloquer la carte : on retombe sur le défaut.
    func testUnknownStoredBandMatchFallsBackToAny() {
        UserDefaults.standard.set("quelque-chose", forKey: MapBandMatchStore.key)
        XCTAssertEqual(MapBandMatchStore.last(), .any)
    }

    // MARK: Style d'azimut

    /// Secteurs par défaut, comme le web et Android (décision du 20/10).
    func testAzimuthStyleDefaultsToSectors() {
        XCTAssertEqual(MapAzimuthStyleStore.last(), .lobes)
    }

    /// L'ancienne clé portait « Traits » sans dire s'il avait été choisi :
    /// elle n'est plus lue.
    func testLegacyStoredStyleIsIgnored() {
        UserDefaults.standard.set("lines", forKey: "map.azimuthStyle.v1")
        defer { UserDefaults.standard.removeObject(forKey: "map.azimuthStyle.v1") }
        XCTAssertEqual(MapAzimuthStyleStore.last(), .lobes)
    }

    /// « Aucun » ne s'enregistrait que par un choix : le testeur retrouve
    /// l'interrupteur éteint, et Secteurs au rallumage.
    func testLegacyHiddenTurnsTheSwitchOffWithSectorsBehindIt() {
        UserDefaults.standard.set("hidden", forKey: MapAzimuthStyleStore.legacyKey)
        defer { UserDefaults.standard.removeObject(forKey: MapAzimuthStyleStore.legacyKey) }
        XCTAssertEqual(MapAzimuthStyleStore.last(), .hidden)
        XCTAssertEqual(MapAzimuthStyleStore.lastDrawing(), .lobes)
    }

    /// Éteindre puis rallumer rend le dernier dessin choisi.
    func testSwitchingBackOnRestoresTheLastDrawing() {
        MapAzimuthStyleStore.save(.lines)
        MapAzimuthStyleStore.save(.hidden)
        XCTAssertEqual(MapAzimuthStyleStore.last(), .hidden)
        XCTAssertEqual(MapAzimuthStyleStore.lastDrawing(), .lines)
    }

    func testAzimuthStyleRoundTrips() {
        for style in AzimuthStyle.allCases {
            MapAzimuthStyleStore.save(style)
            XCTAssertEqual(MapAzimuthStyleStore.last(), style)
        }
    }

    func testUnknownStoredAzimuthStyleFallsBackToTheDefault() {
        UserDefaults.standard.set("fleches", forKey: MapAzimuthStyleStore.key)
        XCTAssertEqual(MapAzimuthStyleStore.last(), .lobes)
    }

    /// Deux dessins plus l'interrupteur éteint (`hidden`) : le quatrième
    /// style (flèches) a été écarté, ce test évite qu'il revienne par inadvertance.
    func testThreeAzimuthStylesAreOffered() {
        XCTAssertEqual(AzimuthStyle.allCases, [.lobes, .lines, .hidden])
    }
}

/// Dégagement des contenus flottants posés sur une carte plein écran.
///
/// Ces contenus (légende, notice, panneau de contrôle) sont dans un `ZStack`
/// avec une carte qui fait `ignoresSafeArea()` : ils retombent donc au bas
/// PHYSIQUE de l'écran, là où le dock flottant les recouvre. Le
/// `sqDockSafeArea()` posé sur l'onglet ne les atteint pas.
final class DockFloatingInsetTests: XCTestCase {

    /// Le dégagement doit couvrir toute la hauteur du dock, sinon le contenu
    /// passe dessous — c'est le retour testeur qui a motivé la constante.
    func testFloatingInsetClearsTheWholeDock() {
        let inset = SQDock.floatingContentInset
        if SQDock.isInUse {
            XCTAssertGreaterThanOrEqual(inset, SQDock.clearance,
                                        "le dock SignalQuest se superpose : il faut réserver toute sa hauteur")
        } else {
            // Barre native : la safe area est déjà décalée, un simple souffle suffit.
            XCTAssertGreaterThan(inset, 0)
            XCTAssertLessThan(inset, SQDock.clearance)
        }
    }

    /// Les vues combinent l'inset avec leur propre marge d'habillage. Avec la
    /// barre native l'inset VAUT `SQSpace.lg` : une soustraction nue donnerait
    /// alors zéro — acceptable — mais une marge plus grande donnerait un padding
    /// négatif, qui retire de l'espace. Le helper doit borner à zéro.
    func testCombinedInsetNeverGoesNegative() {
        XCTAssertGreaterThanOrEqual(SQDock.floatingContentInset(subtracting: SQSpace.lg), 0)
        XCTAssertGreaterThanOrEqual(SQDock.floatingContentInset(subtracting: SQSpace.md), 0)
        // Cas extrême : une marge bien plus grande que l'inset.
        XCTAssertEqual(SQDock.floatingContentInset(subtracting: 500), 0)
    }

    /// IOS-062 : la barre native (iOS 26+) se rétracte seule ; seul le dock SignalQuest
    /// suit le défilement, sans republier le routeur (voir `SQDockScrollTests`).
    func testOnlyTheSignalQuestDockFollowsTheScroll() {
        XCTAssertEqual(SQDock.minimizesOnScroll, SQDock.isInUse)
    }

    /// Avec le dock SignalQuest, le dégagement combiné doit rester substantiel :
    /// c'est lui qui empêche la légende de passer sous la rangée flottante.
    func testSignalQuestDockKeepsARealClearanceAfterSubtraction() throws {
        try XCTSkipUnless(SQDock.isInUse, "cas du dock SignalQuest uniquement")
        XCTAssertGreaterThanOrEqual(SQDock.floatingContentInset(subtracting: SQSpace.lg), SQDock.clearance - SQSpace.lg)
    }
}

/// Dock SignalQuest, piste E (choix d'Alexandre du 14/12) : il suit le doigt au
/// défilement, se cale ouvert ou masqué au relâché, et le glissé sur la rangée
/// choisit l'onglet sous le doigt.
@MainActor
final class SQDockScrollTests: XCTestCase {

    func testGlassDockShrinksContinuouslyAndReversesAtTheOldThreshold() {
        let scroll = SQDockScroll()
        func layout() -> SQGlassDockLayout {
            SQGlassDockLayout(containerWidth: 393, progress: scroll.progress)
        }
        let expanded = layout().width
        scroll.follow(59)
        let before = layout().width
        scroll.follow(1)
        let middle = layout().width
        scroll.follow(1)
        let after = layout().width
        XCTAssertGreaterThan(expanded, before)
        XCTAssertGreaterThan(before, middle)
        XCTAssertGreaterThan(middle, after)
        XCTAssertLessThan(before - after, 6, "Pas de saut au passage des 60 pt")
        scroll.follow(-2)
        XCTAssertEqual(layout().width, before, accuracy: 0.001)
        scroll.follow(120)
        XCTAssertEqual(layout().width, SQGlassDockLayout.diameter)
        XCTAssertEqual(middle, (expanded + layout().width) / 2, accuracy: 0.001)
    }

    func testGlassDockKeepsItsLeftEdgeFixedAndBringsEveryTabIntoTheCircle() {
        for width: CGFloat in [320, 393, 560] {
            let open = SQGlassDockLayout(containerWidth: width, progress: 0)
            let half = SQGlassDockLayout(containerWidth: width, progress: 0.5)
            let closed = SQGlassDockLayout(containerWidth: width, progress: 1)
            let slot = open.expandedContentWidth / 5
            XCTAssertGreaterThanOrEqual(slot, 44)
            XCTAssertEqual(closed.width, 50)
            for layout in [open, half, closed] {
                XCTAssertEqual(layout.centerX - layout.width / 2, 23, accuracy: 0.001)
            }
            XCTAssertEqual(open.inactiveOpacity, 1)
            XCTAssertLessThan(half.inactiveOpacity, 0.5)
            XCTAssertEqual(closed.inactiveOpacity, 0)
            for index in 0..<5 {
                let x = (CGFloat(index) - 2) * slot
                XCTAssertEqual(open.itemOffset(at: index, count: 5), 0)
                let start = width / 2 + x
                let midpoint = half.centerX + x + half.itemOffset(at: index, count: 5)
                let end = closed.centerX + x + closed.itemOffset(at: index, count: 5)
                XCTAssertEqual(midpoint, (start + 48) / 2, accuracy: 0.001)
                XCTAssertEqual(end, 48, accuracy: 0.001)
            }
        }
    }

    func testTapKeepsGlassDockOpenThroughInertiaUntilTheNextGesture() {
        let scroll = SQDockScroll()
        scroll.follow(120)
        scroll.revealFromTap(nil)
        scroll.follow(80)
        scroll.settle(nil)
        XCTAssertEqual(scroll.offset, 0, "L’élan du même geste ne doit pas refermer la barre")
        scroll.beginGesture()
        scroll.follow(80)
        scroll.settle(nil)
        XCTAssertEqual(scroll.progress, 1)
    }

    /// Le dock descend de ce que le contenu défile et remonte d'autant, borné
    /// entre déployé (0) et masqué (`hideDistance`).
    func testFollowsTheFingerWithinBounds() {
        let scroll = SQDockScroll()
        scroll.follow(30)
        XCTAssertEqual(scroll.offset, 30)
        scroll.follow(-10)
        XCTAssertEqual(scroll.offset, 20)
        scroll.follow(500)
        XCTAssertEqual(scroll.offset, SQDockScroll.hideDistance)
        XCTAssertEqual(scroll.progress, 1)
        scroll.follow(-1_000)
        XCTAssertEqual(scroll.offset, 0)
    }

    /// Au relâché, il se cale du côté le plus proche ; `reveal` le redéploie.
    func testSettlesOnTheNearestSideThenReveals() {
        let half = SQDockScroll.hideDistance / 2
        let scroll = SQDockScroll()
        scroll.follow(half - 1)
        scroll.settle(nil)
        XCTAssertEqual(scroll.offset, 0, "moins de la moitié : il revient")
        scroll.follow(half + 1)
        scroll.settle(nil)
        XCTAssertEqual(scroll.offset, SQDockScroll.hideDistance, "plus de la moitié : il se masque")
        scroll.reveal(nil)
        XCTAssertEqual(scroll.offset, 0)
    }

    /// IOS-062 : la position du dock change à chaque image du défilement ; le
    /// routeur, observé par toute l'interface, ne doit pas republier pour autant.
    func testDockScrollDoesNotRepublishTheRouter() {
        let router = AppRouter()
        var published = 0
        let subscription = router.objectWillChange.sink { _ in published += 1 }
        router.dockScroll.follow(40)
        router.dockScroll.follow(60)
        router.dockScroll.settle(nil)
        router.dockScroll.reveal(nil)
        router.dockScroll.setScrubbing(true)
        router.dockScroll.setScrubbing(false)
        XCTAssertEqual(published, 0)
        subscription.cancel()
    }

    /// Glissé sur la rangée : la page s'efface (voile) le temps du geste, puis revient.
    func testScrubbingTogglesTheVeil() {
        let scroll = SQDockScroll()
        XCTAssertFalse(scroll.isScrubbing)
        scroll.setScrubbing(true, icon: "map")
        XCTAssertTrue(scroll.isScrubbing)
        XCTAssertEqual(scroll.scrubIcon, "map", "Icône de l'onglet survolé sur la page effacée")
        scroll.setScrubbing(true, icon: "speedometer")
        XCTAssertEqual(scroll.scrubIcon, "speedometer")
        scroll.setScrubbing(false)
        XCTAssertFalse(scroll.isScrubbing)
        XCTAssertEqual(scroll.scrubIcon, "speedometer", "Gardée le temps du fondu de sortie")
    }

    /// Le glissé choisit l'onglet sous le doigt, borné aux deux bouts.
    func testScrubPicksTheTabUnderTheFinger() {
        XCTAssertEqual(SQDock.items.map(\.tab), [.home, .map, .speed, .community, .messages])
        XCTAssertEqual(SQDock.itemIndex(at: 0, width: 350, count: 5), 0)
        XCTAssertEqual(SQDock.itemIndex(at: 69.9, width: 350, count: 5), 0)
        XCTAssertEqual(SQDock.itemIndex(at: 70, width: 350, count: 5), 1)
        XCTAssertEqual(SQDock.itemIndex(at: 175, width: 350, count: 5), 2)
        XCTAssertEqual(SQDock.itemIndex(at: 349, width: 350, count: 5), 4)
        XCTAssertEqual(SQDock.itemIndex(at: -20, width: 350, count: 5), 0, "le doigt déborde à gauche")
        XCTAssertEqual(SQDock.itemIndex(at: 420, width: 350, count: 5), 4, "le doigt déborde à droite")
        XCTAssertNil(SQDock.itemIndex(at: 10, width: 0, count: 5), "rangée pas encore mesurée")
    }

    /// Choix du 14/12 : le dock SignalQuest remplace la barre native sur toutes les versions.
    func testSignalQuestDockIsUsedEverywhere() {
        XCTAssertTrue(SQFeatures.signalQuestDockEverywhere)
        XCTAssertTrue(SQDock.isInUse)
        XCTAssertTrue(SQDock.minimizesOnScroll)
    }
}

final class SQDockLensTests: XCTestCase {
    func testLensFollowsFingerBetweenTwoIconsAndStopsAtEdges() {
        for width: CGFloat in [266, 339, 506] {
            func lens(_ x: CGFloat?) -> SQDockLens {
                SQDockLens(contentWidth: width, count: 5, index: 2, contact: x, reduceMotion: false)
            }
            let start = lens(-50)
            let end = lens(width + 50)
            XCTAssertGreaterThanOrEqual(start.center - start.width / 2, 0)
            XCTAssertLessThanOrEqual(end.center + end.width / 2, width)
            let slot = width / 5
            let active = lens(width / 2)
            XCTAssertEqual(active.center, width / 2, accuracy: 0.01)
            XCTAssertEqual(active.scale(at: 2), 1.38, accuracy: 0.01)
            XCTAssertEqual(active.scale(at: 1), 1, accuracy: 0.01)
            let between = lens(2 * slot)
            XCTAssertEqual(between.center, 2 * slot, accuracy: 0.01)
            XCTAssertEqual(between.scale(at: 2), between.scale(at: 1), accuracy: 0.01)
            XCTAssertEqual(between.attraction(at: 2), -between.attraction(at: 1), accuracy: 0.01)
            XCTAssertEqual(lens(nil).scale(at: 2), 1)
        }
    }

    func testInkIsClippedByGlassAcrossBothHalvesOfOneIcon() {
        let slot: CGFloat = 70
        let box = CGRect(x: 0, y: 0, width: slot, height: 50)
        let halfWidth = SQDockLens(contentWidth: 350, count: 5, index: 2,
                                   contact: 175, reduceMotion: false).width / 2
        for sign: CGFloat in [-1, 1] {
            let at = 175 + sign * halfWidth
            let lens = SQDockLens(contentWidth: 350, count: 5, index: 2, contact: at, reduceMotion: false)
            let mask = SQDockLensMask(lens: lens, index: 2)
            let black = mask.path(in: box)
            let outline = mask.inverse.path(in: box)
            for x: CGFloat in [-6, -2, 2, 6] {
                let point = CGPoint(x: box.midX + x, y: box.midY)
                XCTAssertEqual(black.contains(point), x * sign > 0)
                XCTAssertEqual(outline.contains(point, eoFill: true), !black.contains(point))
            }
            // Les autres onglets ne deviennent pas noirs par sélection logique.
            let far = SQDockLensMask(lens: lens, index: sign == 1 ? 0 : 4)
            XCTAssertFalse(far.path(in: box).contains(CGPoint(x: 35, y: 25)))
        }
    }

    /// Barre verticale : la même lentille, tournée d'un quart de tour, qui se soulève vers la page.
    func testLensMaskFollowsTheVerticalBar() {
        let length = SQDock.sideContentLength
        let lens = SQDockLens(contentWidth: length, count: 5, index: 2, contact: length / 2, reduceMotion: false)
        let box = CGRect(x: 0, y: 0, width: 50, height: lens.slot)
        for (edge, side) in [(HorizontalEdge.trailing, CGFloat(-1)), (.leading, 1)] {
            let frame = SQDockLensMask(lens: lens, index: 2, edge: edge).path(in: box).boundingRect
            XCTAssertEqual(frame.midY, box.midY, accuracy: 0.01)
            XCTAssertEqual(frame.midX, box.midX - side * lens.lift, accuracy: 0.01)
            XCTAssertEqual(frame.width, lens.height, accuracy: 0.01)
            let next = SQDockLensMask(lens: lens, index: 3, edge: edge).path(in: box).boundingRect
            XCTAssertEqual(next.midY, box.midY - lens.slot, accuracy: 0.01)
        }
    }

    func testReduceMotionKeepsFocusOnTheHoveredTabWithoutZoom() {
        let lens = SQDockLens(contentWidth: 350, count: 5, index: 3, contact: 217, reduceMotion: true)
        XCTAssertEqual(lens.center, 245)
        XCTAssertEqual(lens.lift, 0)
        XCTAssertFalse(lens.active)
        XCTAssertEqual(lens.scale(at: 3), 1)
        XCTAssertEqual(lens.attraction(at: 3), 0)
    }
}
