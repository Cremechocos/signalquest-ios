import WidgetKit
import SwiftUI
import UIKit

struct SpeedtestEntry: TimelineEntry {
    let date: Date
    let snapshot: SpeedtestWidgetSnapshot?
}

/// Âge d'un test dans les widgets : « À l'instant » la première minute, puis « il y a … »
/// que le système fait avancer seul. Le passage de l'un à l'autre demande une seconde entrée
/// de timeline, une minute après le test (`laterEntryDate`).
enum WidgetAge {
    static func isJustNow(_ tested: Date, at now: Date) -> Bool { now.timeIntervalSince(tested) < 60 }

    /// Instant où « À l'instant » doit laisser la place au compte écoulé ; `nil` si c'est déjà passé.
    static func laterEntryDate(for tested: Date, now: Date) -> Date? {
        let flip = tested.addingTimeInterval(60)
        return flip > now ? flip : nil
    }
}

struct WidgetAgeText: View {
    let date: Date
    let now: Date

    var body: some View {
        if WidgetAge.isJustNow(date, at: now) {
            Text("À l'instant")
        } else {
            Text("il y a \(Text(date, style: .relative))")
        }
    }
}

struct SpeedtestProvider: TimelineProvider {
    func placeholder(in context: Context) -> SpeedtestEntry {
        SpeedtestEntry(date: Date(), snapshot: SpeedtestWidgetSnapshot(
            downloadMbps: 412, uploadMbps: 64, pingMs: 18, jitterMs: 3, network: "5G", label: "Dernier test", date: Date()
        ))
    }

    func getSnapshot(in context: Context, completion: @escaping (SpeedtestEntry) -> Void) {
        completion(SpeedtestEntry(date: Date(), snapshot: WidgetSharedStore.lastSpeedtest() ?? placeholder(in: context).snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SpeedtestEntry>) -> Void) {
        let now = Date()
        let snapshot = WidgetSharedStore.lastSpeedtest()
        var entries = [SpeedtestEntry(date: now, snapshot: snapshot)]
        if let tested = snapshot?.date, let later = WidgetAge.laterEntryDate(for: tested, now: now) {
            entries.append(SpeedtestEntry(date: later, snapshot: snapshot))
        }
        // L'app rafraîchit explicitement via WidgetCenter après chaque test.
        completion(Timeline(entries: entries, policy: .never))
    }
}

// MARK: - Échelle de couleur de la jauge

/// Palette qualité DA « Halo » (alignée app / share) :
/// danger brique → ambre → olive (pas le rainbow Tailwind historique).
let sqGaugeColors: [Color] = [
    Color(hex: 0xE37E6B), // Faible
    Color(hex: 0xDF9364), // Bof
    Color(hex: 0xE3B65E), // Moyen
    Color(hex: 0xBFAE6C), // Bon
    Color(hex: 0xA3B37A)  // Excellent
]

/// Position 0…1 d'un débit sur l'échelle log (1→1000 Mbps), comme l'app.
func speedRatio(_ mbps: Double) -> Double {
    guard mbps > 0 else { return 0 }
    return max(0, min(1, log10(mbps) / 3))
}

/// Couleur de qualité d'un débit — interpolation continue des `sqGaugeColors`
/// (vert si très bon, rouge si faible). Teinte des arcs, halos et icônes des
/// widgets et de la Live Activity ; un texte ne la prend que sur le fond noir
/// de la Dynamic Island.
func speedColor(_ mbps: Double) -> Color {
    let v = speedRatio(mbps)
    let count = sqGaugeColors.count
    let segment = 1.0 / Double(count - 1)
    let index = Int(v / segment)
    if index >= count - 1 { return sqGaugeColors[count - 1] }
    let t = (v - Double(index) * segment) / segment
    return sqLerp(sqGaugeColors[index], sqGaugeColors[index + 1], t)
}

/// Libellé qualitatif court affiché sous le cadran.
/// Paliers et mots de l'échelle unique de l'app (`SQQualityScale`) : un même
/// débit porte le même verdict dans l'app et sur l'écran d'accueil.
func speedQualityLabel(_ mbps: Double) -> String {
    switch SQQualityScale.Throughput(mbps: mbps) {
    case .exceptional: return String(localized: "Exceptionnel")
    case .veryGood: return String(localized: "Très bon")
    case .good: return String(localized: "Bon")
    case .medium: return String(localized: "Moyen")
    case .slow: return String(localized: "Lent")
    case .verySlow: return String(localized: "Très lent")
    }
}

/// Deep-link ouvrant l'app sur l'onglet Speedtest (géré par `onOpenURL`).
let speedtestWidgetURL = SQSharedConfiguration.deepLink("speedtest")

/// Normalise un débit (Mbps) en 0…1 sur une échelle log (jauge accessoire).
func speedNormalized(_ mbps: Double) -> Double {
    guard mbps > 0 else { return 0 }
    return max(0.02, min(1, log10(mbps) / 3))
}

/// Interpolation linéaire de deux couleurs en sRGB (comme `lerpColor` de l'app).
private func sqLerp(_ a: Color, _ b: Color, _ t: Double) -> Color {
    let ua = UIColor(a), ub = UIColor(b)
    var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
    var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
    ua.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
    ub.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
    let f = CGFloat(max(0, min(1, t)))
    return Color(.sRGB,
                 red: Double(r1 + (r2 - r1) * f),
                 green: Double(g1 + (g2 - g1) * f),
                 blue: Double(b1 + (b2 - b1) * f),
                 opacity: 1)
}

// MARK: - Palette (couleurs EXACTES de l'app — le widget n'a pas l'asset catalog)

private extension Color {
    /// Couleur fixe depuis un hex 0xRRGGBB.
    init(hex: UInt) { self = Color(uiColor: UIColor(hex: hex)) }

