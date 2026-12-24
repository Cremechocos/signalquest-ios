import SwiftUI
import Charts

// MARK: - Filter Enum

/// Une bande en pastille : la clé servie de la série, et sa génération pour
/// VoiceOver (aucune pour « Tous réseaux » au Canada).
struct ANFRFilterType: Identifiable, Hashable {
    let key: String
    /// Libellé affiché : « 5G 3,5 GHz » devient « 5G 3.5 GHz » en anglais.
    let label: String
    let generation: ANFRGeneration?

    var id: String { key }
    var bands: Set<String> { [key] }

    static let g4 = ANFRFilterType(key: "4g", label: String(localized: "4G"), generation: .g4)
    /// La même 4G, dite « LTE » au Canada (décision du 04/12) : clé ISED inchangée.
    static let lte = ANFRFilterType(key: "4g", label: "LTE", generation: .g4)

    /// La 4G et les trois bandes 5G de la métropole et de l'outre-mer.
    static let france: [ANFRFilterType] = [
        .g4,
        ANFRFilterType(key: "n78", label: String(localized: "5G 3,5 GHz"), generation: .g5),
        ANFRFilterType(key: "n1", label: String(localized: "5G 2,1 GHz"), generation: .g5),
        ANFRFilterType(key: "n28", label: String(localized: "5G 700 MHz"), generation: .g5)
    ]

    /// Clés ISED (contrat §11) : tous réseaux, une génération entière, ou une famille.
    static let canada: [ANFRFilterType] = [
        ANFRFilterType(key: "all", label: String(localized: "Tous réseaux"), generation: nil),
        .lte,
        ANFRFilterType(key: "5g", label: String(localized: "5G"), generation: .g5),
        ANFRFilterType(key: "5g-3500", label: String(localized: "5G 3,5 GHz"), generation: .g5)
    ]
}

// MARK: - ViewModel

@MainActor
final class ANFRStatsViewModel: ObservableObject {
    @Published var stats: ANFRStats? { didSet { trendCache.removeAll() } }
    @Published var isLoading = false
    @Published var errorMessage: String?
    /// Métropole, les cinq départements d'outre-mer, ou le Canada.
    @Published private(set) var market: ANFRStatsMarket
    /// Opérateur sélectionné pour le graphe d'évolution.
    @Published var selectedOperator = ANFRStatsOperator(.orange)
    /// Bascule opérationnel ↔ total (incluant le projeté).
    @Published var showProjected = false
    /// Filtre sélectionné (par défaut 4G).
    @Published var selectedFilter: ANFRFilterType = .g4

    private let service: ANFRServicing
    /// Séries déjà calculées, par opérateur × filtre × métrique. Lire le doigt sur
    /// la courbe redessine l'écran à chaque mouvement : sans cache, chaque rendu
    /// refiltrait, retriait et reparsait des milliers de lignes de la série nationale,
    /// plusieurs fois (courbe, résumé VoiceOver). Vidé quand les statistiques changent.
    private var trendCache: [String: [ANFRTrendPoint]] = [:]
    /// Dernières statistiques de chaque marché : revenir à l'autre est immédiat.
    private var loadedByMarket: [ANFRStatsMarket: ANFRStats] = [:]
    init(service: ANFRServicing, market: ANFRStatsMarket = .fr) {
        self.service = service
        self.market = market
        selectedFilter = market == .ca ? ANFRFilterType.canada[0] : .g4
    }

    /// Les pastilles de bande du marché.
    var filters: [ANFRFilterType] { market == .ca ? ANFRFilterType.canada : ANFRFilterType.france }

    /// Le sélecteur France / Outre-mer, hors données de démo (métropole seule).
    var offersOverseas: Bool {
        #if DEBUG
        if AppEnvironment.usesDemoData { return false }
        #endif
        return SQFeatures.anfrDromStatsEnabled
    }

    /// Les opérateurs du marché : les quatre de la métropole, ou ceux que le
    /// serveur sert en outre-mer, dans l'ordre de la carte.
    var operators: [ANFRStatsOperator] {
        market == .fr ? ANFRStatsOperator.france : (stats?.operators ?? [])
    }

    /// Régions en métropole, départements en outre-mer, provinces au Canada.
    var territories: [ANFRTerritoryMetric] {
        switch market {
        case .fr: return stats?.regions ?? []
        case .drom: return stats?.departments ?? []
        case .ca: return stats?.provinces ?? []
        }
    }

    func select(market: ANFRStatsMarket) async {
        guard market != self.market else { return }
        self.market = market
        errorMessage = nil
        stats = loadedByMarket[market]
        // ISED ne connaît pas les sites en projet ; les bandes changent de clés.
        if market == .ca { showProjected = false }
        // La 4G reste choisie d'un marché à l'autre, sous son nom local (« LTE » au Canada).
        if !filters.contains(selectedFilter), let first = filters.first {
            selectedFilter = filters.first { $0.key == selectedFilter.key } ?? first
        }
        keepSelectedOperator()
        guard stats == nil else { return }
        await load()
    }

    /// Un opérateur absent du nouveau marché cède la place au premier présent.
    private func keepSelectedOperator() {
        let operators = operators
        if !operators.contains(selectedOperator), let first = operators.first {
            selectedOperator = first
        }
    }

    /// Une réponse d'un autre marché que celui demandé est refusée : jamais de
    /// chiffres de la métropole sous le titre « Outre-mer », ni l'inverse.
    private func fetch(_ market: ANFRStatsMarket) async throws -> ANFRStats {
        let loaded = try await service.stats(market: market)
        guard market.accepts(served: loaded.market) else { throw URLError(.cannotParseResponse) }
        loadedByMarket[market] = loaded
        return loaded
    }

    func load() async {
        #if DEBUG
        if AppEnvironment.usesDemoData {
            stats = ANFRDemoData.stats
            errorMessage = nil
            return
        }
        #endif
        guard stats == nil else { return }
        let market = market
        isLoading = true
        errorMessage = nil
        defer { if market == self.market { isLoading = false } }
        do {
            let loaded = try await fetch(market)
            guard market == self.market else { return }
            stats = loaded
            keepSelectedOperator()
        } catch {
            if !error.isCancellation, market == self.market { errorMessage = error.userFacingMessage }
        }
    }

    func refresh() async {
        #if DEBUG
        if AppEnvironment.usesDemoData {
            stats = ANFRDemoData.stats
            return
        }
        #endif
        let market = market
        do {
            let loaded = try await fetch(market)
            guard market == self.market else { return }
            stats = loaded
            keepSelectedOperator()
            errorMessage = nil
        } catch {
            if !error.isCancellation, market == self.market { errorMessage = error.userFacingMessage }
        }
    }

    // MARK: Dérivations (rollups depuis national.latest)

    /// Total national de sites opérateurs (somme par opérateur sur la bande filtrée).
    /// On somme les bandes « porteuses » par opérateur pour un total de sites.
    var totalOperational: Int {
        latestForMetric.reduce(0) { $0 + $1.value }
    }

    var totalDelta: Int {
        guard let stats else { return 0 }
        return stats.latest
            .filter { headlineBands.contains($0.band) }
            .reduce(0) { $0 + (showProjected ? $1.deltaTotal : $1.deltaOperational) }
    }

    /// Bandes retenues pour le total « supports » (4G globale + chaque bande 5G).
    private var headlineBands: Set<String> {
        selectedFilter.bands
    }

    /// Valeur agrégée par opérateur sur les bandes phares.
    private var latestForMetric: [(operator: ANFRStatsOperator, value: Int)] {
        guard let stats else { return [] }
        let operators = operators
        var byOp: [String: Int] = [:]
        for row in stats.latest where headlineBands.contains(row.band) {
            byOp[row.operatorKey, default: 0] += showProjected ? row.total : row.operational
        }
        return operators.compactMap { op in
            byOp[op.key].map { (op, $0) }
        }
    }

