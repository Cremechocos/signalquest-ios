import WidgetKit
import SwiftUI
import ActivityKit

/// Live Activity affichée pendant un test de débit (écran verrouillé + Dynamic
/// Island). Alimentée par l'app via `SpeedtestLiveActivityController`.
///
/// Depuis iOS 18, la famille « small » la rend aussi sur le tableau de bord
/// CarPlay (iOS 26) et la pile de l'Apple Watch : le drive test lancé en
/// voiture reste lisible quand l'écran affiche Plans (choix d'Alexandre du
/// 12/11). Avant iOS 18, la configuration reste celle d'origine.
@available(iOS 16.1, *)
struct SpeedtestLiveActivity: Widget {
    var body: some WidgetConfiguration {
        // Deux types différents selon la version : permis pour un type opaque
        // tant que la seule condition est `#available` (SE-0360).
        if #available(iOS 18.0, *) {
            return configuration.supplementalActivityFamilies([.small])
        } else {
            return configuration
        }
    }

    private var configuration: ActivityConfiguration<SpeedtestActivityAttributes> {
        ActivityConfiguration(for: SpeedtestActivityAttributes.self) { context in
            let state = displayedState(context)
            SpeedtestActivityContent(state: state, attributes: context.attributes)
                .activityBackgroundTint(Color(.systemBackground))
                .activitySystemActionForegroundColor(speedColor(state.downloadMbps))
        } dynamicIsland: { context in
            let state = displayedState(context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    IslandMetric(
                        value: WidgetUnits.liveThroughputValue(mbps: state.downloadMbps),
                        numericValue: state.downloadMbps,
                        label: "Réception",
                        unit: WidgetUnits.throughputUnit(mbps: state.downloadMbps),
                        tint: speedColor(state.downloadMbps),
                        icon: "arrow.down"
                    )
                    .padding(.leading, 2)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    IslandMetric(
                        value: WidgetUnits.liveThroughputValue(mbps: state.uploadMbps),
                        numericValue: state.uploadMbps,
                        label: "Envoi",
                        unit: WidgetUnits.throughputUnit(mbps: state.uploadMbps),
                        tint: SpeedtestLiveStyle.upload,
                        icon: "arrow.up"
                    )
                    .padding(.trailing, 2)
                }

                DynamicIslandExpandedRegion(.center) {
                    IslandStatus(state: state)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        LiveProgressBar(
                            progress: clamped(state.progress),
                            tint: state.finished ? SpeedtestLiveStyle.success : speedColor(state.downloadMbps),
                            track: .white.opacity(0.16)
                        )
                        .frame(height: 5)

                        if state.isBurst {
                            Text("Rafale \(state.runIndex)/\(state.runTotal)")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(SpeedtestLiveStyle.warning)
                                .monospacedDigit()
                                .stableNumericTransition(Double(state.runIndex))
                        }
                    }
                    .padding(.horizontal, 2)
                }
            } compactLeading: {
                CompactGlyph(state: state)
            } compactTrailing: {
                Text(WidgetUnits.liveThroughputValue(mbps: state.downloadMbps, compact: true))
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(speedColor(state.downloadMbps))
                    .monospacedDigit()
                    .stableNumericTransition(state.downloadMbps)
                    .frame(maxWidth: 34, alignment: .trailing)
            } minimal: {
                CompactGlyph(state: state)
            }
            .keylineTint(state.finished ? SpeedtestLiveStyle.success : speedColor(state.downloadMbps))
        }
    }
}

/// Sans mise à jour passé `staleDate` (5 minutes, posée par l'app), l'app a sans doute été
/// coupée en plein test : on ne laisse pas l'ancien débit passer pour l'actuel (FIN-8).
/// `isStale` demande iOS 16.2 ; avant, l'activité garde son affichage. Un test fini n'a pas de date.
@available(iOS 16.1, *)
private func displayedState(_ context: ActivityViewContext<SpeedtestActivityAttributes>) -> SpeedtestActivityAttributes.ContentState {
    if #available(iOS 16.2, *), context.isStale, !context.state.finished {
        return context.state.interrupted
    }
    return context.state
}

@available(iOS 16.1, *)
extension SpeedtestActivityAttributes.ContentState {
    /// Même rafale, plus aucune valeur : les débits s'affichent « — ».
    var interrupted: SpeedtestActivityAttributes.ContentState {
        SpeedtestActivityAttributes.ContentState(
            phaseLabel: String(localized: "Test interrompu"),
            downloadMbps: 0, uploadMbps: 0, pingMs: 0, progress: 0,
            runIndex: runIndex, runTotal: runTotal, finished: false
        )
    }
}