    /// Couleur dynamique reproduisant un Color Asset (clair/sombre).
    init(lightHex: UInt, darkHex: UInt) {
        self = Color(uiColor: UIColor { trait in
            UIColor(hex: trait.userInterfaceStyle == .dark ? darkHex : lightHex)
        })
    }
}

private extension UIColor {
    convenience init(hex: UInt) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

enum WidgetPalette {
    // Textes (DA chaude — SQColor.label / labelSecondary / labelTertiary).
    static let label = Color(lightHex: 0x1C201E, darkHex: 0xF1F4F1)
    static let labelSecondary = Color(lightHex: 0x3C443F, darkHex: 0xC9D2CC)
    static let labelTertiary = Color(lightHex: 0x545B57, darkHex: 0x98A29C)
    static let separator = Color(lightHex: 0xC4BCA6, darkHex: 0x4C4636)
    static let fill = Color(lightHex: 0xECEAE1, darkHex: 0x232927)
    // Marque « Halo » : mêmes valeurs que les assets de l'app
    // (MES-12). L'ancien rouge vif #E2001A n'est plus la marque.
    static let brand = Color(lightHex: 0xA8123A, darkHex: 0xFF5C7A)       // BrandRed
    static let brandDeep = Color(lightHex: 0x8A0E30, darkHex: 0xFF5C7A)   // AccentInk (= envoi)
    // Latence / gigue : ocre de l'app (Warning) plutôt qu'un cyan système.
    static let latency = Color(lightHex: 0x8C6313, darkHex: 0xE3B65E)
    // Fond (SurfaceElevated → BackgroundPrimary).
    static let surfaceTop = Color(lightHex: 0xFFFFFF, darkHex: 0x181D1B)
    static let surfaceBottom = Color(lightHex: 0xF4F2EC, darkHex: 0x0F1312)
}

// MARK: - Fond du widget (dégradé chaud de la DA + halo de qualité)

private struct WidgetBackdrop: View {
    let tint: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [WidgetPalette.surfaceTop, WidgetPalette.surfaceBottom],
                startPoint: .top,
                endPoint: .bottom
            )
            RadialGradient(
                colors: [tint.opacity(scheme == .dark ? 0.24 : 0.13), .clear],
                center: .topLeading,
                startRadius: 4,
                endRadius: 260
            )
        }
    }
}