    /// Répartition par opérateur (pour barres / pastilles).
    var operatorBreakdown: [(operator: ANFRStatsOperator, value: Int, delta: Int)] {
        guard let stats else { return [] }
        var value: [String: Int] = [:]
        var delta: [String: Int] = [:]
        for row in stats.latest where headlineBands.contains(row.band) {
            value[row.operatorKey, default: 0] += showProjected ? row.total : row.operational
            delta[row.operatorKey, default: 0] += showProjected ? row.deltaTotal : row.deltaOperational
        }
        return operators.compactMap { op in
            value[op.key].map { (op, $0, delta[op.key] ?? 0) }
        }
        // Un opérateur sans site ni variation sur la bande (fréquent en 5G
        // outre-mer) n'apprend rien : pas de ligne « 0 stable ».
        .filter { $0.value > 0 || $0.delta != 0 }
        .sorted { $0.value > $1.value }
    }

    /// Détail par bande (n78 / n1 / n28 / 4G…) pour l'opérateur sélectionné : toutes
    /// ses bandes, la plus fournie d'abord, sans ligne à zéro (comme « Par opérateur »). « Tous
    /// réseaux » (Canada) est un total, pas une bande : le haut de la page le dit déjà.
    var bandBreakdown: [ANFRStatsLatest] {
        guard let stats else { return [] }
        let order = filters.map(\.key)
        return stats.latest
            .filter { $0.operatorKey == selectedOperator.key && $0.band != "all" }
            .filter { ($0.count(projected: showProjected)) > 0 }
            .sorted {
                let (a, b) = ($0.count(projected: showProjected), $1.count(projected: showProjected))
                if a != b { return a > b }
                return (order.firstIndex(of: $0.band) ?? order.count) < (order.firstIndex(of: $1.band) ?? order.count)
            }
    }

    /// Nom d'une bande dans la langue de l'app (celui des pastilles) ; le libellé du serveur sinon.
    func bandName(_ row: ANFRStatsLatest) -> String {
        filters.first { $0.key == row.band }?.label ?? row.bandLabel
    }

    /// Les six premiers territoires de l'opérateur et de la bande choisis, au même
    /// décompte que le reste de l'écran (« Avec projeté » compris).
    var topTerritories: [ANFRTerritoryMetric] {
        territories
            .filter { $0.operatorKey == selectedOperator.key && selectedFilter.bands.contains($0.band) }
            .sorted { $0.count(projected: showProjected) > $1.count(projected: showProjected) }
            .prefix(6)
            .map { $0 }
    }

    /// Série temporelle de l'opérateur sélectionné, sur la bande filtrée.
    var trendSeries: [ANFRTrendPoint] { trendSeries(for: selectedOperator) }

    /// Série d'un opérateur sur la bande filtrée : le plein écran en superpose
    /// plusieurs.
    func trendSeries(for op: ANFRStatsOperator) -> [ANFRTrendPoint] {
        guard let stats else { return [] }
        let cacheKey = "\(op.key)|\(selectedFilter.key)|\(showProjected)"
        if let cached = trendCache[cacheKey] { return cached }
        let band = selectedFilter.key
        let gen = selectedFilter.generation
        let points = stats.series
            .filter { $0.operatorKey == op.key && $0.band == band }
            .sorted { $0.date < $1.date }
            .compactMap { row in
                ANFRDateParser.date(from: row.date).map {
                    ANFRTrendPoint(date: $0, value: showProjected ? row.total : row.operational, generation: gen)
                }
            }
        trendCache[cacheKey] = points
        return points
    }

    /// Variation relative entre le premier et le dernier relevé d'une série.
    static func change(of points: [ANFRTrendPoint]) -> Double? {
        guard let first = points.first?.value, let last = points.last?.value, first > 0, points.count > 1 else { return nil }
        return Double(last - first) / Double(first)
    }

    var latestDateLabel: String {
        guard let raw = stats?.latestDate, let date = ANFRDateParser.date(from: raw) else { return "—" }
        return date.formatted(ANFRDateParser.style().day().month(.wide).year())
    }
}

/// Point de la courbe d'évolution.
struct ANFRTrendPoint: Identifiable {
    let date: Date
    let value: Int
    /// Aucune pour « Tous réseaux » (Canada).
    let generation: ANFRGeneration?
    /// Stable d'un rendu à l'autre : un identifiant tiré à chaque calcul
    /// faisait retracer la courbe à chaque mouvement du doigt.
    var id: Date { date }
}

/// Une courbe du graphique : la série d'un opérateur.
struct ANFRTrendSeries: Identifiable {
    let op: ANFRStatsOperator
    let points: [ANFRTrendPoint]
    var id: String { op.key }
}

// MARK: - View

