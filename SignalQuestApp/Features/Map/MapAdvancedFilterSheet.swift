import SwiftUI
import MapKit

/// Écran ANFR à ouvrir une fois la feuille Carte fermée.
enum MapANFRDestination {
    case map
    case stats
    /// Comparatif d'opérateurs autour du centre de la carte (équivalent de l'appui long).
    case zoneCompare
}

extension MapFilterSelection {
    /// Réglages fins qui s'écartent du défaut : le chiffre du bouton Filtres.
    /// Pays, opérateur et couches n'en font pas partie : la pastille d'état les montre.
    var activeRefinementCount: Int {
        var count = 0
        if !technologies.isEmpty { count += 1 }
        if !bands.isEmpty { count += 1 }
        if !sharing.isEmpty { count += 1 }
        if speedtestDays != 0 { count += 1 }
        if coverageDays != 0 { count += 1 }
        if !includeObserved { count += 1 }
        if layers.contains(.planned), plannedStatuses != Set(PlannedActivationStatus.allCases) { count += 1 }
        if layers.contains(.antenna) { count += siteFilters.activeCount }
        return count
    }
}

/// Feuille Filtres : seulement les réglages des couches affichées. Pays,
/// opérateur et couches se choisissent dans la feuille Carte.
struct MapAdvancedFilterSheet: View {
    @State private var draft: MapFilterSelection
    @State private var applyError: String?
    private let dromRegion: DromRegion?
    let allMarkets: [MarketRegistryEntry]
    /// Photos et identification ne sont servies qu'au zoom quartier : en dessous, leurs filtres
    /// sont grisés plutôt que de sembler actifs sans rien changer.
    let contributionDataAvailable: Bool
    let onApply: (MapFilterSelection) -> Bool
    @Environment(\.dismiss) private var dismiss

    init(selection: MapFilterSelection, allMarkets: [MarketRegistryEntry],
         dromRegion: DromRegion?, contributionDataAvailable: Bool = true,
         onApply: @escaping (MapFilterSelection) -> Bool) {
        _draft = State(initialValue: selection)
        self.dromRegion = dromRegion
        self.allMarkets = allMarkets
        self.contributionDataAvailable = contributionDataAvailable
        self.onApply = onApply
    }

    private var selectedEntry: MarketRegistryEntry? {
        allMarkets.first { $0.code.caseInsensitiveCompare(draft.market) == .orderedSame
            || $0.marketCode.caseInsensitiveCompare(draft.market) == .orderedSame }
    }
    private var catalogMarket: String { selectedEntry?.marketCode ?? draft.market }
    private var communityAvailable: Bool { selectedEntry?.hasCommunityCells == true }
    private var plannedAvailable: Bool { selectedEntry?.capabilities.previsionnel == true }

    /// Couches qui ont des réglages ici.
    private static let filterableLayers: Set<MapDisplayItem.Kind> = [.antenna, .coverage, .speedtest, .planned, .communitySite]
    private var shownFilterableLayers: [MapDisplayItem.Kind] {
        MapLayersSheet.layerOrder.filter { draft.layers.contains($0) && Self.filterableLayers.contains($0) }
    }
    private var sharingOptions: [MapFilterCatalog.SharingOption] { MapFilterCatalog.sharing(forMarket: catalogMarket) }
    private var showsRadio: Bool { !shownFilterableLayers.isEmpty }
    private var showsSharing: Bool { draft.layers.contains(.antenna) && !sharingOptions.isEmpty }
    private var showsPlanned: Bool { plannedAvailable && draft.layers.contains(.planned) }
    /// Filtres de sites (IOS-037) : sur les antennes officielles, pas dans un pays sans référentiel.
    private var showsSiteFilters: Bool { draft.layers.contains(.antenna) && selectedEntry?.isCommunityOnly != true }
    private var showsObserved: Bool {
        communityAvailable && (draft.layers.contains(.antenna) || draft.layers.contains(.communitySite))
    }

    private var title: String {
        guard shownFilterableLayers.count == 1, let only = shownFilterableLayers.first else {
            return String(localized: "Filtres")
        }
        let layer = MapLayersSheet.layerTitle(only, communityOnly: selectedEntry?.isCommunityOnly == true)
        return String(localized: "Filtres · \(layer)")
    }

    /// Le brouillon tel qu'il sera appliqué : toutes les technologies choisies valent « toutes ».
    private var normalizedDraft: MapFilterSelection {
        var next = draft
        next.technologies = Self.normalizedTechnologies(draft.technologies, all: Set(technologies.map(\.value)))
        return next
    }