extension View {
    @ViewBuilder
    func sqWidgetBackground(tint: Color) -> some View {
        if #available(iOS 17.0, *) {
            self.containerBackground(for: .widget) { WidgetBackdrop(tint: tint) }
        } else {
            self.padding(14).background(WidgetBackdrop(tint: tint))
        }
    }

    /// Pour les familles `accessory*` (verrouillage) : iOS 17+ exige l'adoption
    /// de `containerBackground`, sinon le système affiche « Please adopt
    /// containerBackground API » à la place du widget. Fond transparent car le
    /// verrouillage impose de toute façon son propre rendu vibrant. Avant iOS 17
    /// ces familles s'affichaient déjà sans cet appel, donc `self` suffit.
    @ViewBuilder
    func sqAccessoryBackground() -> some View {
        if #available(iOS 17.0, *) {
            self.containerBackground(.clear, for: .widget)
        } else {
            self
        }
    }
}

// MARK: - Cadran (arc de jauge + chiffre central) — calque du SignatureSpeedDial

struct SpeedDialView: View {
    let value: Double
    let diameter: CGFloat
    let lineWidth: CGFloat
    var numberSize: CGFloat
    var showQuality: Bool = true

    @Environment(\.colorScheme) private var scheme

    private let arcSpan: Double = 0.75 // 270°
    private var ratio: Double { speedRatio(value) }
    private var tint: Color { speedColor(value) }

    private var numberString: String {
        guard value > 0, value.isFinite else { return "—" }
        return WidgetUnits.throughputValue(mbps: value)
    }

    var body: some View {
        ZStack {
            // Halo de profondeur teinté par la qualité.
            Circle()
                .fill(RadialGradient(
                    colors: [tint.opacity(scheme == .dark ? 0.30 : 0.16), .clear],
                    center: .center,
                    startRadius: 1,
                    endRadius: diameter * 0.55
                ))
                .blur(radius: 9)

            // Rail de fond (SQColor.fill, comme la jauge vide de l'app).
            Circle()
                .trim(from: 0, to: arcSpan)
                .stroke(WidgetPalette.fill,
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(135))

            // Arc actif : dégradé angulaire des gaugeColors (identique à l'app).
            Circle()
                .trim(from: 0, to: arcSpan * max(0.02, ratio))
                .stroke(
                    AngularGradient(
                        colors: sqGaugeColors,
                        center: .center,
                        startAngle: .degrees(0),
                        endAngle: .degrees(360 * arcSpan)
                    ),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(135))
                .shadow(color: tint.opacity(0.35), radius: 4)

            // Textes en encre : la teinte de qualité reste portée par l'arc.
            VStack(spacing: 0) {
                Text(numberString)
                    .font(.system(size: numberSize, weight: .black, design: .rounded))
                    .foregroundStyle(WidgetPalette.label)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text(WidgetUnits.throughputUnit(mbps: value))
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(WidgetPalette.labelSecondary)
                    .lineLimit(1)
                if showQuality, value > 0 {
                    Text(speedQualityLabel(value))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(WidgetPalette.labelSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal, lineWidth)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Débit \(numberString) \(WidgetUnits.throughputUnit(mbps: value)), \(speedQualityLabel(value))")
    }
}

// MARK: - Petits composants

/// Pastille réseau (5G / Wi-Fi / 4G…).
struct NetworkChip: View {
    let network: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: networkSymbol(network))
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(WidgetPalette.brand)
            Text(networkShort(network))
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(WidgetPalette.labelSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(WidgetPalette.fill.opacity(0.7), in: Capsule())
        .fixedSize()
    }
}

/// En-tête de marque : glyphe rouge + wordmark optionnel.
struct BrandMark: View {
    var showWordmark = true

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "speedometer")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(WidgetPalette.brand)
            if showWordmark {
                Text(verbatim: "SignalQuest")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WidgetPalette.labelSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .fixedSize()
    }
}

/// Ligne de métrique (medium) : icône teintée + libellé + valeur.
private struct MetricRow: View {
    let icon: String
    let label: LocalizedStringKey
    let value: String
    let unit: String
    let tint: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 22, height: 22)
                .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(WidgetPalette.labelSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 4)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(WidgetPalette.label)
                    .monospacedDigit()
                    .lineLimit(1)
                Text(verbatim: unit)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WidgetPalette.labelSecondary)
            }
            .fixedSize()
        }
    }
}

