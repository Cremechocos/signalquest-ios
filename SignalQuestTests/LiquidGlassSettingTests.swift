import XCTest
@testable import SignalQuest

/// Réglage Liquid Glass (lot 4 de la refonte, 16/12) : il n'agit qu'à partir d'iOS 26, et
/// seulement une fois activé ; désactivé, l'app reste Halo.
final class LiquidGlassSettingTests: XCTestCase {
    func testGlassIsActiveOnlyWhenChosenAndSupported() {
        XCTAssertFalse(SQLiquidGlass.isActive(stored: false), "désactivé : Halo")
        XCTAssertEqual(SQLiquidGlass.isActive(stored: true), SQLiquidGlass.isSupported)
        if #available(iOS 26.0, *) {
            XCTAssertTrue(SQLiquidGlass.isSupported)
        } else {
            XCTAssertFalse(SQLiquidGlass.isSupported, "avant iOS 26, le verre n'existe pas")
        }
        XCTAssertEqual(SQLiquidGlass.storageKey, "sq_liquidGlass_enabled")
        XCTAssertFalse(SQLiquidGlass.storageKey.contains("."), "une clé observée par @AppStorage sans point (TRX-39)")
    }

    func testAccessibleSurfacesAndSingleGlassLayer() {
        for appearance in [SQAppearance(stored: true, field: true),
                           SQAppearance(stored: true, reduceTransparency: true),
                           SQAppearance(stored: true, increasedContrast: true), SQAppearance()] {
            XCTAssertFalse(appearance.glass(.command, in: .page))
            XCTAssertFalse(appearance.glass(.sheet, in: .sheet))
        }
        let appearance = SQAppearance(stored: true, oled: true)
        XCTAssertFalse(appearance.glass(.card, in: .page))
        XCTAssertFalse(appearance.glass(.field, in: .sheet))
        XCTAssertFalse(appearance.glass(.command, in: .drawer))
        XCTAssertEqual(appearance.glass(.navigation, in: .page), SQLiquidGlass.isSupported)
        XCTAssertEqual(appearance.glass(.command, in: .fullScreen), SQLiquidGlass.isSupported)
    }

    func testSharedGradientExcludesOpaqueBackgroundsAndSheets() {
        let glass = SQAppearance(stored: true)
        for context in [SQPresentationContext.page, .fullScreen] {
            XCTAssertEqual(glass.usesPageGradient(in: context, scheme: .dark), SQLiquidGlass.isSupported)
            XCTAssertFalse(SQAppearance().usesPageGradient(in: context, scheme: .light))
            XCTAssertFalse(SQAppearance(stored: true, reduceTransparency: true).usesPageGradient(in: context, scheme: .light))
            let oled = SQAppearance(stored: true, oled: true)
            XCTAssertFalse(oled.usesPageGradient(in: context, scheme: .dark))
            XCTAssertEqual(oled.usesPageGradient(in: context, scheme: .light), SQLiquidGlass.isSupported)
        }
        for context in [SQPresentationContext.sheet, .subpage, .drawer] {
            XCTAssertFalse(glass.usesPageGradient(in: context, scheme: .light))
        }
    }
}