/// Écran verrouillé, ou petite vue quand le système la demande (iOS 18+).
@available(iOS 16.1, *)
private struct SpeedtestActivityContent: View {
    let state: SpeedtestActivityAttributes.ContentState
    let attributes: SpeedtestActivityAttributes

    var body: some View {
        if #available(iOS 18.0, *) {
            FamilyAwareSpeedtestActivity(state: state, attributes: attributes)
        } else {
            LockScreenSpeedtestActivity(state: state, attributes: attributes)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
        }
    }
}

@available(iOS 18.0, *)
private struct FamilyAwareSpeedtestActivity: View {
    @Environment(\.activityFamily) private var family
    let state: SpeedtestActivityAttributes.ContentState
    let attributes: SpeedtestActivityAttributes

    var body: some View {
        switch family {
        case .small:
            SmallSpeedtestActivity(state: state)
        default:
            LockScreenSpeedtestActivity(state: state, attributes: attributes)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
        }
    }
}

/// Tableau de bord CarPlay et Apple Watch : une ligne d'état et un seul
/// chiffre, lisibles d'un coup d'œil. Pour le drive test, l'état est celui du
/// trajet (« Bouygues · Test 3 · Réception », « En pause — à l'arrêt ») et le
/// chiffre le dernier débit descendant.
@available(iOS 18.0, *)
private struct SmallSpeedtestActivity: View {
    let state: SpeedtestActivityAttributes.ContentState

