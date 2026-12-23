import SwiftUI

/// Garder l’unité lisible même si elle doit passer sous la valeur, notamment
/// pour un débit en Gb/s à trois décimales ou une demi-colonne avec un grand texte.
struct HomeFigure: View {
    let value: String
    let unit: String?
    var large = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: SQSpace.xs) {
                figure
                suffix
            }.fixedSize()
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                figure.minimumScaleFactor(0.65)
                suffix
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var figure: some View {
        Text(verbatim: value)
            .font(large ? SQType.metricLarge : SQFont.display(24, .bold, relativeTo: .title2))
            .monospacedDigit()
            .foregroundStyle(SQColor.label)
            .lineLimit(1)
    }

    @ViewBuilder private var suffix: some View {
        if let unit {
            Text(verbatim: unit)
                .font(large ? SQType.body(.semibold) : SQType.subhead(.semibold))
                .foregroundStyle(SQColor.ink2)
                .fixedSize()
        }
    }

    static func rate(_ mbps: Double, large: Bool = false) -> Self {
        guard mbps.isFinite, mbps > 0 else { return Self(value: "—", unit: nil, large: large) }
        return Self(value: SQUnits.throughputValue(mbps: mbps),
                    unit: SQUnits.throughputUnit(mbps: mbps), large: large)
    }
}

private struct HomeInsightCard<Content: View>: View {
    let module: HomeModule
    let size: HomeModuleSize
    var stamp: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: size == .large ? SQSpace.md : SQSpace.sm) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: SQSpace.sm) {
                    heading.fixedSize()
                    if let stamp {
                        Spacer(minLength: SQSpace.sm)
                        timestamp(stamp).fixedSize()
                    }
                }
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    heading
                    if let stamp { timestamp(stamp) }
                }
            }
            content()
        }
        .padding(size == .large ? SQSpace.lg : SQSpace.cardPadding)
        .frame(maxWidth: .infinity, minHeight: size == .small ? 116 : 44,
               maxHeight: .infinity, alignment: .topLeading)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
        .contentShape(Rectangle())
    }

    private var heading: some View {
        HStack(spacing: SQSpace.xs2) {
            if size != .large {
                Image(systemName: module == .week ? "chart.bar" : module.systemImage)
                    .font(SQType.body(.semibold))
                    .foregroundStyle(module == .week ? SQColor.accentInk : SQColor.success)
                    .accessibilityHidden(true)
            }
            Text(verbatim: module == .operators ? String(localized: "Opérateurs ici") : module.title)
                .font(size == .small ? SQType.caption(.semibold) : SQType.heading)
                .foregroundStyle(size == .small ? SQColor.ink2 : SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func timestamp(_ text: String) -> some View {
        Text(verbatim: text).font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
    }
}

struct HomeLatestTest: View {
    let size: HomeModuleSize
    let showDetails: Bool
    let measurement: SignalQuestHomeView.DisplayedMeasurement?
    let history: [SpeedtestRunResult]
    let failed: Bool
    let isOnline: Bool
    let onTest: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button {
            Haptics.selection()
            onTest()
        } label: {
            HomeInsightCard(module: .latestTest, size: size, stamp: size == .large ? timestamp : nil) {
                if let measurement {
                    if size == .large {
                        largeResult(measurement)
                    } else {
                        HomeFigure.rate(measurement.downloadMbps)
                        if showDetails {
                            if size == .medium { secondary(measurement) }
                            if let timestamp {
                                Text(verbatim: timestamp)
                                    .font(SQType.caption)
                                    .foregroundStyle(SQColor.labelSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                } else {
                    Text(failed ? "Indisponible pour l’instant" : "Lance un premier test pour créer ton repère.")
                        .font(SQType.subhead)
                        .foregroundStyle(SQColor.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if size == .large {
                    Label(isOnline ? "Tester ma connexion" : "Test indisponible", systemImage: "speedometer")
                        .font(SQType.button)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(isOnline ? SQColor.onInk : SQColor.labelSecondary)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .padding(.horizontal, SQSpace.md)
                        .background(isOnline ? SQColor.label : SQColor.fill, in: Capsule())
                }
            }
        }
        .buttonStyle(SQPressButtonStyle())
        .disabled(!isOnline && size == .large)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Ouvre le Speedtest")
        .accessibilityIdentifier("home.latestMeasurement")
    }

    private var timestamp: String? {
        guard showDetails, let date = measurement?.date else { return nil }
        let hour = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(date) { return String(localized: "Aujourd’hui à \(hour)") }
        if Calendar.current.isDateInYesterday(date) { return String(localized: "Hier à \(hour)") }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    @ViewBuilder
    private func largeResult(_ test: SignalQuestHomeView.DisplayedMeasurement) -> some View {
        let series = Self.downloads(history: history, endingAt: test)
        let axis = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.sm))
            : AnyLayout(HStackLayout(spacing: SQSpace.md))
        axis {
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                Label("Réception", systemImage: "arrow.down")
                    .font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
                HomeFigure.rate(test.downloadMbps, large: true)
            }.layoutPriority(1)
            if series.count > 1 {
                HomeTestTrace(values: series)
                    .frame(minWidth: 70, maxWidth: .infinity)
                    .transition(.opacity)
            }
        }
        .sqAnimation(SQMotion.standard, value: series)
        let hasUpload = test.uploadMbps.map { $0.isFinite && $0 > 0 } ?? false
        let hasLatency = test.latencyMs.map { $0 >= 0 && Int(exactly: $0.rounded()) != nil } ?? false
        if showDetails && (hasUpload || hasLatency) {
            Divider().overlay(SQColor.separator)
            secondary(test)
        }
    }

    /// L'historique local arrive du plus récent au plus ancien. Un résultat
    /// de compte plus récent ne doit pas recevoir la courbe de cet appareil.
    static func downloads(history: [SpeedtestRunResult], endingAt test: SignalQuestHomeView.DisplayedMeasurement) -> [Double] {
        guard let latest = history.first, latest.createdAt == test.date,
              latest.downloadAverageMbps == test.downloadMbps, test.downloadMbps > 0,
              test.downloadMbps.isFinite else { return [] }
        return history.prefix(12).reversed().map(\.downloadAverageMbps).filter { $0.isFinite && $0 > 0 }
    }

    private func secondary(_ test: SignalQuestHomeView.DisplayedMeasurement) -> some View {
        let axis = typeSize >= .xLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.xs))
            : AnyLayout(HStackLayout(spacing: SQSpace.sm))
        return axis {
            if let up = test.uploadMbps, up.isFinite, up > 0 {
                detail("Envoi", icon: "arrow.up", value: SQUnits.throughput(mbps: up))
            }
            if let ms = test.latencyMs, ms >= 0, Int(exactly: ms.rounded()) != nil {
                if typeSize < .xLarge, let up = test.uploadMbps, up.isFinite, up > 0 { Spacer(minLength: 0) }
                detail("Latence", icon: "waveform.path.ecg", value: SQUnits.milliseconds(ms))
            }
        }
    }

    private func detail(_ name: LocalizedStringKey, icon: String, value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: SQSpace.xs) {
                Label(name, systemImage: icon).font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
                Text(verbatim: value).font(SQType.callout(.bold))
            }.fixedSize()
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                Text(name).font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
                Text(verbatim: value).font(SQType.callout(.bold)).minimumScaleFactor(0.75)
            }
        }
        .foregroundStyle(SQColor.label)
        .accessibilityElement(children: .combine)
    }
}