struct ANFRStatsView: View {
    /// Faux dans « ton espace », où aucun dock ne se pose sous l'écran (relecture du 17/12).
    @Environment(\.sqHasDock) private var hasDock
    @StateObject private var model: ANFRStatsViewModel
    @EnvironmentObject private var services: AppServices
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    /// Pilote l'animation des barres/donuts : passe à 1 après apparition.
    @State private var appeared = false
    /// Relevé lu au doigt sur la courbe de la carte.
    @State private var scrubDate: Date?
    @State private var showFilters = false
    @State private var showShare = false
    @Environment(\.locale) private var locale
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.controlSize) private var controlSize
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let service: ANFRServicing
    /// Vrai quand l'écran a été ouvert depuis la carte ANFR : le lien vers la carte revient en arrière.
    private let cameFromMap: Bool

    /// `market` : le marché imposé (l'annonce ISED ouvre le Canada), sinon celui de « Mon pays ».
    init(service: ANFRServicing, cameFromMap: Bool = false, market: ANFRStatsMarket? = nil) {
        self.service = service
        self.cameFromMap = cameFromMap
        _model = StateObject(wrappedValue: ANFRStatsViewModel(service: service, market: market ?? .initial))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.xl) {
                header
                // Des chiffres sont affichés, mais l'actualisation a échoué : on ne laisse pas
                // croire qu'ils sont à jour.
                if model.stats != nil, model.errorMessage != nil {
                    SQInlineError(message: String(localized: "Actualisation impossible. Dernières données conservées."))
                }
                if let stats = model.stats, !stats.latest.isEmpty {
                    heroCard
                        .sqFadeUp()
                    bandsLink
                        .sqFadeUp()
                    // Le Canada n'a pas de statistiques d'identification (décision du 30/11).
                    if let identification = IdentificationStatsMarket(rawValue: model.market.rawValue) {
                        identificationLink(identification)
                            .sqFadeUp()
                    }
                    // La carte des changements suit la métropole et le Canada.
                    if model.market != .drom {
                        changesMapLink
                            .sqFadeUp()
                    }
                    operatorSection
                        .sqFadeUp()
                    trendSection
                        .sqFadeUp()
                    if !model.bandBreakdown.isEmpty {
                        bandSection
                            .sqFadeUp()
                    }
                    if !model.topTerritories.isEmpty {
                        regionsSection
                            .sqFadeUp()
                    }
                    Group {
                        switch model.market {
                        case .fr: Text("Source : Observatoire ANFR. Les régions suivent l’opérateur choisi dans « Évolution ».")
                        case .drom: Text("Source : Observatoire ANFR. Les départements suivent l’opérateur choisi dans « Évolution ».")
                        case .ca: Text("Source : ISED (Innovation, Sciences et Développement économique Canada), sites autorisés. Les provinces suivent l’opérateur choisi dans « Évolution ».")
                        }
                    }
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, SQSpace.xs)
                    if stats.isPartial {
                        Text("Relevé incomplet : il peut manquer des chiffres.")
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, SQSpace.xs)
                    }
                } else if model.errorMessage != nil {
                    ErrorStateView(title: "Statistiques indisponibles", message: friendlyError) {
                        Task { await model.refresh() }
                    }
                } else if model.stats != nil {
                    // Réponse reçue mais sans relevé : un état vide, pas un chargement sans fin.
                    EmptyStateView(
                        title: "Aucune statistique disponible",
                        message: model.market == .ca
                            ? "Les extraits ISED ne sont pas encore disponibles. Tire l’écran vers le bas pour actualiser."
                            : "Les relevés ANFR ne sont pas encore disponibles. Tire l’écran vers le bas pour actualiser.",
                        systemImage: "chart.bar"
                    )
                } else {
                    loadingState
                        .padding(.top, SQSpace.huge)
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
        .navigationTitle("Statistiques des antennes")
        .signalQuestBackground()
        .sqRefreshable { await model.refresh() }
        .task { await model.load() }
        .sqPresent(isPresented: $showFilters) {
            ANFRStatsFilterSheet(model: model, offersOverseas: model.offersOverseas, onSelectMarket: { market in
                scrubDate = nil
                Task { await model.select(market: market) }
            }, onSelectProjected: setProjected, onSelectFilter: { type in
                withAnimation(reduceMotion ? nil : SQMotion.standard) { model.selectedFilter = type }
            })
                // Pas de détent moyen : iOS 26 y réduit la feuille à 96 % et les
                // puces de 44 pt tombent à 42 (IOS-073, comme « Affiner » du Classement).
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sqPresent(isPresented: $showShare) {
            if let stats = model.stats {
                ANFRStatsShareSheet(stats: stats, market: model.market, initialBandKey: model.selectedFilter.key)
            }
        }
        .onAppear {
            withAnimation(reduceMotion ? nil : SQMotion.slow.delay(0.1)) { appeared = true }
        }
    }

    /// Plein écran tourné en paysage ; la langue et le mode terrain suivent,
    /// l'hôte UIKit ne recevant que l'environnement système.
    private func openFullScreen() {
        ANFRLandscapeHost.present(
            ANFRTrendFullScreen(model: model, onClose: ANFRLandscapeHost.dismissCurrent)
                .environment(\.locale, locale)
                .environment(\.legibilityWeight, legibilityWeight)
                .controlSize(controlSize)
        )
    }

    /// Message serveur parfois technique : l'écran dit quoi faire, sauf hors
    /// ligne, qui a son propre état.
    private var friendlyError: String {
        if model.errorMessage == SQOfflineText.message { return SQOfflineText.message }
        return String(localized: "Impossible de charger les statistiques pour l’instant. Vérifie ta connexion, puis réessaie.")
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            HStack {
                SQIconButton("chevron.left", label: "Retour", identifier: "anfr.stats.back") { dismiss() }
                Spacer(minLength: SQSpace.md)
                // Le web n'a pas d'image pour le Canada.
                if model.stats != nil, model.market != .ca {
                    SQIconButton("square.and.arrow.up", label: "Partager l’image", identifier: "anfr.stats.share") {
                        showShare = true
                    }
                }
                // Après un échec, le choix du territoire reste possible : il n'y a plus que lui pour sortir de l'impasse.
                if model.stats != nil || (model.errorMessage != nil && model.offersOverseas) {
                    SQIconButton("slider.horizontal.3", label: "Filtres", identifier: "anfr.stats.filters") {
                        showFilters = true
                    }
                    .accessibilityValue(Text(verbatim: filtersSummary))
                }
            }
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                Text("Statistiques des antennes")
                    .font(SQFont.display(28, .bold, relativeTo: .largeTitle))
                    .foregroundStyle(SQColor.label)
                    .sqHeader()
                    .accessibilityIdentifier("anfr.stats.title")
                Group {
                    switch model.market {
                    case .fr: Text("Le réseau mobile français, d’après l’Agence nationale des fréquences.")
                    case .drom: Text("Guadeloupe, Martinique, Guyane, La Réunion et Mayotte, d’après l’Agence nationale des fréquences.")
                    case .ca: Text("Le réseau mobile canadien, d’après les licences publiées par ISED.")
                    }
                }
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.stats != nil {
                    Label(model.market == .ca ? "Extrait du \(model.latestDateLabel)" : "Relevé du \(model.latestDateLabel)", systemImage: "clock")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .padding(.top, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Territoire et sites comptés

    /// Résumé du territoire et des sites comptés ; les choix sont dans une feuille.
    private var filtersSummary: String {
        // ISED ne connaît pas les sites en projet (contrat §11).
        let metric = model.market == .ca ? String(localized: "Sites autorisés")
            : model.showProjected ? String(localized: "Avec projeté") : String(localized: "Opérationnel")
        let parts = (model.offersOverseas || model.market == .ca ? [model.market.label] : []) + [model.selectedFilter.label, metric]
        return parts.joined(separator: " · ")
    }

    private func setProjected(_ value: Bool) {
        guard model.showProjected != value else { return }
        withAnimation(reduceMotion ? nil : SQMotion.standard) {
            model.showProjected = value
        }
    }

    // MARK: Hero total

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            HStack(alignment: .firstTextBaseline) {
                Text("Sites opérateurs · \(model.selectedFilter.label)")
                    .sqKicker()
                Spacer(minLength: SQSpace.sm)
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(SQColor.labelSecondary)
                    .accessibilityHidden(true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm) {
                    heroValue
                    deltaTag(model.totalDelta)
                }
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    heroValue
                    deltaTag(model.totalDelta)
                }
            }
            // Somme par opérateur : un pylône partagé compte une fois par opérateur,
            // à la différence du total « Tous » de l'écran Bandes.
            Text(model.market == .ca ? "Sites autorisés, tous opérateurs."
                 : model.showProjected ? "Sites opérationnels et projetés, tous opérateurs."
                 : "Sites opérationnels, tous opérateurs.")
                .font(SQType.callout)
                .foregroundStyle(SQColor.ink2)
                .fixedSize(horizontal: false, vertical: true)
            // Au Canada, un site physique n'a qu'un opérateur (contrat §11).
            if model.market != .ca {
                Text("Un pylône partagé compte une fois par opérateur.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(SQSpace.lg)
        .sqCardBackground()
    }

    private var heroValue: some View {
        Text(model.totalOperational, format: .number.grouping(.automatic))
            .font(SQType.metricLarge)
            .foregroundStyle(SQColor.label)
            .monospacedDigit()
            .contentTransition(.numericText())
            .animation(reduceMotion ? nil : SQMotion.snappy, value: model.totalOperational)
    }

    // MARK: Générations et bandes

    private var bandsLink: some View {
        NavigationLink {
            ANFRBandsView(service: service, market: model.market, operators: model.operators)
        } label: {
            HStack(spacing: SQSpace.md) {
                // Comme les réglages : sans pastille en très grand texte, le titre ne se coupe plus
                // au milieu d’un mot (« Changem / ents », IOS-096).
                if !dynamicTypeSize.isAccessibilitySize { SQIconPastille(systemImage: "square.stack.3d.up.fill", size: 40) }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Générations et bandes")
                        .font(SQType.heading)
                        .foregroundStyle(SQColor.label)
                        .lineLimit(3).minimumScaleFactor(0.6)
                    Text("2G et 3G en extinction, 4G et 5G par fréquence")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(SQColor.labelTertiary)
                    .accessibilityHidden(true)
            }
            .padding(SQSpace.lg)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .sqCardBackground()
        }
        .buttonStyle(SQPressButtonStyle(scale: 0.98))
        .accessibilityIdentifier("anfr.stats.bands")
    }

    /// Les chiffres de la semaine, vus sur la carte : les supports qui ont changé.
    /// Arrivé depuis la carte, on y retourne au lieu d'empiler un second écran.
    /// La part du réseau que la communauté a identifiée (ticket cmx0ags9s5np801nuvpl2wmr0) :
    /// l'onglet Identification de la page web /stats, ouvert sur le même marché.
    private func identificationLink(_ market: IdentificationStatsMarket) -> some View {
        NavigationLink {
            IdentificationStatsView(service: IdentificationStatsService(api: services.api), markets: services.markets,
                                    market: market)
        } label: {
            HStack(spacing: SQSpace.md) {
                if !dynamicTypeSize.isAccessibilitySize { SQIconPastille(systemImage: "checkmark.seal.fill", size: 40) }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Identification par la communauté").font(SQType.heading).foregroundStyle(SQColor.label)
                        // En très grand texte, rétrécir plutôt que couper « Identificatio / n » (IOS-096).
                        .lineLimit(3).minimumScaleFactor(0.6)
                    Text("La part du réseau identifiée, par opérateur, bande et région").font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .foregroundStyle(SQColor.labelTertiary).accessibilityHidden(true)
            }
            .padding(SQSpace.lg)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .sqCardBackground()
        }
        .buttonStyle(SQPressButtonStyle(scale: 0.98))
        .accessibilityIdentifier("anfr.stats.identification")
    }

    @ViewBuilder
    private var changesMapLink: some View {
        if cameFromMap {
            Button { dismiss() } label: { changesMapRow }
                .buttonStyle(SQPressButtonStyle(scale: 0.98))
                .accessibilityIdentifier("anfr.stats.changes")
        } else {
            NavigationLink {
                ANFRMapView(service: service, cameFromStats: true, market: model.market == .ca ? .ca : .fr)
            } label: { changesMapRow }
                .buttonStyle(SQPressButtonStyle(scale: 0.98))
                .accessibilityIdentifier("anfr.stats.changes")
        }
    }

    private var changesMapRow: some View {
        HStack(spacing: SQSpace.md) {
            if !dynamicTypeSize.isAccessibilitySize { SQIconPastille(systemImage: "map.fill", size: 40) }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.market == .ca ? "Changements du mois" : "Changements de la semaine")
                    .font(SQType.heading)
                    .foregroundStyle(SQColor.label)
                    .lineLimit(3).minimumScaleFactor(0.6)
                Text(model.market == .ca ? "Les sites modifiés selon ISED, sur la carte" : "Les supports modifiés par l’ANFR, sur la carte")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(SQColor.labelTertiary)
                .accessibilityHidden(true)
        }
        .padding(SQSpace.lg)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .sqCardBackground()
    }

    /// Variation sur 7 jours (un mois au Canada) dite en mots : « +3 en 7 j », « −3 en 1 mois », « stable ».
    @ViewBuilder
    private func deltaTag(_ delta: Int) -> some View {
        let monthly = model.market.isMonthly
        if delta != 0 {
            let positive = delta > 0
            Text(monthly
                 ? (positive ? "+\(delta) en 1 mois" : "−\(abs(delta)) en 1 mois")
                 : (positive ? "+\(delta) en 7 j" : "−\(abs(delta)) en 7 j"))
                .font(SQFont.body(12.5, .bold))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(positive ? SQColor.successInk : SQColor.dangerInk)
                .padding(.horizontal, SQSpace.sm)
                .padding(.vertical, SQSpace.xs)
                .background(positive ? SQColor.successSoft : SQColor.dangerSoft, in: Capsule(style: .continuous))
                .sqSingleLine()
                // En très grand texte, la pastille peut passer sur plusieurs lignes.
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
                .accessibilityLabel(monthly
                    ? (positive ? "en hausse de \(delta) en un mois" : "en baisse de \(abs(delta)) en un mois")
                    : (positive ? "en hausse de \(delta) cette semaine" : "en baisse de \(abs(delta)) cette semaine"))
        } else {
            // Delta nul MAIS donnée présente (la pastille n'est rendue que pour un
            // opérateur/total ayant des données) → indicateur NEUTRE « stable »,
            // distinct de « aucune donnée » (rien). Corrige le cas Free, dont
            // l'`operational` n'a pas bougé cette semaine et qui paraissait « vide ».
            Text("stable")
                .font(SQFont.body(12.5, .bold))
                .foregroundStyle(SQColor.labelSecondary)
                .padding(.horizontal, SQSpace.sm)
                .padding(.vertical, SQSpace.xs)
                .sqGlassFill(SQColor.chip, in: Capsule(style: .continuous), interactive: false)
                .sqSingleLine()
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
                .accessibilityLabel(monthly ? "stable en un mois" : "stable cette semaine")
        }
    }

    // MARK: Opérateurs

    private var operatorSection: some View {
        let rows = model.operatorBreakdown
        let maxValue = max(rows.map(\.value).max() ?? 1, 1)
        return statsCard("Par opérateur") {
            Text(model.market.isMonthly ? "sur 1 mois" : "sur 7 jours")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
        } content: {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.operator) { index, row in
                    operatorBar(row, fraction: Double(row.value) / Double(maxValue))
                        .padding(.vertical, SQSpace.sm2)
                        .mapRowDivider(index > 0)
                }
            }
        }
    }

    private func operatorBar(_ row: (operator: ANFRStatsOperator, value: Int, delta: Int), fraction: Double) -> some View {
        VStack(spacing: SQSpace.sm) {
            // En très grand texte, nom, nombre et pastille ne tenaient pas sur une ligne :
            // « Bouy / gues », « 33 15 / 4 », et la rangée débordait de l'écran (IOS-096).
            // Le nom sur sa ligne, puis le nombre et la pastille.
            let stacked = dynamicTypeSize.isAccessibilitySize
            let layout = stacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.xs))
                : AnyLayout(HStackLayout(spacing: SQSpace.sm))
            layout {
                HStack(spacing: SQSpace.sm) {
                    Circle().fill(row.operator.color).frame(width: 9, height: 9)
                    Text(row.operator.label)
                        .font(SQType.body(.bold))
                        .foregroundStyle(SQColor.label)
                }
                if !stacked { Spacer() }
                Text(row.value, format: .number.grouping(.automatic))
                    .font(SQType.body(.bold))
                    .monospacedDigit()
                    .foregroundStyle(SQColor.label)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                deltaTag(row.delta)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            bar(fraction: appeared ? fraction : 0, color: row.operator.color, height: 6)
        }
        .animation(reduceMotion ? nil : SQMotion.slow, value: appeared)
        .animation(reduceMotion ? nil : SQMotion.standard, value: fraction)
    }

    private func bar(fraction: Double, color: Color, height: CGFloat) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(SQColor.chip)
                Capsule()
                    .fill(color)
                    .frame(width: proxy.size.width * min(1, max(0, fraction)))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    // MARK: Évolution (line chart)

    private var trendSection: some View {
        let points = model.trendSeries
        let op = model.selectedOperator
        return statsCard("Évolution") {
            SQIconButton(
                "arrow.up.left.and.arrow.down.right",
                label: "Ouvrir le graphique en plein écran",
                identifier: "anfr.stats.fullscreen"
            ) {
                scrubDate = nil
                openFullScreen()
            }
        } content: {
            VStack(alignment: .leading, spacing: SQSpace.md) {
                operatorPicker
                trendReadout(points)
                ANFRTrendChart(
                    series: [ANFRTrendSeries(op: op, points: points)],
                    selection: $scrubDate,
                    animate: appeared && !reduceMotion,
                    drawKey: "\(op.key)-\(model.selectedFilter.key)-\(model.showProjected)",
                    onTap: { openFullScreen() }
                )
                .frame(height: 196)
                // Alternative non visuelle (A11Y-08) : on résume la courbe pour
                // VoiceOver en nommant explicitement la génération.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(trendAccessibilityLabel)
                .accessibilityHint("Ouvre le graphique en plein écran")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { openFullScreen() }
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    HStack(spacing: SQSpace.xs2) {
                        Capsule().fill(op.color).frame(width: 14, height: 3)
                            .accessibilityHidden(true)
                        Text(seriesCaption(for: op))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Glisse le doigt sur la courbe, touche-la pour l’agrandir.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
            }
        }
    }

    /// Valeur actuelle et hausse sur la période ; au doigt, la date et la valeur
    /// du relevé touché.
    @ViewBuilder
    private func trendReadout(_ points: [ANFRTrendPoint]) -> some View {
        let touched = scrubDate.flatMap { date in points.first { $0.date == date } }
        let value = touched?.value ?? points.last?.value
        if let value {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm) {
                    readoutValue(value)
                    readoutCaption
                    Spacer(minLength: SQSpace.xs)
                    readoutTrailing(points, touched: touched)
                }
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm) {
                        readoutValue(value)
                        readoutCaption
                    }
                    readoutTrailing(points, touched: touched)
                }
            }
        }
    }

    private func readoutValue(_ value: Int) -> some View {
        Text(value, format: .number.grouping(.automatic))
            .font(SQFont.display(22, .bold))
            .monospacedDigit()
            .foregroundStyle(SQColor.label)
            .contentTransition(.numericText())
    }

    private var readoutCaption: some View {
        Text("sites \(model.selectedFilter.label) \(model.selectedOperator.label)")
            .font(SQType.subhead)
            .foregroundStyle(SQColor.labelSecondary)
            .sqSingleLine()
    }

    @ViewBuilder
    private func readoutTrailing(_ points: [ANFRTrendPoint], touched: ANFRTrendPoint?) -> some View {
        if let touched {
            Text(ANFRTrendChart.pointLabel(touched.date, monthly: model.market.isMonthly))
                .font(SQType.caption(.semibold))
                .foregroundStyle(SQColor.ink2)
                .sqSingleLine()
        } else if let change = ANFRStatsViewModel.change(of: points) {
            ANFRChangePill(change: change)
        }
    }

    private func seriesCaption(for op: ANFRStatsOperator) -> String {
        let metric = model.market == .ca ? String(localized: "sites autorisés")
            : model.showProjected ? String(localized: "sites opérationnels et projetés")
            : String(localized: "sites opérationnels")
        return "\(op.label) · \(model.selectedFilter.label), \(metric)"
    }

    /// Opérateurs en pastilles, le choisi en encre.
    private var operatorPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: SQSpace.sm) {
                ForEach(model.operators) { op in
                    let selected = model.selectedOperator == op
                    SQChip(
                        label: op.label, isSelected: selected, dot: op.color,
                        selectedFill: SQColor.label, selectedInk: SQColor.onInk
                    ) {
                        scrubDate = nil
                        withAnimation(reduceMotion ? nil : SQMotion.standard) {
                            model.selectedOperator = op
                        }
                    }
                    .sqAnimation(SQMotion.fast, value: selected)
                }
            }
        }
    }

    /// Résumé textuel de la courbe d'évolution pour VoiceOver : nomme la génération
    /// (4G / 5G), l'opérateur et la variation du début à la fin de la période.
    private var trendAccessibilityLabel: String {
        let points = model.trendSeries
        let scope = model.selectedFilter.label
        let opName = model.selectedOperator.label
        guard !points.isEmpty else {
            return String(localized: "Évolution des supports \(opName) en \(scope) : aucune donnée disponible sur la période.")
        }
        let metric = model.market == .ca ? String(localized: "autorisés")
            : model.showProjected ? String(localized: "opérationnels et projetés") : String(localized: "opérationnels")
        let segments = ANFRGeneration.allCases
            .filter { gen in points.contains { $0.generation == gen } }
            .map { gen -> String in
                let series = points.filter { $0.generation == gen }.sorted { $0.date < $1.date }
                let start = (series.first?.value ?? 0).formatted(.number.grouping(.automatic))
                let end = (series.last?.value ?? 0).formatted(.number.grouping(.automatic))
                return String(localized: "\(gen.label) de \(start) à \(end) supports")
            }
            // « Tous réseaux » (Canada) : une seule courbe, sans génération.
            + (points.allSatisfy { $0.generation == nil } ? [
                String(localized: "de \((points.first?.value ?? 0).formatted(.number.grouping(.automatic))) à \((points.last?.value ?? 0).formatted(.number.grouping(.automatic))) supports")
            ] : [])
        return String(localized: "Évolution des supports \(opName) en \(scope), \(metric) : ")
            + segments.joined(separator: " ; ") + String(localized: " sur la période.")
    }

    // MARK: Bandes (opérateur sélectionné)

    /// Bandes en lignes à pointillés, comme les détails du Tester.
    private var bandSection: some View {
        statsCard("Bandes · \(model.selectedOperator.label)") {
            VStack(spacing: SQSpace.xs) {
                ForEach(model.bandBreakdown) { band in
                    SQFactRow(
                        label: model.bandName(band),
                        value: band.count(projected: model.showProjected).formatted(.number.grouping(.automatic))
                    )
                }
            }
        }
    }

    // MARK: Régions (top)

    private var regionsSection: some View {
        let rows = model.topTerritories
        let projected = model.showProjected
        let maxValue = max(rows.map { $0.count(projected: projected) }.max() ?? 1, 1)
        let title: LocalizedStringKey
        switch model.market {
        case .fr: title = "Top régions · \(model.selectedOperator.label) \(model.selectedFilter.label)"
        case .drom: title = "Par département · \(model.selectedOperator.label) \(model.selectedFilter.label)"
        case .ca: title = "Par province · \(model.selectedOperator.label) \(model.selectedFilter.label)"
        }
        return statsCard(title) {
            VStack(spacing: SQSpace.sm2) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, region in
                    HStack(spacing: SQSpace.sm2) {
                        Text("\(index + 1)")
                            .font(SQFont.body(13, .bold))
                            .monospacedDigit()
                            .foregroundStyle(SQColor.labelSecondary)
                            .frame(minWidth: 16)
                        VStack(alignment: .leading, spacing: 5) {
                            // En très grand texte, le nombre passe sous le nom : côte à côte, le nom
                            // se coupait et finissait tronqué (« Nouvell / e-Aqu… », IOS-096).
                            let stacked = dynamicTypeSize.isAccessibilitySize
                            let layout = stacked
                                ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.xs2))
                                : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                            layout {
                                Text(region.displayName(in: model.market))
                                    .font(SQFont.body(14.5, .semibold))
                                    .foregroundStyle(SQColor.label)
                                    .lineLimit(stacked ? nil : 2)
                                    .fixedSize(horizontal: false, vertical: stacked)
                                if !stacked { Spacer(minLength: SQSpace.sm) }
                                Text(region.count(projected: projected), format: .number.grouping(.automatic))
                                    .font(SQType.subhead(.bold))
                                    .monospacedDigit()
                                    .foregroundStyle(SQColor.label)
                            }
                            bar(
                                fraction: appeared ? Double(region.count(projected: projected)) / Double(maxValue) : 0,
                                color: model.selectedOperator.color, height: 5
                            )
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .animation(reduceMotion ? nil : SQMotion.slow, value: appeared)
                }
            }
        }
    }

    // MARK: Helpers

    /// Carte titrée de la page : titre à gauche, accessoire éventuel à droite.
    private func statsCard<Trailing: View, Content: View>(
        _ title: LocalizedStringKey,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            // En très grand texte, le titre et sa mention (« sur 7 jours ») se partageaient la
            // largeur : « opérateu / r », et la carte débordait de l'écran (IOS-096).
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.xs))
                : AnyLayout(HStackLayout(alignment: .center, spacing: SQSpace.sm))
            layout {
                Text(title)
                    .font(SQType.heading)
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .sqHeader()
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: SQSpace.sm) }
                trailing()
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(SQSpace.lg)
        .sqCardBackground()
    }

    private var loadingState: some View {
        VStack(spacing: SQSpace.lg) {
            SQSpinner()
                .tint(SQColor.brandRed)
            Text("Chargement des statistiques…")
                .font(SQType.subhead)
                .foregroundStyle(SQColor.labelSecondary)
        }
        .frame(maxWidth: .infinity)
    }
}