    private var tint: Color { state.finished ? SpeedtestLiveStyle.success : speedColor(state.downloadMbps) }
    private var hasValue: Bool { state.downloadMbps > 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: state.finished ? "checkmark.circle.fill" : "speedometer")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
                Text(state.phaseLabel)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(verbatim: WidgetUnits.liveThroughputValue(mbps: state.downloadMbps))
                    .font(.system(size: 26, weight: .black, design: .rounded))
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .stableNumericTransition(state.downloadMbps)
                if hasValue {
                    Text(verbatim: WidgetUnits.throughputUnit(mbps: state.downloadMbps))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

@available(iOS 16.1, *)
private struct LockScreenSpeedtestActivity: View {
    let state: SpeedtestActivityAttributes.ContentState
    let attributes: SpeedtestActivityAttributes

    private var downloadValue: String { WidgetUnits.liveThroughputValue(mbps: state.downloadMbps) }
    private var uploadValue: String { WidgetUnits.liveThroughputValue(mbps: state.uploadMbps) }
    private var pingValue: Int { Int(state.pingMs.rounded()) }
    private var progress: Double { clamped(state.progress) }
    private var tint: Color { state.finished ? SpeedtestLiveStyle.success : speedColor(state.downloadMbps) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                // Chiffre en encre : la qualité reste portée par la barre et l'icône.
                AnimatedNumber(value: downloadValue, numericValue: state.downloadMbps, size: 40, tint: .primary)
                Text(WidgetUnits.throughputUnit(mbps: state.downloadMbps))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text("\(Int((progress * 100).rounded()))%")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .stableNumericTransition(progress)
            }

            LiveProgressBar(progress: progress, tint: tint, track: Color.primary.opacity(0.12))
                .frame(height: 7)

            HStack(spacing: 14) {
                InlineMetric(label: "Envoi", value: uploadValue, numericValue: state.uploadMbps, unit: WidgetUnits.throughputUnit(mbps: state.uploadMbps), icon: "arrow.up", tint: SpeedtestLiveStyle.upload)
                InlineMetric(label: "Latence", value: state.pingMs > 0 ? "\(pingValue)" : "-", numericValue: Double(pingValue), unit: "ms", icon: "bolt.fill", tint: SpeedtestLiveStyle.ping)

                if state.isBurst {
                    InlineMetric(label: "Rafale", value: "\(state.runIndex)", numericValue: Double(state.runIndex), unit: "/\(state.runTotal)", icon: "repeat", tint: SpeedtestLiveStyle.warning)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: state.finished ? "checkmark.seal.fill" : "speedometer")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 1) {
                Text(state.phaseLabel)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(subtitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Text(attributes.network)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var subtitle: String {
        if state.isBurst {
            return String(localized: "Speedtest en rafale \(state.runIndex)/\(state.runTotal)")
        }
        return attributes.serverName.isEmpty ? "Speedtest" : attributes.serverName
    }
}

@available(iOS 16.1, *)
private struct LiveProgressBar: View {
    let progress: Double
    let tint: Color
    let track: Color

    var body: some View {
        GeometryReader { proxy in
            let width = max(0, proxy.size.width * progress)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(track)

                Capsule()
                    .fill(tint)
                    .frame(width: width)
                    .animation(.easeInOut(duration: 0.25), value: progress)
            }
        }
        .accessibilityLabel("Progression")
        .accessibilityValue("\(Int((progress * 100).rounded())) %")
    }
}

@available(iOS 16.1, *)
private struct InlineMetric: View {
    let label: LocalizedStringKey
    let value: String
    let numericValue: Double
    let unit: String
    let icon: String
    let tint: Color

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 12)

            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(value)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                        .stableNumericTransition(numericValue)
                    Text(verbatim: unit)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@available(iOS 16.1, *)
private struct AnimatedNumber: View {
    let value: String
    let numericValue: Double
    let size: CGFloat
    let tint: Color

    var body: some View {
        Text(verbatim: value)
            .font(.system(size: size, weight: .black, design: .rounded))
            .foregroundStyle(tint)
            .monospacedDigit()
            .minimumScaleFactor(0.74)
            .lineLimit(1)
            .stableNumericTransition(numericValue)
    }
}

@available(iOS 16.1, *)
private struct IslandMetric: View {
    let value: String
    let numericValue: Double
    /// Lu par VoiceOver ; la flèche dit déjà le sens à l'écran.
    let label: LocalizedStringKey
    let unit: String
    let tint: Color
    let icon: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(tint)

            VStack(alignment: .leading, spacing: -1) {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(verbatim: value)
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(tint)
                        .monospacedDigit()
                        .stableNumericTransition(numericValue)
                    Text(verbatim: unit)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(label))
    }
}

@available(iOS 16.1, *)
private struct IslandStatus: View {
    let state: SpeedtestActivityAttributes.ContentState

    private var tint: Color { state.finished ? SpeedtestLiveStyle.success : speedColor(state.downloadMbps) }

    // En mots (MES-12) : « UL / DL / Sync » ne disaient rien à un débutant.
    private var compactPhaseLabel: LocalizedStringKey {
        if state.finished { return "Terminé" }
        let label = state.phaseLabel.lowercased()
        // L'app publie « Latence » / « Latency » (titre de la phase), pas « ping ».
        if label.contains("ping") || label.contains("latence") || label.contains("latency") { return "Latence" }
        if label.contains("upload") || label.contains("envoi") { return "Envoi" }
        if label.contains("download") || label.contains("réception") || label.contains("reception") { return "Réception" }
        if label.contains("sauvegarde") || label.contains("saving") || label.contains("sync") { return "Enregistrement" }
        if state.isBurst { return "Test \(state.runIndex)/\(state.runTotal)" }
        return "Test"
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                Circle()
                    .fill(tint)
                    .frame(width: 5, height: 5)
                Text(compactPhaseLabel)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    .accessibilityLabel(state.phaseLabel)
            }

            if state.pingMs > 0 {
                Text("\(Int(state.pingMs.rounded())) ms")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .monospacedDigit()
                    .stableNumericTransition(state.pingMs)
            }
        }
        .frame(maxWidth: 92)
    }
}

@available(iOS 16.1, *)
private struct CompactGlyph: View {
    let state: SpeedtestActivityAttributes.ContentState

    private var tint: Color { state.finished ? SpeedtestLiveStyle.success : speedColor(state.downloadMbps) }

    var body: some View {
        Image(systemName: state.finished ? "checkmark.circle.fill" : "speedometer")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 18, height: 18)
            .contentShape(Rectangle())
    }
}

@available(iOS 16.1, *)
private enum SpeedtestLiveStyle {
    // Mêmes jetons que l'app et le widget (MES-12) : encre d'accent pour
    // l'envoi, ocre pour la latence et la rafale, vert olive pour « terminé ».
    static let upload = WidgetPalette.brandDeep
    static let ping = WidgetPalette.latency
    static let warning = WidgetPalette.latency
    static let success = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0xA3 / 255, green: 0xB3 / 255, blue: 0x7A / 255, alpha: 1)
            : UIColor(red: 0x60 / 255, green: 0x6B / 255, blue: 0x46 / 255, alpha: 1)
    })
}

@available(iOS 16.1, *)
private extension View {
    @ViewBuilder
    func stableNumericTransition(_ value: Double) -> some View {
        if #available(iOS 17.0, *) {
            self.contentTransition(.numericText(value: value))
        } else {
            self
        }
    }
}

@available(iOS 16.1, *)
private func clamped(_ value: Double) -> Double {
    max(0, min(1, value))
}
