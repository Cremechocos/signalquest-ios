import SwiftUI
import CoreLocation
import MapKit

/// La zone consultée est temporaire. Elle ne modifie ni le réseau de l’iPhone, ni le
/// marché des tests, ni les coordonnées d’un signalement.
struct HomeAreaPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    let choose: (PlaceResult?) -> Void
    @AppStorage(HomeAreaRadius.key) private var storedRadius = HomeAreaRadius.fallback
    @StateObject private var search = HomeCitySearch()
    @State private var query = ""
    /// Ville touchée, le temps de lire ses coordonnées.
    @State private var opening: HomeCitySearch.City.ID?
    @State private var openingFailed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.md) {
                SQSearchField(text: $query, placeholder: "Ville ou commune", onSubmit: { search.update(trimmed) })
                    .accessibilityIdentifier("home.area.query")
                // Pendant la frappe, toute la place va aux villes : le clavier en prend déjà la moitié.
                if trimmed.isEmpty { options } else { found }
            }
            .padding(SQSpace.lg)
        }
        .foregroundStyle(SQColor.label)
        .onChangeCompat(of: trimmed) { _, typed in
            openingFailed = false
            search.update(typed)
        }
        .sqSheetBar("Choisir une ville", closeIdentifier: "home.area.close", background: SQColor.surface)
        .sqSheet()
    }

    @ViewBuilder private var options: some View {
        radius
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
    }

    /// Le rayon s'applique tout de suite, sans choisir de nouveau la ville.
    private var radius: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            Text("Rayon")
                .font(SQType.caption(.semibold))
                .foregroundStyle(SQColor.labelSecondary)
            // Deux par ligne en très grand texte : « 12.4 mi » ne tenait plus à quatre.
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: typeSize.isAccessibilitySize ? 2 : 4),
                      spacing: 3) {
                ForEach(HomeAreaRadius.choices, id: \.self) { kilometers in
                    radiusButton(kilometers)
                }
            }
            .padding(SQSpace.xs)
            .background(SQColor.segTrack, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.area.radius")
    }

    private func radiusButton(_ kilometers: Int) -> some View {
        let isSelected = HomeAreaRadius.valid(storedRadius) == kilometers
        return Button {
            guard !isSelected else { return }
            Haptics.selection()
            storedRadius = kilometers
        } label: {
            Text(verbatim: SQUnits.radius(kilometers: kilometers))
                .font(SQType.chip)
                .foregroundStyle(isSelected ? SQColor.label : SQColor.labelSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(SQColor.segThumb)
                            .shadow(color: SQColor.shadowSoft, radius: 2, y: 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("home.area.radius.\(kilometers)")
    }

    @ViewBuilder private var found: some View {
        if openingFailed || (search.cities.isEmpty && search.phase == .empty) {
            Text("Aucun résultat disponible. Vérifie le nom et ta connexion.")
                .font(SQType.callout)
        } else if search.cities.isEmpty && search.phase == .searching {
            ProgressView().frame(maxWidth: .infinity, minHeight: 44)
        }
        ForEach(search.cities) { city in
            Button { open(city) } label: {
                HStack(spacing: SQSpace.md) {
                    SQIconPastille(systemImage: "mappin", size: 38)
                    VStack(alignment: .leading, spacing: SQSpace.xs) {
                        Text(verbatim: city.name).font(SQType.heading)
                        if !city.detail.isEmpty {
                            Text(verbatim: city.detail).font(SQType.caption)
                                .foregroundStyle(SQColor.labelSecondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if opening == city.id { ProgressView() }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(opening != nil)
        }
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func open(_ city: HomeCitySearch.City) {
        opening = city.id
        openingFailed = false
        Task {
            let place = await search.place(for: city)
            opening = nil
            guard let place else {
                openingFailed = true
                return
            }
            choose(place)
            dismiss()
        }
    }
}

/// Villes proposées pendant la frappe (« greno » → Grenoble). `MKLocalSearch` ne connaît que les noms
/// entiers ; le complément d'Apple répond à chaque lettre et règle lui-même le rythme des demandes.
@MainActor
final class HomeCitySearch: NSObject, ObservableObject, @preconcurrency MKLocalSearchCompleterDelegate {
    struct City: Identifiable, Equatable {
        let name: String
        let detail: String
        fileprivate let completion: MKLocalSearchCompletion?
        var id: String { "\(name)|\(detail)" }

        init(title: String, subtitle: String, completion: MKLocalSearchCompletion? = nil) {
            // Un code postal seul ne dit pas la ville : « 69001 » devient « 69001 Lyon ».
            let isPostalCode = !title.isEmpty && title.allSatisfy(\.isNumber)
            let city = subtitle.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            name = isPostalCode && !city.isEmpty ? "\(title) \(city)" : title
            detail = subtitle
            self.completion = completion
        }
    }

    enum Phase { case idle, searching, empty, found }

    @Published private(set) var cities: [City] = []
    @Published private(set) var phase: Phase = .idle
    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = .address
        if #available(iOS 18.0, *) {
            completer.addressFilter = MKAddressFilter(including: [.locality, .postalCode])
        }
    }

    /// Les villes déjà proposées restent jusqu'aux suivantes ; un champ vidé les retire.
    func update(_ typed: String) {
        guard !typed.isEmpty else {
            completer.cancel()
            cities = []
            phase = .idle
            return
        }
        phase = .searching
        completer.queryFragment = typed
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        // Une réponse arrivée après l'effacement du champ ne remplit pas la liste.
        guard phase != .idle else { return }
        var seen = Set<String>()
        cities = completer.results
            .map { City(title: $0.title, subtitle: $0.subtitle, completion: $0) }
            .filter { seen.insert($0.id).inserted }
        phase = cities.isEmpty ? .empty : .found
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        guard phase != .idle else { return }
        cities = []
        phase = .empty
    }

    func place(for city: City) async -> PlaceResult? {
        guard let completion = city.completion,
              let response = try? await MKLocalSearch(request: .init(completion: completion)).start(),
              let point = response.mapItems.first?.placemark.coordinate,
              CLLocationCoordinate2DIsValid(point), point.latitude != 0 || point.longitude != 0 else { return nil }
        return PlaceResult(id: "place-\(city.id)", name: city.name, subtitle: city.detail,
                           latitude: point.latitude, longitude: point.longitude)
    }
}

/// Rayon des données locales de l'Accueil (choix d'Alexandre du 26/12) : tests, opérateurs, pannes et
/// nouveautés suivent le même. « Mon réseau » reste à 1 km (`NearbyNetworkQualityService`).
enum HomeAreaRadius {
    static let key = "home_area_radius_km"
    static let fallback = 20
    /// Le serveur refuse plus de 20 km pour les derniers tests (`/api/social/nearby-speedtests`).
    static let choices = [1, 5, 10, 20]

    static func valid(_ kilometers: Int) -> Int { choices.contains(kilometers) ? kilometers : fallback }
    static func meters(_ kilometers: Int) -> Double { Double(kilometers) * 1000 }
    static var current: Int { valid(UserDefaults.standard.integer(forKey: key)) }
}

extension ZoneMetrics {
    /// Les opérateurs classés de la zone, dans la forme du module « Opérateurs ici ».
    var homeRanking: [OperatorMetricStat] {
        ranked.compactMap { item in
            guard item.isRanked, let median = item.median, let value = Int(exactly: median.rounded()) else { return nil }
            return OperatorMetricStat(operatorName: item.key, value: value, sampleCount: item.sampleCount, detail: nil)
        }
    }
}

/// Une panne de l'Accueil, d'où qu'elle vienne : signalée par les membres, ou déclarée par un
/// opérateur. La carte montre les deux ; l'Accueil ne lisait que la première et répondait « aucune
/// panne » à côté d'un site déclaré hors service (retour d'Alexandre du 26/12).
enum HomeOutage: Identifiable, Equatable {
    case reported(CommunityOutage)
    case declared(OutageSiteLive, market: String)

    var id: String {
        switch self {
        case .reported(let outage): return "reported-\(outage.id)"
        case .declared(let site, _): return "declared-\(site.id)"
        }
    }

    var coordinate: CLLocationCoordinate2D? {
        let value: CLLocationCoordinate2D
        switch self {
        case .reported(let outage): value = .init(latitude: outage.latitude, longitude: outage.longitude)
        case .declared(let site, _):
            guard let lat = site.lat, let lon = site.lon else { return nil }
            value = .init(latitude: lat, longitude: lon)
        }
        // (0, 0) est le repli du décodeur, pas un lieu.
        return CLLocationCoordinate2DIsValid(value) && (value.latitude != 0 || value.longitude != 0) ? value : nil
    }

    var operatorKey: String? {
        switch self {
        case .reported(let outage): return outage.operatorKey
        case .declared(let site, _): return site.operator
        }
    }

    /// Même lecture que le marqueur de la carte : une maintenance est ambre, comme un service dégradé.
    var severity: OutageSeverity {
        switch self {
        case .reported(let outage): return outage.severity
        case .declared(let site, _):
            return ["degraded", "maintenance"].contains(site.issueType?.lowercased()) ? .degraded : .down
        }
    }

    /// Un signalement seul reste évidé ; confirmé par les membres ou déclaré par l'opérateur, il est plein.
    var isConfirmed: Bool {
        if case .reported(let outage) = self { return outage.state == .confirmed }
        return true
    }

    var what: String {
        if case .declared(let site, _) = self, site.issueType?.lowercased() == "maintenance" {
            return String(localized: "maintenance programmée")
        }
        return severity == .degraded ? String(localized: "service dégradé") : String(localized: "aucun service")
    }

    var place: String? {
        switch self {
        case .reported(let outage): return outage.address ?? outage.siteName
        case .declared(let site, _): return site.commune.map(ANFRText.city)
        }
    }

    /// D'où vient l'information : ce que la carte dit par la forme du marqueur.
    var status: String {
        switch self {
        case .reported(let outage):
            if outage.state == .confirmed { return String(localized: "confirmée") }
            return SignalFormatters.date(outage.startedAt, includingTime: true, relative: true)
                .map { String(localized: "signalée \($0)") } ?? String(localized: "signalée")
        case .declared: return String(localized: "déclarée par l’opérateur")
        }
    }

    @MainActor
    func open(in router: AppRouter) {
        switch self {
        case .reported(let outage): router.route(toCommunityOutage: outage)
        case .declared(let site, let market):
            router.route(toOperatorOutage: OperatorOutageRequest(
                codeSiteOp: site.siteId, operatorKey: site.operator, market: market,
                position: coordinate.map { Coordinates(latitude: $0.latitude, longitude: $0.longitude) }
            ))
        }
    }

    /// Les pannes du rayon, la plus proche d'abord. Un signalement rattaché à coup sûr à une panne
    /// déclarée ne compte pas deux fois, la même règle que sur la carte (OUTAGE-MERGE §3).
    /// `nil` : rien de trouvé, et une source n'a pas répondu ou pas en entier. Rien ne permet alors de
    /// dire « aucune ».
    @MainActor
    static func nearby(reported: [CommunityOutage]?, declared: MapFeedResult<OutageSiteLive>?, market: String,
                       around location: CLLocation, radiusMeters: Double) -> [HomeOutage]? {
        let open = (reported ?? []).filter(\.state.isVisible)
        let incidents = declared?.sites ?? []
        let hidden = MapExplorerView.mergedOutages(
            community: open.map { ($0.id, $0.operatorIncident.flatMap { $0.matchConfidence.isSure ? $0.key : nil }) },
            incidents: incidents.compactMap { site in site.incidentKey.map { (site.id, $0) } }
        ).hidden
        let all = open.filter { !hidden.contains($0.id) }.map(HomeOutage.reported)
            + incidents.map { HomeOutage.declared($0, market: market) }
        let found = all.compactMap { outage -> (HomeOutage, Double)? in
            guard let place = outage.coordinate else { return nil }
            let distance = location.distance(from: CLLocation(latitude: place.latitude, longitude: place.longitude))
            return distance <= radiusMeters ? (outage, distance) : nil
        }.sorted { $0.1 < $1.1 }.map(\.0)
        // Un pays sans source publique (`available` faux) n'est pas une source en panne.
        let complete = reported != nil && declared?.availability.failedSourceCount == 0
        return found.isEmpty && !complete ? nil : found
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