/// « +22 % sur la période », vert en hausse, rouge en baisse.
struct ANFRChangePill: View {
    let change: Double
    var suffix: String? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let positive = change >= 0
        let percent = change.formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always()))
        Label(suffix ?? String(localized: "\(percent) sur la période"), systemImage: positive ? "arrow.up.right" : "arrow.down.right")
            .font(SQType.caption(.bold))
            .foregroundStyle(positive ? SQColor.successInk : SQColor.dangerInk)
            .padding(.horizontal, SQSpace.sm)
            .padding(.vertical, SQSpace.xs)
            .background(positive ? SQColor.successSoft : SQColor.dangerSoft, in: Capsule(style: .continuous))
            .sqSingleLine()
            // En très grand texte, la pastille passe sur plusieurs lignes : figée sur une seule,
            // elle élargissait toute la page au-delà de l'écran (IOS-096).
            .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
    }
}

// MARK: - Trend chart (Swift Charts)

/// Courbe d'évolution : une ou plusieurs séries à la couleur de leur opérateur,
/// lecture au doigt (trait pointillé et points sur chaque courbe).
private struct ANFRTrendChart: View {
    let series: [ANFRTrendSeries]
    /// Période affichée ; toute la série par défaut.
    var domain: ClosedRange<Date>? = nil
    @Binding var selection: Date?
    let animate: Bool
    /// Change quand le jeu de données change (opérateur, bande…) : la courbe se retrace.
    let drawKey: String
    /// Plein écran : axe à l'échelle des valeurs, info-bulle et sélection gardée.
    var isExpanded = false
    /// Un point par mois (Canada) : l'info-bulle dit « Extrait du… ».
    var monthly = false
    var onTap: (() -> Void)? = nil
    @State private var drawn = false
    @State private var lastHapticDate: Date?
    @State private var chartWidth: CGFloat = 0