    private var subtitle: String {
        let count = normalizedDraft.activeRefinementCount
        return count == 0 ? String(localized: "Aucun filtre actif") : String(localized: "\(count) filtres actifs")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: SQSpace.xl) {
                        Text(subtitle).font(SQType.subhead).foregroundStyle(SQColor.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if !showsRadio {
                            SQNotice(message: "Les couches affichées n’ont pas de filtre. Choisis-les avec le bouton Carte.")
                        }
                        if showsRadio { technologySection }
                        if showsRadio || showsSharing { refineSection }
                        if showsSiteFilters { supportSection }
                        if showsSiteFilters && catalogMarket.uppercased() == "CA" { isedSection }
                        if draft.layers.contains(.speedtest) || draft.layers.contains(.coverage) { periodSection }
                        if showsPlanned { plannedSection }
                        if showsObserved { observedSection }
                    }
                    .padding(.horizontal, SQSpace.lg)
                    .padding(.top, SQSpace.sm)
                    .padding(.bottom, SQSpace.xl)
                }
                .accessibilityIdentifier("map.filters.content")
                footer
            }
            // Le fond court jusqu'au bord bas : sous le bouton, la zone sûre gardait une autre teinte.
            .background { SQPageSurface().ignoresSafeArea(edges: [.bottom, .horizontal]) }
            // En-tête fixe : titre à gauche, « Effacer » puis la croix à droite (maquette v2 du 16/12).
            .sqSheetBar(Text(verbatim: title), closeIdentifier: "map.filters.cancel", background: SQColor.bg) {
                Button { resetDraft() } label: {
                    Text("Effacer").font(SQType.callout(.bold)).foregroundStyle(SQColor.label)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(normalizedDraft.activeRefinementCount == 0)
                .opacity(normalizedDraft.activeRefinementCount == 0 ? 0.4 : 1)
                .accessibilityIdentifier("map.filters.reset")
            }
        }
    }

    // MARK: Sections (listes groupées, maquette v2 validée le 16/12 : pas de pilule, des coches)

    /// La plus récente en tête.
    private var technologies: [MapFilterCatalog.TechOption] {
        MapFilterCatalog.technologies(forMarket: catalogMarket).reversed()
    }

    private var technologySection: some View {
        MapListSection("Technologies", footer: "Aucune cochée : toutes les technologies s’affichent.") {
            ForEach(Array(technologies.enumerated()), id: \.element.value) { index, technology in
                // Même sens que les bandes et le partage : rien de coché vaut « toutes », on coche pour restreindre.
                MapCheckRow(isOn: draft.technologies.contains(technology.value),
                            identifier: "map.filters.technology.\(technology.value)") {
                    draft.technologies = Self.toggled(draft.technologies, technology.value)
                } label: {
                    Circle().fill(SQBrand.techColor(technology.value))
                        .frame(width: 10, height: 10)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    Text(technology.label).font(SQType.callout(.semibold)).foregroundStyle(SQColor.label)
                }
                .mapRowDivider(index > 0)
            }
        }
    }

    private var refineSection: some View {
        MapListSection("Affiner") {
            if showsRadio {
                NavigationLink {
                    MapBandsPage(draft: $draft, catalogMarket: catalogMarket,
                                 marketName: selectedEntry.map(MapMarketNaming.name) ?? catalogMarket)
                } label: {
                    MapValueRow(title: String(localized: "Bandes"), value: bandsSummary, active: !draft.bands.isEmpty)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("map.filters.bands")
            }
            if showsSharing {
                NavigationLink {
                    MapSharingPage(draft: $draft, options: sharingOptions)
                } label: {
                    MapValueRow(title: String(localized: "Partage du support"), value: sharingSummary,
                                active: !draft.sharing.isEmpty)
                }
                .buttonStyle(.plain)
                .mapRowDivider(showsRadio)
                .accessibilityIdentifier("map.filters.sharing")
            }
        }
    }

    /// Comme Android : photos et identification partout, hauteur et mise en service sur les
    /// données ANFR (France, DROM). Le filtrage se fait sur la carte, sans requête.
    @ViewBuilder
    private var supportSection: some View {
        if MapSiteFilters.isANFRMarket(catalogMarket) {
            MapListSection("Supports") {
                choiceRow("Hauteur", selection: $draft.siteFilters.supportHeight, options: heightOptions,
                          identifier: "map.filters.supportHeight")
                NavigationLink {
                    MapChoicePage(title: "Mise en service", selection: commissioningChoice,
                                  options: commissioningOptions, identifier: "map.filters.commissioned") {
                        if draft.siteFilters.commissionedSince != nil {
                            DatePicker("Depuis le", selection: commissionedSince, in: ...Date(), displayedComponents: .date)
                                .font(SQType.callout(.semibold))
                                .foregroundStyle(SQColor.label)
                                .tint(SQColor.label)
                                .padding(.horizontal, SQSpace.md)
                                .frame(minHeight: 50)
                                .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
                                .accessibilityIdentifier("map.filters.commissionedSince")
                        }
                    }
                } label: {
                    MapValueRow(title: String(localized: "Mise en service"), value: commissioningSummary,
                                active: commissioningChoice.wrappedValue != 0)
                }
                .buttonStyle(.plain)
                .mapRowDivider(true)
                .accessibilityIdentifier("map.filters.commissioned")
            }
        }
        // Servis au seul zoom quartier : grisés au-dessus plutôt que de sembler actifs sans effet.
        MapListSection("Au zoom quartier",
                       footer: contributionDataAvailable
                           ? nil : "Photos et identification se lisent à l’échelle du quartier : zoome pour les filtrer.") {
            choiceRow("Identification", selection: $draft.siteFilters.identification,
                      options: [(.all, String(localized: "Tous")), (.notIdentified, String(localized: "Non identifiés")),
                                (.identified, String(localized: "Identifiés"))],
                      identifier: "map.filters.identification")
            choiceRow("Photos", selection: $draft.siteFilters.photos,
                      options: [(.all, String(localized: "Toutes")), (.with, String(localized: "Avec photo")),
                                (.without, String(localized: "Sans photo"))],
                      identifier: "map.filters.photos")
                .mapRowDivider(true)
        }
        .disabled(!contributionDataAvailable)
        .opacity(contributionDataAvailable ? 1 : 0.5)
    }

    /// Canada : tranches des émetteurs ISED, seuils d'Android (puissance en watts, gain en dBi).
    private var isedSection: some View {
        MapListSection("Émetteurs") {
            choiceRow("Puissance d’émission", selection: $draft.siteFilters.caPower,
                      options: bucketOptions("≤ 10 W", "10–40 W", "> 40 W"), identifier: "map.filters.caPower")
            choiceRow("Gain d’antenne", selection: $draft.siteFilters.caGain,
                      options: bucketOptions("≤ 5 dBi", "5–20 dBi", "> 20 dBi"), identifier: "map.filters.caGain")
                .mapRowDivider(true)
            choiceRow("Hauteur de structure", selection: $draft.siteFilters.caHeight,
                      options: bucketOptions("≤ 10 m", "10–40 m", "> 40 m"), identifier: "map.filters.caHeight")
                .mapRowDivider(true)
        }
    }

    private var heightOptions: [(MapSiteFilters.SupportHeight, String)] {
        [(.all, String(localized: "Toutes")), (.under20, "< 20 m"), (.from20To40, "20–40 m"), (.over40, "> 40 m")]
    }

    private func bucketOptions(_ low: String, _ mid: String, _ high: String) -> [(MapSiteFilters.Bucket, String)] {
        [(.all, String(localized: "Tout")), (.low, low), (.mid, mid), (.high, high)]
    }

    /// Une ligne « titre … valeur › » qui ouvre la liste de ses choix.
    private func choiceRow<Value: Hashable>(_ title: String, selection: Binding<Value>,
                                            options: [(Value, String)], identifier: String) -> some View {
        let current = options.first { $0.0 == selection.wrappedValue }
        return NavigationLink {
            MapChoicePage(title: LocalizedStringKey(title), selection: selection, options: options, identifier: identifier)
        } label: {
            MapValueRow(title: title, value: current?.1 ?? "", active: options.first?.0 != selection.wrappedValue)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    private var commissioningOptions: [(Int, String)] {
        [(0, String(localized: "Toutes")), (6, String(localized: "6 mois")), (12, String(localized: "1 an")),
         (-1, String(localized: "Depuis une date"))]
    }

    private var commissioningSummary: String {
        if let since = draft.siteFilters.commissionedSince {
            return String(localized: "Depuis le \(since.formatted(date: .numeric, time: .omitted))")
        }
        return commissioningOptions.first { $0.0 == draft.siteFilters.commissionedWithinMonths }?.1 ?? ""
    }

    /// 0, 6 ou 12 mois ; -1 : un jour choisi au calendrier (un an en arrière d'abord).
    private var commissioningChoice: Binding<Int> {
        Binding(get: { draft.siteFilters.commissionedSince != nil ? -1 : draft.siteFilters.commissionedWithinMonths },
                set: { value in
                    if value == -1 {
                        draft.siteFilters.commissionedWithinMonths = 0
                        if draft.siteFilters.commissionedSince == nil {
                            let today = Calendar.current.startOfDay(for: Date())
                            draft.siteFilters.commissionedSince = Calendar.current.date(byAdding: .year, value: -1, to: today)
                        }
                    } else {
                        draft.siteFilters.commissionedSince = nil
                        draft.siteFilters.commissionedWithinMonths = value
                    }
                })
    }

    private var commissionedSince: Binding<Date> {
        Binding(get: { draft.siteFilters.commissionedSince ?? Date() },
                set: { draft.siteFilters.commissionedSince = Calendar.current.startOfDay(for: $0) })
    }

    private var periodSection: some View {
        MapListSection("Période") {
            if draft.layers.contains(.speedtest) {
                choiceRow("Débits", selection: $draft.speedtestDays, options: periodOptions, identifier: "map.filters.speedtestDays")
            }
            if draft.layers.contains(.coverage) {
                choiceRow("Couverture", selection: $draft.coverageDays, options: periodOptions, identifier: "map.filters.coverageDays")
                    .mapRowDivider(draft.layers.contains(.speedtest))
            }
        }
    }

    private var periodOptions: [(Int, String)] { [0, 7, 30, 90].map { ($0, periodLabel($0)) } }

    private var plannedSection: some View {
        MapListSection("Statut prévisionnel") {
            ForEach(Array(PlannedActivationStatus.allCases.enumerated()), id: \.element) { index, status in
                MapCheckRow(isOn: draft.plannedStatuses.contains(status),
                            identifier: "map.filters.planned.\(status.rawValue)") {
                    toggle(status, in: &draft.plannedStatuses)
                } label: {
                    Image(systemName: MapExplorerView.plannedStatusGlyph(status))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SQColor.labelSecondary)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    Text(LocalizedStringKey(MapExplorerView.plannedStatusLabel(status)))
                        .font(SQType.callout(.semibold)).foregroundStyle(SQColor.label)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .mapRowDivider(index > 0)
            }
        }
    }

    private var observedSection: some View {
        MapListSection("Cellules observées", footer: "Affiche aussi les cellules captées, en plus des sites probables consolidés") {
            MapCheckRow(isOn: draft.includeObserved, identifier: "map.filters.includeObserved") {
                draft.includeObserved.toggle()
            } label: {
                Text("Inclure les cellules non consolidées").font(SQType.callout(.semibold)).foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footer: some View {
        VStack(spacing: SQSpace.sm) {
            if let applyError {
                Text(applyError).font(SQType.caption).foregroundStyle(SQColor.dangerInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            MapPrimaryButton(title: "Afficher les résultats", identifier: "map.filters.done") {
                if onApply(normalizedDraft) { dismiss() }
                else { applyError = String(localized: "Les pays disponibles ont changé. Vérifie ton choix.") }
            }
            .disabled(selectedEntry == nil)
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.top, SQSpace.md)
        .padding(.bottom, SQSpace.sm)
        .background { SQPageSurface().ignoresSafeArea(edges: [.bottom, .horizontal]) }
        .overlay(alignment: .top) { Rectangle().fill(SQColor.separator).frame(height: 1) }
    }

    // MARK: Aides

    private var bandsSummary: String {
        Self.bandsSummary(draft.bands, options: MapFilterCatalog.bands(forMarket: catalogMarket))
            ?? String(localized: "Toutes")
    }

    /// « 700, 3500 MHz » : de la plus basse à la plus haute, l'unité une fois, à la fin, quand
    /// toutes sont des fréquences. Rien de choisi : nil (« Toutes »).
    nonisolated static func bandsSummary(_ chosen: Set<Int>, options: [MapFilterCatalog.BandOption]) -> String? {
        let frequencies = MapBandsPage.sorted(options).filter { chosen.contains($0.band) }.map { MapBandsPage.frequency(of: $0) }
        guard !frequencies.isEmpty else { return nil }
        let joined = frequencies.joined(separator: ", ")
        return frequencies.allSatisfy({ Int($0) != nil }) ? "\(joined) MHz" : joined
    }

    private var sharingSummary: String {
        guard !draft.sharing.isEmpty else { return String(localized: "Tous") }
        return sharingOptions.filter { draft.sharing.contains($0.value) }.map(\.label).joined(separator: ", ")
    }

    private func periodLabel(_ days: Int) -> String {
        switch days {
        case 7: return String(localized: "7 j")
        case 30: return String(localized: "30 j")
        case 90: return String(localized: "90 j")
        default: return String(localized: "Tout")
        }
    }

    /// Cocher ajoute, décocher retire ; l'ensemble vide vaut « toutes ».
    nonisolated static func toggled(_ current: Set<String>, _ value: String) -> Set<String> {
        var next = current
        if next.contains(value) { next.remove(value) } else { next.insert(value) }
        return next
    }

    /// Toutes cochées équivaut à aucune : le filtre ne restreint rien et ne compte pas.
    nonisolated static func normalizedTechnologies(_ chosen: Set<String>, all: Set<String>) -> Set<String> {
        !all.isEmpty && chosen.isSuperset(of: all) ? [] : chosen
    }

    /// Pays, opérateur et couches ne bougent pas : ils ne se règlent pas ici.
    private func resetDraft() {
        applyError = nil
        var next = MapFilterSelection.defaults(market: draft.market, operatorName: draft.operatorName)
        next.layers = draft.layers
        next.photosFriendsOnly = draft.photosFriendsOnly
        // Le rendu des azimuts se règle dans la feuille Carte, pas ici.
        next.azimuthStyle = draft.azimuthStyle
        if let selectedEntry { next = next.normalized(for: selectedEntry, dromRegion: dromRegion) }
        draft = next
    }

    private func toggle<Value: Hashable>(_ value: Value, in set: inout Set<Value>) {
        if set.contains(value) { set.remove(value) } else { set.insert(value) }
    }
}

// MARK: - Sous-pages

/// Bandes, en lignes à cocher, et la règle de croisement. Le retour garde le choix : pas de
/// bouton « Valider » en plus d'« Afficher les résultats » (maquette v2 du 16/12).
struct MapBandsPage: View {
    @Binding var draft: MapFilterSelection
    let catalogMarket: String
    let marketName: String

    private var bands: [MapFilterCatalog.BandOption] { Self.sorted(MapFilterCatalog.bands(forMarket: catalogMarket)) }

    /// Du plus bas au plus haut en fréquence, comme on les cite.
    nonisolated static func sorted(_ bands: [MapFilterCatalog.BandOption]) -> [MapFilterCatalog.BandOption] {
        bands.sorted {
            (Int(frequency(of: $0)) ?? .max, $0.band) < (Int(frequency(of: $1)) ?? .max, $1.band)
        }
    }

    /// « B3 (1800) » → « 1800 » ; un libellé sans fréquence reste entier.
    nonisolated static func frequency(of band: MapFilterCatalog.BandOption) -> String {
        guard let open = band.label.firstIndex(of: "("), let close = band.label.lastIndex(of: ")"), open < close else {
            return band.label
        }
        return String(band.label[band.label.index(after: open)..<close])
    }

    nonisolated static func designation(of band: MapFilterCatalog.BandOption) -> String {
        guard let open = band.label.firstIndex(of: "(") else { return "" }
        return band.label[..<open].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: " · ")
    }

    private var subtitle: String {
        draft.bands.isEmpty ? String(localized: "Toutes les bandes") : String(localized: "\(draft.bands.count) bandes choisies")
    }

    var body: some View {
        MapSheetSubpage(title: "Bandes", subtitle: Text(subtitle), backIdentifier: "map.filters.bands.back") {
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                MapSubpageKicker(title: marketName, clearLabel: "Toutes les bandes",
                                 identifier: "map.filters.bands.clear", showsClear: !draft.bands.isEmpty) {
                    draft.bands.removeAll()
                }
                MapRowsTile {
                    ForEach(Array(bands.enumerated()), id: \.element.band) { index, band in
                        MapCheckRow(isOn: draft.bands.contains(band.band),
                                    identifier: "map.filters.band.\(band.band)") {
                            if draft.bands.contains(band.band) { draft.bands.remove(band.band) }
                            else { draft.bands.insert(band.band) }
                        } label: {
                            let frequency = Self.frequency(of: band)
                            Text(verbatim: Int(frequency) == nil ? frequency : "\(frequency) MHz")
                                .font(SQType.callout(.bold)).monospacedDigit()
                                .foregroundStyle(SQColor.label)
                                .frame(minWidth: 92, alignment: .leading)
                            Text(verbatim: Self.designation(of: band))
                                .font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
                        }
                        .mapRowDivider(index > 0)
                    }
                }
            }
            if !draft.bands.isEmpty {
                MapListSection("Un site doit avoir", footer: LocalizedStringKey(draft.bandMatch.explanation)) {
                    ForEach(Array(BandMatchMode.allCases.enumerated()), id: \.element) { index, mode in
                        MapCheckRow(isOn: draft.bandMatch == mode, identifier: "map.filters.bandMatch.\(mode)") {
                            draft.bandMatch = mode
                        } label: {
                            Text(verbatim: mode.label).font(SQType.callout(.semibold)).foregroundStyle(SQColor.label)
                        }
                        .mapRowDivider(index > 0)
                    }
                }
            }
        }
    }
}

/// Partage d'infrastructure, en lignes à cocher, écrit en clair.
struct MapSharingPage: View {
    @Binding var draft: MapFilterSelection
    let options: [MapFilterCatalog.SharingOption]

    var body: some View {
        MapSheetSubpage(title: "Partage", subtitle: draft.sharing.isEmpty ? Text("Tous les sites") : nil,
                        backIdentifier: "map.filters.sharing.back") {
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                MapSubpageKicker(title: String(localized: "Partage du support"), clearLabel: "Tous les sites",
                                 identifier: "map.filters.sharing.clear", showsClear: !draft.sharing.isEmpty) {
                    draft.sharing.removeAll()
                }
                MapRowsTile {
                    ForEach(Array(options.enumerated()), id: \.element.value) { index, option in
                        MapCheckRow(isOn: draft.sharing.contains(option.value),
                                    identifier: "map.filters.sharing.\(option.value)") {
                            if draft.sharing.contains(option.value) { draft.sharing.remove(option.value) }
                            else { draft.sharing.insert(option.value) }
                        } label: {
                            MapRowIcon(systemName: option.icon)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.label).font(SQType.callout(.semibold)).foregroundStyle(SQColor.label)
                                if let detail = option.detail {
                                    Text(detail).font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
                                }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, SQSpace.xs)
                        }
                        .mapRowDivider(index > 0)
                    }
                }
            }
        }
    }
}

// MARK: - Pièces Halo des feuilles de la carte

/// Bouton rond de 44 pt posé sur une carte : fond de surface et ombre, comme
/// les boutons de l'onglet Carte. Le point signale un réglage modifié.
struct MapFloatingIconButton: View {
    let systemImage: String
    let label: LocalizedStringKey
    let identifier: String
    var tint: Color = SQColor.label
    var showsDot = false
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.light()
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .sqGlassSurface(SQColor.surface, in: Circle(), interactive: true)
                .sqHaloShadowCard()
                .overlay(alignment: .topTrailing) {
                    if showsDot {
                        Circle().fill(SQColor.brandRed)
                            .frame(width: 10, height: 10)
                            .overlay { Circle().strokeBorder(SQColor.surface, lineWidth: 2) }
                            .offset(x: -1, y: 1)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// Titre d'une page carte, en capsule à côté du bouton retour.
struct MapFloatingTitle: View {
    let title: LocalizedStringKey
    let identifier: String

    var body: some View {
        Text(title)
            .font(SQType.heading)
            .foregroundStyle(SQColor.label)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SQSpace.lg)
            .frame(minHeight: 44)
            .sqGlassSurface(SQColor.surface, in: Capsule())
            .sqHaloShadowCard()
            .sqHeader()
            .accessibilityIdentifier(identifier)
    }
}

/// Sélecteur segmenté pleine largeur (piste et pastille pleine). Les grands
/// textes l'empilent plutôt que de tronquer les libellés ; quand les libellés
/// ne tiennent pas sur une ligne, la piste défile au lieu de couper les mots.
struct MapSegmented<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]
    let identifier: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Bords estompés de la piste qui défile.
    @State private var fadingEdges = MapSegmentedEdges()
    /// Dernières mesures de la piste, hors état observé : le défilement envoie un cadre par
    /// image, seul un changement de bords redessine la piste.
    @State private var measures = MapSegmentedMeasures()
    private static var scrollSpace: String { "map.segmented.scroll" }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            track(VStackLayout(spacing: 3), fills: true)
        } else {
            // Cinq onglets en français ne tiennent pas sur un iPhone : « Discussi / on ».
            ViewThatFits(in: .horizontal) {
                track(HStackLayout(spacing: 3), fills: true, singleLine: true)
                ScrollView(.horizontal, showsIndicators: false) {
                    ScrollViewReader { proxy in
                        track(HStackLayout(spacing: 3), fills: false, singleLine: true)
                            .background(GeometryReader { geo in
                                Color.clear
                                    .onAppear { updateEdges(track: geo.frame(in: .named(Self.scrollSpace))) }
                                    .onChangeCompat(of: geo.frame(in: .named(Self.scrollSpace))) { _, frame in
                                        updateEdges(track: frame)
                                    }
                            })
                            // L'onglet choisi reste visible, même ouvert d'office (Discussion d'une notification).
                            .onAppear { proxy.scrollTo(selection, anchor: .center) }
                            .onChangeCompat(of: selection) { _, value in
                                withAnimation(reduceMotion ? nil : SQMotion.snappy) { proxy.scrollTo(value, anchor: .center) }
                            }
                    }
                }
                .coordinateSpace(name: Self.scrollSpace)
                // Largeur visible ; le cadre de la piste vient de la piste elle-même (une préférence
                // ne sort pas du défilement sur iOS 27 : elle restait à zéro).
                .background(GeometryReader { viewport in
                    Color.clear
                        .onAppear { updateEdges(viewportWidth: viewport.size.width) }
                        .onChangeCompat(of: viewport.size.width) { _, width in updateEdges(viewportWidth: width) }
                })
                .clipShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                // Lot 1e : la piste coupée au bord (« Discussion » de la fiche antenne) ne disait pas
                // qu'elle défile. Le bord s'estompe tant qu'il reste des onglets de ce côté.
                .mask {
                    HStack(spacing: 0) {
                        edgeMask(fades: fadingEdges.leading, towards: .leading)
                        Rectangle()
                        edgeMask(fades: fadingEdges.trailing, towards: .trailing)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: fadingEdges)
            }
        }
    }

    private func updateEdges(track: CGRect? = nil, viewportWidth: CGFloat? = nil) {
        if let track { measures.track = track }
        if let viewportWidth { measures.viewportWidth = viewportWidth }
        let edges = MapSegmentedEdges.fading(track: measures.track, viewportWidth: measures.viewportWidth)
        if edges != fadingEdges { fadingEdges = edges }
    }

    /// Bande de masque d'un bord : dégradé vers le transparent s'il s'estompe, plein sinon.
    private func edgeMask(fades: Bool, towards edge: HorizontalEdge) -> some View {
        LinearGradient(colors: [fades ? .clear : .black, .black],
                       startPoint: edge == .leading ? .leading : .trailing,
                       endPoint: edge == .leading ? .trailing : .leading)
            .frame(width: MapSegmentedEdges.fadeWidth)
    }

    private func track<L: Layout>(_ layout: L, fills: Bool, singleLine: Bool = false) -> some View {
        layout {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                segment(option.0, label: option.1, fills: fills, singleLine: singleLine)
            }
        }
        .padding(SQSpace.xs)
        .background(SQColor.segTrack, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
    }

    private func segment(_ value: Value, label: String, fills: Bool, singleLine: Bool) -> some View {
        let isSelected = value == selection
        return Button {
            Haptics.selection()
            withAnimation(reduceMotion ? nil : SQMotion.snappy) { selection = value }
        } label: {
            Text(LocalizedStringKey(label))
                .font(SQType.chip)
                .foregroundStyle(isSelected ? SQColor.label : SQColor.labelSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: singleLine, vertical: false)
                .padding(.horizontal, fills ? SQSpace.sm : SQSpace.md)
                .frame(maxWidth: fills ? .infinity : nil, minHeight: 36)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(SQColor.segThumb)
                            .shadow(color: SQColor.shadowSoft, radius: 2, y: 1)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(value)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("\(identifier).\(String(describing: value))")
    }
}

/// Bords d'une piste segmentée qui défile à estomper : un bord s'estompe seulement s'il reste
/// des onglets de ce côté, pour signaler le défilement sans voiler l'onglet du bout.
struct MapSegmentedEdges: Equatable {
    var leading = false
    var trailing = false

    static let fadeWidth: CGFloat = 28

    /// `track` : cadre de la piste dans le repère du défilement ; `viewportWidth` : largeur visible.
    /// Une marge d'un point absorbe les arrondis de mise en page.
    static func fading(track: CGRect, viewportWidth: CGFloat) -> MapSegmentedEdges {
        guard viewportWidth > 0, track.width > viewportWidth + 1 else { return MapSegmentedEdges() }
        return MapSegmentedEdges(leading: track.minX < -1, trailing: track.maxX > viewportWidth + 1)
    }
}

/// Mesures de la piste qui défile, gardées par `MapSegmented` sans être observées.
private final class MapSegmentedMeasures {
    var track: CGRect = .zero
    var viewportWidth: CGFloat = 0
}

/// Section d'une feuille de la carte, comme Réglages : un titre, une carte de lignes, une note.
struct MapListSection<Content: View>: View {
    let title: LocalizedStringKey
    var footer: LocalizedStringKey?
    @ViewBuilder var content: () -> Content

    init(_ title: LocalizedStringKey, footer: LocalizedStringKey? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text(title).sqKicker().accessibilityAddTraits(.isHeader).padding(.horizontal, SQSpace.xs)
            MapRowsTile(content: content)
            if let footer {
                Text(footer).font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, SQSpace.xs)
            }
        }
    }
}

