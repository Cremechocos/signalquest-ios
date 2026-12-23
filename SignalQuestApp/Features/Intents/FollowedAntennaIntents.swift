import AppIntents
import Foundation

/// Antenne suivie, proposée dans Raccourcis et Siri (plan 3, vague 1). Lue dans
/// les favoris du compte, déjà gardés sur l'appareil.
struct FollowedAntennaEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Antenne suivie"
    static let defaultQuery = FollowedAntennaQuery()

    /// Clé du favori (« FR:37199 ») : un même site peut être suivi dans deux marchés.
    let id: String
    let siteId: String
    let market: String
    let title: String
    let subtitle: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(subtitle)")
    }

    /// Même présentation que la liste des antennes suivies du Profil : noms du registre, pays en
    /// toutes lettres, tous les opérateurs suivis sur le site.
    init(_ favorite: FavoriteAntenna, siblings: [FavoriteAntenna] = [], registry: MarketRegistryPayload? = nil) {
        id = favorite.id
        siteId = favorite.siteId
        market = favorite.market
        title = favorite.displayName
        subtitle = favorite.subtitle(siblings: siblings, registry: registry)
    }
}

struct FollowedAntennaQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [FollowedAntennaEntity.ID]) async throws -> [FollowedAntennaEntity] {
        let favorites = await Self.favorites()
        let registry = await AppServicesHolder.services.markets.registry()
        return identifiers.compactMap { id in
            favorites.first { $0.id == id }.map { FollowedAntennaEntity($0, siblings: favorites, registry: registry) }
        }
    }

    /// Une entrée par site : la fiche s'ouvre sur le site, quel que soit l'opérateur suivi.
    @MainActor
    func suggestedEntities() async throws -> [FollowedAntennaEntity] {
        var seen = Set<String>()
        let favorites = await Self.favorites()
        let registry = await AppServicesHolder.services.markets.registry()
        return favorites.filter { seen.insert($0.id).inserted }
            .map { FollowedAntennaEntity($0, siblings: favorites, registry: registry) }
    }

    @MainActor
    private static func favorites() async -> [FavoriteAntenna] {
        let service = AppServicesHolder.services.favoriteAntennas
        if !service.hasLoaded { await service.load() }
        return service.favorites
    }
}

/// « Ouvrir une antenne suivie » : la fiche du site sur la carte, par le même
/// chemin que la liste des antennes suivies du Profil.
struct OpenFollowedAntennaIntent: AppIntent {
    static let title: LocalizedStringResource = "Ouvrir une antenne suivie"
    static let description = IntentDescription("Ouvre la fiche d’une antenne que tu suis, sur la carte.")
    static let openAppWhenRun = true

    @Parameter(title: "Antenne")
    var antenna: FollowedAntennaEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        Self.open(antenna, with: AppServicesHolder.services.router)
        return .result()
    }

    @MainActor
    static func open(_ antenna: FollowedAntennaEntity, with router: AppRouter) {
        router.route(toSite: antenna.siteId, market: antenna.market)
    }
}