    /// « Semaine du 3 mars 2025 » : les relevés ANFR sont hebdomadaires ;
    /// « Extrait du 6 octobre 2026 » : ISED publie un extrait par mois, sans date fixe.
    static func pointLabel(_ date: Date, monthly: Bool) -> String {
        let day = date.formatted(ANFRDateParser.style().day().month(.wide).year())
        return monthly ? String(localized: "Extrait du \(day)") : String(localized: "Semaine du \(day)")
    }

    static func nearest(in points: [ANFRTrendPoint], to date: Date) -> ANFRTrendPoint? {
        points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }

    private var allPoints: [ANFRTrendPoint] { series.flatMap(\.points) }

    private var fullDomain: ClosedRange<Date>? {
        guard let first = allPoints.map(\.date).min(), let last = allPoints.map(\.date).max(), first < last else { return nil }
        return first...last
    }

    private var xDomain: ClosedRange<Date>? { domain ?? fullDomain }

    private func visible(_ points: [ANFRTrendPoint]) -> [ANFRTrendPoint] {
        guard let xDomain else { return points }
        return points.filter { xDomain.contains($0.date) }
    }

    /// Relevés tracés : un de plus de chaque côté de la période, pour que la
    /// courbe aille jusqu'aux bords au lieu de s'arrêter au dernier relevé visible.
    private func drawn(_ points: [ANFRTrendPoint]) -> [ANFRTrendPoint] {
        guard let xDomain,
              let first = points.firstIndex(where: { $0.date >= xDomain.lowerBound }),
              let last = points.lastIndex(where: { $0.date <= xDomain.upperBound }) else {
            return xDomain == nil ? points : []
        }
        return Array(points[max(first - 1, 0)...min(last + 1, points.count - 1)])
    }

