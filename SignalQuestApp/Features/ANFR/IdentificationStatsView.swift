import SwiftUI

// MARK: - Modèle de vue

/// Statistiques d'identification (ticket cmx0ags9s5np801nuvpl2wmr0, contrat r1, servi le 30/11) :
/// la part du réseau que la communauté a identifiée, par opérateur, bande et région. Même contenu
/// que l'onglet Identification de /stats (planche S5a4yzCTPfQHyo1tmsKWwj, validée le 30/11).
@MainActor
final class IdentificationStatsViewModel: ObservableObject {
    @Published private(set) var market: IdentificationStatsMarket
    @Published private(set) var stats: IdentificationStats?
    @Published private(set) var errorMessage: String?
    /// Le registre du marché : les noms et couleurs des opérateurs de l'app (le `label` servi
    /// n'est qu'un repli, contrat r1).
    @Published private(set) var registryEntry: MarketRegistryEntry?
    @Published var tech = "4G"
    @Published var bandOperatorKey: String?

    /// Une réponse par marché, gardée pour revenir sans recharger, comme la page web.
    private var cache: [IdentificationStatsMarket: IdentificationStats] = [:]
    private let service: IdentificationStatsServicing
    private let markets: MarketRegistryServicing?

    init(service: IdentificationStatsServicing, markets: MarketRegistryServicing?, market: IdentificationStatsMarket) {
        self.service = service
        self.markets = markets
        self.market = market
    }

    var operators: [IdentificationStats.Operator] {
        stats.map(IdentificationStatsPresentation.visibleOperators) ?? []
    }

    var techs: [String] {
        stats.map(IdentificationStatsPresentation.techs) ?? []
    }

    var bandOperator: IdentificationStats.Operator? {
        operators.first { $0.key == bandOperatorKey } ?? operators.first
    }

    func load() async {
        guard stats == nil else { return }
        await fetch(force: false)
    }

    /// Hors de la tâche du geste : SwiftUI l'annule pendant « tirer pour actualiser », et la
    /// réponse, même reçue, serait perdue (IOS-090).
    func refresh() async {
        await Task { await self.fetch(force: true) }.value
    }

    func select(_ next: IdentificationStatsMarket) async {
        guard next != market else { return }
        market = next
        errorMessage = nil
        stats = cache[next]
        registryEntry = nil
        normalizeChoices()
        await fetch(force: false)
    }

    private func fetch(force: Bool) async {
        let requested = market
        if !force, let cached = cache[requested] {
            stats = cached
            normalizeChoices()
        } else {
            do {
                let loaded = try await service.stats(market: requested)
                guard requested == market else { return }
                // Une réponse d'un autre marché ne s'affiche jamais sous ce nom.
                guard loaded.market.uppercased() == requested.rawValue else { throw URLError(.cannotParseResponse) }
                cache[requested] = loaded
                stats = loaded
                errorMessage = nil
                normalizeChoices()
            } catch {
                guard !error.isCancellation, requested == market else { return }
                errorMessage = IdentificationStatsError.message(for: error)
            }
        }
        if registryEntry == nil, let markets {
            let entry = await markets.market(forCode: requested.rawValue)
            if requested == market { registryEntry = entry }
        }
    }

    /// Un marché change les technologies et les opérateurs servis : un choix qui n'y est plus
    /// revient au premier.
    private func normalizeChoices() {
        if !techs.contains(tech) { tech = techs.first ?? "4G" }
        if !operators.contains(where: { $0.key == bandOperatorKey }) { bandOperatorKey = operators.first?.key }
    }

    /// Le nom et la couleur que l'app donne à l'opérateur.
    func look(_ op: IdentificationStats.Operator) -> IdentificationOperatorLook {
        IdentificationOperatorLook(op, market: market, registry: registryEntry)
    }
}

/// Nom complet, nom court (là où la place manque) et couleur d'un opérateur.
struct IdentificationOperatorLook {
    let name: String
    let shortName: String
    let color: Color

    init(_ op: IdentificationStats.Operator, market: IdentificationStatsMarket, registry: MarketRegistryEntry?) {
        if let entry = registry?.operatorEntry(forKey: op.key) {
            self.init(name: entry.label, shortName: entry.shortLabel, color: entry.swiftUIColor)
        } else {
            self.init(name: op.label, shortName: op.label, color: SQBrand.operatorColor(op.label))
        }
    }