/// Une position par test, dans l'ordre des mesures. La ligne relie les
/// observations sans interpolation lissée ni bruit ajouté à une série stable.
private struct HomeTestTrace: View {
    let values: [Double]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false

    var body: some View {
        Canvas { context, size in
            guard values.count > 1, let peak = values.max(), peak > 0 else { return }
            let plot = CGRect(origin: .zero, size: size).insetBy(dx: 6, dy: 7)
            let ink = SQColor.accentInk
            var grid = Path()
            for y in [plot.minY, plot.midY, plot.maxY] {
                grid.move(to: CGPoint(x: plot.minX, y: y))
                grid.addLine(to: CGPoint(x: plot.maxX, y: y))
            }
            context.stroke(grid, with: .color(SQColor.separator), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            var line = Path()
            for (index, value) in values.enumerated() {
                let x = plot.minX + plot.width * CGFloat(index) / CGFloat(values.count - 1)
                let y = plot.maxY - plot.height * CGFloat(value / peak)
                if index == 0 { line.move(to: CGPoint(x: x, y: y)) }
                else { line.addLine(to: CGPoint(x: x, y: y)) }
            }
            var fill = line
            fill.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
            fill.addLine(to: CGPoint(x: plot.minX, y: plot.maxY))
            fill.closeSubpath()
            context.fill(fill, with: .linearGradient(Gradient(colors: [ink.opacity(0.20), .clear]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: plot.maxY)))
            context.stroke(line, with: .color(ink), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            if let tip = line.currentPoint {
                let dot = CGRect(x: tip.x - 3, y: tip.y - 3, width: 6, height: 6)
                context.fill(Path(ellipseIn: dot.insetBy(dx: -3, dy: -3)), with: .color(ink.opacity(0.14)))
                context.fill(Path(ellipseIn: dot), with: .color(ink))
            }
        }
        .frame(height: 62)
        .mask(Rectangle().scaleEffect(x: revealed || reduceMotion ? 1 : 0, anchor: .leading))
        .sqAnimation(SQMotion.smooth, value: revealed)
        .onAppear { revealed = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Débits descendants des derniers tests sur cet appareil")
        .accessibilityValue(Text(verbatim: values.map { SQUnits.throughput(mbps: $0) }.joined(separator: ", ")))
    }
}

struct HomeWeek: View {
    let size: HomeModuleSize
    let showDetails: Bool
    let week: SignalQuestHomeView.WeekSummary?
    let onOpen: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button {
            Haptics.selection()
            onOpen()
        } label: {
            HomeInsightCard(module: .week, size: size) {
                let number = week?.points?.formatted(.number)
                HomeFigure(value: number ?? "—", unit: number == nil ? nil : String(localized: "pts"), large: size == .large)
                if showDetails { ranking }
            }
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Ouvre les classements")
        .accessibilityIdentifier("home.module.week")
    }

    @ViewBuilder private var ranking: some View {
        let position = week?.rank.flatMap { $0 > 0 ? LeaderboardsView.ordinal($0) : nil }
        if let week, week.friendsCount > 1 {
            if size == .large {
                Divider().overlay(SQColor.separator)
                let axis = typeSize >= .xxLarge
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.md))
                    : AnyLayout(HStackLayout(spacing: SQSpace.md))
                axis {
                    weeklyStat("Rang", symbol: "trophy", value: position ?? "—")
                    weeklyStat("Participants", symbol: "person.2", value: week.friendsCount.formatted())
                }
            } else {
                let text = position.map { String(localized: "\($0) entre amis") } ?? String(localized: "Classement de tes amis")
                Text(verbatim: text)
                    .font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            // L'invitation seulement pour un membre sans ami : un ami inactif cette semaine n'est pas une absence d'amis.
            Text(week?.hasFriends == false ? "Invite des amis pour te comparer" : "Classement de tes amis")
                .font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func weeklyStat(_ label: LocalizedStringKey, symbol: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            Label(label, systemImage: symbol).font(SQType.subhead(.semibold)).foregroundStyle(SQColor.ink2)
            Text(verbatim: value).font(SQType.metricSmall).monospacedDigit().foregroundStyle(SQColor.label)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct HomeOperators: View {
    let size: HomeModuleSize
    let showDetails: Bool
    let stats: [OperatorMetricStat]?
    let registry: MarketRegistryEntry?
    let failed: Bool
    let onRetry: () -> Void
    let onCompare: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var nameWidth: CGFloat = 94

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            if size != .small || failed || stats?.first == nil { heading }
            if failed {
                Text("Indisponible pour l’instant").font(SQType.callout)
                Button("Réessayer", action: onRetry)
                    .font(SQType.callout(.bold)).foregroundStyle(SQColor.accentInk)
                    .frame(minHeight: 44)
            } else if let stats {
                if let first = stats.first {
                    Button {
                        Haptics.selection()
                        onCompare()
                    } label: {
                        if size == .small {
                            small(first)
                        } else {
                            chart(stats)
                        }
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .accessibilityHint("Compare les opérateurs autour de toi")
                } else {
                    Text("Pas encore assez de mesures autour de toi pour comparer les opérateurs.")
                        .font(SQType.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Chargement…").font(SQType.callout)
            }
        }
        .foregroundStyle(SQColor.labelSecondary)
        .padding(.horizontal, size == .small ? 0 : SQSpace.xs)
        .padding(.vertical, size == .small ? 0 : SQSpace.sm)
        .accessibilityIdentifier("home.module.operators")
    }

    private var heading: some View {
        let axis = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.xs))
            : AnyLayout(HStackLayout(spacing: SQSpace.sm))
        return axis {
            Text("Opérateurs ici").font(SQType.title)
                .foregroundStyle(SQColor.label)
                .frame(maxWidth: .infinity, alignment: .leading)
                .sqHeader()
            Text(verbatim: SQUnits.distanceCompact(meters: 1_000))
                .font(SQType.caption(.semibold))
                .foregroundStyle(SQColor.ink2)
                .padding(.horizontal, SQSpace.sm2).padding(.vertical, SQSpace.xs)
                .background(SQColor.fill, in: Capsule())
        }
    }

    private func small(_ stat: OperatorMetricStat) -> some View {
        let carrier = identity(for: stat)
        return HomeInsightCard(module: .operators, size: size) {
            if showDetails {
                HomeFigure.rate(Double(stat.value))
                Text(verbatim: carrier.name + " · " + String(localized: "Débit médian"))
                    .font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
            } else {
                Text(verbatim: carrier.name).font(SQType.heading).foregroundStyle(SQColor.label)
                Text("Comparer").font(SQType.caption(.semibold)).foregroundStyle(SQColor.accentInk)
            }
        }
    }

    private func chart(_ stats: [OperatorMetricStat]) -> some View {
        let shown = stats.prefix(size == .large ? 6 : 4)
        let peak = max(1, shown.map(\.value).max() ?? 1)
        // Unité en tête si tous les tests sont en Mb/s. Au-delà, chaque
        // valeur garde son unité propre pour éviter de lire 1,042 Gb/s en Mb/s.
        let commonUnit = showDetails && peak < 1_000 && typeSize < .xxLarge
        return VStack(alignment: .leading, spacing: SQSpace.xxs) {
            HStack(spacing: SQSpace.sm) {
                Text("Débit descendant médian")
                Spacer(minLength: 0)
                if commonUnit { Text(verbatim: SQUnits.throughputUnit(mbps: Double(peak))).fixedSize() }
            }
            .font(SQType.caption)
            .foregroundStyle(SQColor.labelSecondary)
            .padding(.bottom, SQSpace.xs)
            ForEach(shown) { stat in
                row(stat, peak: peak, commonUnit: commonUnit)
            }
            // La période de la carte est aussi celle de la feuille de comparaison (ACC-5).
            if size != .small {
                Text("Médianes calculées sur l’historique disponible, toutes générations confondues.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, SQSpace.sm)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func row(_ stat: OperatorMetricStat, peak: Int, commonUnit: Bool) -> some View {
        let carrier = identity(for: stat)
        let ratio = CGFloat(max(0, stat.value)) / CGFloat(peak)
        let mbps = Double(stat.value)
        let vertical = typeSize >= .xxLarge
        let axis = vertical
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.xs))
            : AnyLayout(HStackLayout(spacing: SQSpace.sm))
        return axis {
            Text(verbatim: carrier.name)
                .font(SQType.subhead(.semibold))
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: vertical ? nil : nameWidth, alignment: .leading)
            GeometryReader { proxy in
                Capsule().fill(SQColor.fill)
                    .overlay(alignment: .leading) {
                        Capsule().fill(carrier.color)
                            .frame(width: max(0, proxy.size.width * ratio))
                            .sqAnimation(SQMotion.smooth, value: ratio)
                    }
            }
            .frame(height: 7)
            .accessibilityHidden(true)
            if showDetails {
                let speed = commonUnit ? SQUnits.throughputValue(mbps: mbps) : SQUnits.throughput(mbps: mbps)
                Text(verbatim: speed)
                    .font(SQType.subhead(.bold)).monospacedDigit()
                    .foregroundStyle(SQColor.label)
                    .frame(minWidth: vertical ? nil : commonUnit ? 32 : 86, alignment: .trailing)
                    .fixedSize(horizontal: !vertical, vertical: true)
                    .accessibilityLabel(Text(verbatim: SQUnits.throughput(mbps: mbps)))
            }
        }
        .frame(minHeight: size == .large ? 28 : 25, alignment: .leading)
        .padding(.vertical, vertical ? SQSpace.xs : 0)
        .accessibilityElement(children: .combine)
    }

    private func identity(for stat: OperatorMetricStat) -> (name: String, color: Color) {
        let raw = stat.operatorName
        // Les tuiles peuvent porter un libellé et non la clé du registre.
        let entry = registry?.operatorEntry(forKey: raw) ?? registry?.selectableOperators.first { item in
            item.label.caseInsensitiveCompare(raw) == .orderedSame || item.shortLabel.caseInsensitiveCompare(raw) == .orderedSame
        }
        if let entry { return (entry.displayShortLabel, entry.swiftUIColor) }
        return (SQBrand.operatorShortName(raw) ?? SQBrand.operatorDisplayLabel(raw), SQBrand.operatorColor(raw))
    }
}
