import Foundation

/// `GET /api/stats/identification?market=` (contrat r1) : route publique, lue sans session.
protocol IdentificationStatsServicing: Sendable {
    func stats(market: IdentificationStatsMarket) async throws -> IdentificationStats
}

struct IdentificationStatsService: IdentificationStatsServicing {
    let api: APIClient

    func stats(market: IdentificationStatsMarket) async throws -> IdentificationStats {
        let endpoint = APIEndpoint(path: "/api/stats/identification",
                                   query: [URLQueryItem(name: "market", value: market.rawValue)],
                                   authenticated: false)
        return try await api.request(endpoint, as: IdentificationStats.self)
    }
}

/// Le code du 503 que sert la route quand le référentiel officiel du marché manque : le serveur
/// préfère le dire plutôt qu'afficher un faux 0 %.
enum IdentificationStatsError {
    static let sourceUnavailable = "OFFICIAL_ANTENNA_SOURCE_UNAVAILABLE"

    /// Le message de l'écran : le référentiel absent, le réseau, sinon une panne passagère.
    /// Un 5xx n'a que le texte générique d'APIError, d'où le 503 traité ici.
    static func message(for error: Error) -> String {
        if let api = error as? APIError, case .http(503, let code, _, _, _) = api, code == sourceUnavailable {
            return String(localized: "Le référentiel officiel de ce marché est momentanément indisponible. Nouvel essai possible dans une minute.")
        }
        if let api = error as? APIError, case .transport = api { return api.userFacingMessage }
        if error is URLError { return error.userFacingMessage }
        return String(localized: "Les statistiques d’identification sont momentanément indisponibles.")
    }
}