    private init(name: String, shortName: String, color: Color) {
        self.name = name
        self.shortName = shortName
        self.color = color
    }
}

extension IdentificationStatsMarket {
    /// Le nom du marché dans le sélecteur ; les pays suivent la langue de l'app.
    var title: String {
        switch self {
        case .fr: return String(localized: "France métropolitaine")
        case .drom: return String(localized: "Outre-mer")
        default: return Locale.current.localizedString(forRegionCode: rawValue) ?? rawValue
        }
    }
}

// MARK: - Écran

struct IdentificationStatsView: View {
    /// Faux dans « ton espace », où aucun dock ne se pose sous l'écran (relecture du 17/12).
    @Environment(\.sqHasDock) private var hasDock
    @StateObject private var model: IdentificationStatsViewModel
    @EnvironmentObject private var router: AppRouter
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var layout: IdentificationStatsPresentation.Layout {
        IdentificationStatsPresentation.layout(accessibilitySize: dynamicTypeSize.isAccessibilitySize)
    }

    /// `market` : celui de « Mon pays » quand la route le sert, sinon la métropole.
    init(service: IdentificationStatsServicing, markets: MarketRegistryServicing?, market: IdentificationStatsMarket = .fr) {
        _model = StateObject(wrappedValue: IdentificationStatsViewModel(service: service, markets: markets, market: market))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.xl) {
                header
                if let stats = model.stats {
                    if model.errorMessage != nil {
                        SQInlineError(message: String(localized: "Actualisation impossible. Dernières données conservées."))
                    }
                    content(stats)
                } else if let message = model.errorMessage {
                    ErrorStateView(title: String(localized: "Statistiques indisponibles"), message: message) {
                        Task { await model.refresh() }
                    }
                } else {
                    SQSpinner()
                        .frame(maxWidth: .infinity)
                        .padding(.top, SQSpace.huge)
                        .accessibilityLabel(Text("Chargement des statistiques"))
                }
            }
            .padding(.horizontal, SQSpace.xl)
            .padding(.top, SQSpace.sm)
            .padding(.bottom, SQDock.floatingContentInset(hasDock: hasDock))
            .sqReadableWidth()
        }
        .toolbar(.hidden, for: .navigationBar)
        // Barre masquée : UIKit coupe le balayage retour, rétabli ici.
        .sqKeepsSwipeBack()
        .navigationTitle("Statistiques d’identification")
        .signalQuestBackground()
        .sqRefreshable { await model.refresh() }
        .task { await model.load() }
    }

    // MARK: En-tête

    private var header: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            HStack {
                SQIconButton("chevron.left", label: "Retour", identifier: "identification.stats.back") { dismiss() }
                Spacer(minLength: SQSpace.md)
            }
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                Text("Statistiques d’identification")
                    .font(SQFont.display(28, .bold, relativeTo: .largeTitle))
                    .foregroundStyle(SQColor.label)
                    // En AX5, « d’identification » se coupait en « d’identificatio / n » (IOS-094).
                    .lineLimit(2)
                    .minimumScaleFactor(0.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .sqHeader()
                    .accessibilityIdentifier("identification.stats.title")
                Text("La part du réseau que la communauté a identifiée, opérateur par opérateur.")
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            marketMenu
            if let stats = model.stats {
                Label(metaLine(stats), systemImage: "clock")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// « France métropolitaine ▾ » : les neuf marchés du contrat, dans son ordre.
    private var marketMenu: some View {
        SQMenu("Marché") {
            SQActionSection {
                ForEach(IdentificationStatsMarket.allCases) { market in
                    SQActionCheck(market.title, isOn: model.market == market) { Task { await model.select(market) } }
                }
            }
        } label: {
            HStack(spacing: SQSpace.xs2) {
                Text(verbatim: model.market.title)
                    .font(SQType.body(.bold))
                    .foregroundStyle(SQColor.label)
                    .lineLimit(2)
                    .minimumScaleFactor(0.5)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, SQSpace.md2)
            .frame(minHeight: 44)
            .sqGlassSurface(SQColor.surface, in: Capsule(style: .continuous))
            .sqHaloShadowCard()
        }
        .menuOrder(.fixed)
        .accessibilityLabel(Text("Marché"))
        .accessibilityValue(Text(verbatim: model.market.title))
        .accessibilityIdentifier("identification.stats.market")
    }

    /// « Mis à jour le 30 novembre à 01:51 · référence ANFR du 12 novembre · un support compte une
    /// fois par opérateur ».
    private func metaLine(_ stats: IdentificationStats) -> String {
        var parts: [String] = []
        if let generated = Self.generatedDate(stats.generatedAt) {
            let date = generated.formatted(.dateTime.day().month(.wide).hour().minute().locale(locale))
            parts.append(String(localized: "Mis à jour le \(date)"))
        }
        if let reference = stats.reference {
            if let date = reference.date.flatMap(Self.referenceDate) {
                let day = date.formatted(.dateTime.day().month(.wide).locale(locale))
                parts.append(String(localized: "référence \(reference.label) du \(day)"))
            } else {
                parts.append(String(localized: "référence \(reference.label)"))
            }
        }
        if model.market.countsSupports { parts.append(String(localized: "un support compte une fois par opérateur")) }
        return parts.joined(separator: " · ")
    }

    static func generatedDate(_ raw: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
    }

    /// « 2026-11-12 » : un jour, lu dans le fuseau de l'appareil pour ne pas reculer d'un jour.
    static func referenceDate(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: raw)
    }

    // MARK: Contenu

    @ViewBuilder
    private func content(_ stats: IdentificationStats) -> some View {
        let operators = model.operators
        let techs = model.techs
        if stats.reference == nil {
            Text("Aucun référentiel officiel n’est chargé pour ce marché : on compte les sites identifiés par la communauté, sans pourcentage ni sites « à identifier ».")
                .font(SQType.caption)
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, SQSpace.md)
                .padding(.vertical, SQSpace.sm2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SQColor.chip, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                .accessibilityIdentifier("identification.stats.noReference")
        }
        if IdentificationStatsPresentation.hasIdentification(stats) {
            figures(stats, operators: operators, techs: techs)
            operatorCard(stats, operators: operators, techs: techs)
            if stats.reference != nil, !techs.contains("ALL") {
                nodesCard(stats, operators: operators)
            }
            if let bandOperator = model.bandOperator, IdentificationStatsPresentation.hasBands(operators) {
                bandsCard(stats, operators: operators, operator: bandOperator)
            }
            if !stats.regions.isEmpty {
                regionsCard(stats, operators: operators, techs: techs)
            }
        } else {
            emptyCard(stats)
            // Avec un référentiel, les parcs déclarés restent utiles : les opérateurs, à zéro.
            if stats.reference != nil { operatorCard(stats, operators: operators, techs: techs) }
        }
    }

    // MARK: Chiffres clés

    private struct Figure: Hashable {
        let badge: String
        let value: String
        let detail: String
    }

    /// Deux tuiles par rangée, chacune aussi haute que sa voisine ; une seule aux tailles
    /// d'accessibilité.
    private func figures(_ stats: IdentificationStats, operators: [IdentificationStats.Operator], techs: [String]) -> some View {
        let nodes = IdentificationStatsPresentation.nodeTotals(operators)
        var items = techs.map { tech -> Figure in
            let totals = IdentificationStatsPresentation.totals(stats, operators: operators, tech: tech)
            if stats.reference == nil {
                return Figure(badge: techTitle(tech), value: count(totals.identified), detail: String(localized: "Sites identifiés"))
            }
            return Figure(badge: techTitle(tech), value: percent(totals.percent),
                          detail: String(localized: "\(count(totals.identified)) sur \(count(totals.declared ?? 0))"))
        }
        if stats.reference != nil {
            if techs.contains("ALL") {
                items.append(Figure(badge: "eNB · gNB", value: "\(count(nodes.enb)) · \(count(nodes.gnb))", detail: String(localized: "distincts identifiés")))
            } else {
                items.append(Figure(badge: "eNB", value: count(nodes.enb), detail: String(localized: "eNB distincts identifiés")))
                items.append(Figure(badge: "gNB", value: count(nodes.gnb), detail: String(localized: "gNB distincts identifiés")))
            }
        }
        let perRow = layout.figuresPerRow
        let rows = stride(from: 0, to: items.count, by: perRow).map { Array(items[$0..<min($0 + perRow, items.count)]) }
        return Grid(horizontalSpacing: SQSpace.md, verticalSpacing: SQSpace.md) {
            ForEach(rows, id: \.self) { row in
                GridRow {
                    ForEach(row, id: \.self) { figure($0) }
                    if row.count < perRow { Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]) }
                }
            }
        }
        .accessibilityIdentifier("identification.stats.figures")
    }

    private func figure(_ item: Figure) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.xs2) {
            Text(verbatim: item.badge)
                .font(SQType.caption.weight(.heavy))
                .foregroundStyle(SQColor.chipInk)
                .padding(.horizontal, SQSpace.sm)
                .frame(minHeight: 22)
                .sqGlassFill(SQColor.chip, in: Capsule(), interactive: false)
            Text(verbatim: item.value)
                .font(SQFont.display(26, .bold, relativeTo: .title))
                .foregroundStyle(SQColor.label)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(verbatim: item.detail)
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(SQSpace.lg)
        .sqCardBackground()
        .accessibilityElement(children: .combine)
    }

    // MARK: Par opérateur

    private func operatorCard(_ stats: IdentificationStats, operators: [IdentificationStats.Operator], techs: [String]) -> some View {
        let counts = stats.reference == nil
        let tech = model.tech
        let rows = operators.map { ($0, $0.technology(tech)) }
        let scale = IdentificationStatsPresentation.barScale(rows.map { _, entry in
            counts ? Double(entry?.identified ?? 0) : entry?.percent ?? 0
        })
        let identified = IdentificationStatsPresentation.hasIdentification(stats)
        // Deux clés littérales : un ternaire entre deux chaînes donnait une `String`, jamais
        // traduite (titre resté en français dans l'app anglaise, IOS-097).
        let title: LocalizedStringKey = counts ? "Sites identifiés par opérateur" : "Part identifiée par opérateur"
        return card(title, identifier: "identification.stats.operators") {
            if techs.count > 1 { techPicker(techs, identifier: "identification.stats.operators.tech") }
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.0.key) { index, row in
                    operatorRow(row.0, entry: row.1, counts: counts, scale: scale)
                        .padding(.vertical, SQSpace.sm2)
                        .mapRowDivider(index > 0)
                }
            }
            if identified { scaleAxis(scale, counts: counts) }
            note(operatorFootnote(stats, tech: tech, counts: counts, scale: scale, operators: operators, identified: identified))
        }
    }

    private func operatorRow(_ op: IdentificationStats.Operator, entry: IdentificationStats.Technology?, counts: Bool, scale: Double) -> some View {
        let look = model.look(op)
        let identified = entry?.identified ?? 0
        let value = counts ? count(identified) : percent(entry?.percent)
        let share = String(localized: "\(count(identified)) sur \(count(entry?.declared ?? 0))")
        return VStack(alignment: .leading, spacing: SQSpace.xs2) {
            HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm) {
                Circle().fill(look.color).frame(width: 9, height: 9)
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: look.name)
                    Text(verbatim: look.shortName)
                }
                .font(SQType.body(.bold))
                .foregroundStyle(SQColor.label)
                .lineLimit(1)
                Spacer(minLength: SQSpace.sm)
                Text(verbatim: value)
                    .font(SQType.body(.bold))
                    .monospacedDigit()
                    .foregroundStyle(SQColor.label)
            }
            bar(IdentificationStatsPresentation.barFraction(counts ? Double(identified) : entry?.percent, scale: scale), color: look.color)
            if !counts {
                Text(verbatim: share)
                    .font(SQType.caption)
                    .monospacedDigit()
                    .foregroundStyle(SQColor.labelSecondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: look.name))
        .accessibilityValue(Text(verbatim: counts ? value : "\(value), \(share)"))
    }

    private func operatorFootnote(_ stats: IdentificationStats, tech: String, counts: Bool, scale: Double,
                                  operators: [IdentificationStats.Operator], identified: Bool) -> String {
        if counts {
            let nodes = IdentificationStatsPresentation.nodeTotals(operators)
            return [String(localized: "Échelle des barres : \(scaleLabel(scale, counts: true))."),
                    String(localized: "eNB distincts identifiés : \(count(nodes.enb)) ; gNB : \(count(nodes.gnb)).")]
                .joined(separator: " ")
        }
        let source = stats.reference?.label ?? ""
        var parts: [String] = []
        switch (model.market.countsSupports, tech == "ALL") {
        case (true, false): parts.append(String(localized: "Supports où un membre a identifié l’opérateur, sur les supports que la source \(source) lui attribue en \(tech)."))
        case (true, true): parts.append(String(localized: "Supports où un membre a identifié l’opérateur, sur les supports que la source \(source) lui attribue."))
        case (false, false): parts.append(String(localized: "Sites où un membre a identifié l’opérateur, sur les sites que la source \(source) lui attribue en \(tech)."))
        case (false, true): parts.append(String(localized: "Sites où un membre a identifié l’opérateur, sur les sites que la source \(source) lui attribue."))
        }
        if tech == "ALL" {
            parts.append(String(localized: "La source ne distingue ni la 4G de la 5G, ni les bandes : une seule part par opérateur, sans détail par bande."))
        }
        if identified { parts.append(String(localized: "Échelle des barres : \(scaleLabel(scale, counts: false)).")) }
        return parts.joined(separator: " ")
    }

    // MARK: Nœuds

    private func nodesCard(_ stats: IdentificationStats, operators: [IdentificationStats.Operator]) -> some View {
        let totals = IdentificationStatsPresentation.nodeTotals(operators)
        return card("Nœuds identifiés", identifier: "identification.stats.nodes") {
            if layout.stackedTables {
                stackedNodes(operators, totals: totals)
            } else {
            Grid(alignment: .trailing, horizontalSpacing: SQSpace.md, verticalSpacing: SQSpace.sm2) {
                GridRow {
                    Text("Opérateur")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .gridColumnAlignment(.leading)
                    Text(verbatim: "eNB")
                    Text(verbatim: "gNB")
                    Text("Hors réf.")
                }
                .font(SQType.caption.weight(.bold))
                .foregroundStyle(SQColor.labelSecondary)
                .accessibilityHidden(true)
                ForEach(operators, id: \.key) { op in
                    let look = model.look(op)
                    GridRow {
                        HStack(spacing: SQSpace.xs2) {
                            Circle().fill(look.color).frame(width: 8, height: 8)
                            Text(verbatim: look.shortName).lineLimit(1)
                        }
                        .font(SQType.body(.bold))
                        Text(verbatim: count(op.nodes.enb))
                        Text(verbatim: count(op.nodes.gnb))
                        Text(verbatim: count(op.outsideReference))
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: look.name))
                    .accessibilityValue(Text("eNB : \(count(op.nodes.enb)), gNB : \(count(op.nodes.gnb)), hors référence : \(count(op.outsideReference))"))
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    Text("Total").gridColumnAlignment(.leading)
                    Text(verbatim: count(totals.enb))
                    Text(verbatim: count(totals.gnb))
                    Text(verbatim: count(totals.outside))
                }
                .font(SQType.body(.heavy))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Total"))
                .accessibilityValue(Text("eNB : \(count(totals.enb)), gNB : \(count(totals.gnb)), hors référence : \(count(totals.outside))"))
            }
            .font(SQType.body)
            .monospacedDigit()
            .foregroundStyle(SQColor.label)
            }
            note(String(localized: "Un eNB ou un gNB compte une fois. Hors référence : sites identifiés absents de la source \(stats.reference?.label ?? ""), comptés à part."))
        }
    }

    /// Aux tailles d'accessibilité : l'opérateur sur sa ligne, puis ses nœuds (IOS-094).
    private func stackedNodes(_ operators: [IdentificationStats.Operator],
                              totals: IdentificationStatsPresentation.NodeTotals) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm2) {
            ForEach(operators, id: \.key) { op in
                let look = model.look(op)
                VStack(alignment: .leading, spacing: SQSpace.xs2) {
                    HStack(spacing: SQSpace.xs2) {
                        Circle().fill(look.color).frame(width: 8, height: 8)
                        Text(verbatim: look.name).font(SQType.body(.bold))
                    }
                    Text("eNB : \(count(op.nodes.enb)), gNB : \(count(op.nodes.gnb)), hors référence : \(count(op.outsideReference))")
                }
                .accessibilityElement(children: .combine)
                Divider()
            }
            VStack(alignment: .leading, spacing: SQSpace.xs2) {
                Text("Total").font(SQType.body(.heavy))
                Text("eNB : \(count(totals.enb)), gNB : \(count(totals.gnb)), hors référence : \(count(totals.outside))")
            }
            .accessibilityElement(children: .combine)
        }
        .font(SQType.body)
        .monospacedDigit()
        .foregroundStyle(SQColor.label)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Par bande

    private func bandsCard(_ stats: IdentificationStats, operators: [IdentificationStats.Operator], operator op: IdentificationStats.Operator) -> some View {
        let counts = stats.reference == nil
        let look = model.look(op)
        let techs = op.technologies.filter { $0.tech != "ALL" }
        let scale = IdentificationStatsPresentation.barScale(techs.flatMap { tech in
            counts ? [Double(tech.identified)] + tech.bands.map { Double($0.identified) }
                : [tech.percent ?? 0] + tech.bands.map { $0.percent ?? 0 }
        })
        return card("Par bande", identifier: "identification.stats.bands") {
            if operators.count > 1 {
                MapSegmented(selection: Binding(get: { op.key }, set: { model.bandOperatorKey = $0 }),
                             options: operators.map { ($0.key, model.look($0).shortName) },
                             identifier: "identification.stats.bands.operator")
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(techs, id: \.tech) { tech in
                    bandRow(title: Text("\(techTitle(tech.tech)) · Toutes bandes"), heavy: true, row: (tech.declared, tech.identified, tech.toIdentify, tech.percent),
                            counts: counts, scale: scale, color: look.color)
                        .mapRowDivider(true)
                    ForEach(tech.bands, id: \.system) { band in
                        bandRow(title: Text(verbatim: band.system), heavy: false, row: (band.declared, band.identified, band.toIdentify, band.percent),
                                counts: counts, scale: scale, color: look.color)
                            .mapRowDivider(true)
                    }
                    if tech.identifiedWithoutBand > 0 {
                        note(model.market.countsSupports
                             ? String(localized: "Supports identifiés sans bande en \(tech.tech) : \(count(tech.identifiedWithoutBand)). Ils comptent dans le total, dans aucune bande.")
                             : String(localized: "Sites identifiés sans bande en \(tech.tech) : \(count(tech.identifiedWithoutBand)). Ils comptent dans le total, dans aucune bande."))
                            .padding(.vertical, SQSpace.sm)
                    }
                }
            }
            note(bandsFootnote(op, look: look, counts: counts, scale: scale))
        }
    }

    private func bandRow(title: Text, heavy: Bool, row: (declared: Int?, identified: Int, toIdentify: Int?, percent: Double?),
                         counts: Bool, scale: Double, color: Color) -> some View {
        let value = counts ? count(row.identified) : percent(row.percent)
        let detail = [String(localized: "Identifiés : \(count(row.identified))"),
                      String(localized: "À identifier : \(count(row.toIdentify ?? 0))"),
                      String(localized: "Déclarés : \(count(row.declared ?? 0))")].joined(separator: " · ")
        return VStack(alignment: .leading, spacing: SQSpace.xs2) {
            HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm) {
                title
                    .font(heavy ? SQType.body(.heavy) : SQType.body(.bold))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: SQSpace.sm)
                Text(verbatim: value)
                    .font(SQType.body(.bold))
                    .monospacedDigit()
                    .foregroundStyle(SQColor.label)
            }
            bar(IdentificationStatsPresentation.barFraction(counts ? Double(row.identified) : row.percent, scale: scale), color: color)
            if !counts {
                Text(verbatim: detail)
                    .font(SQType.caption)
                    .monospacedDigit()
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, SQSpace.sm2)
        .accessibilityElement(children: .combine)
    }

    private func bandsFootnote(_ op: IdentificationStats.Operator, look: IdentificationOperatorLook, counts: Bool, scale: Double) -> String {
        var parts: [String] = []
        if op.outsideReference > 0 {
            parts.append(String(localized: "Sites identifiés hors référence pour \(look.name) : \(count(op.outsideReference))."))
        }
        parts.append(model.market.countsSupports
                     ? String(localized: "Un support compte dans chaque bande où il est identifié.")
                     : String(localized: "Un site compte dans chaque bande où il est identifié."))
        parts.append(String(localized: "Échelle des barres : \(scaleLabel(scale, counts: counts))."))
        return parts.joined(separator: " ")
    }

    // MARK: Par région

    private func regionsCard(_ stats: IdentificationStats, operators: [IdentificationStats.Operator], techs: [String]) -> some View {
        let tech = model.tech
        let rows = IdentificationStatsPresentation.regionRows(stats, operators: operators, tech: tech, locale: locale)
        return card("Par région", identifier: "identification.stats.regions") {
            if techs.count > 1 { techPicker(techs, identifier: "identification.stats.regions.tech") }
            if layout.stackedTables {
                stackedRegions(operators, rows: rows, tech: tech)
            } else {
            ScrollView(.horizontal, showsIndicators: true) {
                Grid(alignment: .trailing, horizontalSpacing: SQSpace.lg, verticalSpacing: SQSpace.sm2) {
                    GridRow {
                        Text("Région").gridColumnAlignment(.leading)
                        ForEach(operators, id: \.key) { op in
                            Text(verbatim: model.look(op).shortName).lineLimit(1)
                        }
                    }
                    .font(SQType.caption.weight(.bold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .accessibilityHidden(true)
                    GridRow {
                        Text(verbatim: model.market.title)
                            .frame(width: 130, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(operators, id: \.key) { op in
                            Text(verbatim: regionCell(op.technology(tech).map {
                                IdentificationStatsPresentation.RegionCell(identified: $0.identified, declared: $0.declared, percent: $0.percent)
                            }))
                        }
                    }
                    .font(SQType.body(.heavy))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: model.market.title))
                    .accessibilityValue(Text(verbatim: regionSpoken(operators: operators, cells: operators.map { op in
                        op.technology(tech).map { IdentificationStatsPresentation.RegionCell(identified: $0.identified, declared: $0.declared, percent: $0.percent) }
                    })))
                    ForEach(rows) { row in
                        GridRow {
                            Text(verbatim: row.label)
                                .frame(width: 130, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                            ForEach(Array(row.cells.enumerated()), id: \.offset) { _, cell in
                                Text(verbatim: regionCell(cell))
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: row.label))
                        .accessibilityValue(Text(verbatim: regionSpoken(operators: operators, cells: row.cells)))
                    }
                }
                .font(SQType.body)
                .monospacedDigit()
                .foregroundStyle(SQColor.label)
                .padding(.bottom, SQSpace.sm)
            }
            }
            note([layout.stackedTables ? nil : String(localized: "Le tableau défile de côté."),
                  model.market.countsSupports
                    ? (tech == "ALL" ? String(localized: "Part des supports identifiés dans la région, pour chaque opérateur.")
                       : String(localized: "Part des supports identifiés en \(tech) dans la région, pour chaque opérateur."))
                    : (tech == "ALL" ? String(localized: "Part des sites identifiés dans la région, pour chaque opérateur.")
                       : String(localized: "Part des sites identifiés en \(tech) dans la région, pour chaque opérateur."))]
                .compactMap { $0 }
                .joined(separator: " "))
        }
    }

    /// Aux tailles d'accessibilité : la région sur sa ligne, puis un opérateur par ligne (IOS-094).
    private func stackedRegions(_ operators: [IdentificationStats.Operator],
                                rows: [IdentificationStatsPresentation.RegionRow], tech: String) -> some View {
        let total = operators.map { op in
            op.technology(tech).map { IdentificationStatsPresentation.RegionCell(identified: $0.identified, declared: $0.declared, percent: $0.percent) }
        }
        let all = [(label: model.market.title, cells: total, heavy: true)] + rows.map { (label: $0.label, cells: $0.cells, heavy: false) }
        return VStack(alignment: .leading, spacing: SQSpace.sm2) {
            ForEach(Array(all.enumerated()), id: \.offset) { _, row in
                VStack(alignment: .leading, spacing: SQSpace.xs2) {
                    Text(verbatim: row.label).font(row.heavy ? SQType.body(.heavy) : SQType.body(.bold))
                    ForEach(Array(zip(operators, row.cells).enumerated()), id: \.offset) { _, pair in
                        HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm) {
                            Text(verbatim: model.look(pair.0).shortName)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                            Spacer(minLength: SQSpace.sm)
                            Text(verbatim: regionCell(pair.1))
                                .fixedSize()
                        }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: row.label))
                .accessibilityValue(Text(verbatim: regionSpoken(operators: operators, cells: row.cells)))
                Divider()
            }
        }
        .font(SQType.body)
        .monospacedDigit()
        .foregroundStyle(SQColor.label)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// « 3,9 % », le nombre de sites sans référentiel, « — » sans support déclaré.
    private func regionCell(_ cell: IdentificationStatsPresentation.RegionCell?) -> String {
        guard let cell else { return "—" }
        guard let value = cell.percent else { return count(cell.identified) }
        return percent(value)
    }

    private func regionSpoken(operators: [IdentificationStats.Operator], cells: [IdentificationStatsPresentation.RegionCell?]) -> String {
        zip(operators, cells).map { op, cell in "\(model.look(op).name) \(regionCell(cell))" }.joined(separator: ", ")
    }

    // MARK: Vide

    private func emptyCard(_ stats: IdentificationStats) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text("Aucun site identifié pour l’instant")
                .font(SQType.heading)
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
                .sqHeader()
            Text(stats.reference == nil
                 ? "Les comptes apparaîtront dès qu’un membre aura rattaché un opérateur à un site depuis la carte."
                 : "Les parts apparaîtront dès qu’un membre aura rattaché un opérateur à un site depuis la carte.")
                .font(SQType.callout)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                router.selectedTab = .map
                dismiss()
            } label: {
                Text("Ouvrir la carte")
                    .font(SQType.body(.bold))
                    .foregroundStyle(SQColor.accentInk)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("identification.stats.openMap")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(SQSpace.lg)
        .sqCardBackground()
        .accessibilityIdentifier("identification.stats.empty")
    }

    // MARK: Pièces communes

    private func card<Content: View>(_ title: LocalizedStringKey, identifier: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            Text(title)
                .font(SQType.heading)
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
                .sqHeader()
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(SQSpace.lg)
        .sqCardBackground()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }

    private func techPicker(_ techs: [String], identifier: String) -> some View {
        MapSegmented(selection: $model.tech, options: techs.map { ($0, techTitle($0)) }, identifier: identifier)
    }

    private func bar(_ fraction: Double, color: Color) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(SQColor.chip)
                Capsule().fill(color).frame(width: proxy.size.width * min(1, max(0, fraction)))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }

    /// « 0 %   2,5 %   5 % » sous les barres.
    private func scaleAxis(_ scale: Double, counts: Bool) -> some View {
        HStack {
            Text(verbatim: scaleLabel(0, counts: counts))
            Spacer()
            Text(verbatim: scaleLabel(scale / 2, counts: counts))
            Spacer()
            Text(verbatim: scaleLabel(scale, counts: counts))
        }
        .font(SQType.caption)
        .monospacedDigit()
        .foregroundStyle(SQColor.labelSecondary)
        .accessibilityHidden(true)
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(SQType.caption)
            .foregroundStyle(SQColor.labelSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func techTitle(_ tech: String) -> String {
        tech == "ALL" ? String(localized: "Tous réseaux") : tech
    }

    private func count(_ value: Int) -> String {
        value.formatted(.number.locale(locale))
    }

    /// « 3,9 % » ; « 3.9% » en anglais ; « — » sans part.
    private func percent(_ value: Double?) -> String {
        guard let value else { return "—" }
        return (value / 100).formatted(.percent.precision(.fractionLength(1)).locale(locale))
    }

    private func scaleLabel(_ value: Double, counts: Bool) -> String {
        counts ? Int(value.rounded()).formatted(.number.locale(locale))
            : (value / 100).formatted(.percent.precision(.fractionLength(0...2)).locale(locale))
    }
}
