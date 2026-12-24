import WidgetKit
import SwiftUI

/// F8 — Widget d'accueil « réseau autour de moi » : opérateur résolu, génération,
/// antenne la plus proche connue et dernier débit. Alimenté par l'app via l'App
/// Group (`WidgetSharedStore.networkGlance`), écrit après chaque test mobile et
/// pendant le Drive Test (qui seul connaît l'antenne la plus proche). Cible
/// widget isolée : couleurs copiées dans `WidgetPalette` (pas d'accès au design system de l'app).
struct NetworkGlanceEntry: TimelineEntry {
    let date: Date
    let glance: NetworkGlanceSnapshot?
}

struct NetworkGlanceProvider: TimelineProvider {
    private var sample: NetworkGlanceSnapshot {
        NetworkGlanceSnapshot(operatorLabel: "Orange", generation: "5G", nearestDistanceMeters: 180, nearestOperator: "ORANGE", lastDownloadMbps: 312, date: Date())
    }

    func placeholder(in context: Context) -> NetworkGlanceEntry {
        NetworkGlanceEntry(date: Date(), glance: sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (NetworkGlanceEntry) -> Void) {
        completion(NetworkGlanceEntry(date: Date(), glance: WidgetSharedStore.networkGlance() ?? sample))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NetworkGlanceEntry>) -> Void) {
        let now = Date()
        let glance = WidgetSharedStore.networkGlance()
        var entries = [NetworkGlanceEntry(date: now, glance: glance)]
        if let tested = glance?.date, let later = WidgetAge.laterEntryDate(for: tested, now: now) {
            entries.append(NetworkGlanceEntry(date: later, glance: glance))
        }
        // Données mises à jour quand l'utilisateur ouvre l'app : rafraîchir dans ~30 min.
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(1800))))
    }
}

struct NetworkWidgetEntryView: View {
    var entry: NetworkGlanceEntry
    // Carmin Halo, clair et sombre : la couleur commune des widgets (`WidgetPalette.brand`,
    // copie des assets de l'app, la cible widget n'ayant pas accès à SQColor).
    private let brandRed = WidgetPalette.brand

    private var distanceText: String? {
        guard let d = entry.glance?.nearestDistanceMeters else { return nil }
        // Unité choisie par le membre (km/m ou mi/ft), décimale à la langue de l'appareil.
        return WidgetUnits.distance(meters: d, imperial: WidgetSharedStore.prefersImperialUnits())
    }

    var body: some View {
        let g = entry.glance
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .foregroundStyle(brandRed)
                Text(g?.operatorLabel ?? String(localized: "Réseau"))
                    .font(.headline)
                    .lineLimit(1)
                if let gen = g?.generation, !gen.isEmpty {
                    Text(gen)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(brandRed.opacity(0.15), in: Capsule())
                        .foregroundStyle(brandRed)
                }
            }
            Spacer(minLength: 0)
            if let d = g?.lastDownloadMbps {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(WidgetUnits.throughputValue(mbps: d))
                        .font(.system(size: 30, weight: .bold))
                        .monospacedDigit()
                    Text(WidgetUnits.throughputUnit(mbps: d)).font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                Text("Lance un test pour voir ton réseau").font(.caption2).foregroundStyle(.secondary)
            }
            if let distanceText {
                Label("Antenne à \(distanceText)", systemImage: "mappin.and.ellipse")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            // Horodatage relatif : ne pas présenter comme « actuelles » des données
            // qui peuvent dater d'un Drive Test d'il y a des jours (TEL-09/F-09).
            if let date = g?.date {
                WidgetAgeText(date: date, now: entry.date)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        // Même fond crème que les autres widgets ; un appui ouvre la carte, où
        // se trouve l'antenne affichée.
        .sqWidgetBackground(tint: brandRed)
        .widgetURL(SQSharedConfiguration.deepLink("map"))
    }
}

struct NetworkWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "fr.signalquest.ios.widget.network", provider: NetworkGlanceProvider()) { entry in
            NetworkWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Réseau autour de moi")
        .description("Ton opérateur, l'antenne la plus proche et ton dernier débit.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