/// Métrique compacte (footer du small).
private struct CompactMetric: View {
    let icon: String
    let value: String
    let tint: Color

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(tint)
            Text(value)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(WidgetPalette.label)
                .lineLimit(1)
        }
        .fixedSize()
    }
}

func networkSymbol(_ network: String) -> String {
    let lower = network.lowercased()
    if lower.contains("wifi") || lower.contains("wi-fi") { return "wifi" }
    if lower.contains("5g") || lower.contains("4g") || lower.contains("lte") || lower.contains("cellular") { return "antenna.radiowaves.left.and.right" }
    if lower.contains("ether") || lower.contains("wired") { return "cable.connector" }
    return "network"
}

private func networkShort(_ network: String) -> String {
    let lower = network.lowercased()
    if lower.contains("wi-fi") || lower.contains("wifi") { return "Wi-Fi" }
    if lower.contains("5g") { return "5G" }
    if lower.contains("4g") || lower.contains("lte") { return "4G" }
    let trimmed = network.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? "Réseau" : String(trimmed.prefix(8))
}

// MARK: - Vue principale

struct SpeedtestWidgetEntryView: View {
    var entry: SpeedtestEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular: accessoryCircular
        case .accessoryRectangular: accessoryRectangular
        case .accessoryInline: accessoryInline
        default: homeContent
        }
    }

    // MARK: Home (small / medium)

    private var tint: Color { speedColor(entry.snapshot?.downloadMbps ?? 0) }

    @ViewBuilder
    private var homeContent: some View {
        Group {
            if let s = entry.snapshot {
                if family == .systemSmall {
                    homeSmall(s)
                } else {
                    homeMedium(s)
                }
            } else {
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sqWidgetBackground(tint: tint)
        .widgetURL(speedtestWidgetURL)
    }

    private var emptyState: some View {
        VStack(spacing: 7) {
            Image(systemName: "speedometer")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(WidgetPalette.brand)
            Text("Aucun test")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(WidgetPalette.label)
                .lineLimit(1)
            Text("Lance un speedtest")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(WidgetPalette.labelSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private func homeSmall(_ s: SpeedtestWidgetSnapshot) -> some View {
        // Layout proportionnel : le cadran se dimensionne selon la place réelle,
        // pour garantir un vrai espacement entre la pastille réseau et la jauge.
        GeometryReader { geo in
            let dial = min(geo.size.width, geo.size.height * 0.54)
            VStack(spacing: 0) {
                HStack {
                    BrandMark(showWordmark: false)
                    Spacer(minLength: 4)
                    NetworkChip(network: s.network)
                }
                Spacer(minLength: 8)
                SpeedDialView(value: s.downloadMbps, diameter: dial, lineWidth: max(8, dial * 0.115), numberSize: dial * 0.38, showQuality: false)
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 6)
                HStack(spacing: 14) {
                    CompactMetric(icon: "arrow.up", value: s.uploadMbps.map { WidgetUnits.compactThroughput(mbps: $0) } ?? "—", tint: WidgetPalette.brandDeep)
                    CompactMetric(icon: "bolt.fill", value: s.pingMs.map { "\(Int($0.rounded())) ms" } ?? "—", tint: WidgetPalette.latency)
                }
                .frame(maxWidth: .infinity)
                // L'âge du résultat : un débit d'hier ne dit rien du réseau d'aujourd'hui.
                WidgetAgeText(date: s.date, now: entry.date)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(WidgetPalette.labelSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 3)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func homeMedium(_ s: SpeedtestWidgetSnapshot) -> some View {
        HStack(spacing: 16) {
            SpeedDialView(value: s.downloadMbps, diameter: 118, lineWidth: 12, numberSize: 34, showQuality: true)

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    BrandMark()
                    Spacer(minLength: 4)
                    WidgetAgeText(date: s.date, now: entry.date)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(WidgetPalette.labelSecondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                Spacer(minLength: 6)
                VStack(spacing: 7) {
                    MetricRow(icon: "arrow.up", label: "Envoi",
                              value: s.uploadMbps.map { WidgetUnits.throughputValue(mbps: $0) } ?? "—",
                              unit: s.uploadMbps.map { WidgetUnits.throughputUnit(mbps: $0) } ?? WidgetUnits.throughputUnit(mbps: 0), tint: WidgetPalette.brandDeep)
                    MetricRow(icon: "bolt.fill", label: "Latence",
                              value: s.pingMs.map { "\(Int($0.rounded()))" } ?? "—",
                              unit: "ms", tint: WidgetPalette.latency)
                    if let jitter = s.jitterMs {
                        MetricRow(icon: "waveform.path", label: "Gigue",
                                  value: "\(Int(jitter.rounded()))", unit: "ms", tint: WidgetPalette.latency)
                    }
                }
                Spacer(minLength: 6)
                NetworkChip(network: s.network)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Accessory (lock screen)

    private var accessoryCircular: some View {
        let dl = entry.snapshot?.downloadMbps ?? 0
        return Gauge(value: speedNormalized(dl)) {
            Image(systemName: "speedometer")
        } currentValueLabel: {
            // Sans test, « — » plutôt qu'un 0 qui se lirait comme une mesure.
            Text(entry.snapshot == nil ? "—" : WidgetUnits.compactThroughput(mbps: dl))
                .font(.system(size: 15, weight: .heavy, design: .rounded))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
        }
        .gaugeStyle(.accessoryCircular)
        .sqAccessoryBackground()
        .widgetURL(speedtestWidgetURL)
    }

    private var accessoryRectangular: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let s = entry.snapshot {
                HStack(spacing: 5) {
                    Image(systemName: "speedometer")
                        .font(.system(size: 13, weight: .bold))
                    Text(WidgetUnits.throughputValue(mbps: s.downloadMbps))
                        .font(.system(size: 18, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                    Text(WidgetUnits.throughputUnit(mbps: s.downloadMbps))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                HStack(spacing: 8) {
                    Label(s.uploadMbps.map { WidgetUnits.compactThroughput(mbps: $0) } ?? "—", systemImage: "arrow.up")
                    Label(s.pingMs.map { "\(Int($0.rounded())) ms" } ?? "—", systemImage: "bolt.fill")
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                WidgetAgeText(date: s.date, now: entry.date)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            } else {
                Label("Aucun test", systemImage: "speedometer").font(.headline)
            }
        }
        .sqAccessoryBackground()
        .widgetURL(speedtestWidgetURL)
    }

    private var accessoryInline: some View {
        Label(
            entry.snapshot.map { "\(WidgetUnits.throughput(mbps: $0.downloadMbps)) ↓" } ?? "Speedtest",
            systemImage: "speedometer"
        )
        .sqAccessoryBackground()
        .widgetURL(speedtestWidgetURL)
    }
}

struct SpeedtestWidget: Widget {
    let kind = "SignalQuestSpeedtestWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SpeedtestProvider()) { entry in
            SpeedtestWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Dernier Speedtest")
        .description("Affiche ton dernier test de débit SignalQuest.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}
