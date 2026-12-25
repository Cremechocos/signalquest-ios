import SwiftUI

struct SpeedtestHistoryRow: View {
    let result: SpeedtestRunResult
    /// Encore dans la file d'envoi : pastille « À envoyer ».
    var isPending = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: SQSpace.md) {
            // Aux tailles d'accessibilité, la place va au texte : « 1,083 Gb/s » ne se coupe pas.
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: networkSymbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(SQColor.ink2)
                    .frame(width: 34, height: 34)
                    .background(SQColor.chip, in: RoundedRectangle(cornerRadius: SQRadius.iconTile, style: .continuous))
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(titleLine)
                    .font(SQFont.body(15, .bold))
                    .monospacedDigit()
                    .foregroundStyle(SQColor.label)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitleLine)
                    .font(SQFont.body(12.5))
                    .foregroundStyle(SQColor.labelSecondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                if isPending {
                    Text("À envoyer")
                        .font(SQFont.body(11, .semibold))
                        .foregroundStyle(SQColor.warningInk)
                        .padding(.horizontal, SQSpace.sm)
                        .padding(.vertical, 2)
                        .background(SQColor.warningSoft, in: Capsule(style: .continuous))
                        .padding(.top, 2)
                        .accessibilityIdentifier("speedtest.history.pending")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(SQColor.labelTertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, SQSpace.cardPadding)
        .padding(.vertical, SQSpace.sm2)
        .frame(minHeight: 58)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// Pictogramme du réseau mesuré : l'historique ne porte pas l'état d'envoi
    /// d'un test, une coche de succès affirmerait donc plus que ce que l'on sait.
    private var networkSymbol: String {
        switch result.connectionType {
        case .wifi: return "wifi"
        case .cellular: return "cellularbars"
        case .wired: return "cable.connector"
        case .other: return "network"
        }
    }

    /// « 10 juil. · 388 Mbit/s · 21 ms » (« Mbps » en anglais).
    var titleLine: String {
        var parts = [SignalFormatters.shortDay(result.createdAt)]
        parts.append(shortSpeed(result.downloadAverageMbps))
        if let ping = result.primaryPingMs, ping.isFinite, ping >= 0 {
            parts.append(SQUnits.milliseconds(ping))
        }
        // Une valeur ne se coupe jamais (« 27 oct. », « 12 ms ») : la ligne passe à la ligne entre deux valeurs.
        return parts.map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }.joined(separator: " · ")
    }

    /// Sous-titre réseau : « 5G NSA · Orange », « WiFi · Freebox »… Repli sur
    /// l'adresse ou la commune quand elles sont connues (contexte de la mesure).
    var subtitleLine: String {
        var parts = [result.networkDisplayName]
        if result.runOrigin == "drive_test" { parts.insert(String(localized: "Drive Test"), at: 0) }
        if let op = result.displayOperatorName?.trimmingCharacters(in: .whitespacesAndNewlines), !op.isEmpty {
            parts.append(result.withRoaming(op))
        }
        if let city = result.city?.trimmingCharacters(in: .whitespacesAndNewlines), !city.isEmpty {
            parts.append(city)
        }
        return parts.joined(separator: " · ")
    }

    func shortSpeed(_ value: Double?) -> String {
        guard let value, value.isFinite, value > 0 else { return "—" }
        return SQUnits.throughput(mbps: value)
    }
}
