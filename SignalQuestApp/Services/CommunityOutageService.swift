import Foundation

/// L33 : les réglages de la liste « Pannes signalées » en plus de « Toutes / Les miennes ».
///
/// Le serveur ne connaît qu'un cadre, un marché et un opérateur : le client les compose, et
/// aucune position exacte n'y entre (voir `OutageNearMeArea`).
struct OutageFeedFilter: Equatable, Sendable {
    var bounds: MapBounds?
    /// Les clés d'opérateur dépendent du marché (« ORANGE » existe dans plusieurs pays) : un
    /// opérateur part donc TOUJOURS avec son marché.
    var marketCode: String?
    var operatorKey: String?
    /// `places=mine` : les pannes dans au moins un de mes lieux qui préviennent.
    var allMyPlaces = false
    /// `place=<id>` : un seul de mes lieux. Le serveur le lit lui-même : ni son cadre ni sa
    /// position ne passent dans l'URL (contrat outages/places-v1).
    var placeId: String?

    static let none = OutageFeedFilter()

    var queryItems: [URLQueryItem] {
        var items: [URLQueryItem] = []
        // Un lieu exclut le cadre et l'autre forme : le serveur refuse les mélanges en 400.
        if let placeId, !placeId.isEmpty {
            items.append(URLQueryItem(name: "place", value: placeId))
        } else if allMyPlaces {
            items.append(URLQueryItem(name: "places", value: "mine"))
        } else if let bounds, bounds.isFinite {
            // Deux décimales : les bornes sont déjà arrondies à 0,01°, et un `Double` imprimé tel
            // quel écrirait « 45.660000000000004 », une URL différente pour le même cadre.
            items += [
                URLQueryItem(name: "south", value: Self.coordinate(bounds.south)),
                URLQueryItem(name: "west", value: Self.coordinate(bounds.west)),
                URLQueryItem(name: "north", value: Self.coordinate(bounds.north)),
                URLQueryItem(name: "east", value: Self.coordinate(bounds.east)),
            ]
        }
        if let operatorKey, !operatorKey.isEmpty, operatorKey.uppercased() != "ALL",
           let marketCode, !marketCode.isEmpty {
            items += [
                URLQueryItem(name: "marketCode", value: marketCode),
                URLQueryItem(name: "operatorKey", value: operatorKey),
            ]
        }
        return items
    }