/// Carte de lignes séparées par un filet : la surface posée sur le fond de la feuille, comme
/// les listes groupées de Réglages (maquette v2 du 16/12).
struct MapRowsTile<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) { content() }
            .padding(.horizontal, SQSpace.md)
            .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
    }
}

/// Petite tuile d'icône en tête de ligne.
struct MapRowIcon: View {
    let systemName: String
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 30

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(SQColor.ink2)
            .frame(width: min(side, 40), height: min(side, 40))
            .background(SQColor.chip, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Ligne « titre … valeur › » qui ouvre une sous-liste. La valeur passe à l'encre quand elle
/// restreint quelque chose, jamais en carmin.
struct MapValueRow<Icon: View>: View {
    let title: String
    let value: String
    var active = false
    var showsChevron = true
    /// Trait de couleur devant la valeur (l'opérateur, comme sur la pastille de la carte).
    var valueAccent: Color?
    @ViewBuilder var icon: () -> Icon

    var body: some View {
        HStack(spacing: SQSpace.sm2) {
            icon()
            Text(LocalizedStringKey(title)).font(SQType.callout(.semibold)).foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: SQSpace.sm)
            if let valueAccent {
                Capsule().fill(valueAccent).frame(width: 3, height: 14).accessibilityHidden(true)
            }
            if !value.isEmpty {
                Text(verbatim: value)
                    .font(SQType.callout(active ? .semibold : .regular))
                    .foregroundStyle(active ? SQColor.label : SQColor.labelSecondary)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)
            }
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SQColor.labelTertiary)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 50)
        .contentShape(Rectangle())
    }
}

