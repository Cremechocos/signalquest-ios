import XCTest
import UIKit
import SwiftUI
@testable import SignalQuest

/// Vague 8 : barre A (rond de Publier flottant ; la barre identique sur les cinq onglets est
/// couverte par DockMinimizeQATests) et bouton inactif crème lisible.
final class Wave8DockAndButtonsTests: XCTestCase {

    // MARK: - Contraste (WCAG 2.1)

    private func components(_ color: UIColor, _ style: UIUserInterfaceStyle) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getRed(&r, green: &g, blue: &b, alpha: &a)
        return (r, g, b, a)
    }

    private func luminance(_ color: UIColor, _ style: UIUserInterfaceStyle) -> CGFloat {
        let c = components(color, style)
        func channel(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b)
    }

    private func ratio(_ a: UIColor, on b: UIColor, _ style: UIUserInterfaceStyle) -> CGFloat {
        let la = luminance(a, style), lb = luminance(b, style)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// Les quatre thèmes : clair, sombre, « Noir intense » (sombre + réglage) et mode terrain (clair et sombre).
    private func forEachTheme(_ body: (String, UIUserInterfaceStyle) -> Void) {
        let defaults = UserDefaults.standard
        let oledBefore = defaults.object(forKey: SQOledPalette.storageKey)
        let fieldBefore = defaults.object(forKey: SQFieldMode.storageKey)
        defer {
            defaults.set(oledBefore, forKey: SQOledPalette.storageKey)
            defaults.set(fieldBefore, forKey: SQFieldMode.storageKey)
        }
        let themes: [(String, UIUserInterfaceStyle, Bool, Bool)] = [
            ("clair", .light, false, false), ("sombre", .dark, false, false),
            ("noir intense", .dark, true, false),
            ("terrain clair", .light, false, true), ("terrain sombre", .dark, false, true),
        ]
        for (name, style, oled, field) in themes {
            defaults.set(oled, forKey: SQOledPalette.storageKey)
            defaults.set(field, forKey: SQFieldMode.storageKey)
            body(name, style)
        }
    }

    /// Couleur de `top` posée sur `bottom` (alpha de `top` appliqué).
    private func composite(_ top: UIColor, over bottom: UIColor, _ style: UIUserInterfaceStyle) -> UIColor {
        let t = components(top, style), b = components(bottom, style)
        return UIColor(red: t.r * t.a + b.r * (1 - t.a), green: t.g * t.a + b.g * (1 - t.a),
                       blue: t.b * t.a + b.b * (1 - t.a), alpha: 1)
    }

    func testInactiveButtonLabelIsReadableOnItsCreamFill() {
        forEachTheme { name, style in
            let ink = UIColor(GradientButton.inactiveInk), fill = UIColor(GradientButton.inactiveFill)
            XCTAssertGreaterThanOrEqual(ratio(ink, on: fill, style), 4.5, "Libellé inactif illisible (\(name))")
            // Jamais une simple transparence : libellé et fond pleins.
            XCTAssertEqual(components(ink, style).a, 1, accuracy: 0.001, name)
            XCTAssertEqual(components(fill, style).a, 1, accuracy: 0.001, name)
        }
    }

    func testInactiveButtonOutlineIsVisibleOnThePage() {
        forEachTheme { name, style in
            let page = UIColor(SQColor.bg)
            let line = composite(UIColor(GradientButton.inactiveLine), over: UIColor(GradientButton.inactiveFill), style)
            XCTAssertGreaterThanOrEqual(ratio(line, on: UIColor(GradientButton.inactiveFill), style), 1.4, "Filet inactif invisible (\(name))")
            // Le bouton se détache de la page : fond ou filet.
            let fill = UIColor(GradientButton.inactiveFill)
            XCTAssertTrue(ratio(fill, on: page, style) > 1.02 || ratio(line, on: page, style) >= 1.4, "Bouton inactif fondu dans la page (\(name))")
        }
    }

    func testInactiveButtonFillIsNotTheInkOfAnActiveButton() {
        // Le bouton principal actif est à l'encre ; l'inactif ne doit pas lui ressembler.
        for style in [UIUserInterfaceStyle.light, .dark] {
            let active = UIColor(SQColor.label), inactive = UIColor(GradientButton.inactiveFill)
            XCTAssertNotEqual(luminance(active, style).rounded(toPlaces: 2), luminance(inactive, style).rounded(toPlaces: 2))
        }
    }

    // MARK: - Barre A

    func testComposeButtonIsA56PointCircleAboveTheBar() {
        XCTAssertEqual(SQCommunityComposeButton.size, 56)
        // Au-dessus de la réserve du dock, donc de ses icônes ; à droite, avec la marge de la maquette.
        XCTAssertGreaterThan(SQCommunityComposeButton.bottomInset, SQDock.clearance)
        XCTAssertEqual(SQCommunityComposeButton.trailingInset, 20)
    }
}

private extension CGFloat {
    func rounded(toPlaces places: Int) -> CGFloat {
        let factor = pow(10, CGFloat(places))
        return (self * factor).rounded() / factor
    }
}
