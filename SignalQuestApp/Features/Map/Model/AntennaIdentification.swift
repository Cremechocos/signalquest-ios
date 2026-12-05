import SwiftUI
import UIKit

/// Ce que la communauté a identifié pour l'opérateur d'un point d'antenne, servi par le
/// serveur (`identification`, #1745) dans les tuiles dès le zoom 12 (#1750) et dans /api/antennas.
/// Une seule coche par point (planche commune au web, à Android et à iOS, validée par
/// Alexandre le 05/12) : verte pour l'eNB, dorée pour l'eNB et le gNB, violette pour le gNB
/// seul. Le PCI et le Cell ID ne comptent pas ; la 5G du point ne change pas avec le gNB.
enum AntennaIdentification: String, Equatable, Sendable {
    case enb
    case enbGnb = "enb_gnb"
    case gnb

    /// Valeur servie ; une valeur inconnue ou absente ne dessine rien.
    init?(served raw: String?) {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        self.init(rawValue: raw)
    }

    /// Rien sous le zoom 12, comme sur le web et Android (décision du 05/12, d'abord 13) :
    /// /api/antennas la sert à tout zoom.
    static func shown(_ value: AntennaIdentification?, zoom: Double) -> AntennaIdentification? {
        zoom >= 12 ? value : nil
    }

    /// Entrée de légende, et ce que VoiceOver lit sur le point.
    var label: String {
        switch self {
        case .enb: return String(localized: "eNB identifié")
        case .enbGnb: return String(localized: "eNB et gNB identifiés")
        case .gnb: return String(localized: "gNB identifié")
        }
    }

    enum Theme: String { case light, dark, sun }

    /// Clair, sombre, ou plein soleil quand le mode terrain est allumé.
    static func theme(dark: Bool, fieldMode: Bool = SQFieldMode.isEnabled) -> Theme {
        fieldMode ? .sun : dark ? .dark : .light
    }

    /// Pastille, coche et liseré de la planche ; dans chaque thème les trois pastilles ont
    /// aussi des clartés différentes, pour qu'on les distingue sans voir les couleurs.
    func colors(_ theme: Theme) -> (fill: UIColor, tick: UIColor, outline: UIColor) {
        let ink = UIColor(hex: 0x1C201E)
        let night = UIColor(hex: 0x0F1312)
        let nightOutline = UIColor(hex: 0x181D1B)
        switch (self, theme) {
        case (.enb, .light): return (UIColor(hex: 0x1B8A3F), .white, .white)
        case (.enb, .dark): return (UIColor(hex: 0x7BD89A), night, nightOutline)
        case (.enb, .sun): return (UIColor(hex: 0x116B32), .white, ink)
        case (.enbGnb, .light): return (UIColor(hex: 0xD29A1E), ink, .white)
        case (.enbGnb, .dark): return (UIColor(hex: 0xD9A441), night, nightOutline)
        case (.enbGnb, .sun): return (UIColor(hex: 0xC08A12), ink, ink)
        case (.gnb, .light): return (UIColor(hex: 0x6D28D9), .white, .white)
        case (.gnb, .dark): return (UIColor(hex: 0x9F7AEA), night, nightOutline)
        case (.gnb, .sun): return (UIColor(hex: 0x5B21B6), .white, ink)
        }
    }
}

/// La pastille de la légende, aux couleurs du thème affiché.
struct AntennaIdentificationBadge: View {
    let identification: AntennaIdentification
    var size: CGFloat = 16
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let colors = identification.colors(AntennaIdentification.theme(dark: colorScheme == .dark))
        Circle()
            .fill(Color(uiColor: colors.fill))
            .overlay {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.5, weight: .heavy))
                    .foregroundStyle(Color(uiColor: colors.tick))
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