extension MapValueRow where Icon == EmptyView {
    init(title: String, value: String, active: Bool = false, showsChevron: Bool = true, valueAccent: Color? = nil) {
        self.init(title: title, value: value, active: active, showsChevron: showsChevron, valueAccent: valueAccent) { EmptyView() }
    }
}

/// Liste d'un seul choix (coche à l'encre). Le retour garde le choix, sans bouton à valider.
struct MapChoicePage<Value: Hashable, Footer: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let options: [(Value, String)]
    let identifier: String
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        MapSheetSubpage(title: title, backIdentifier: "\(identifier).back") {
            MapRowsTile {
                ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                    MapCheckRow(isOn: option.0 == selection, identifier: "\(identifier).\(String(describing: option.0))") {
                        selection = option.0
                    } label: {
                        Text(LocalizedStringKey(option.1)).font(SQType.callout(.semibold)).foregroundStyle(SQColor.label)
                    }
                    .mapRowDivider(index > 0)
                }
            }
            footer()
        }
    }
}

extension MapChoicePage where Footer == EmptyView {
    init(title: LocalizedStringKey, selection: Binding<Value>, options: [(Value, String)], identifier: String) {
        self.init(title: title, selection: selection, options: options, identifier: identifier) { EmptyView() }
    }
}

/// Sous-page d'une feuille de la carte : retour rond, titre, contenu défilant sur le fond de la feuille.
struct MapSheetSubpage<Content: View>: View {
    let title: LocalizedStringKey
    var subtitle: Text?
    let backIdentifier: String
    @ViewBuilder var content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.xl) { content() }
                .padding(.horizontal, SQSpace.lg)
                .padding(.top, SQSpace.md)
                .padding(.bottom, SQSpace.xl)
        }
        .sqSheetSubpageBar(title, subtitle: subtitle, backIdentifier: backIdentifier, background: SQColor.bg) { dismiss() }
        .background { SQPageSurface().ignoresSafeArea(edges: [.bottom, .horizontal]) }
        .toolbar(.hidden, for: .navigationBar)
        .sqKeepsSwipeBack()
    }
}

