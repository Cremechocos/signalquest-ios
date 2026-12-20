import Foundation

/// Les repères de la carte sont indépendants des modules affichés en dessous.
enum HomeMapLayer: String, CaseIterable, Codable, Sendable {
    case outages, news, measures

    var title: String {
        switch self {
        case .outages: return String(localized: "Pannes")
        case .news: return String(localized: "Nouveautés")
        case .measures: return String(localized: "Mesures")
        }
    }
}

enum HomeModule: String, CaseIterable, Identifiable, Sendable {
    case localMap, outages, evolutions, network, latestTest, week, operators
    case nearbyMeasures, followedSites, community, liveFriends, shortcuts

    var id: String { rawValue }

    /// Nom dans la liste d'édition (clé du catalogue).
    var title: String {
        switch self {
        case .localMap: return String(localized: "Carte locale")
        case .network: return String(localized: "Ma connexion")
        case .outages: return String(localized: "Pannes à proximité")
        case .latestTest: return String(localized: "Dernier test")
        case .week: return String(localized: "Ma semaine")
        case .evolutions: return String(localized: "Nouveautés")
        case .community: return String(localized: "Communauté")
        case .followedSites: return String(localized: "Antennes suivies")
        case .operators: return String(localized: "Opérateurs à proximité")
        case .nearbyMeasures: return String(localized: "Mesures locales")
        case .liveFriends: return String(localized: "Amis en direct")
        case .shortcuts: return String(localized: "Raccourcis")
        }
    }

    var systemImage: String {
        switch self {
        case .localMap: return "map"
        case .network: return "cellularbars"
        case .outages: return "exclamationmark.triangle"
        case .latestTest: return "speedometer"
        case .week: return "trophy"
        case .evolutions: return "sparkles"
        case .community: return "person.2"
        case .followedSites: return "star.fill"
        case .operators: return "chart.bar"
        case .nearbyMeasures: return "mappin.and.ellipse"
        case .liveFriends: return "location.circle"
        case .shortcuts: return "square.grid.2x2"
        }
    }

    var supportedSizes: [HomeModuleSize] { HomeModuleSize.allCases }

    var defaultSize: HomeModuleSize {
        switch self {
        case .localMap: return .large
        case .latestTest, .week: return .small
        default: return .medium
        }
    }
}

enum HomeModuleSize: String, CaseIterable, Codable, Sendable {
    case small, medium, large

    var title: String {
        switch self {
        case .small: return String(localized: "Petit")
        case .medium: return String(localized: "home.module.size.medium", defaultValue: "Moyen")
        case .large: return String(localized: "Grand")
        }
    }
}

struct HomeModuleEntry: Equatable, Identifiable, Sendable {
    var module: HomeModule
    var size: HomeModuleSize
    var id: String { module.rawValue }
}

/// L'accueil d'un compte : les modules affichés, dans l'ordre, avec leur taille.
struct HomeLayout: Equatable, Sendable {
    enum Preset: String, CaseIterable, Identifiable, Sendable {
        case nearby, community, field, essential
        var id: String { rawValue }

        var title: String {
            switch self {
            case .nearby: return String(localized: "Autour de moi")
            case .community: return String(localized: "Communauté")
            case .field: return String(localized: "Terrain")
            case .essential: return String(localized: "Essentiel")
            }
        }

        var summary: String {
            switch self {
            case .nearby:
                return String(localized: "Carte, pannes et nouveautés du quartier, puis tes tests et les opérateurs à proximité. Par défaut.")
            case .community:
                return String(localized: "Mon réseau, pannes, ton test, ta semaine, les nouveautés, la communauté et tes antennes.")
            case .field:
                return String(localized: "Mon réseau, pannes, ce qui bouge, opérateurs ici, mesures autour de toi et antennes suivies.")
            case .essential:
                return String(localized: "Mon réseau, pannes et ton dernier test. Rien d’autre.")
            }
        }
    }

    static let schemaVersion = 2
    var entries: [HomeModuleEntry]
    var mapLayers = Set(HomeMapLayer.allCases)