    /// Courbe prolongée hors de la période : on la coupe au bord du graphique.
    private var clipsPlot: Bool {
        series.contains { drawn($0.points).count != visible($0.points).count }
    }

    /// Marge au-dessus du plus haut point : le dernier libellé de l'axe n'est
    /// plus coupé par le haut du graphique.
    private var yDomain: ClosedRange<Int> {
        let values = series.flatMap { visible($0.points) }.map(\.value)
        let high = max(values.max() ?? 1, 1)
        guard isExpanded, let low = values.min() else { return 0...Int(Double(high) * 1.12) }
        let pad = max(Int(Double(high - low) * 0.12), 1)
        return max(0, low - pad)...(high + pad)
    }

    /// Une seule courbe : on la remplit dessous.
    private var areaSeries: [ANFRTrendSeries] { series.count == 1 && !isExpanded ? series : [] }

    /// Tableaux de 0 ou 1 élément plutôt que des `if` dans `Chart {}` (plantage
    /// connu de Swift Charts avec `symbolSize`).
    private var selectionDates: [Date] { selection.map { [$0] } ?? [] }

    private var selectedPoints: [(op: ANFRStatsOperator, point: ANFRTrendPoint)] {
        guard let selection else { return [] }
        return series.compactMap { s in Self.nearest(in: visible(s.points), to: selection).map { (s.op, $0) } }
    }