/// Le seul bouton plein d'une feuille de la carte : un rectangle arrondi à l'encre, pas une capsule.
struct MapPrimaryButton: View {
    let title: LocalizedStringKey
    let identifier: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button {
            Haptics.light()
            action()
        } label: {
            Text(title)
                .font(SQType.button)
                .foregroundStyle(isEnabled ? SQColor.onInk : SQColor.labelSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(isEnabled ? SQColor.label : SQColor.chip,
                            in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityIdentifier(identifier)
    }
}

/// Ligne à cocher : contenu libre, coche à l'encre à droite, 50 pt de haut.
struct MapCheckRow<Label: View>: View {
    let isOn: Bool
    let identifier: String
    let action: () -> Void
    @ViewBuilder var label: () -> Label

    var body: some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            HStack(spacing: SQSpace.sm2) {
                label()
                Spacer(minLength: SQSpace.sm)
                MapCheckmark(isOn: isOn)
            }
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

/// Coche à l'encre, sans case : rien quand ce n'est pas choisi, comme les listes de Réglages
/// (maquette v2 du 16/12 ; l'encre, comme toute sélection des feuilles de la carte depuis le 21/11).
struct MapCheckmark: View {
    let isOn: Bool

    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(SQColor.label)
            .opacity(isOn ? 1 : 0)
            .frame(width: 22)
            .accessibilityHidden(true)
    }
}

/// Étiquette de génération : la couleur de la carte, encre sombre.
struct MapTechTag: View {
    let technology: String
    let label: String
    @Environment(\.networkVocabulary) private var vocabulary
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(vocabulary.label(label))
            .font(SQFont.body(11, .heavy, relativeTo: .caption2))
            // Blanc sur le violet de la 5G et le bleu de la 4G, où l'encre se lisait mal.
            .foregroundStyle(SQBrand.operatorBadgeForeground(for: SQBrand.techColor(technology), colorScheme: colorScheme))
            .padding(.horizontal, 7)
            .frame(minHeight: 22)
            .background(SQBrand.techColor(technology), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            // Pastille décorative (le libellé suit en clair) : plafonnée pour rester dans sa tuile.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

/// Titre de section d'une sous-page de filtres, avec « Tout » pour effacer le choix.
struct MapSubpageKicker: View {
    let title: String
    let clearLabel: LocalizedStringKey
    let identifier: String
    let showsClear: Bool
    let onClear: () -> Void

    var body: some View {
        // « Tout » se pose par-dessus la ligne : son apparition ne décale pas la liste sous le doigt.
        Text(title).sqKicker().accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SQSpace.xs)
            .overlay(alignment: .trailing) {
                if showsClear {
                    Button {
                        Haptics.selection()
                        onClear()
                    } label: {
                        Text("Tout").font(SQType.caption.weight(.semibold)).foregroundStyle(SQColor.ink2)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(clearLabel)
                    .accessibilityIdentifier(identifier)
                }
            }
    }
}

extension View {
    /// Filet entre deux lignes d'une même tuile.
    func mapRowDivider(_ shown: Bool) -> some View {
        overlay(alignment: .top) {
            if shown { Rectangle().fill(SQColor.separator).frame(height: 1).allowsHitTesting(false) }
        }
    }
}
