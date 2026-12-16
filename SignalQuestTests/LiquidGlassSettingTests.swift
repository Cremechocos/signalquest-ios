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
}