    private static func coordinate(_ value: Double) -> String {
        String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

/// « Près de moi » sans envoyer sa position (règle commune avec le web, 15/12).
///
/// Le centre est arrondi à une grille de 0,1° (environ 11 km), puis le cadre s'étend de 10 km
/// plus une demi-maille autour de ce centre : il couvre toujours les 10 km autour de la vraie
/// position, et ni l'URL ni les journaux du serveur ne la portent à mieux qu'une dizaine de
/// kilomètres. Pas de filtre de cercle ensuite : la pagination du serveur reste intacte, et
/// le texte dit « environ 10 km ».
enum OutageNearMeArea {
    static let radiusMeters: Double = 10_000
    static let gridDegrees: Double = 0.1
    private static let metersPerDegree: Double = 111_320

    static func bounds(latitude: Double, longitude: Double) -> MapBounds? {
        guard latitude.isFinite, longitude.isFinite, abs(latitude) <= 90, abs(longitude) <= 180 else { return nil }
        let half = gridDegrees / 2
        let centerLatitude = (latitude / gridDegrees).rounded() * gridDegrees
        let centerLongitude = (longitude / gridDegrees).rounded() * gridDegrees
        let latitudeDelta = radiusMeters / metersPerDegree + half
        // Le cosinus le plus défavorable de la maille, côté pôle, avec le même plancher que le
        // préfiltre du serveur.
        let poleward = min(abs(centerLatitude) + half, 90)
        let cosine = max(cos(poleward * .pi / 180), 0.01)
        let longitudeDelta = radiusMeters / (metersPerDegree * cosine) + half
        return MapBounds(
            north: outward(min(centerLatitude + latitudeDelta, 90), up: true),
            south: outward(max(centerLatitude - latitudeDelta, -90), up: false),
            east: outward(min(centerLongitude + longitudeDelta, 180), up: true),
            west: outward(max(centerLongitude - longitudeDelta, -180), up: false)
        )
    }

    /// Arrondi au centième VERS L'EXTÉRIEUR du cadre, pour ne jamais le rétrécir.
    private static func outward(_ value: Double, up: Bool) -> Double {
        let scaled = value * 100
        let rounded = up ? scaled.rounded(.up) : scaled.rounded(.down)
        return rounded / 100
    }
}

/// Signalement communautaire de pannes.
///
/// Lire les pannes d'un site ou d'une emprise de carte, ouvrir la fiche de l'une d'elles, en
/// signaler une, se prononcer, refermer la sienne. La machine à états, les seuils et les points
/// vivent entièrement côté serveur — le client n'en réimplémente rien, il affiche ce qu'on lui rend.
protocol CommunityOutageServicing: Sendable {
    func outages(forSiteId siteId: String, targetKind: String, marketCode: String, operatorKey: String?) async throws -> [CommunityOutage]
    func outages(in bounds: MapBounds, marketCode: String, operatorKey: String?) async throws -> [CommunityOutage]
    func feed(scope: OutageFeedScope, filter: OutageFeedFilter, offset: Int, limit: Int) async throws -> (outages: [CommunityOutage], hasMore: Bool)
    func detail(outageId: String) async throws -> CommunityOutage
    func report(_ request: OutageReportRequest) async throws -> OutageWriteResponse
    func vote(outageId: String, kind: String, latitude: Double?, longitude: Double?, accuracyMeters: Double?) async throws -> OutageWriteResponse
    func close(outageId: String) async throws -> OutageWriteResponse
}

final class CommunityOutageService: CommunityOutageServicing {
    private let api: APIClient

    init(api: APIClient) { self.api = api }

    /// Les pannes ouvertes d'un site.
    ///
    /// Jamais mise en cache : `myVote` et `canVote` dépendent de la personne connectée, et un
    /// cache ferait proposer « Confirmer » à quelqu'un qui a déjà voté.
    ///
    /// `targetKind` n'est PAS figé à `anfr` : dans les 44 marchés sans référentiel public, la
    /// seule antenne existante est un site posé à la main (`custom`). Le préfixe de `targetKey`
    /// est ce qui distingue les deux référentiels côté serveur — le figer rendait la panne d'un
    /// site communautaire introuvable depuis sa propre fiche.
    func outages(
        forSiteId siteId: String,
        targetKind: String,
        marketCode: String,
        operatorKey: String?
    ) async throws -> [CommunityOutage] {
        var query = [
            URLQueryItem(name: "targetKey", value: "\(targetKind):\(siteId)"),
            URLQueryItem(name: "marketCode", value: marketCode),
        ]
        if let operatorKey, !operatorKey.isEmpty, operatorKey != "ALL" {
            query.append(URLQueryItem(name: "operatorKey", value: operatorKey))
        }
        let response: CommunityOutagesResponse = try await api.request(
            APIEndpoint(path: "/api/community-outages", method: .get, query: query),
            as: CommunityOutagesResponse.self
        )
        return response.outages
    }

    /// Les pannes visibles sous l'emprise de la carte.
    ///
    /// La liste bornée par bbox, et NON la route de tuiles `/api/android/map/tiles/outages/…`,
    /// pour deux raisons. D'abord le volume : les pannes sont rares et dispersées, alors qu'un
    /// viewport se découpe en une vingtaine de tuiles (cf. `MapSnapshotService.visibleTiles`) —
    /// vingt requêtes dont presque toutes rendraient zéro marqueur, là où l'emprise n'en demande
    /// qu'une. Ensuite le contenu : la tuile AMPUTE l'objet (ni `canVote`, ni `myVote`, ni
    /// `confirmThreshold`, ni l'auteur), si bien que chaque tap sur un marqueur aurait exigé un
    /// second aller-retour avant de savoir s'il faut proposer l'arbitrage. Ici la carte tient
    /// déjà tout ce que la feuille affiche.
    ///
    /// Le prix payé est le cache HTTP de 30 s de la tuile. C'est le bon échange : sur une panne,
    /// la fraîcheur EST la valeur — et `myVote` n'est de toute façon pas cachable.
    func outages(
        in bounds: MapBounds,
        marketCode: String,
        operatorKey: String?
    ) async throws -> [CommunityOutage] {
        // Les `Double` non finis produiraient une URL que le serveur rejette en 500 plutôt qu'en
        // « rien à afficher ». Même garde que les couches de tuiles.
        guard bounds.isFinite else { throw APIError.cancelled }
        var query = [
            URLQueryItem(name: "south", value: "\(bounds.south)"),
            URLQueryItem(name: "west", value: "\(bounds.west)"),
            URLQueryItem(name: "north", value: "\(bounds.north)"),
            URLQueryItem(name: "east", value: "\(bounds.east)"),
            // Plafond serveur. En dessous, une région dense se ferait tronquer en silence sur
            // les pannes les moins récentes, sans que rien ne le signale à l'écran.
            URLQueryItem(name: "limit", value: "500"),
            URLQueryItem(name: "marketCode", value: marketCode),
        ]
        if let operatorKey, !operatorKey.isEmpty, operatorKey != "ALL" {
            query.append(URLQueryItem(name: "operatorKey", value: operatorKey))
        }
        let response: CommunityOutagesResponse = try await api.request(
            APIEndpoint(path: "/api/community-outages", method: .get, query: query),
            as: CommunityOutagesResponse.self
        )
        return response.outages
    }

    /// La liste paginée, pour la page « Pannes signalées » du profil.
    ///
    /// `mine` retient les pannes où l'on a mis quelque chose — signalée OU arbitrée. Quelqu'un
    /// qui a confirmé dix pannes a contribué autant que celui qui en a signalé une, et sa page
    /// doit le lui montrer.
    func feed(
        scope: OutageFeedScope,
        filter: OutageFeedFilter,
        offset: Int,
        limit: Int
    ) async throws -> (outages: [CommunityOutage], hasMore: Bool) {
        var query = [
            URLQueryItem(name: "scope", value: scope == .mine ? "mine" : "all"),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        // « Les miennes » garde une mémoire : une panne rétablie reste quelque chose qu'on a
        // fait, la masquer donnerait l'impression d'avoir contribué moins qu'en réalité.
        if scope == .mine {
            query.append(URLQueryItem(name: "includeClosed", value: "true"))
        }
        query += filter.queryItems
        let response: CommunityOutagesResponse = try await api.request(
            APIEndpoint(path: "/api/community-outages", method: .get, query: query),
            as: CommunityOutagesResponse.self
        )
        return (response.outages, response.hasMore ?? false)
    }

    /// La fiche d'une panne, avec sa chronologie.
    ///
    /// Une lecture de plus alors que la carte et la liste portent déjà l'objet : c'est la SEULE
    /// route qui charge `timeline`, que les deux autres rendent à `null` pour ne pas payer une
    /// jointure d'événements par ligne. Elle accepte aussi les pannes closes, contrairement à la
    /// liste — une notification « c'est rétabli » ouvre cette fiche.
    func detail(outageId: String) async throws -> CommunityOutage {
        let response: CommunityOutageDetailResponse = try await api.request(
            APIEndpoint(path: "/api/community-outages/\(outageId)"),
            as: CommunityOutageDetailResponse.self
        )
        guard let outage = response.outage else { throw APIError.decoding("outage") }
        return outage
    }

    func report(_ request: OutageReportRequest) async throws -> OutageWriteResponse {
        try await write(path: "/api/community-outages", body: request)
    }

    func vote(
        outageId: String,
        kind: String,
        latitude: Double?,
        longitude: Double?,
        accuracyMeters: Double?
    ) async throws -> OutageWriteResponse {
        try await write(
            path: "/api/community-outages/\(outageId)/vote",
            body: OutageVoteRequest(
                kind: kind,
                deviceId: InstallationIdentity().deviceID(),
                latitude: latitude,
                longitude: longitude,
                accuracyMeters: accuracyMeters
            )
        )
    }

    /// L'auteur referme sa panne.
    ///
    /// Route dédiée et non une nature de voix de plus : l'unicité `(panne, personne)` côté serveur
    /// convertirait la ligne `report` de l'auteur, qui perdrait sa propre voix au moment même où il
    /// clôt. Fermer n'est pas se prononcer, c'est disposer de sa contribution.
    ///
    /// Sans corps : le serveur n'attend rien d'autre que l'identité du compte, portée par le
    /// cookie. `requestJSON` aurait exigé un `Encodable` vide inventé pour l'occasion.
    func close(outageId: String) async throws -> OutageWriteResponse {
        try await api.request(
            APIEndpoint(path: "/api/community-outages/\(outageId)/close", method: .post),
            as: OutageWriteResponse.self
        )
    }

    /// Envoi commun.
    ///
    /// L'erreur remonte TELLE QUELLE : c'est `OutageWriteError.message(for:)` qui la met en mots,
    /// au moment de l'afficher. La traduire ici obligerait à rendre une `String` là où l'appelant
    /// a parfois besoin de l'erreur elle-même (annulation à ignorer, 401 à router).
    private func write<Body: Encodable>(path: String, body: Body) async throws -> OutageWriteResponse {
        try await api.requestJSON(path, method: .post, body: body)
    }
}

/// La phrase d'un refus d'ÉCRITURE — signaler, se prononcer, refermer.
///
/// Le serveur ne rédige qu'en français (« Vous êtes trop loin de ce site », « Seul l'auteur peut
/// refermer cette panne ») : affichée telle quelle, cette phrase atteignait un utilisateur
/// anglophone dans une langue qu'il ne lit pas. Le CODE, lui, fait partie du contrat client↔serveur
/// au même titre qu'`ATTESTATION_FAILED` ailleurs — c'est donc sur lui que le client choisit sa
/// phrase, exactement comme Android le fait déjà (`outageWriteErrorRes` / `outageCloseErrorRes`).
///
/// Codes couverts, relevés dans les routes elles-mêmes (`apps/api/app/api/community-outages/`
/// `route.ts`, `[id]/vote/route.ts`, `[id]/close/route.ts`) et dans le type `OutageSignalRejection`
/// de `packages/db/outages.ts`, que les deux dernières remontent en majuscules par leur branche
/// `error.reason.toUpperCase()`.
///
/// ⚠️ `NOT_ELIGIBLE` transporte un motif fin dans `details.refusal` (`too_far`,
/// `inaccurate_position`, `no_position`, `no_history`) que cette table n'exploite PAS :
/// `APIError.http` ne porte ni `details` ni aucun autre champ libre, et l'y ajouter aurait touché
/// la vingtaine de sites qui filtrent ce cas dans toute l'app. La phrase unique ci-dessous nomme
/// donc les deux remèdes — s'approcher, ou avoir relevé du signal — au lieu du seul qui s'applique.
enum OutageWriteError {
    /// La phrase à afficher, quelle que soit l'erreur reçue.
    ///
    /// Une erreur qui n'est pas un refus HTTP (coupure réseau, réponse illisible) garde son propre
    /// libellé : `APIError.errorDescription` le rend déjà localisé et côté client.
    static func message(for error: Error) -> String {
        guard let api = error as? APIError,
              case .http(let status, let code, _, _, _) = api
        else { return error.userFacingMessage }
        return phrase(forCode: code) ?? APIError.statusFallback(status)
    }

    /// `nil` quand le code n'est pas connu de cette table : l'appelant retombe alors sur le repli
    /// par statut HTTP, jamais sur la phrase du serveur.
    static func phrase(forCode code: String?) -> String? {
        switch code?.trimmingCharacters(in: .whitespaces).uppercased() {
        case "UNAUTHORIZED":
            return String(localized: "Connecte-toi pour signaler une panne ou donner ton avis.")
        case "NOT_FOUND", "OUTAGE_NOT_FOUND":
            return String(localized: "Cette panne n'existe plus.")
        case "NOT_AUTHOR":
            return String(localized: "Seul l'auteur du signalement peut refermer cette panne.")
        case "OUTAGE_CLOSED":
            return String(localized: "Cette panne est refermée. Signales-en une nouvelle si le problème dure.")
        case "SELF_CONFIRMATION":
            return String(localized: "Tu ne peux pas confirmer ton propre signalement.")
        case "ALREADY_REPORTED", "DUPLICATE_REPORT":
            return String(localized: "Tu as déjà signalé cette panne.")
        case "OPERATOR_INCIDENT_ACTIVE":
            return String(localized: "L’opérateur a déjà déclaré cet incident. Il est affiché sur la carte, sans doublon communautaire.")
        case "OPEN_CONFLICT":
            return String(localized: "Une panne est déjà ouverte sur ce site pour cet opérateur.")
        case "NOT_ELIGIBLE":
            return String(localized: "Approche-toi du site, ou relèves-y du signal : c'est ce qui te permet de donner ton avis.")
        case "POSITION_REQUIRED":
            return String(localized: "Active la localisation pour signaler une panne ici.")
        case "UNKNOWN_SITE", "INVALID_TARGET_KIND":
            return String(localized: "Ce site n'a pas été reconnu.")
        case "MISSING_SCOPE", "INVALID_OPERATOR", "MARKET_OPERATOR_MISMATCH":
            return String(localized: "Impossible de rattacher ce signalement à un opérateur.")
        case "COMMENT_TOO_LONG":
            return String(localized: "Le commentaire est trop long.")
        case "PAYLOAD_TOO_LARGE":
            return String(localized: "Les mesures jointes sont trop volumineuses.")
        case "INVALID_DEVICE_ID":
            return String(localized: "SignalQuest n’a pas pu vérifier cette installation. Relance l’app puis réessaie.")
        default:
            return nil
        }
    }
}