    var body: some View {
        chart
            .chartXScale(domain: xDomain ?? Date()...Date().addingTimeInterval(1))
            .chartYScale(domain: yDomain)
            .chartLegend(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine().foregroundStyle(SQColor.separator.opacity(0.5))
                    AxisValueLabel {
                        if let intValue = value.as(Int.self) {
                            Text(intValue.formatted(.number.notation(.compactName)))
                                .font(SQType.micro)
                                .foregroundStyle(SQColor.labelSecondary)
                        }
                    }
                }
            }
            .chartXAxis { xAxis }
            .background {
                GeometryReader { geo in
                    Color.clear
                        .onAppear { chartWidth = geo.size.width }
                        .onChangeCompat(of: geo.size.width) { _, width in chartWidth = width }
                }
            }
            .chartPlotStyle { plot in
                if clipsPlot {
                    plot.background(Color.clear).clipped()
                } else {
                    plot.background(Color.clear)
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    let plot = geo[proxy.plotAreaFrame]
                    let scrub: (CGFloat) -> Void = { x in
                        guard let date: Date = proxy.value(atX: x - plot.origin.x),
                              let point = Self.nearest(in: series.flatMap { visible($0.points) }, to: date)
                        else { return }
                        if lastHapticDate != point.date {
                            lastHapticDate = point.date
                            Haptics.selection()
                        }
                        selection = point.date
                    }
                    ZStack(alignment: .topLeading) {
                        Rectangle()
                            .fill(Color.clear)
                            .contentShape(Rectangle())
                            .onTapGesture { onTap?() }
                            // Plein écran : la valeur lue reste après le doigt.
                            .sqChartScrub(isExpanded ? .fullScreen : .page, holdsFirstBeforeiOS18: true, onScrub: { scrub($0.x) },
                                          onEnded: { if !isExpanded { selection = nil } })
                        if isExpanded, let selection, let x = proxy.position(forX: selection) {
                            tooltip(at: selection)
                                .offset(
                                    x: plot.origin.x + x + 14 + 214 < plot.maxX
                                        ? plot.origin.x + x + 14
                                        : max(plot.origin.x, plot.origin.x + x - 14 - 214),
                                    y: plot.origin.y + 6
                                )
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            // Tracé progressif : on masque puis révèle horizontalement.
            .mask(alignment: .leading) {
                GeometryReader { proxy in
                    Rectangle().frame(width: drawn ? proxy.size.width : 0)
                }
            }
            .onAppear {
                guard animate else { drawn = true; return }
                withAnimation(.easeInOut(duration: 0.9)) { drawn = true }
            }
            .onChangeCompat(of: drawKey) { _, _ in
                // Nouveau jeu de données : re-trace, sauf sous « Réduire les
                // animations » où la courbe reste tracée.
                guard animate else { return }
                drawn = false
                withAnimation(.easeInOut(duration: 0.7)) { drawn = true }
            }
            // Un résumé par série (début et fin) : un élément par point faisait lire
            // plusieurs centaines de lignes au graphique en plein écran.
            .accessibilityRepresentation {
                VStack(alignment: .leading) {
                    Text(accessibilitySummary)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(series) { s in
                        if let line = seriesSummary(s) { Text(line) }
                    }
                }
            }
    }

    private func seriesSummary(_ series: ANFRTrendSeries) -> String? {
        let points = visible(series.points)
        guard let first = points.first, let last = points.last else { return nil }
        let start = first.date.formatted(ANFRDateParser.style().month().year())
        let end = last.date.formatted(ANFRDateParser.style().month().year())
        return String(localized: "\(series.op.label) : \(first.value.formatted()) supports en \(start), \(last.value.formatted()) en \(end)")
    }

    private var chart: some View {
        Chart {
            ForEach(areaSeries) { s in
                ForEach(drawn(s.points)) { point in
                    AreaMark(
                        x: .value("Date", point.date),
                        y: .value("Supports", point.value)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(s.op.color.opacity(0.12))
                }
            }
            ForEach(series) { s in
                ForEach(drawn(s.points)) { point in
                    LineMark(
                        x: .value("Date", point.date),
                        y: .value("Supports", point.value),
                        series: .value("Opérateur", s.op.label)
                    )
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: isExpanded ? 2.6 : 2.4, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(s.op.color)
                }
            }
            ForEach(selectionDates, id: \.self) { date in
                RuleMark(x: .value("Date", date))
                    .foregroundStyle(SQColor.label.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
            }
            ForEach(selectedPoints, id: \.op) { item in
                PointMark(
                    x: .value("Date", item.point.date),
                    y: .value("Supports", item.point.value)
                )
                .symbolSize(70)
                .foregroundStyle(item.op.color)
            }
        }
    }

    private var xAxis: some AxisContent {
        let span = xDomain.map { $0.upperBound.timeIntervalSince($0.lowerBound) } ?? 0
        let months = span / (30.44 * 86_400)
        // Le pas suit la place disponible : un libellé « janv. 25 » tous les
        // 64 pt au plus (5 en portrait, une douzaine en paysage), à l’année
        // quand même un semestre serait trop serré.
        let room = Double(max(Int((chartWidth > 0 ? chartWidth : 320) / 64), 2))
        let stride = [1, 2, 3, 6].first { months / Double($0) <= room }
        return AxisMarks(values: stride.map { .stride(by: .month, count: $0) } ?? .stride(by: .year)) { _ in
            AxisGridLine().foregroundStyle(SQColor.separator.opacity(0.4))
            AxisValueLabel(format: stride == nil ? .dateTime.year() : .dateTime.month(.abbreviated).year(.twoDigits))
                .font(SQType.micro)
                .foregroundStyle(SQColor.labelSecondary)
        }
    }

    /// Info-bulle du plein écran : la semaine et la valeur de chaque courbe affichée.
    private func tooltip(at date: Date) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(Self.pointLabel(date, monthly: monthly))
                .font(SQType.caption(.semibold))
                .foregroundStyle(SQColor.labelSecondary)
            ForEach(selectedPoints.sorted { $0.point.value > $1.point.value }, id: \.op) { item in
                HStack(spacing: SQSpace.xs2) {
                    Circle().fill(item.op.color).frame(width: 8, height: 8)
                    Text(item.op.label)
                        .font(SQType.caption(.semibold))
                        .foregroundStyle(SQColor.ink2)
                    Spacer(minLength: SQSpace.sm)
                    Text(item.point.value, format: .number.grouping(.automatic))
                        .font(SQType.caption(.bold))
                        .monospacedDigit()
                        .foregroundStyle(SQColor.label)
                }
            }
        }
        .padding(SQSpace.sm2)
        .frame(width: 214, alignment: .leading)
        .background(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous)
                .strokeBorder(SQColor.separator, lineWidth: 1)
        }
    }

    private var accessibilitySummary: String {
        let names = series.map(\.op.label).joined(separator: ", ")
        let points = series.flatMap { visible($0.points) }
        guard let first = points.min(by: { $0.date < $1.date }),
              let last = points.max(by: { $0.date < $1.date }) else {
            return String(localized: "Évolution ANFR : aucune donnée")
        }
        return String(localized: "Évolution ANFR \(names), de \(first.date.formatted(ANFRDateParser.style().month().year())) à \(last.date.formatted(ANFRDateParser.style().month().year())).")
    }
}

// MARK: - Plein écran (paysage)

/// Graphique d'évolution en plein écran, téléphone tourné : plusieurs
/// opérateurs superposés, période 1 an / 3 ans / tout, lecture au doigt de
/// chaque relevé et pincement pour zoomer.
private struct ANFRTrendFullScreen: View {
    @ObservedObject var model: ANFRStatsViewModel
    let onClose: () -> Void
    @State private var shown: Set<ANFRStatsOperator>
    @State private var range: TrendRange = .all
    /// Période ajustée au pincement ; `nil` = celle du segment.
    @State private var zoomDomain: ClosedRange<Date>?
    @State private var pinchBase: ClosedRange<Date>?
    @State private var selection: Date?

    private enum TrendRange: Hashable { case oneYear, threeYears, all }

    init(model: ANFRStatsViewModel, onClose: @escaping () -> Void) {
        self.model = model
        self.onClose = onClose
        _shown = State(initialValue: Set(model.operators))
    }

    private var series: [ANFRTrendSeries] {
        model.operators
            .filter { shown.contains($0) }
            .map { ANFRTrendSeries(op: $0, points: model.trendSeries(for: $0)) }
    }

    private var fullDomain: ClosedRange<Date>? {
        let dates = model.operators.flatMap { model.trendSeries(for: $0) }.map(\.date)
        guard let first = dates.min(), let last = dates.max(), first < last else { return nil }
        return first...last
    }

    private var rangeDomain: ClosedRange<Date>? {
        guard let full = fullDomain else { return nil }
        let years: Double
        switch range {
        case .oneYear: years = 1
        case .threeYears: years = 3
        case .all: return full
        }
        let start = max(full.lowerBound, full.upperBound.addingTimeInterval(-years * 365 * 86_400))
        return start...full.upperBound
    }

    private var domain: ClosedRange<Date>? { zoomDomain ?? rangeDomain }

    private var title: String {
        model.market == .ca
            ? String(localized: "Évolution · sites \(model.selectedFilter.label) autorisés")
            : model.showProjected
            ? String(localized: "Évolution · sites \(model.selectedFilter.label), opérationnels et projetés")
            : String(localized: "Évolution · sites \(model.selectedFilter.label) opérationnels")
    }

    /// Hausse de l'opérateur choisi (ou du premier affiché) sur la période visible.
    private var changeSummary: (op: ANFRStatsOperator, change: Double)? {
        let op = shown.contains(model.selectedOperator) ? model.selectedOperator : series.first?.op
        guard let op, let domain else { return nil }
        let points = model.trendSeries(for: op).filter { domain.contains($0.date) }
        return ANFRStatsViewModel.change(of: points).map { (op, $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            header
            operatorToggles
            ANFRTrendChart(
                series: series,
                domain: domain,
                selection: $selection,
                animate: false,
                drawKey: "full",
                isExpanded: true,
                monthly: model.market.isMonthly
            )
            .modifier(ANFRPinchZoom(onChange: zoom(scale:anchor:), onEnd: { pinchBase = nil }))
            .frame(maxHeight: .infinity)
            .accessibilityIdentifier("anfr.stats.fullscreen.chart")
            footer
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.sm)
        .background { SQPageSurface().ignoresSafeArea() }
        .accessibilityAction(.escape) { onClose() }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: SQSpace.sm2) {
                closeButton
                titleStack
                Spacer(minLength: SQSpace.sm)
                rangePicker.frame(width: 260)
            }
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                HStack(spacing: SQSpace.sm2) {
                    closeButton
                    titleStack
                }
                rangePicker
            }
        }
    }

    private var closeButton: some View {
        SQIconButton("xmark", label: "Fermer", identifier: "anfr.stats.fullscreen.close") { onClose() }
    }

    private var titleStack: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(SQType.heading)
                .foregroundStyle(SQColor.label)
                .sqHeader()
                .fixedSize(horizontal: false, vertical: true)
            Text(model.market == .ca ? "ISED · extraits mensuels" : "Observatoire ANFR · relevés hebdomadaires")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
        }
    }

    private var rangePicker: some View {
        MapSegmented(
            selection: Binding(get: { range }, set: { value in
                range = value
                zoomDomain = nil
                selection = nil
            }),
            options: [
                (.oneYear, String(localized: "1 an")),
                (.threeYears, String(localized: "3 ans")),
                (.all, String(localized: "Tout"))
            ],
            identifier: "anfr.stats.fullscreen.range"
        )
    }

    /// Pastilles à bascule : chaque opérateur s'affiche ou se masque, il en
    /// reste toujours un.
    private var operatorToggles: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: SQSpace.sm) {
                    ForEach(model.operators) { op in
                        let on = shown.contains(op)
                        SQChip(
                            label: op.label, isSelected: on, selectedSystemImage: "checkmark", dot: op.color,
                            selectedFill: SQColor.label, selectedInk: SQColor.onInk,
                            spokenValue: on ? "Affiché" : "Masqué"
                        ) {
                            if on {
                                guard shown.count > 1 else { Haptics.error(); return }
                                shown.remove(op)
                            } else {
                                shown.insert(op)
                            }
                        }
                    }
                }
            }
            // Sous les pastilles, sur toute la largeur : dans la rangée qui défile, la phrase était coupée.
            Text("Touche un opérateur pour l’afficher ou le masquer")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: SQSpace.sm) {
                hint.fixedSize()
                Spacer(minLength: SQSpace.sm)
                changePill
            }
            VStack(alignment: .leading, spacing: SQSpace.xs2) {
                hint.fixedSize(horizontal: false, vertical: true)
                changePill
            }
        }
    }

    private var hint: some View {
        Text("Glisse le doigt pour lire chaque relevé · pince pour zoomer sur une période")
            .font(SQType.caption)
            .foregroundStyle(SQColor.labelSecondary)
    }

    @ViewBuilder private var changePill: some View {
        if let summary = changeSummary {
            let percent = summary.change.formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always()))
            ANFRChangePill(change: summary.change, suffix: String(localized: "\(percent) pour \(summary.op.label) sur la période"))
        }
    }

    /// Pincement : resserre ou élargit la période autour des doigts (au centre
    /// avant iOS 17), sans sortir des relevés ni descendre sous deux mois.
    private func zoom(scale: Double, anchor: Double) {
        guard let full = fullDomain, let current = domain else { return }
        let base = pinchBase ?? current
        if pinchBase == nil { pinchBase = base }
        let fullSpan = full.upperBound.timeIntervalSince(full.lowerBound)
        let baseSpan = base.upperBound.timeIntervalSince(base.lowerBound)
        let span = min(max(baseSpan / max(scale, 0.05), 60 * 86_400), fullSpan)
        let a = min(max(anchor, 0), 1)
        let anchorDate = base.lowerBound.addingTimeInterval(baseSpan * a)
        var lower = anchorDate.addingTimeInterval(-span * a)
        if lower < full.lowerBound { lower = full.lowerBound }
        var upper = lower.addingTimeInterval(span)
        if upper > full.upperBound {
            upper = full.upperBound
            lower = upper.addingTimeInterval(-span)
        }
        zoomDomain = lower...upper
    }
}

