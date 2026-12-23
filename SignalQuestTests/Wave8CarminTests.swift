import XCTest
import UIKit
import SwiftUI
@testable import SignalQuest

/// Carmin B : le carmin ne marque que ce qui se touche ou ce qui est nouveau.
/// Ces tests figent ce qui se mesure sans écran : les barres d'un sondage et les
/// pastilles neutres des cartes du fil.
final class Wave8CarminTests: XCTestCase {

    private func rgba(_ color: UIColor, _ style: UIUserInterfaceStyle) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
            .getRed(&r, green: &g, blue: &b, alpha: &a)
        return (r, g, b, a)
    }

    private func luminance(_ c: (CGFloat, CGFloat, CGFloat, CGFloat)) -> CGFloat {
        func channel(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(c.0) + 0.7152 * channel(c.1) + 0.0722 * channel(c.2)
    }

    private func ratio(_ a: (CGFloat, CGFloat, CGFloat, CGFloat), _ b: (CGFloat, CGFloat, CGFloat, CGFloat)) -> CGFloat {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// `top` posé sur `bottom`, selon l'alpha de `top`.
    private func blend(_ top: (CGFloat, CGFloat, CGFloat, CGFloat),
                       over bottom: (CGFloat, CGFloat, CGFloat, CGFloat)) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        let a = top.3
        return (top.0 * a + bottom.0 * (1 - a), top.1 * a + bottom.1 * (1 - a), top.2 * a + bottom.2 * (1 - a), 1)
    }

    /// UI-38 : la barre des autres réponses ne se confond plus avec le fond de la ligne,
    /// et le libellé reste lisible dessus, dans les deux apparences.
    func testPollBarsStandOutFromRowBackgroundAndKeepTextReadable() {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let row = rgba(UIColor(SQColor.chip), style)
            let ink = rgba(UIColor(SQColor.label), style)
            for voted in [false, true] {
                let bar = blend(rgba(UIColor(FeedPollView.barFill(votedByMe: voted)), style), over: row)
                XCTAssertGreaterThanOrEqual(ratio(bar, row), 1.3,
                                            "barre (tienne : \(voted)) trop proche du fond, style \(style.rawValue)")
                XCTAssertGreaterThanOrEqual(ratio(ink, bar), 4.5,
                                            "libellé illisible sur la barre (tienne : \(voted)), style \(style.rawValue)")
            }
        }
    }

    /// La barre d'une autre réponse n'était qu'un `fill` identique au fond de la ligne.
    func testOtherAnswerBarDiffersFromFillToken() {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let bar = blend(rgba(UIColor(FeedPollView.barFill(votedByMe: false)), style), over: rgba(UIColor(SQColor.chip), style))
            XCTAssertGreaterThan(ratio(bar, rgba(UIColor(SQColor.fill), style)), 1.3)
        }
    }

    /// Une pastille de type de carte (« Photo indisponible », activité) reste neutre : ni le
    /// carmin de la marque, ni son fond teinté.
    func testNeutralKindTintIsNotCarmin() {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let ink = rgba(UIColor(FeedKindLine.Tint.accent.ink), style)
            let soft = rgba(UIColor(FeedKindLine.Tint.accent.soft), style)
            let carmin = rgba(UIColor(SQColor.accentInk), style)
            XCTAssertGreaterThan(abs(ink.0 - carmin.0) + abs(ink.1 - carmin.1) + abs(ink.2 - carmin.2), 0.2,
                                 "l'encre de la pastille neutre est restée carmin, style \(style.rawValue)")
            let background = rgba(UIColor(SQColor.surface), style)
            XCTAssertGreaterThanOrEqual(ratio(ink, blend(soft, over: background)), 4.5,
                                        "pastille neutre illisible, style \(style.rawValue)")
        }
    }
}
