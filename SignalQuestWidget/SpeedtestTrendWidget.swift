import WidgetKit
import SwiftUI

struct SpeedtestTrendEntry: TimelineEntry {
    let date: Date
    let recent: [SpeedtestWidgetSnapshot]
}

struct SpeedtestTrendProvider: TimelineProvider {
    private var sample: [SpeedtestWidgetSnapshot] {
        (0..<8).map { i in
            SpeedtestWidgetSnapshot(
                downloadMbps: [120.0, 240, 310, 180, 420, 360, 510, 290][i],
                uploadMbps: 40, pingMs: 20, network: "5G", label: "test",
                date: Date().addingTimeInterval(Double(-i) * 3600)
            )
        }
    }

    func placeholder(in context: Context) -> SpeedtestTrendEntry {
        SpeedtestTrendEntry(date: Date(), recent: sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (SpeedtestTrendEntry) -> Void) {
        let recent = WidgetSharedStore.recentSpeedtests()
        completion(SpeedtestTrendEntry(date: Date(), recent: recent.isEmpty ? sample : recent))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SpeedtestTrendEntry>) -> Void) {
        let now = Date()
        let recent = WidgetSharedStore.recentSpeedtests()
        var entries = [SpeedtestTrendEntry(date: now, recent: recent)]
        if let tested = recent.first?.date, let later = WidgetAge.laterEntryDate(for: tested, now: now) {
            entries.append(SpeedtestTrendEntry(date: later, recent: recent))
        }
        completion(Timeline(entries: entries, policy: .never))
    }
}

struct SpeedtestTrendEntryView: View {
    var entry: SpeedtestTrendEntry

    private var series: [SpeedtestWidgetSnapshot] {
        Self.series(from: entry.recent)
    }

    /// Les tests dessinés : du plus ancien au plus récent pour lire le graphique de gauche à droite.
    static func series(from recent: [SpeedtestWidgetSnapshot]) -> [SpeedtestWidgetSnapshot] {
        Array(recent.prefix(10).reversed())
    }

    // Moyenne et record portent sur les barres dessinées, jamais sur des tests hors du graphique (EXP-4).
    private var avg: Double {
        guard !series.isEmpty else { return 0 }
        return series.map(\.downloadMbps).reduce(0, +) / Double(series.count)
    }

    private var best: Double { series.map(\.downloadMbps).max() ?? 0 }

    var body: some View {
        Group {
            if series.isEmpty {
                emptyState
            } else {
                content
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sqWidgetBackground(tint: speedColor(best))
        .widgetURL(speedtestWidgetURL)
    }

    private var emptyState: some View {
        VStack(spacing: 7) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(WidgetPalette.brand)
            Text("Aucun test")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(WidgetPalette.label)
                .lineLimit(1)
            Text("Pas encore de tendance")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(WidgetPalette.labelSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(speedColor(best))
                // Casse normale, 11 pt : la DA Crème proscrit les micro-libellés
                // en capitales espacées (MES-12).
                Text("Tendance du débit")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(WidgetPalette.labelSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(series.count) test")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(WidgetPalette.labelSecondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
            }

            chart

            HStack(spacing: 10) {
                // Une seule unité tant que le record reste sous 1 000 Mbit/s ; au-delà,
                // chaque valeur porte la sienne (moyenne en Mbit/s, record en Gbit/s).
                stat("Moy.", avg, showsUnit: best >= 1_000)
                stat("Record", best, showsUnit: best >= 1_000)
                if best < 1_000 {
                    Text(WidgetUnits.throughputUnit(mbps: best))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(WidgetPalette.labelSecondary)
                }
                Spacer(minLength: 4)
                if let last = entry.recent.first {
                    WidgetAgeText(date: last.date, now: entry.date)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(WidgetPalette.labelSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .layoutPriority(-1)
                }
            }
            .lineLimit(1)
        }
    }

    private var chart: some View {
        GeometryReader { proxy in
            let maxVal = max(best, 1)
            let avgRatio = min(1, avg / maxVal)

            ZStack(alignment: .bottom) {
                // Ligne de moyenne (pointillés, teinte de qualité de la moyenne).
                if avg > 0 {
                    Path { path in
                        let y = proxy.size.height * (1 - CGFloat(avgRatio))
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: proxy.size.width, y: y))
                    }
                    .stroke(style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .foregroundStyle(speedColor(avg).opacity(0.55))
                }

                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(Array(series.enumerated()), id: \.element.id) { idx, snap in
                        let isLast = idx == series.count - 1
                        let color = speedColor(snap.downloadMbps)
                        let h = max(4, proxy.size.height * CGFloat(min(1, snap.downloadMbps / maxVal)))

                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(LinearGradient(
                                colors: [color, color.opacity(0.32)],
                                startPoint: .top,
                                endPoint: .bottom
                            ))
                            .frame(height: h)
                            .opacity(isLast ? 1 : 0.62)
                            .overlay {
                                if isLast {
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .stroke(color, lineWidth: 1.5)
                                        .shadow(color: color.opacity(0.6), radius: 4)
                                }
                            }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
        .frame(maxHeight: .infinity)
        // Les barres ne disent rien à VoiceOver : un résumé chiffré les remplace.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Débit des derniers tests : moyenne \(WidgetUnits.throughput(mbps: avg)), record \(WidgetUnits.throughput(mbps: best))"))
    }

    private func stat(_ label: LocalizedStringKey, _ value: Double, showsUnit: Bool) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(WidgetPalette.labelSecondary)
            Text(WidgetUnits.throughputValue(mbps: value))
                .font(.system(size: 15, weight: .heavy, design: .rounded))
                .foregroundStyle(WidgetPalette.label)
                .monospacedDigit()
            if showsUnit {
                Text(WidgetUnits.throughputUnit(mbps: value))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(WidgetPalette.labelSecondary)
            }
        }
        .lineLimit(1)
        .fixedSize()
    }
}

/// Widget « tendance » : barres des derniers débits + moyenne / record.
struct SpeedtestTrendWidget: Widget {
    let kind = "SignalQuestSpeedtestTrendWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SpeedtestTrendProvider()) { entry in
            SpeedtestTrendEntryView(entry: entry)
        }
        .configurationDisplayName("Tendance débit")
        .description("Tes derniers tests de débit en un coup d'œil.")
        .supportedFamilies([.systemMedium])
    }
}