/// Hôte UIKit du plein écran. L'Info.plist garde l'iPhone en portrait et un
/// `fullScreenCover` SwiftUI s'y tient : seul un contrôleur présenté par UIKit
/// peut déclarer le paysage, le temps de sa présentation.
///
/// Sur un écran déjà plus large que haut (iPhone Duo déplié), rien n'est tourné, ni à l'ouverture
/// ni à la fermeture.
final class ANFRLandscapeHost: UIHostingController<AnyView> {
    private static weak var current: ANFRLandscapeHost?
    /// La fenêtre était en hauteur à l'ouverture : c'est nous qui la tournons, puis la redressons.
    private var turnsScreen = false

    private var isPhone: Bool { traitCollection.userInterfaceIdiom == .phone }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        isPhone ? .allButUpsideDown : .all
    }

    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        turnsScreen ? .landscapeRight : super.preferredInterfaceOrientationForPresentation
    }

    static func present<Content: View>(_ content: Content) {
        guard current == nil,
              let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
              let window = scene.keyWindow ?? scene.windows.first,
              var presenter = window.rootViewController else { return }
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        let host = ANFRLandscapeHost(rootView: AnyView(content.modifier(SQHostedAppearance(presentation: .fullScreen))))
        host.modalPresentationStyle = .fullScreen
        host.turnsScreen = window.traitCollection.userInterfaceIdiom == .phone
            && window.bounds.height > window.bounds.width
        current = host
        SQOrientation.allowLandscape(true)
        presenter.present(host, animated: true)
    }

    static func dismissCurrent() {
        current?.dismiss(animated: true)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard turnsScreen, let window = view.window, let scene = window.windowScene,
              window.bounds.height > window.bounds.width else { return }
        setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { _ in }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { SQOrientation.allowLandscape(false, restoresPortrait: turnsScreen) }
    }
}

/// Geste de pincement : la position des doigts n'est connue qu'à partir d'iOS 17.
struct ANFRPinchZoom: ViewModifier {
    let onChange: (Double, Double) -> Void
    let onEnd: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 17, *) {
            content.simultaneousGesture(
                MagnifyGesture()
                    .onChanged { onChange($0.magnification, $0.startAnchor.x) }
                    .onEnded { _ in onEnd() }
            )
        } else {
            content.simultaneousGesture(
                MagnificationGesture()
                    .onChanged { onChange(Double($0), 0.5) }
                    .onEnded { _ in onEnd() }
            )
        }
    }
}

// MARK: - Date parsing

enum ANFRDateParser {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    static func date(from string: String) -> Date? {
        formatter.date(from: string)
    }

    /// Style de date d'un relevé : un jour calendaire (minuit UTC), dit dans l'UTC.
    /// Dans le fuseau d'un téléphone des Antilles ou de Guyane, le 19 s'afficherait le 18
    /// et le 1ᵉʳ du mois tomberait sur le mois précédent. À enchaîner avec `.day().month()…`.
    static func style(locale: Locale = .autoupdatingCurrent) -> Date.FormatStyle {
        Date.FormatStyle(locale: locale, timeZone: TimeZone(identifier: "UTC") ?? .gmt)
    }
}


// MARK: - Feuille : territoire et sites comptés

/// Les choix qui changent toute la page, hors de la page : territoire et sites
/// comptés. Chaque choix s'applique tout de suite, comme les filtres de la carte.
private struct ANFRStatsFilterSheet: View {
    @ObservedObject var model: ANFRStatsViewModel
    let offersOverseas: Bool
    let onSelectMarket: (ANFRStatsMarket) -> Void
    let onSelectProjected: (Bool) -> Void
    let onSelectFilter: (ANFRFilterType) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.xl) {
                if offersOverseas {
                    section("Territoire") {
                        ForEach(ANFRStatsMarket.allCases) { market in
                            option(
                                title: market.label, detail: detail(of: market), systemImage: symbol(of: market),
                                isSelected: model.market == market, identifier: "anfr.stats.market.\(market.rawValue)"
                            ) {
                                onSelectMarket(market)
                            }
                        }
                    }
                }

                section("Technologie") {
                    FlexibleChips(model.filters) { type in
                        SQChip(
                            label: type.label, isSelected: model.selectedFilter == type,
                            selectedFill: SQColor.label, selectedInk: SQColor.onInk
                        ) {
                            guard model.selectedFilter != type else { return }
                            Haptics.selection()
                            onSelectFilter(type)
                        }
                    }
                }

                section("Sites comptés") {
                    if model.market == .ca {
                        Text("ISED ne publie que les sites autorisés : il n’y a pas de sites en projet au Canada.")
                            .font(SQType.callout)
                            .foregroundStyle(SQColor.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        option(
                            title: String(localized: "Opérationnel"), detail: String(localized: "Les sites en service."),
                            systemImage: "antenna.radiowaves.left.and.right", isSelected: !model.showProjected,
                            identifier: "anfr.stats.metric.operational"
                        ) { onSelectProjected(false) }
                        option(
                            title: String(localized: "Avec projeté"),
                            detail: String(localized: "Ajoute les sites autorisés qui ne sont pas encore en service."),
                            systemImage: "hammer", isSelected: model.showProjected,
                            identifier: "anfr.stats.metric.projected"
                        ) { onSelectProjected(true) }
                    }
                }
            }
            .padding(SQSpace.lg)
            .padding(.bottom, SQSpace.xl)
        }
        .signalQuestBackground()
        // Chaque choix s'applique tout de suite : rien à valider, donc la croix ronde et pas de « Terminé ».
        .sqSheetBar("Filtres", closeIdentifier: "anfr.stats.filters.close")
    }

    private func detail(of market: ANFRStatsMarket) -> String {
        switch market {
        case .fr: return String(localized: "Observatoire ANFR, relevé chaque semaine.")
        case .drom: return String(localized: "Guadeloupe, Martinique, Guyane, La Réunion et Mayotte.")
        case .ca: return String(localized: "Licences ISED, extrait chaque mois.")
        }
    }

    private func symbol(of market: ANFRStatsMarket) -> String {
        switch market {
        case .fr: return "map"
        case .drom: return "sun.horizon"
        case .ca: return "leaf"
        }
    }

    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text(title)
                .font(SQType.heading)
                .foregroundStyle(SQColor.label)
                .sqHeader()
            content()
        }
    }

    /// Une rangée à choix unique : pastille d'icône, titre, précision, coche.
    private func option(
        title: String, detail: String, systemImage: String, isSelected: Bool, identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            guard !isSelected else { return }
            Haptics.selection()
            action()
        } label: {
            HStack(spacing: SQSpace.md) {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isSelected ? SQColor.onAccent : SQColor.accentInk)
                    .frame(width: 40, height: 40)
                    .background(isSelected ? SQColor.brandRed : SQColor.accentSoft, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(SQType.rowTitle)
                        .foregroundStyle(SQColor.label)
                    Text(verbatim: detail)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(isSelected ? SQColor.brandRed : SQColor.labelTertiary)
                    .accessibilityHidden(true)
            }
            .padding(SQSpace.md)
            .frame(minHeight: 64)
            .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier(identifier)
    }
}
