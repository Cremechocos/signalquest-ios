import SwiftUI

/// Garder l’unité lisible même si elle doit passer sous la valeur, notamment
/// pour un débit en Gb/s à trois décimales ou une demi-colonne avec un grand texte.
struct HomeFigure: View {
    let value: String
    let unit: String?
    var large = false
    /// Le chiffre de la carte encre du dernier test : plus grand, sur fond d'encre.
    var hero = false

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
        // Déjà très grand : au-delà, le chiffre ne ferait que déborder de la carte.
        .dynamicTypeSize(...(hero ? DynamicTypeSize.xxxLarge : DynamicTypeSize.accessibility5))
        .accessibilityElement(children: .combine)
    }

    private var figure: some View {
        Text(verbatim: value)
            .font(hero ? SQFont.display(72, .bold, relativeTo: .largeTitle)
                  : large ? SQType.metricLarge : SQFont.display(24, .bold, relativeTo: .title2))
            .monospacedDigit()
            .foregroundStyle(hero ? HomeInk.paper : SQColor.label)
            .lineLimit(1)
    }

    @ViewBuilder private var suffix: some View {
        if let unit {
            Text(verbatim: unit)
                .font(hero ? SQFont.display(22, .semibold, relativeTo: .title2)
                      : large ? SQType.body(.semibold) : SQType.subhead(.semibold))
                .foregroundStyle(hero ? HomeInk.secondary : SQColor.ink2)
                .fixedSize()
        }
    }

    static func rate(_ mbps: Double, large: Bool = false, hero: Bool = false) -> Self {
        guard mbps.isFinite, mbps > 0 else { return Self(value: "—", unit: nil, large: large, hero: hero) }
        return Self(value: SQUnits.throughputValue(mbps: mbps),
                    unit: SQUnits.throughputUnit(mbps: mbps), large: large, hero: hero)
    }
}

/// Couleurs de la carte encre. En clair, l'encre pleine (`SQColor.label`) ; en sombre, la plus
/// haute surface, et non le papier : une grande carte claire éblouirait la nuit. Le texte est
/// donc clair dans les deux apparences, le secondaire à 80 % (contrastes : `Wave8HomeTests`).
enum HomeInk {
    static let secondaryOpacity = 0.8
    static var card: Color { adaptive(light: SQColor.label, dark: SQColor.fill) }
    static var paper: Color { adaptive(light: SQColor.onInk, dark: SQColor.label) }
    static var secondary: Color { paper.opacity(secondaryOpacity) }
    /// Libellé du bouton papier.
    static var onPaper: Color { adaptive(light: SQColor.label, dark: SQColor.onInk) }
    /// Vert de succès de l'apparence sombre : la carte est sombre dans les deux.
    static let success = Color(uiColor: UIColor(red: 0x7B / 255, green: 0xD8 / 255, blue: 0x9A / 255, alpha: 1))

    private static func adaptive(light: Color, dark: Color) -> Color {
        let (light, dark) = (UIColor(light), UIColor(dark))
        return Color(uiColor: UIColor { traits in
            (traits.userInterfaceStyle == .dark ? dark : light).resolvedColor(with: traits)
        })
    }
}

private struct HomeInsightCard<Content: View>: View {
    let module: HomeModule
    let size: HomeModuleSize
    var stamp: String? = nil
    var title: String? = nil
    var symbol: String? = nil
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
                Image(systemName: symbol ?? (module == .week ? "chart.bar" : module.systemImage))
                    .font(SQType.body(.semibold))
                    .foregroundStyle(module == .week ? SQColor.ink2 : SQColor.success)
                    .accessibilityHidden(true)
            }
            Text(verbatim: title ?? (module == .operators ? String(localized: "Opérateurs ici") : module.title))
                .font(size == .small ? SQType.caption(.semibold) : SQType.heading)
                .foregroundStyle(size == .small ? SQColor.ink2 : SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
        }
        // Deux pictogrammes de hauteurs différentes : les titres de deux tuiles voisines s'alignent.
        .frame(minHeight: 20)
    }

    private func timestamp(_ text: String) -> some View {
        Text(verbatim: text).font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
    }
}