    static let `default` = preset(.nearby)

    static func preset(_ preset: Preset) -> HomeLayout {
        switch preset {
        case .nearby:
            let modules: [HomeModule] = [.localMap, .outages, .evolutions, .network, .latestTest, .week, .operators]
            return HomeLayout(entries: modules.map { HomeModuleEntry(module: $0, size: $0.defaultSize) })
        case .community:
            return HomeLayout(entries: [
                .init(module: .network, size: .large), .init(module: .outages, size: .large),
                .init(module: .latestTest, size: .small), .init(module: .week, size: .small),
                .init(module: .evolutions, size: .large), .init(module: .community, size: .large),
                .init(module: .followedSites, size: .large),
            ])
        case .field:
            return HomeLayout(entries: [
                .init(module: .network, size: .large), .init(module: .outages, size: .large),
                .init(module: .evolutions, size: .large), .init(module: .operators, size: .large),
                .init(module: .nearbyMeasures, size: .large), .init(module: .followedSites, size: .large),
            ])
        case .essential:
            return HomeLayout(entries: [
                .init(module: .network, size: .large), .init(module: .outages, size: .large),
                .init(module: .latestTest, size: .large),
            ])
        }
    }

    /// Le préréglage dont l'accueil est la copie exacte, s'il y en a un.
    var matchingPreset: Preset? {
        Preset.allCases.first { HomeLayout.preset($0) == self }
    }

    /// Les modules qu'on peut encore ajouter, dans l'ordre du catalogue.
    var available: [HomeModule] {
        HomeModule.allCases.filter { module in !entries.contains { $0.module == module } }
    }

    /// Conserver l’ordre, la première occurrence et les repères choisis, même sans carte.
    func reconciled() -> HomeLayout {
        var seen = Set<HomeModule>()
        return HomeLayout(entries: entries.filter { seen.insert($0.module).inserted }, mapLayers: mapLayers)
    }

    mutating func remove(_ module: HomeModule) {
        entries.removeAll { $0.module == module }
    }

    mutating func add(_ module: HomeModule) {
        guard !entries.contains(where: { $0.module == module }) else { return }
        entries.append(HomeModuleEntry(module: module, size: module.defaultSize))
    }

    mutating func setSize(_ size: HomeModuleSize, for module: HomeModule) {
        guard let index = entries.firstIndex(where: { $0.module == module }) else { return }
        entries[index].size = size
    }

    mutating func toggleSize(_ module: HomeModule) {
        guard let current = entries.first(where: { $0.module == module })?.size else { return }
        switch current {
        case .small: setSize(.medium, for: module)
        case .medium: setSize(.large, for: module)
        case .large: setSize(.small, for: module)
        }
    }

    /// Monte (`offset` négatif) ou descend un module, sans sortir de la liste.
    mutating func move(_ module: HomeModule, by offset: Int) {
        guard let index = entries.firstIndex(where: { $0.module == module }) else { return }
        let target = min(max(index + offset, 0), entries.count - 1)
        guard target != index else { return }
        let entry = entries.remove(at: index)
        entries.insert(entry, at: target)
    }

    mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        // Même règle que `Array.move(fromOffsets:toOffset:)` de SwiftUI, sans dépendre de lui ici.
        guard (0...entries.count).contains(destination), source.allSatisfy(entries.indices.contains) else { return }
        let moving = source.map { entries[$0] }
        let before = source.filter { $0 < destination }.count
        entries = entries.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        entries.insert(contentsOf: moving, at: destination - before)
    }

    /// Les rangées affichées : deux « Petit » consécutifs partagent une rangée ; un « Petit »
    /// seul, ou tous aux grandes tailles de texte, prend la pleine largeur.
    func rows(pairingSmall: Bool) -> [[HomeModuleEntry]] {
        var rows: [[HomeModuleEntry]] = []
        var index = 0
        while index < entries.count {
            let entry = entries[index]
            if pairingSmall, entry.size == .small, index + 1 < entries.count, entries[index + 1].size == .small {
                rows.append([entry, entries[index + 1]])
                index += 2
            } else {
                rows.append([entry])
                index += 1
            }
        }
        return rows
    }
}

