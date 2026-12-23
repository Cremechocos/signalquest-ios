import SwiftUI
import Foundation

/// Détail dépliable « Pouls réseau » du feed : agrégat réseau autour de la position
/// (RSRP moyen, débit descendant médian, meilleur opérateur de la zone). Parité
/// avec le `NetworkPulseHero` Android. Alimenté par `GET /api/social/network-pulse`.
///
/// DA « Crème & Terre cuite » : c'est LA surface accent de l'écran Communauté —
/// carte pleine brique, rayon 22, ombre accent, textes en `onAccent`.
struct NetworkPulseHero: View {
    let pulse: NetworkPulse
    @State private var pulsing = false
    @State private var freshnessClock = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            HStack(spacing: SQSpace.xs + 3) {
                // Pastille « live » : pulsation opacity 1 → 0.35, cycle 1,4 s
                // (désactivée sous Reduce Motion via sqAnimation).
                //
                // ⚠️ Elle ne s'anime QUE si le pouls décrit vraiment l'instant
                // présent (fenêtre courte + mesure récente). Elle clignotait
                // auparavant en toutes circonstances, y compris devant une moyenne
                // agrégée sur douze mois : une animation qui affirmait « direct »
                // sans que rien ne le soit.
                Circle()
                    .fill(pulseIsLive ? SQColor.success : SQColor.labelSecondary)
                    .frame(width: 7, height: 7)
                    .opacity(pulseIsLive ? (pulsing ? 0.35 : 1) : 0.45)
                    .sqAnimation(
                        SQMotion.repeating(
                            .easeInOut(duration: 0.7),
                            active: pulseIsLive && pulsing,
                            reduceMotion: reduceMotion
                        ),
                        value: pulsing
                    )
                // La feuille porte déjà le titre « Pouls réseau » (F-33).
                Text("Autour de toi")
                    .font(SQType.heading)
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }

            // Ce que le chiffre représente, et de quand il date.
            Text(contextLine)
                .font(SQType.caption)
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
            stats
                .padding(.vertical, SQSpace.md)
                .sqSurface(SQColor.chip, in: RoundedRectangle(cornerRadius: SQRadius.md))