struct HomeLatestTest: View {
    let size: HomeModuleSize
    let showDetails: Bool
    let measurement: SignalQuestHomeView.DisplayedMeasurement?
    let failed: Bool
    let isOnline: Bool
    let onTest: () -> Void
    /// Le dernier test n'est pas encore lu (ni ici ni sur le compte) : une attente, pas « aucun test ».
    var loading = false
    var onRetry: () -> Void = {}

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if size == .large {
            inkCard
        } else {
            compactCard
        }
    }

    private var compactCard: some View {
        Button {
            Haptics.selection()
            onTest()
        } label: {
            HomeInsightCard(module: .latestTest, size: size) {
                if let measurement {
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
                } else {
                    Text(failed ? "Indisponible pour l’instant" : "Lance un premier test pour créer ton repère.")
                        .font(SQType.subhead)
                        .foregroundStyle(SQColor.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .buttonStyle(SQPressButtonStyle())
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

    // MARK: Carte encre (grande taille)

    /// Le dernier test en vedette : le débit en très grand et « Tester » dans la même carte.
    private var inkCard: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            VStack(alignment: .leading, spacing: SQSpace.md) {
                inkHeader
                ZStack(alignment: .topLeading) {
                    // La place du résultat, à toute taille de texte : attente, « aucun test » et
                    // résultat se relaient sans que la carte saute.
                    if loading || measurement == nil { inkReserve.hidden().accessibilityHidden(true) }
                    inkBody
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("home.latestMeasurement")
            if !loading, measurement == nil, failed {
                Button(action: onRetry) {
                    Text("Réessayer")
                        .font(SQType.callout(.bold))
                        .foregroundStyle(HomeInk.paper)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
            }
            testButton
        }
        .padding(.horizontal, SQSpace.xl)
        .padding(.vertical, SQSpace.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqCardBackground(HomeInk.card, cornerRadius: SQRadius.xxl)
    }

    private var pillText: String? {
        guard !loading, let measurement else { return nil }
        let text = [measurement.technology, measurement.operatorName]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return text.isEmpty ? nil : text
    }

    private var inkHeader: some View {
        let title = Label {
            Text("Dernier test")
        } icon: {
            Image(systemName: "speedometer").foregroundStyle(HomeInk.success)
        }
        .font(SQType.body(.semibold))
        .foregroundStyle(HomeInk.secondary)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: SQSpace.sm) {
                title.fixedSize()
                if let pillText {
                    Spacer(minLength: SQSpace.sm)
                    pill(pillText).fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                title
                if let pillText { pill(pillText) }
            }
        }
    }

    private func pill(_ text: String) -> some View {
        Text(verbatim: text)
            .font(SQType.subhead(.bold))
            .foregroundStyle(HomeInk.paper)
            .padding(.horizontal, SQSpace.md).padding(.vertical, SQSpace.xs2)
            .background(HomeInk.paper.opacity(0.14), in: Capsule())
    }

    @ViewBuilder private var inkBody: some View {
        if loading {
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                RoundedRectangle(cornerRadius: SQRadius.sm, style: .continuous)
                    .fill(HomeInk.paper.opacity(0.16)).frame(width: 160, height: 72)
                RoundedRectangle(cornerRadius: SQRadius.sm, style: .continuous)
                    .fill(HomeInk.paper.opacity(0.16)).frame(width: 120, height: 12)
                if showDetails {
                    RoundedRectangle(cornerRadius: SQRadius.sm, style: .continuous)
                        .fill(HomeInk.paper.opacity(0.16)).frame(width: 140, height: 12)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Chargement…")
        } else if let measurement {
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                HomeFigure.rate(measurement.downloadMbps, hero: true)
                if let timestamp { inkLine(timestamp) }
                if showDetails, let extra = extraDetails(measurement) { inkLine(extra) }
            }
        } else {
            Text(failed ? "Indisponible pour l’instant" : "Lance un premier test pour créer ton repère.")
                .font(SQType.body)
                .foregroundStyle(HomeInk.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var inkReserve: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            HomeFigure.rate(100, hero: true)
            inkLine(" ")
            if showDetails { inkLine(" ") }
        }
    }

    private func inkLine(_ text: String) -> some View {
        Text(verbatim: text)
            .font(SQType.callout)
            .foregroundStyle(HomeInk.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// « Envoi 48 Mb/s · Latence 18 ms », seulement avec des valeurs réellement mesurées.
    private func extraDetails(_ test: SignalQuestHomeView.DisplayedMeasurement) -> String? {
        var parts: [String] = []
        if let up = test.uploadMbps, up.isFinite, up > 0 {
            parts.append(String(localized: "Envoi") + " " + SQUnits.throughput(mbps: up))
        }
        if let ms = test.latencyMs, ms >= 0, Int(exactly: ms.rounded()) != nil {
            parts.append(String(localized: "Latence") + " " + SQUnits.milliseconds(ms))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Même action que le bouton « Tester » de la carte réseau : ouvrir l'onglet Tester.
    private var testButton: some View {
        HomeInkTestButton(isOnline: isOnline, onTest: onTest)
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
        if size == .small {
            smallTile
        } else {
            wideBody
        }
    }

    private var wideBody: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            heading
            if failed {
                Text("Indisponible pour l’instant").font(SQType.callout)
                Button("Réessayer", action: onRetry)
                    .font(SQType.callout(.bold)).foregroundStyle(SQColor.accentInk)
                    .frame(minHeight: 44)
            } else if let stats {
                if stats.first != nil {
                    Button {
                        Haptics.selection()
                        onCompare()
                    } label: {
                        chart(stats)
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
        .padding(.horizontal, SQSpace.xs)
        .padding(.vertical, SQSpace.sm)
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
            Text(verbatim: SQUnits.distanceCompact(meters: Double(SignalQuestHomeView.nearbyRadiusMeters)))
                .font(SQType.caption(.semibold))
                .foregroundStyle(SQColor.ink2)
                .padding(.horizontal, SQSpace.sm2).padding(.vertical, SQSpace.xs)
                .background(SQColor.fill, in: Capsule())
        }
    }

    /// « Ici, le plus rapide » : toujours une carte, même en attente ou en échec, pour que la
    /// demi-rangée avec « Ma semaine » garde ses deux tuiles.
    @ViewBuilder private var smallTile: some View {
        Group {
            if failed {
                tile {
                    Text("Indisponible pour l’instant").font(SQType.subhead).foregroundStyle(SQColor.ink2)
                    Button("Réessayer", action: onRetry)
                        .font(SQType.callout(.bold)).foregroundStyle(SQColor.accentInk)
                        .frame(minHeight: 44)
                }
            } else if let stats {
                if let first = stats.first {
                    Button {
                        Haptics.selection()
                        onCompare()
                    } label: {
                        small(first)
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Compare les opérateurs autour de toi")
                } else {
                    tile {
                        Text("Pas encore assez de mesures autour de toi pour comparer les opérateurs.")
                            .font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                tile {
                    SkeletonBlock(width: 90, height: 18, radius: 5)
                    SkeletonBlock(width: 110, height: 12, radius: 4)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Chargement…")
            }
        }
        .accessibilityIdentifier("home.module.operators")
    }

    private func tile<Content: View>(@ViewBuilder _ content: @escaping () -> Content) -> some View {
        HomeInsightCard(module: .operators, size: .small, title: String(localized: "Ici, le plus rapide"),
                        symbol: "bolt") { content() }
    }

    private func small(_ stat: OperatorMetricStat) -> some View {
        let carrier = identity(for: stat)
        return tile {
            HStack(spacing: SQSpace.xs2) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(carrier.color)
                    .frame(width: 4, height: 18)
                    .accessibilityHidden(true)
                Text(verbatim: carrier.name)
                    .font(SQType.metricSmall)
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showDetails {
                (Text(verbatim: SQUnits.throughputValue(mbps: Double(stat.value)))
                    .font(SQType.callout(.bold)).foregroundColor(SQColor.label)
                 + Text(verbatim: " " + SQUnits.throughputUnit(mbps: Double(stat.value)) + " · "
                        + SQUnits.distanceCompact(meters: Double(SignalQuestHomeView.nearbyRadiusMeters)))
                    .font(SQType.caption).foregroundColor(SQColor.labelSecondary))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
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

/// « Tester » en pilule papier sur la carte encre : celle du dernier test et celle de l'Accueil sans compte.
struct HomeInkTestButton: View {
    let isOnline: Bool
    let onTest: () -> Void

    var body: some View {
        Button {
            Haptics.medium()
            onTest()
        } label: {
            Label(isOnline ? "Tester" : "Test indisponible", systemImage: "speedometer")
                .font(SQType.title)
                .foregroundStyle(isOnline ? HomeInk.onPaper : GradientButton.inactiveInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 56)
                .padding(.horizontal, SQSpace.md)
                // Hors connexion : le dessin inactif crème, lisible sur l'encre, sans opacité.
                .background(isOnline ? HomeInk.paper : GradientButton.inactiveFill, in: Capsule())
                .overlay {
                    if !isOnline {
                        Capsule().strokeBorder(GradientButton.inactiveLine, lineWidth: 1).allowsHitTesting(false)
                    }
                }
        }
        .buttonStyle(SQPressButtonStyle(scale: 0.97))
        .disabled(!isOnline)
        .accessibilityLabel(isOnline ? Text("Tester mon débit") : Text("Test indisponible"))
        .accessibilityHint("Ouvre le Speedtest")
        // Ancre STABLE des tests UI : le libellé change avec la langue, pas l'identifiant.
        .accessibilityIdentifier("home.action.speedtest")
    }
}