extension HomeLayout: Codable {
    private enum CodingKeys: String, CodingKey { case version, entries, mapLayers }
    /// Lu champ par champ : un module ajouté par une version plus récente, puis relu par
    /// celle-ci, est ignoré au lieu de faire perdre tout l'accueil.
    private struct StoredEntry: Codable {
        let module: String
        let size: String
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let stored = try container.decode([StoredEntry].self, forKey: .entries)
        // v1 n’a pas de clé mapLayers. Distinguer une liste absente d’un choix volontairement vide.
        if let layers = try container.decodeIfPresent([String].self, forKey: .mapLayers) {
            mapLayers = Set(layers.compactMap(HomeMapLayer.init(rawValue:)))
        }
        entries = stored.compactMap { item in
            guard let module = HomeModule(rawValue: item.module) else { return nil }
            return HomeModuleEntry(module: module, size: HomeModuleSize(rawValue: item.size) ?? .large)
        }
        self = reconciled()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.schemaVersion, forKey: .version)
        try container.encode(mapLayers.map(\.rawValue).sorted(), forKey: .mapLayers)
        try container.encode(entries.map { StoredEntry(module: $0.module.rawValue, size: $0.size.rawValue) }, forKey: .entries)
    }
}

/// L'accueil de chaque compte, gardé sur l'appareil. Rien ne part au serveur, comme les
/// préférences du tableau de bord d'Android.
enum HomeLayoutStore {
    static let didChange = Notification.Name("SignalQuest.HomeLayoutDidChange")
    // La clé de stockage reste stable : les comptes existants retrouvent leur disposition v1.
    private static let prefix = "SignalQuest.HomeLayout.v1"

    private static func key(_ ownerScopeId: String) -> String {
        #if DEBUG && targetEnvironment(simulator)
        // Un parcours de personnalisation peut vider la page. Isoler ses deux lancements
        // sans toucher aux réglages de la démo, des autres tests ou d’un compte connecté.
        if AppEnvironment.usesDemoData,
           let scope = ProcessInfo.processInfo.environment["SQ_HOME_LAYOUT_QA_SCOPE"],
           let id = UUID(uuidString: scope) {
            return "\(prefix).qa.\(id.uuidString)"
        }
        #endif
        return "\(prefix).\(LocalAccountScope.storageNamespace(for: ownerScopeId))"
    }

    static func layout(
        ownerScopeId: String = LocalAccountScope.currentOwnerScopeId,
        defaults: UserDefaults = .standard
    ) -> HomeLayout {
        guard let data = defaults.data(forKey: key(ownerScopeId)),
              let layout = try? JSONDecoder().decode(HomeLayout.self, from: data) else { return .default }
        return layout
    }

    static func save(
        _ layout: HomeLayout,
        ownerScopeId: String = LocalAccountScope.currentOwnerScopeId,
        defaults: UserDefaults = .standard
    ) {
        let cleaned = layout.reconciled()
        if cleaned == .default {
            defaults.removeObject(forKey: key(ownerScopeId))
        } else if let data = try? JSONEncoder().encode(cleaned) {
            defaults.set(data, forKey: key(ownerScopeId))
        }
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

/// Historique transitoire de la feuille. Seule la validation écrit dans HomeLayoutStore.
struct HomeLayoutDraft {
    private(set) var layout: HomeLayout
    private var history: [HomeLayout] = []

    init(_ initial: HomeLayout) { layout = initial }

    var canUndo: Bool { !history.isEmpty }

    mutating func apply(_ change: (inout HomeLayout) -> Void) {
        let before = layout
        change(&layout)
        guard layout != before else { return }
        history.append(before)
        if history.count > 60 { history.removeFirst() }
    }

    mutating func undo() {
        if let previous = history.popLast() { layout = previous }
    }
}
