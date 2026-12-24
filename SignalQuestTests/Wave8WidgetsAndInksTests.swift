import XCTest
import UIKit
import SwiftUI
@testable import SignalQuest

/// Vague 8 : encres des petits textes (DSG-6), échelle de débit des widgets (EXP-10),
/// couleur de marque du widget Réseau (CPT-3) et carte des modifications sur iPad (UI-27).
final class Wave8WidgetsAndInksTests: XCTestCase {

    private typealias RGB = (CGFloat, CGFloat, CGFloat)

    private func rgb(_ color: Color, _ style: UIUserInterfaceStyle) -> RGB {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
            .getRed(&r, green: &g, blue: &b, alpha: &a)
        return (r, g, b)
    }

    private func luminance(_ c: RGB) -> CGFloat {
        func channel(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(c.0) + 0.7152 * channel(c.1) + 0.0722 * channel(c.2)
    }

    private func ratio(_ a: RGB, _ b: RGB) -> CGFloat {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// DSG-6 : sous 13 pt, le projet vise 6:1 sur le fond ; `fill` est le pire fond courant.
    func testSmallTextInksReachSixToOneOnBackground() {
        let inks: [(String, Color)] = [
            ("successInk", SQColor.successInk), ("warningInk", SQColor.warningInk),
            ("infoInk", SQColor.infoInk), ("dangerInk", SQColor.dangerInk)
        ]
        for style in [UIUserInterfaceStyle.light, .dark] {
            let bg = rgb(SQColor.bg, style)
            let fill = rgb(SQColor.fill, style)
            let surface = rgb(SQColor.surface, style)
            for (name, ink) in inks {
                let c = rgb(ink, style)
                XCTAssertGreaterThanOrEqual(ratio(c, bg), 6.0, "\(name) sur le fond, style \(style.rawValue)")
                XCTAssertGreaterThanOrEqual(ratio(c, surface), 6.0, "\(name) sur la carte, style \(style.rawValue)")
                XCTAssertGreaterThanOrEqual(ratio(c, fill), 5.7, "\(name) sur fill, style \(style.rawValue)")
            }
        }
    }

    /// Les encres restent de la même famille que les couleurs pleines : plus foncées en clair,
    /// identiques en sombre où les pleines passent déjà.
    func testInksAreDarkerThanSolidColorsInLightOnly() {
        let pairs: [(Color, Color)] = [
            (SQColor.successInk, SQColor.success), (SQColor.warningInk, SQColor.warning),
            (SQColor.infoInk, SQColor.info)
        ]
        for (ink, solid) in pairs {
            XCTAssertLessThan(luminance(rgb(ink, .light)), luminance(rgb(solid, .light)))
            let dark = (rgb(ink, .dark), rgb(solid, .dark))
            XCTAssertEqual(dark.0.0, dark.1.0, accuracy: 0.004)
            XCTAssertEqual(dark.0.1, dark.1.1, accuracy: 0.004)
            XCTAssertEqual(dark.0.2, dark.1.2, accuracy: 0.004)
        }
    }

    // MARK: Widgets

    private func widgetSource(_ name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("SignalQuestWidget/\(name)"), encoding: .utf8)
    }

    /// EXP-10 : seuils et teintes de l'échelle partagée avec la cible widget (six paliers, v2).
    func testThroughputScaleThresholdsAndColorsSharedWithWidget() {
        let expected: [(Double, UInt32)] = [
            (0, 0xEF4444), (9.99, 0xEF4444), (10, 0xF97316), (29.99, 0xF97316), (30, 0xEAB308),
            (99.99, 0xEAB308), (100, 0x84CC16), (299.99, 0x84CC16), (300, 0x22C55E),
            (999.99, 0x22C55E), (1_000, 0x15803D)
        ]
        for (mbps, hex) in expected {
            XCTAssertEqual(SQQualityScale.Throughput(mbps: mbps).hex, hex, "\(mbps) Mb/s")
        }
        XCTAssertEqual(SQQualityScale.Throughput.allCases.count, 6)
    }

    /// EXP-10 : l'arc du widget prend la teinte du palier de l'app, sans rampe à part.
    func testSpeedWidgetColorFollowsAppScale() throws {
        let source = try widgetSource("SpeedtestWidget.swift")
        XCTAssertFalse(source.contains("sqGaugeColors"), "rampe de cinq teintes encore présente")
        XCTAssertTrue(source.contains("SQQualityScale.Throughput(mbps: mbps).hex"))
        XCTAssertFalse(source.contains("AngularGradient"), "l'arc ne doit plus être un dégradé à part")
    }

    /// CPT-3 : le widget Réseau prend la couleur de marque commune, claire et sombre.
    func testNetworkWidgetUsesCommonBrandColor() throws {
        let source = try widgetSource("NetworkWidget.swift")
        XCTAssertTrue(source.contains("WidgetPalette.brand"))
        XCTAssertFalse(source.contains("Color(red:"), "couleur fixe sans variante sombre")
    }

    // MARK: iPad

    /// UI-27 : plus de colonne latérale sur la carte des modifications ; le panneau flotte.
    func testChangesMapHasNoSideColumn() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("SignalQuestApp/Features/ANFR/ANFRMapView.swift"),
                                encoding: .utf8)
        XCTAssertFalse(source.contains("showsSidePanel"))
        XCTAssertFalse(source.contains("showsFloatingPanel"))
    }
}
