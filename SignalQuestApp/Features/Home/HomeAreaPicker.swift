import SwiftUI
import CoreLocation

/// La zone consultée est temporaire. Elle ne modifie ni le réseau de l’iPhone, ni le
/// marché des tests, ni les coordonnées d’un signalement.
struct HomeAreaPicker: View {
    @Environment(\.dismiss) private var dismiss
    let choose: (PlaceResult?) -> Void
    @State private var query = ""
    @State private var results: [PlaceResult] = []
    @State private var searching = false
    @State private var submitted: String?
    @State private var searchID = UUID()
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.md) {
                HStack {
                    TextField("Ville ou commune", text: $query)
                        .focused($focused)
                        .submitLabel(.search)
                        .onSubmit { search() }
                        .accessibilityIdentifier("home.area.query")
                    SQIconButton("magnifyingglass", label: "Rechercher", identifier: "home.area.submit") {
                        search()
                    }
                    .disabled(trimmed.isEmpty || searching)
                }
                .padding(.leading, SQSpace.lg)
                .padding(SQSpace.xs)
                .sqSurface(SQColor.fill, in: Capsule())
                Button {
                    choose(nil)
                    dismiss()
                } label: {
                    Label("Autour de moi", systemImage: "location.fill")
                        .font(SQType.callout(.bold))
                        .frame(minHeight: 44)
                }
                .foregroundStyle(SQColor.accentInk)
                .accessibilityIdentifier("home.area.current")
                Text("Pour une ville, les distances partent du lieu choisi. Ta connexion et tes tests restent ceux de ton appareil.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                if searching {
                    ProgressView().frame(maxWidth: .infinity)
                } else if submitted != nil && results.isEmpty {
                    Text("Aucun résultat disponible. Vérifie le nom et ta connexion.")
                        .font(SQType.callout)
                }
                ForEach(results) { place in
                    Button {
                        choose(place)
                        dismiss()
                    } label: {
                        HStack(spacing: SQSpace.md) {
                            SQIconPastille(systemImage: "mappin", size: 38)
                            VStack(alignment: .leading, spacing: SQSpace.xs) {
                                Text(verbatim: place.name).font(SQType.heading)
                                if let subtitle = place.subtitle {
                                    Text(verbatim: subtitle).font(SQType.caption)
                                        .foregroundStyle(SQColor.labelSecondary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(SQSpace.lg)
        }
        .foregroundStyle(SQColor.label)
        .onChangeCompat(of: query) { _, _ in
            results = []
            submitted = nil
            searching = false
        }
        .task(id: searchID) {
            guard let submitted else { return }
            let found = await MapExplorerViewModel.geocodePlaces(submitted, near: nil)
            guard !Task.isCancelled, self.submitted == submitted else { return }
            results = found
            searching = false
        }
        .sqSheetBar("Choisir une ville", closeIdentifier: "home.area.close", background: SQColor.surface)
        .sqSheet()
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func search() {
        guard !trimmed.isEmpty, !searching else { return }
        focused = false
        results = []
        searching = true
        submitted = trimmed
        searchID = UUID()
    }
}

/// Ne demander que les sources requises par la disposition et les repères visibles.
struct HomeAreaRequest: Equatable {
    let outages: Bool
    let planned: Bool
    let canadian: Bool
    let measures: Bool
    let ranking: Bool
    let quality: Bool

    init(layout: HomeLayout, market: String?, plannedAvailable: Bool, manual: Bool) {
        let modules = Set(layout.entries.map(\.module))
        let pins: Set<HomeMapLayer> = modules.contains(.localMap) ? layout.mapLayers : []
        let news = modules.contains(.evolutions) || pins.contains(.news)
        outages = market != nil && (modules.contains(.outages) || pins.contains(.outages))
        planned = news && (market == "FR" || market == "DROM") && plannedAvailable
        canadian = news && market == "CA"
        measures = market != nil && (modules.contains(.nearbyMeasures) || pins.contains(.measures) || modules.contains(.evolutions))
        ranking = market != nil && modules.contains(.operators)
        quality = market != nil && !manual && modules.contains(.network)
    }
}

extension HomeModule {
    var isAreaModule: Bool {
        switch self {
        case .localMap, .outages, .operators, .nearbyMeasures, .evolutions: true
        default: false
        }
    }
}

/// Sur iPad, un grand module occupe les deux colonnes, même au milieu de l’accueil.
struct HomeDashboardRow: Identifiable {
    let first: [HomeModuleEntry]
    let second: [HomeModuleEntry]?
    var id: String { first.first?.id ?? "" }
    var fullWidth: Bool { first.first?.size == .large }
    /// Une rangée seule, suivie d'un grand module, prend les deux colonnes : sinon sa voisine reste vide.
    var spansBothColumns: Bool { second == nil }

    /// `isShort` : fenêtre large et basse (iPhone Duo déplié). Un grand module y partage sa rangée avec le
    /// suivant au lieu de remplir l'écran à lui seul ; deux petites tuiles ont déjà chacune leur colonne
    /// (choix d'Alexandre du 25/12).
    static func columns(_ rows: [[HomeModuleEntry]], isShort: Bool = false) -> [Self] {
        func shares(_ previous: Self, with row: [HomeModuleEntry]) -> Bool {
            guard previous.second == nil else { return false }
            guard isShort else { return !previous.fullWidth && row.first?.size != .large }
            return previous.first.count == 1 && row.count == 1 && (previous.fullWidth || row.first?.size != .large)
        }
        var result: [Self] = []
        for row in rows where !row.isEmpty {
            if let previous = result.last, shares(previous, with: row) {
                result[result.count - 1] = Self(first: previous.first, second: row)
            } else {
                result.append(Self(first: row, second: nil))
            }
        }
        return result
    }
}