            if hasDetails {
                Divider()
                    .overlay(SQColor.separator)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    if let trendText {
                        Text(trendText)
                            .font(SQType.caption(.semibold))
                            .foregroundStyle(SQColor.label)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // Sans numéro : le serveur range les opérateurs par nombre de
                    // mesures, pas par qualité, et « 1. » passait pour un podium.
                    ForEach(pulse.operators.prefix(6), id: \.operatorKey) { op in
                        operatorRow(op)
                    }
                    if let technologyLine {
                        Text(technologyLine)
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.label)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let referenceLine {
                        Text(referenceLine)
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.label)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.horizontal, SQSpace.cardPadding)
        .padding(.vertical, SQSpace.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
        .accessibilityIdentifier("community.networkPulse")
        // L'animation en boucle ne tourne qu'à l'écran, app active et hors
        // Économie d'énergie : elle empêchait l'app d'être jamais au repos,
        // d'où batterie et tests d'interface ralentis (SOC-45).
        .onAppear { pulsing = Self.canAnimate(scenePhase) }
        .onDisappear { pulsing = false }
        .onChangeCompat(of: scenePhase) { _, phase in pulsing = Self.canAnimate(phase) }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            pulsing = Self.canAnimate(scenePhase)
        }
        // Quelques battements suffisent à dire « direct » ; la pastille reste
        // ensuite pleine.
        .task(id: pulsing) {
            guard pulsing else { return }
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            pulsing = false
        }
        .task(id: pulse.lastMeasuredAt) {
            freshnessClock = Date()
            guard pulse.lastMeasuredAt != nil else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    return
                }
                freshnessClock = Date()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilitySummary)
    }

    /// « 7 derniers jours · 214 mesures · il y a 12 min » — la ligne qui donne son
    /// sens aux trois nombres du dessous.
    private var contextLine: String {
        var parts: [String] = [pulse.windowLabel, String(localized: "\(pulse.measurementsCount) mesure")]
        if let radius = pulse.radiusMeters { parts.append(String(localized: "rayon \(formatRadius(radius))")) }
        if let freshness = freshnessLabel { parts.append(freshness) }
        return parts.joined(separator: " · ")
    }

    private var trendText: String? {
        guard let trend = pulse.trend else { return nil }
        if trend.deltaPercent > 2 { return String(localized: "+\(trend.deltaPercent) % par rapport aux 30 jours précédents") }
        if trend.deltaPercent < -2 { return String(localized: "\(trend.deltaPercent) % par rapport aux 30 jours précédents") }
        return String(localized: "Stable par rapport aux 30 jours précédents")
    }

    private var technologyLine: String? {
        let values = pulse.technologies
            .filter { $0.share >= 0.05 }
            .prefix(4)
            .map { "\($0.technology) \(Int(($0.share * 100).rounded())) %" }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }

    private var referenceLine: String? {
        guard let reference = pulse.reference else { return nil }
        return String(localized: "Référence \(reference.label) : \(SQUnits.throughput(mbps: Double(reference.medianDownloadMbps))) (\(reference.sampleCount) speedtests)")
    }

    private var hasDetails: Bool {
        trendText != nil || pulse.operators.count > 1 || technologyLine != nil || referenceLine != nil
    }

    private func operatorMetrics(_ op: NetworkPulseOperator) -> String {
        var values: [String] = []
        if let speed = op.medianDownloadMbps { values.append(SQUnits.throughput(mbps: Double(speed))) }
        if let rsrp = op.avgRsrpDbm { values.append("\(rsrp) dBm") }
        values.append(String(localized: "\(op.sampleCount) mesures"))
        return values.joined(separator: " · ")
    }

    private func formatRadius(_ meters: Int) -> String {
        SQUnits.distanceCompact(meters: Double(meters))
    }

    /// `nil` si le serveur n'a pas renvoyé la date : on n'affiche alors rien plutôt
    /// qu'une fraîcheur inventée.
    private var freshnessLabel: String? {
        guard let last = pulse.lastMeasuredAt else { return nil }
        let minutes = Int(freshnessClock.timeIntervalSince(last) / 60)
        guard minutes >= 0 else { return nil }
        switch minutes {
        case ..<2: return String(localized: "à l'instant")
        case ..<60: return String(localized: "il y a \(minutes) min")
        case ..<(60 * 24): return String(localized: "il y a \(minutes / 60) h")
        default: return String(localized: "il y a \(minutes / (60 * 24)) j")
        }
    }

    private var pulseIsLive: Bool { pulse.isLive(at: freshnessClock) }

    private func stat(value: String, label: String, compact: Bool = false) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(compact ? SQType.heading : SQType.title)
                .monospacedDigit()
                .foregroundStyle(SQColor.label)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Text(LocalizedStringKey(label))
                .font(SQType.caption(.medium))
                .foregroundStyle(SQColor.label)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
        }
        // Les libellés à deux lignes ne touchent pas les séparateurs.
        .padding(.horizontal, SQSpace.xs)
        .frame(maxWidth: .infinity)
    }

    /// Un chiffre absent ne laisse pas de « — » : sa colonne disparaît.
    private var statItems: [(value: String, label: String, compact: Bool)] {
        var items: [(value: String, label: String, compact: Bool)] = []
        if let rsrp = pulse.avgRsrpDbm { items.append(("\(rsrp)", "signal moyen (dBm)", false)) }
        if let mbps = pulse.medianDownloadMbps {
            // Valeur et unité communes de l'app, comme la ligne des opérateurs juste dessous.
            let unit = SQUnits.throughputUnit(mbps: Double(mbps))
            items.append((SQUnits.throughputValue(mbps: Double(mbps)), String(localized: "réception médiane (\(unit))"), false))
        }
        items.append((operatorText, operatorLabel, hasOperator))
        return items
    }

    @ViewBuilder
    private var stats: some View {
        let items = statItems
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: SQSpace.sm) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    if index > 0 { horizontalDivider }
                    stat(value: item.value, label: item.label, compact: item.compact)
                }
            }
        } else {
            HStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    if index > 0 { divider }
                    stat(value: item.value, label: item.label, compact: item.compact)
                }
            }
        }
    }

    @ViewBuilder
    private func operatorRow(_ op: NetworkPulseOperator) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: SQBrand.operatorDisplayLabel(op.label)).font(SQType.subhead(.semibold))
                Text(operatorMetrics(op))
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(SQType.caption(.medium))
            .foregroundStyle(SQColor.label)
        } else {
            HStack(spacing: SQSpace.sm) {
                Capsule().fill(SQBrand.operatorColor(op.label))
                    .frame(width: 4, height: 16).accessibilityHidden(true)
                Text(verbatim: SQBrand.operatorDisplayLabel(op.label)).font(SQType.subhead(.semibold))
                Spacer(minLength: SQSpace.xs)
                Text(operatorMetrics(op))
            }
            .font(SQType.caption(.medium))
            .foregroundStyle(SQColor.label)
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(SQColor.separator)
            .frame(width: 1, height: 30)
            .accessibilityHidden(true)
    }

    private var horizontalDivider: some View {
        Rectangle()
            .fill(SQColor.separator)
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    private static func canAnimate(_ phase: ScenePhase) -> Bool {
        phase == .active && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private var hasOperator: Bool { pulse.bestOperator?.isEmpty == false }

    /// Meilleur opérateur si disponible, sinon repli sur le nombre de mesures.
    private var operatorText: String {
        if let op = pulse.bestOperator, !op.isEmpty { return op }
        return "\(pulse.measurementsCount)"
    }
    private var operatorLabel: String {
        hasOperator ? String(localized: "en tête") : String(localized: "mesures")
    }

    private var accessibilitySummary: String {
        // TOUS les morceaux passent par le catalogue. Deux d'entre eux ne le
        // faisaient pas, et VoiceOver énonçait un libellé mi-français
        // mi-anglais — le genre de défaut qu'aucune relecture de code ne
        // rattrape, seulement l'écoute ou un relevé des textes rendus.
        var parts: [String] = [String(localized: "Pouls réseau autour de toi")]
        // Les mêmes mots qu'à l'écran (F-33).
        if let rsrp = pulse.avgRsrpDbm { parts.append(String(localized: "signal moyen \(rsrp) dBm")) }
        if let mbps = pulse.medianDownloadMbps { parts.append(String(localized: "réception médiane \(mbps) mégabits par seconde")) }
        if hasOperator, let op = pulse.bestOperator { parts.append(String(localized: "\(op) en tête")) }
        else { parts.append(String(localized: "\(pulse.measurementsCount) mesure")) }
        parts.append(contextLine)
        if let trendText { parts.append(trendText) }
        parts += pulse.operators.prefix(6).map { "\($0.label) \(operatorMetrics($0))" }
        if let referenceLine { parts.append(referenceLine) }
        return parts.joined(separator: ", ")
    }
}
