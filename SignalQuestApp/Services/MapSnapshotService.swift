import Foundation
import CoreLocation

protocol MapSnapshotServicing: Sendable {
    /// Opaque login generation; token refreshes keep the same session.
    var sessionIdentifier: UUID { get }
    func invalidateTiles() async
    func snapshot(bounds: MapBounds, zoom: Double, lightweight: Bool) async throws -> SocialMapSnapshot
    /// Flux temps réel des amis (position + présence + radio), branché sur le SSE
    /// serveur `/api/social/map/stream`. Se reconnecte automatiquement.
    func friendsStream(sse: SSEClient) -> AsyncStream<[SocialFriendLive]>
    /// Repli REST minimal si le SSE se termine définitivement.
    func friendsSnapshot() async throws -> [SocialFriendLive]
    func plannedSites(market: String, operatorName: String, territory: String?, bands: Set<Int>) async throws -> [PlannedSiteLive]
    func outageSites(market: String, operatorName: String, territory: String?, bands: Set<Int>) async throws -> [OutageSiteLive]
    func plannedSitesLayer(market: String, operatorName: String, territory: String?, bands: Set<Int>) async throws -> MapFeedResult<PlannedSiteLive>
    /// Sites prévus d'un cadre seulement (Accueil, audit du 21/11, E3).
    func plannedSitesLayer(market: String, operatorName: String, near bounds: MapBounds) async throws -> MapFeedResult<PlannedSiteLive>
    func outageSitesLayer(market: String, operatorName: String, territory: String?, bands: Set<Int>) async throws -> MapFeedResult<OutageSiteLive>
    /// Les incidents déclarés par les opérateurs pour UN site (fiche antenne).
    func operatorIncidents(forSiteId siteId: String?, market: String, operatorName: String?, latitude: Double, longitude: Double, territory: String?) async throws -> SiteOperatorIncidentsResponse
    func coveragePoints(bounds: MapBounds, market: String, operatorName: String, technology: String?, bands: Set<Int>) async throws -> [CoverageHeatPoint]
    func publicPhotos(bounds: MapBounds, zoom: Double, market: String, operatorName: String, friendsOnly: Bool) async throws -> [MapPublicPhoto]
    func antennaTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, withAzimuth: Bool, bands: Set<Int>) async throws -> [AndroidAntennaTileResponse]
    /// COMMUNITY-TILES : les mêmes tuiles, sites ajoutés par les membres compris sur demande.
    func antennaTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, withAzimuth: Bool, bands: Set<Int>, community: AntennaTileCommunity) async throws -> [AndroidAntennaTileResponse]
    /// Même lot, avec les tuiles déjà reçues signalées en route.
    func antennaTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, withAzimuth: Bool, bands: Set<Int>, community: AntennaTileCommunity, onProgress: @escaping @Sendable (MapTileProgress<AndroidAntennaTileResponse>) -> Void) async throws -> [AndroidAntennaTileResponse]
    func speedtestTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, days: Int, bands: Set<Int>, maxAge: TimeInterval?) async throws -> [AndroidSpeedtestTileResponse]
    func coverageTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, days: Int, bands: Set<Int>, maxAge: TimeInterval?) async throws -> [AndroidCoverageTileResponse]
    func coverageTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, days: Int, bands: Set<Int>, maxAge: TimeInterval?, focus: AntennaCoverageFocus?) async throws -> [AndroidCoverageTileResponse]
    /// Même lot, avec les tuiles déjà reçues signalées en route (C13).
    func coverageTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, days: Int, bands: Set<Int>, maxAge: TimeInterval?, focus: AntennaCoverageFocus?, onProgress: @escaping @Sendable (MapTileProgress<AndroidCoverageTileResponse>) -> Void) async throws -> [AndroidCoverageTileResponse]
    func communitySiteTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, includeObserved: Bool, bands: Set<Int>) async throws -> [AndroidCommunitySiteTileResponse]
    func customSiteTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String) async throws -> [AndroidCustomSiteTileResponse]
}

/// COMMUNITY-TILES r2 : ce que la tuile d'antennes compte en plus des supports officiels.
enum AntennaTileCommunity: String, Sendable {
    /// Supports officiels seuls, la tuile d'avant octet pour octet (paramètre absent).
    case off
    /// Supports officiels et sites ajoutés par les membres (`community=1`).
    case included = "1"
}

extension MapSnapshotServicing {
    /// Doublures de test et serveur d'avant : la tuile d'antennes seule. Le client garde alors
    /// son calque de sites ajoutés, faute de `community.included`.
    func antennaTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, withAzimuth: Bool, bands: Set<Int>, community: AntennaTileCommunity) async throws -> [AndroidAntennaTileResponse] {
        try await antennaTiles(bounds: bounds, zoom: zoom, market: market, operatorName: operatorName, withAzimuth: withAzimuth, bands: bands)
    }

    /// Sans suivi des tuiles (doublures de test) : le lot arrive d'un bloc.
    func antennaTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, withAzimuth: Bool, bands: Set<Int>, community: AntennaTileCommunity, onProgress: @escaping @Sendable (MapTileProgress<AndroidAntennaTileResponse>) -> Void) async throws -> [AndroidAntennaTileResponse] {
        try await antennaTiles(bounds: bounds, zoom: zoom, market: market, operatorName: operatorName, withAzimuth: withAzimuth, bands: bands, community: community)
    }

    /// Sans suivi des tuiles (doublures de test) : le lot arrive d'un bloc.
    func coverageTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, days: Int, bands: Set<Int>, maxAge: TimeInterval?, focus: AntennaCoverageFocus?, onProgress: @escaping @Sendable (MapTileProgress<AndroidCoverageTileResponse>) -> Void) async throws -> [AndroidCoverageTileResponse] {
        try await coverageTiles(bounds: bounds, zoom: zoom, market: market, operatorName: operatorName, days: days, bands: bands, maxAge: maxAge, focus: focus)
    }
}

struct MapBounds: Equatable, Sendable {
    let north: Double
    let south: Double
    let east: Double
    let west: Double

    /// MapKit peut produire des `span` NaN après certaines transitions de caméra
    /// (rotation, changement de scène, redimensionnement de fenêtre). Or les
    /// conversions `Int(...)` qui construisent les clés de cache et les indices
    /// de tuile **trappent** sur NaN ou infini — ce n'est pas un dépassement
    /// rattrapable, c'est un crash. Même garde que `MarketRegistryService:91`.
    var isFinite: Bool {
        north.isFinite && south.isFinite && east.isFinite && west.isFinite
    }
}

final class MapSnapshotService: MapSnapshotServicing {
    private let api: APIClient
    private let socialCache: TileCache
    private let tileCache: TileCache
    private let feedCache: MapFeedCache
    var sessionIdentifier: UUID { api.credentials.snapshot().sessionID }

    // Dossier DÉDIÉ. `MapSnapshotService` et `MarketRegistryService` prenaient
    // tous deux le `DiskCache()` par défaut, donc le même dossier — deux acteurs
    // distincts sur un même répertoire : le throttle d'éviction est par
    // instance, le scan tournait deux fois plus souvent, et chacun pouvait
    // supprimer les fichiers de l'autre en atteignant le plafond de 64 Mo. Leurs
    // TTL n'ont rien à voir (snapshot 30 s, registre 24 h).
    // `feedCacheTTL` : durée de vie des listes au périmètre du marché (incidents,
    // sites prévus), alignée sur le `max-age=300` du serveur ; 0 la désactive.
    init(api: APIClient, cache: DiskCache = DiskCache(folderName: "SignalQuestMapCache"), tileCache: TileCache = TileCache(),
         feedCacheTTL: TimeInterval = 5 * 60) {
        self.api = api
        self.socialCache = TileCache(disk: cache, memoryTTL: 30, diskTTL: 30)
        self.tileCache = tileCache
        self.feedCache = MapFeedCache(ttl: feedCacheTTL)
    }

    func snapshot(bounds: MapBounds, zoom: Double, lightweight: Bool = true) async throws -> SocialMapSnapshot {
        // Les `Int(...)` de la clé de cache trappent sur NaN/infini. `.cancelled`
        // plutôt qu'une vraie erreur : une région dégénérée n'est pas un échec à
        // montrer à l'utilisateur, il n'y a simplement rien à charger — et
        // `Error.isCancellation` fait déjà taire ce cas chez tous les appelants.
        guard bounds.isFinite, zoom.isFinite else { throw APIError.cancelled }
        let owner = api.credentials.snapshot()
        // Les couches sociales sont privées ; un invité ne doit ni les demander
        // ni déclencher un refresh de session à chaque déplacement de carte.
        guard owner.accessToken?.isEmpty == false else { return .empty }
        let segments = try bounds.canonicalSegments
        var parts: [SocialMapSnapshot] = []
        for segment in segments {
            guard api.credentials.isCurrent(owner) else { throw APIError.cancelled }
            parts.append(try await snapshotSegment(bounds: segment, zoom: zoom, lightweight: lightweight, owner: owner))
        }
        guard api.credentials.isCurrent(owner) else { throw APIError.cancelled }
        return try MapSnapshotMerging.social(parts, lightweight: lightweight)
    }

    private func snapshotSegment(bounds: MapBounds, zoom: Double, lightweight: Bool,
                                 owner: CredentialStore.Snapshot) async throws -> SocialMapSnapshot {
        let key = "social-map-v2-\(owner.sessionID)-\(bounds.north.bitPattern)-\(bounds.south.bitPattern)-\(bounds.east.bitPattern)-\(bounds.west.bitPattern)-\(zoom.bitPattern)-\(lightweight)"
        let bytes = try await socialCache.data(for: key, maxAge: 30, validate: {
            _ = try JSONDecoder.signalQuest.decode(SocialMapSnapshot.self, from: $0)
        }) { [api] in
            try await api.requestData(
                APIEndpoint(
                    path: "/api/social/map/snapshot",
                    query: [
                        URLQueryItem(name: "north", value: "\(bounds.north)"),
                        URLQueryItem(name: "south", value: "\(bounds.south)"),
                        URLQueryItem(name: "east", value: "\(bounds.east)"),
                        URLQueryItem(name: "west", value: "\(bounds.west)"),
                        URLQueryItem(name: "zoom", value: "\(zoom)"),
                        URLQueryItem(name: "lightweight", value: lightweight ? "1" : "0"),
                    ],
                    headers: ["Cache-Control": "no-cache"],
                    responseDeadline: .seconds(30)
                ),
                expectedSessionID: owner.sessionID
            )
        }
        guard api.credentials.isCurrent(owner) else { throw APIError.cancelled }
        return try JSONDecoder.signalQuest.decode(SocialMapSnapshot.self, from: bytes)
    }

    /// Amis en temps réel via le SSE `/api/social/map/stream` (le backend re-poll
    /// son snapshot toutes les 5 s). `full=false` = snapshot allégé. Le flux n'est
    /// pas géo-borné : on n'en extrait QUE les amis (peu nombreux), décodés via une
    /// enveloppe partielle pour rester robuste aux autres couches. Les positions
    /// sont déjà gatées serveur par `shareLiveLocationWithFriends`.
    func friendsStream(sse: SSEClient) -> AsyncStream<[SocialFriendLive]> {
        struct FriendsEnvelope: Decodable { let friends: [SocialFriendLive] }
        return AsyncStream { continuation in
            let task = Task {
                let decoder = JSONDecoder.signalQuest
                for await (_, data) in sse.dataStream(
                    path: "/api/social/map/stream",
                    query: [
                        URLQueryItem(name: "full", value: "false"),
                        URLQueryItem(name: "only", value: "friends")
                    ],
                    keep: ["snapshot"]
                ) {
                    guard let payload = data.data(using: .utf8),
                          let envelope = try? decoder.decode(FriendsEnvelope.self, from: payload)
                    else { continue }
                    continuation.yield(envelope.friends)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func friendsSnapshot() async throws -> [SocialFriendLive] {
        guard api.credentials.snapshot().accessToken?.isEmpty == false else { return [] }
        struct FriendsEnvelope: Decodable { let friends: [SocialFriendLive] }
        let envelope: FriendsEnvelope = try await api.request(
            APIEndpoint(
                path: "/api/social/map/snapshot",
                query: [
                    URLQueryItem(name: "lightweight", value: "1"),
                    URLQueryItem(name: "only", value: "friends")
                ]
            ),
            as: FriendsEnvelope.self
        )
        return envelope.friends
    }

    func plannedSites(market: String, operatorName: String, territory: String? = nil, bands: Set<Int> = []) async throws -> [PlannedSiteLive] {
        try await plannedSitesLayer(market: market, operatorName: operatorName, territory: territory, bands: bands).sites
    }

    func plannedSitesLayer(market: String, operatorName: String, territory: String? = nil, bands: Set<Int> = []) async throws -> MapFeedResult<PlannedSiteLive> {
        var query = [
            URLQueryItem(name: "market", value: market),
            URLQueryItem(name: "operator", value: operatorName)
        ]
        if let territory, !territory.isEmpty {
            query.append(URLQueryItem(name: "territory", value: territory))
        }
        query.append(contentsOf: Self.bandQueryItems(bands))
        return try await plannedSitesFeed(query)
    }

    /// Sites prévus d'un cadre seulement : le serveur ne renvoie que ceux du cadre, triés par
    /// distance au centre (north, south, east et west ensemble, sinon 400 INVALID_BOUNDS).
    /// L'Accueil n'en garde que ceux à 5 km : la liste du marché entier n'a plus à descendre
    /// (audit du 21/11, E3).
    func plannedSitesLayer(market: String, operatorName: String, near bounds: MapBounds) async throws -> MapFeedResult<PlannedSiteLive> {
        try await plannedSitesFeed([
            URLQueryItem(name: "market", value: market),
            URLQueryItem(name: "operator", value: operatorName),
            URLQueryItem(name: "north", value: String(bounds.north)),
            URLQueryItem(name: "south", value: String(bounds.south)),
            URLQueryItem(name: "east", value: String(bounds.east)),
            URLQueryItem(name: "west", value: String(bounds.west))
        ])
    }

    private func plannedSitesFeed(_ query: [URLQueryItem]) async throws -> MapFeedResult<PlannedSiteLive> {
        let endpoint = APIEndpoint(path: "/api/map/planned-sites", query: query)
        // Route authentifiée : la réponse peut dépendre du compte, la session entre dans la clé.
        let key = Self.feedKey(endpoint, session: api.credentials.snapshot().sessionID)
        let generation = await feedCache.currentGeneration()
        if let cached = await feedCache.value(MapFeedResult<PlannedSiteLive>.self, for: key) { return cached }
        let response: PlannedSitesResponse = try await api.request(endpoint, as: PlannedSitesResponse.self)
        let result = MapFeedResult(sites: response.sites, availability: response.availability)
        if result.availability.isComplete { await feedCache.store(result, for: key, generation: generation) }
        return result
    }

    func outageSites(market: String, operatorName: String, territory: String? = nil, bands: Set<Int> = []) async throws -> [OutageSiteLive] {
        try await outageSitesLayer(market: market, operatorName: operatorName, territory: territory, bands: bands).sites
    }

    func outageSitesLayer(market: String, operatorName: String, territory: String? = nil, bands: Set<Int> = []) async throws -> MapFeedResult<OutageSiteLive> {
        // `/api/android/map/incidents` accepte « ALL » pour FR (tous opérateurs
        // confondus, ~800 incidents) comme pour DROM/CA — pas besoin d'agréger.
        var query = [
            URLQueryItem(name: "market", value: market),
            URLQueryItem(name: "operator", value: operatorName)
        ]
        if let territory, !territory.isEmpty {
            query.append(URLQueryItem(name: "territory", value: territory))
        }
        query.append(contentsOf: Self.bandQueryItems(bands))
        // `/api/android/map/incidents` (le même endpoint qu'Android) renvoie des
        // coordonnées `lat`/`lon` minuscules + un `issueType` exploitable, là où
        // `/api/sites-hs` renvoyait `Lat`/`Lon` (majuscules) que iOS ne décodait
        // pas → les pannes ne s'affichaient jamais.
        let endpoint = APIEndpoint(path: "/api/android/map/incidents", query: query, authenticated: false)
        let key = Self.feedKey(endpoint, session: nil)
        let generation = await feedCache.currentGeneration()
        if let cached = await feedCache.value(MapFeedResult<OutageSiteLive>.self, for: key) { return cached }
        let response: OutageSitesResponse = try await api.request(endpoint, as: OutageSitesResponse.self)
        let result = MapFeedResult(sites: response.sites, availability: response.availability)
        if result.availability.isComplete { await feedCache.store(result, for: key, generation: generation) }
        return result
    }

    /// Clé d'une liste au périmètre du marché : chemin et paramètres exacts, plus
    /// la session quand la route est authentifiée.
    private static func feedKey(_ endpoint: APIEndpoint, session: UUID?) -> String {
        let query = endpoint.query.map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&")
        return "\(endpoint.path)?\(query)#\(session?.uuidString ?? "public")"
    }

    /// Les incidents qu'un opérateur déclare LUI-MÊME sur un site précis.
    ///
    /// Route dédiée, et pas un champ de plus dans la lecture des pannes communautaires : sa
    /// réponse est la même pour tout le monde donc cacheable (5 min côté serveur), là où
    /// `myVote`/`canVote`/`canClose` interdisent tout cache à l'autre. Les deux lectures partent
    /// donc en parallèle depuis la fiche antenne, et chaque bloc s'affiche dès qu'il arrive.
    ///
    /// `lat`/`lon` sont OBLIGATOIRES côté serveur : le code de site d'un opérateur n'est pas le
    /// `sup_id` de l'ANFR, si bien que l'égalité de clé ne se déclenche presque jamais et que
    /// c'est la distance qui rapproche réellement les deux référentiels.
    func operatorIncidents(
        forSiteId siteId: String?,
        market: String,
        operatorName: String?,
        latitude: Double,
        longitude: Double,
        territory: String? = nil
    ) async throws -> SiteOperatorIncidentsResponse {
        // Sans session, la route répond toujours 401 (voir plus bas) : on ne l'appelle pas
        // (audit du 21/11, C12 : deux allers-retours pour rien à chaque fiche en invité).
        guard api.credentials.accessToken() != nil else { throw APIError.missingAuthToken }
        var query = [
            URLQueryItem(name: "market", value: market),
            URLQueryItem(name: "lat", value: "\(latitude)"),
            URLQueryItem(name: "lon", value: "\(longitude)")
        ]
        // « ALL » n'est pas un opérateur : le transmettre restreindrait le flux à un opérateur
        // nommé « ALL », qui n'existe pas. L'omettre rend tous les opérateurs du pylône, ce qui
        // est le comportement voulu sur un support partagé.
        if let operatorName, !operatorName.isEmpty, operatorName.uppercased() != "ALL" {
            query.append(URLQueryItem(name: "operator", value: operatorName))
        }
        if let siteId, !siteId.isEmpty {
            query.append(URLQueryItem(name: "siteKey", value: siteId))
        }
        if let territory, !territory.isEmpty {
            query.append(URLQueryItem(name: "territory", value: territory))
        }
        // Le contenu est public, mais la ROUTE ne l'est pas : elle est gardée par
        // `policy: 'first-party-or-api-key'`, contrairement à `/api/android/map/incidents` juste
        // au-dessus qui, elle, n'appelle pas du tout `authorizeApiAccess`.
        //
        // Or iOS ne porte NI `x-first-party-token` (l'attestation est un mécanisme Android :
        // `APIClient.clientInfoHeaders` n'émet que `X-Client-Platform`/`Os`/`Model`/`App-Version`),
        // NI `Origin`/`Referer` (donc `isProbablyTrustedFirstPartyWebRequest` rend `false`), NI
        // clé d'API. Le cookie de session est le SEUL laissez-passer dont il dispose, via le repli
        // `allowSessionFallback` d'`authorizeApiAccess`. L'ôter rendait 401 à tout le monde et
        // vidait définitivement le bloc « Déclaré par l'opérateur » de la fiche antenne.
        //
        // Vérifié en production sur la route sœur de MÊME politique, `/api/sites-hs`, appelée
        // exactement comme le ferait cette app sans cookie : HTTP 401 `API_KEY_REQUIRED`.
        //
        // Conséquence assumée : un visiteur non connecté ne voit pas ce bloc. La lever demanderait
        // de passer la route en `policy: 'public'` côté serveur — décision serveur, pas cliente.
        return try await api.request(
            APIEndpoint(path: "/api/network-incidents/site", query: query),
            as: SiteOperatorIncidentsResponse.self
        )
    }

    func coveragePoints(bounds: MapBounds, market: String, operatorName: String, technology: String?, bands: Set<Int> = []) async throws -> [CoverageHeatPoint] {
        let owner = api.credentials.snapshot()
        let segments = try bounds.canonicalSegments
        var parts: [[CoverageHeatPoint]] = []
        for segment in segments {
            guard api.credentials.isCurrent(owner) else { throw APIError.cancelled }
            parts.append(try await coveragePointsSegment(bounds: segment, market: market, operatorName: operatorName, technology: technology, bands: bands, owner: owner))
        }
        guard api.credentials.isCurrent(owner) else { throw APIError.cancelled }
        return MapSnapshotMerging.unique(parts, id: \.id)
    }

    private func coveragePointsSegment(bounds: MapBounds, market: String, operatorName: String, technology: String?, bands: Set<Int>, owner: CredentialStore.Snapshot) async throws -> [CoverageHeatPoint] {
        var query = [
            URLQueryItem(name: "north", value: "\(bounds.north)"),
            URLQueryItem(name: "south", value: "\(bounds.south)"),
            URLQueryItem(name: "east", value: "\(bounds.east)"),
            URLQueryItem(name: "west", value: "\(bounds.west)"),
            URLQueryItem(name: "market", value: market),
            URLQueryItem(name: "operator", value: operatorName),
            URLQueryItem(name: "limit", value: "2000"),
            URLQueryItem(name: "expanded", value: "false")
        ]
        if let technology, !technology.isEmpty {
            query.append(URLQueryItem(name: "technology", value: technology))
        }
        query.append(contentsOf: Self.bandQueryItems(bands))
        let response: AvailableTile<CoveragePointsResponse> = try await api.request(
            APIEndpoint(path: "/api/coverage/points", query: query, headers: ["Cache-Control": "no-cache"]),
            as: AvailableTile<CoveragePointsResponse>.self, expectedSessionID: owner.sessionID
        )
        return response.value.points
    }

    /// Photos publiques de tous les membres dans la zone (endpoint additif
    /// `/api/map/photos`). Filtre par opérateur DE LA PHOTO ; `friendsOnly`
    /// restreint aux amis (mode « Amis »). Coords résolues côté backend.
    func publicPhotos(bounds: MapBounds, zoom: Double, market: String, operatorName: String, friendsOnly: Bool) async throws -> [MapPublicPhoto] {
        let owner = api.credentials.snapshot()
        let segments = try bounds.canonicalSegments
        var parts: [[MapPublicPhoto]] = []
        for segment in segments {
            guard api.credentials.isCurrent(owner) else { throw APIError.cancelled }
            parts.append(try await publicPhotosSegment(bounds: segment, zoom: zoom, market: market, operatorName: operatorName, friendsOnly: friendsOnly, owner: owner))
        }
        guard api.credentials.isCurrent(owner) else { throw APIError.cancelled }
        return MapSnapshotMerging.unique(parts, id: \.id)
    }

    private func publicPhotosSegment(bounds: MapBounds, zoom: Double, market: String, operatorName: String, friendsOnly: Bool, owner: CredentialStore.Snapshot) async throws -> [MapPublicPhoto] {
        guard zoom.isFinite else { throw MapTilePlanningError.invalidZoom }
        let query = [
            URLQueryItem(name: "north", value: "\(bounds.north)"),
            URLQueryItem(name: "south", value: "\(bounds.south)"),
            URLQueryItem(name: "east", value: "\(bounds.east)"),
            URLQueryItem(name: "west", value: "\(bounds.west)"),
            URLQueryItem(name: "zoom", value: "\(Int(min(20, max(0, floor(zoom)))))"),
            URLQueryItem(name: "market", value: market),
            URLQueryItem(name: "operator", value: operatorName),
            URLQueryItem(name: "friendsOnly", value: friendsOnly ? "1" : "0")
        ]
        let response: MapPublicPhotosResponse = try await api.request(
            APIEndpoint(path: "/api/map/photos", query: query),
            as: MapPublicPhotosResponse.self, expectedSessionID: owner.sessionID
        )
        return response.photos
    }

    func antennaTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, withAzimuth: Bool = true, bands: Set<Int> = []) async throws -> [AndroidAntennaTileResponse] {
        try await antennaTiles(bounds: bounds, zoom: zoom, market: market, operatorName: operatorName,
                               withAzimuth: withAzimuth, bands: bands, community: .off)
    }

    func antennaTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, withAzimuth: Bool, bands: Set<Int>, community: AntennaTileCommunity) async throws -> [AndroidAntennaTileResponse] {
        try await antennaTiles(bounds: bounds, zoom: zoom, market: market, operatorName: operatorName,
                               withAzimuth: withAzimuth, bands: bands, community: community, progress: nil)
    }

    func antennaTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, withAzimuth: Bool, bands: Set<Int>, community: AntennaTileCommunity, onProgress: @escaping @Sendable (MapTileProgress<AndroidAntennaTileResponse>) -> Void) async throws -> [AndroidAntennaTileResponse] {
        try await antennaTiles(bounds: bounds, zoom: zoom, market: market, operatorName: operatorName,
                               withAzimuth: withAzimuth, bands: bands, community: community, progress: onProgress)
    }

    private func antennaTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, withAzimuth: Bool, bands: Set<Int>, community: AntennaTileCommunity, progress: (@Sendable (MapTileProgress<AndroidAntennaTileResponse>) -> Void)?) async throws -> [AndroidAntennaTileResponse] {
        let bandKey = Self.bandCacheKey(bands)
        return try await fetchTiles(
            bounds: bounds,
            zoom: zoom,
            onProgress: progress,
            progressInterval: Self.antennaProgressInterval,
            cacheKey: { tile in
                // `antennas-v2` : la tuile porte désormais hasEnb/hasGnb et les
                // composants d'adresse. Cette version de clé distingue les
                // anciens contrats ; la purge actuelle vide aussi le disque.
                // Sans `community`, la clé d'avant : la tuile servie n'a pas changé.
                let key = "antennas-v2:\(market):\(operatorName):\(tile.z)/\(tile.x)/\(tile.y):az=\(withAzimuth):bands=\(bandKey)"
                return community == .off ? key : key + ":community=\(community.rawValue)"
            },
            endpoint: { tile in
                // « ORANGE,SFR » : plusieurs réseaux, que le serveur filtre avant de compter ses groupes.
                let several = operatorName.contains(",")
                var query = [
                    URLQueryItem(name: "market", value: market),
                    URLQueryItem(name: "operator", value: several ? "ALL" : operatorName),
                    URLQueryItem(name: "withAzimuth", value: withAzimuth ? "true" : "false")
                ]
                if several { query.append(URLQueryItem(name: "operators", value: operatorName)) }
                query.append(contentsOf: Self.bandQueryItems(bands))
                if community != .off { query.append(URLQueryItem(name: "community", value: community.rawValue)) }
                return APIEndpoint(
                    path: "/api/android/map/tiles/antennas/\(tile.z)/\(tile.x)/\(tile.y)",
                    query: query
                )
            }
        )
    }

    func speedtestTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, days: Int = 0, bands: Set<Int> = [], maxAge: TimeInterval? = nil) async throws -> [AndroidSpeedtestTileResponse] {
        // Pagination bornée : les limites restantes restent visibles dans stats.
        // Le plan couvre l'emprise entière en adaptant son niveau avant énumération.
        let tiles = try MapTilePlanner.plan(bounds: bounds, zoom: zoom).tiles
        let owner = api.credentials.snapshot()
        return try await Self.collectTiles(tiles, api: api, owner: owner) { [api, tileCache] tile in
            try await Self.fetchSpeedtestTilePaged(
                api: api, tileCache: tileCache, tile: tile, market: market,
                operatorName: operatorName, days: days, bands: bands, maxAge: maxAge,
                owner: owner
            )
        }
    }

    private static let speedtestPageSize = 5000
    private static let speedtestMaxPages = 4

    private static func fetchSpeedtestTilePaged(
        api: APIClient,
        tileCache: TileCache,
        tile: AndroidMapTile,
        market: String,
        operatorName: String,
        days: Int,
        bands: Set<Int>,
        maxAge: TimeInterval?,
        owner: CredentialStore.Snapshot
    ) async throws -> AndroidSpeedtestTileResponse {
        var merged: [AndroidSpeedtestMarker] = []
        var tileMeta: AndroidMapTile?
        var lastStats: AndroidSpeedtestStats?
        var offset = 0
        for _ in 0..<speedtestMaxPages {
            try Task.checkCancellation()
            guard api.credentials.isCurrent(owner) else { throw APIError.cancelled }
            let pageOffset = offset
            let key = "speedtests:\(market):\(operatorName):\(tile.z)/\(tile.x)/\(tile.y):days=\(days):bands=\(bandCacheKey(bands)):off=\(pageOffset)"
            let data = try await tileCache.data(for: key, maxAge: maxAge, validate: {
                _ = try MapTileAdmission.decode(AndroidSpeedtestTileResponse.self, from: $0, expectedTile: tile)
            }) {
                var query = [
                    URLQueryItem(name: "market", value: market),
                    URLQueryItem(name: "operator", value: operatorName),
                    URLQueryItem(name: "days", value: days <= 0 ? "all" : String(days)),
                    URLQueryItem(name: "limit", value: String(speedtestPageSize)),
                    URLQueryItem(name: "offset", value: String(pageOffset))
                ]
                query.append(contentsOf: bandQueryItems(bands))
                return try await api.requestData(
                    APIEndpoint(
                        path: "/api/android/map/tiles/speedtests/\(tile.z)/\(tile.x)/\(tile.y)",
                        query: query,
                        headers: ["Cache-Control": "no-cache"],
                        authenticated: false,
                        responseDeadline: .seconds(30)
                    ), expectedSessionID: owner.sessionID
                )
            }
            let page = try JSONDecoder.signalQuest.decode(AndroidSpeedtestTileResponse.self, from: data)
            tileMeta = page.tile
            lastStats = page.stats
            merged.append(contentsOf: page.markers)
            guard page.stats?.hasMore == true, let next = page.stats?.nextOffset, next > pageOffset else { break }
            offset = next
        }
        guard let tileMeta else { throw APIError.decoding("Missing speedtest tile page") }
        var seen = Set<String>()
        merged = merged.filter { seen.insert($0.id).inserted }
        let remaining = lastStats?.hasMore == true || lastStats?.truncated == true
        return AndroidSpeedtestTileResponse(tile: tileMeta, clusters: [], markers: merged,
            stats: AndroidSpeedtestStats(returnedCount: merged.count, hasMore: remaining,
                                          nextOffset: remaining ? lastStats?.nextOffset : nil, truncated: remaining))
    }

    func coverageTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, days: Int = 0, bands: Set<Int> = [], maxAge: TimeInterval? = nil) async throws -> [AndroidCoverageTileResponse] {
        try await coverageTiles(bounds: bounds, zoom: zoom, market: market, operatorName: operatorName, days: days, bands: bands, maxAge: maxAge, focus: nil)
    }

    /// Fraîcheur maximale d'une tuile de grille gardée sur l'appareil (D-N2-GRILLE).
    static let coverageGridMaxAge: TimeInterval = 5 * 60
    /// Fraîcheur visée pour une tuile de points (D-N2-TUILES) : la carte l'affiche
    /// d'abord depuis le cache, puis la revalide avec cet âge maximal.
    static let coveragePointsMaxAge: TimeInterval = 60

    func coverageTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, days: Int = 0, bands: Set<Int> = [], maxAge: TimeInterval? = nil, focus: AntennaCoverageFocus?) async throws -> [AndroidCoverageTileResponse] {
        try await coverageTiles(bounds: bounds, zoom: zoom, market: market, operatorName: operatorName, days: days, bands: bands, maxAge: maxAge, focus: focus, progress: nil)
    }

    func coverageTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, days: Int, bands: Set<Int>, maxAge: TimeInterval?, focus: AntennaCoverageFocus?, onProgress: @escaping @Sendable (MapTileProgress<AndroidCoverageTileResponse>) -> Void) async throws -> [AndroidCoverageTileResponse] {
        try await coverageTiles(bounds: bounds, zoom: zoom, market: market, operatorName: operatorName, days: days, bands: bands, maxAge: maxAge, focus: focus, progress: onProgress)
    }

    private func coverageTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, days: Int, bands: Set<Int>, maxAge: TimeInterval?, focus: AntennaCoverageFocus?, progress: (@Sendable (MapTileProgress<AndroidCoverageTileResponse>) -> Void)?) async throws -> [AndroidCoverageTileResponse] {
        let bandKey = Self.bandCacheKey(bands)
        // Le focus entre dans la CLÉ de cache : sans ça, la couverture isolée
        // d'un site servirait les tuiles déjà en cache pour « tout l'opérateur ».
        let focusKey = focus.map { "|focus=\($0.id)" } ?? ""
        // COV-DENSITY : un cran plus fin entre les zooms 10 et 11 seulement, où il fait
        // passer aux points bruts (plafonnés par tuile) ; voir `CoverageRenderPolicy.tileRequest`.
        let request = CoverageRenderPolicy.tileRequest(forZoom: zoom)
        return try await fetchTiles(
            bounds: bounds,
            zoom: zoom,
            detailBoost: request.detailBoost,
            maxTiles: request.tileBudget,
            onProgress: progress,
            // Par tuile : la grille du dézoom garde sa propre fraîcheur, 5 min au plus
            // (D-N2-GRILLE, 10/11, contre 60 min sur disque par défaut), que seul un
            // rafraîchissement forcé (0) contourne ; une revalidation des points à 60 s
            // ne la redemande donc pas. Les tuiles de points suivent l'appelant.
            tileMaxAge: { tile in
                guard tile.z < CoverageRenderPolicy.rawPointsFromZoom else { return maxAge }
                return maxAge == 0 ? 0 : Self.coverageGridMaxAge
            },
            cacheKey: { tile in
                // Le z fait partie de la clé, donc detail/limit (dérivés du z)
                // sont couverts ; days et bandes doivent être explicites.
                "coverage-bands-v3:\(market):\(operatorName):\(tile.z)/\(tile.x)/\(tile.y):days=\(days):bands=\(bandKey)\(focusKey)"
            },
            endpoint: { tile in
                var query = [
                    URLQueryItem(name: "market", value: market),
                    URLQueryItem(name: "operator", value: operatorName),
                    URLQueryItem(name: "days", value: days <= 0 ? "all" : String(days))
                ]
                query.append(contentsOf: Self.bandQueryItems(bands))
                // Couverture isolée : le backend croise eNB et gNB en OU.
                if let focus { query.append(contentsOf: focus.queryItems) }
                // Points bruts dès le « zoom ville » (z11) ; grille en dessous, servie
                // depuis le cache du serveur (~150 ms au p95, contre 2 s et plus pour
                // overview, calculé à chaque appel : N2-3a, 10/11). Seuil iOS
                // uniquement — Android garde sa propre constante (z13).
                if tile.z < CoverageRenderPolicy.rawPointsFromZoom {
                    query.append(URLQueryItem(name: "detail", value: "grid"))
                } else {
                    query.append(URLQueryItem(name: "limit", value: String(CoverageRenderPolicy.pointCapPerTile)))
                }
                return APIEndpoint(
                    path: "/api/android/map/tiles/coverage/\(tile.z)/\(tile.x)/\(tile.y)",
                    query: query,
                    authenticated: false
                )
            },
            validate: { try CoverageRenderPolicy.validate($0, selectedBands: bands) }
        )
    }

    func communitySiteTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String, includeObserved: Bool, bands: Set<Int> = []) async throws -> [AndroidCommunitySiteTileResponse] {
        let bandKey = Self.bandCacheKey(bands)
        return try await fetchTiles(
            bounds: bounds,
            zoom: zoom,
            cacheKey: { tile in
                "community-sites:\(market):\(operatorName):obs\(includeObserved ? 1 : 0):bands=\(bandKey):\(tile.z)/\(tile.x)/\(tile.y)"
            },
            endpoint: { tile in
                var query = [
                    URLQueryItem(name: "market", value: market),
                    URLQueryItem(name: "operator", value: operatorName),
                    // Le backend inclut les cellules observées par défaut ;
                    // on ne restreint qu'en envoyant explicitement « false ».
                    URLQueryItem(name: "includeObserved", value: includeObserved ? "true" : "false")
                ]
                query.append(contentsOf: Self.bandQueryItems(bands))
                return APIEndpoint(
                    path: "/api/android/map/tiles/community-sites/\(tile.z)/\(tile.x)/\(tile.y)",
                    query: query
                )
            }
        )
    }

    /// Sites ajoutés à la main par les membres.
    ///
    /// Pas de filtre `bands` ni `includeObserved` : la route n'accepte que
    /// `market` et `operator`. Et pas de garde de marché côté client — c'est la
    /// seule couche d'antennes qui existe là où il n'y a pas d'open data.
    /// Sites ajoutés : très peu nombreux (6 en France, 841 au plus dans une tuile, au
    /// Luxembourg, relevé du 21/11), mais demandés sur la même grille que les antennes,
    /// presque toujours vide (audit perf, C10 : 100 réponses vides sur 126). Dès le
    /// zoom 9, tuiles plus grossières (deux crans à partir du zoom 10), jamais sous z8,
    /// où une tuile reste sous le plafond serveur de 800 sites (695 au plus) ; sous le
    /// zoom 9, rien ne change.
    static let customSiteFloorZoom = 8

    static func customSiteDetailBoost(forZoom zoom: Double) -> Int {
        guard zoom.isFinite else { return 0 }
        let base = Int(min(16, max(0, floor(zoom))))
        guard base > customSiteFloorZoom else { return 0 }
        return max(customSiteFloorZoom, base - 2) - base
    }

    func customSiteTiles(bounds: MapBounds, zoom: Double, market: String, operatorName: String) async throws -> [AndroidCustomSiteTileResponse] {
        try await fetchTiles(
            bounds: bounds,
            zoom: zoom,
            detailBoost: Self.customSiteDetailBoost(forZoom: zoom),
            cacheKey: { tile in "custom-sites:\(market):\(operatorName):\(tile.z)/\(tile.x)/\(tile.y)" },
            endpoint: { tile in
                APIEndpoint(
                    path: "/api/android/map/tiles/custom-sites/\(tile.z)/\(tile.x)/\(tile.y)",
                    query: [
                        URLQueryItem(name: "market", value: market),
                        URLQueryItem(name: "operator", value: operatorName)
                    ]
                )
            }
        )
    }

    private func fetchTiles<T: MapTilePayload>(
        bounds: MapBounds,
        zoom: Double,
        detailBoost: Int = 0,
        maxTiles: Int = 24,
        maxAge: TimeInterval? = nil,
        onProgress: (@Sendable (MapTileProgress<T>) -> Void)? = nil,
        progressInterval: Duration = MapSnapshotService.progressInterval,
        tileMaxAge: (@Sendable (AndroidMapTile) -> TimeInterval?)? = nil,
        cacheKey: @escaping @Sendable (AndroidMapTile) -> String,
        endpoint: @escaping @Sendable (AndroidMapTile) -> APIEndpoint,
        validate: @escaping @Sendable (T) throws -> Void = { _ in }
    ) async throws -> [T] {
        let tiles = try MapTilePlanner.plan(bounds: bounds, zoom: zoom,
                                             detailBoost: detailBoost, tileBudget: maxTiles).tiles
        let owner = api.credentials.snapshot()
        return try await Self.collectTiles(tiles, api: api, owner: owner, onProgress: onProgress, progressInterval: progressInterval) { [api, tileCache] tile in
            let data = try await tileCache.data(for: cacheKey(tile), maxAge: tileMaxAge.map { $0(tile) } ?? maxAge, validate: {
                let value = try MapTileAdmission.decode(T.self, from: $0, expectedTile: tile)
                try validate(value)
            }) {
                var request = endpoint(tile)
                request.headers["Cache-Control"] = "no-cache"
                request.responseDeadline = .seconds(30)
                return try await api.requestData(request, expectedSessionID: owner.sessionID)
            }
            return try JSONDecoder.signalQuest.decode(T.self, from: data)
        }
    }

    /// Délai avant de montrer les tuiles déjà reçues d'un lot, puis entre deux envois (C13).
    /// Un lot servi plus vite reste publié d'un seul coup, comme avant.
    static let progressInterval: Duration = .milliseconds(400)
    /// Les antennes sont légères et attendues : premier envoi plus tôt, pour qu'une tuile en
    /// retard ne retienne pas les autres (retour d'Alexandre du 25/12).
    static let antennaProgressInterval: Duration = .milliseconds(150)

    /// Réveil du suivi d'un lot : une tâche du groupe, d'index négatif, jamais une tuile.
    private struct ProgressWake: Error {}

    static func collectTiles<T: MapTilePayload>(
        _ tiles: [AndroidMapTile], api: APIClient, owner: CredentialStore.Snapshot,
        onProgress: (@Sendable (MapTileProgress<T>) -> Void)? = nil,
        progressInterval: Duration = MapSnapshotService.progressInterval,
        fetch: @escaping @Sendable (AndroidMapTile) async throws -> T
    ) async throws -> [T] {
        try Task.checkCancellation()
        guard api.credentials.isCurrent(owner) else { throw APIError.cancelled }
        return try await withThrowingTaskGroup(of: (Int, Result<T, Error>).self) { group in
            for (index, tile) in tiles.enumerated() {
                group.addTask {
                    do {
                        try Task.checkCancellation()
                        guard api.credentials.isCurrent(owner) else { throw APIError.cancelled }
                        let value = try await fetch(tile)
                        try Task.checkCancellation()
                        guard api.credentials.isCurrent(owner) else { throw APIError.cancelled }
                        return (index, .success(value))
                    } catch {
                        // Cancellation (including cache invalidation or account
                        // replacement) invalidates the batch, never just one tile.
                        guard !error.isCancellation, !Task.isCancelled,
                              api.credentials.isCurrent(owner) else { throw APIError.cancelled }
                        return (index, .failure(error))
                    }
                }
            }
            var results: [(Int, Result<T, Error>)] = []
            // C13 : passé `progressInterval`, les tuiles reçues partent à l'appelant, puis au
            // plus une fois par intervalle ; le réveil est annulé dès la dernière tuile.
            let clock = ContinuousClock()
            var lastProgress = clock.now
            var wakePending = false
            var unpublished = false
            if onProgress != nil, !tiles.isEmpty {
                wakePending = true
                group.addTask {
                    try? await Task.sleep(for: progressInterval)
                    return (-1, .failure(ProgressWake()))
                }
            }
            for try await result in group {
                if result.0 >= 0 {
                    results.append(result)
                    if results.count == tiles.count { group.cancelAll(); break }
                    if case .success = result.1 { unpublished = true }
                } else {
                    wakePending = false
                }
                guard let onProgress, unpublished else { continue }
                let elapsed = clock.now - lastProgress
                if elapsed >= progressInterval {
                    unpublished = false
                    lastProgress = clock.now
                    let received = results.sorted { $0.0 < $1.0 }.compactMap { try? $0.1.get() }
                    onProgress(MapTileProgress(received: received, requested: tiles))
                } else if !wakePending {
                    wakePending = true
                    let delay = progressInterval - elapsed
                    group.addTask {
                        try? await Task.sleep(for: delay)
                        return (-1, .failure(ProgressWake()))
                    }
                }
            }
            try Task.checkCancellation()
            guard api.credentials.isCurrent(owner) else { throw APIError.cancelled }
            var successful: [T] = []
            var failed: [AndroidMapTile] = []
            var firstError: Error?
            for (index, result) in results.sorted(by: { $0.0 < $1.0 }) {
                switch result {
                case .success(let value): successful.append(value)
                case .failure(let error):
                    failed.append(tiles[index])
                    firstError = firstError ?? error
                }
            }
            if let firstError {
                throw MapTileBatchFailure(requestedTiles: tiles, successfulTiles: successful,
                                          failedTiles: failed, cause: firstError)
            }
            return successful
        }
    }

    /// Supprime les tuiles persistées et invalide les réponses antérieures.
    /// Utilisé après une mutation de visibilité ou un changement de contrat.
    func invalidateTiles() async {
        async let tiles: Void = tileCache.removeAll()
        async let social: Void = socialCache.removeAll()
        async let feeds: Void = feedCache.removeAll()
        _ = await (tiles, social, feeds)
    }

    private struct AvailableTile<Value: Decodable>: Decodable {
        let value: Value
        private enum CodingKeys: String, CodingKey { case degraded }
        init(from decoder: Decoder) throws {
            let flags = try decoder.container(keyedBy: CodingKeys.self)
            if try flags.decodeIfPresent(Bool.self, forKey: .degraded) == true {
                throw APIError.http(status: 503, code: "DATABASE_UNAVAILABLE",
                    message: "Données cartographiques temporairement indisponibles", requestId: nil, retryAfter: 15)
            }
            value = try Value(from: decoder)
        }
    }

    private static func bandQueryItems(_ bands: Set<Int>) -> [URLQueryItem] {
        let values = bands.sorted()
        guard !values.isEmpty else { return [] }
        let bandValue = values.map(String.init).joined(separator: ",")
        var items = [
            URLQueryItem(name: "bands", value: bandValue),
            URLQueryItem(name: "band", value: bandValue),
            URLQueryItem(name: "frequencyBands", value: bandValue)
        ]
        let frequencyValue = values.compactMap(frequencyMHz(forBand:)).map(String.init).joined(separator: ",")
        if !frequencyValue.isEmpty {
            items.append(URLQueryItem(name: "frequencies", value: frequencyValue))
            items.append(URLQueryItem(name: "frequency", value: frequencyValue))
        }
        return items
    }

    private static func bandCacheKey(_ bands: Set<Int>) -> String {
        bands.isEmpty ? "all" : bands.sorted().map(String.init).joined(separator: "-")
    }

    private static func frequencyMHz(forBand band: Int) -> Int? {
        switch band {
        case 1: return 2100
        case 3: return 1800
        case 7: return 2600
        case 20: return 800
        case 28: return 700
        case 78: return 3500
        default: return nil
        }
    }


}

extension SocialMapSnapshot {
    func displayItems(include filters: Set<MapDisplayItem.Kind>) -> [MapDisplayItem] {
        var items: [MapDisplayItem] = []
        if filters.contains(.friend) {
            items += friends.compactMap { friend in
                guard let location = friend.location else { return nil }
                return MapDisplayItem(
                    id: "friend-\(friend.id)",
                    kind: .friend,
                    title: friend.name ?? "Ami",
                    subtitle: friend.radio?.technology ?? friend.presence?.status ?? "Presence",
                    coordinate: CLLocationCoordinate2D(latitude: location.lat, longitude: location.lng),
                    metric: friend.radio?.operator
                )
            }
        }
        if filters.contains(.photo) {
            items += photos.compactMap { photo in
                guard let lat = photo.lat, let lng = photo.lng else { return nil }
                return MapDisplayItem(id: "photo-\(photo.id)", kind: .photo, title: "Photo", subtitle: photo.siteId ?? "Site", coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng), metric: nil)
            }
        }
        if filters.contains(.speedtest) {
            items += speedtests.compactMap { speedtest in
                guard let lat = speedtest.latitude, let lng = speedtest.longitude else { return nil }
                return MapDisplayItem(id: "speed-\(speedtest.id)", kind: .speedtest, title: "\(Int(speedtest.averageSpeed)) Mb/s", subtitle: speedtest.mobileOperator ?? speedtest.networkType ?? "Speedtest", coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng), metric: speedtest.uploadAvg.map { "\(Int($0)) up" })
            }
        }
        if filters.contains(.coverage) {
            items += coveragePoints.map { point in
                MapDisplayItem(id: "coverage-\(point.id)", kind: .coverage, title: point.technology ?? "Couverture", subtitle: point.rsrp.map { "\(Int($0)) dBm" } ?? "Signal serveur", coordinate: CLLocationCoordinate2D(latitude: point.lat, longitude: point.lng), metric: point.band.map { SQUnits.band($0, technology: point.technology) })
            }
        }
        if filters.contains(.validation) {
            items += validations.compactMap { validation in
                guard let lat = validation.lat, let lng = validation.lng else { return nil }
                return MapDisplayItem(id: "validation-\(validation.id)", kind: .validation, title: validation.value ?? "Validation", subtitle: validation.operator ?? validation.siteId ?? "Site", coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng), metric: validation.type)
            }
        }
        if filters.contains(.session) {
            items += sessions.compactMap { session in
                guard let lat = session.lat, let lng = session.lng else { return nil }
                return MapDisplayItem(id: "session-\(session.id)", kind: .session, title: session.isActive == true ? "Session active" : "Session", subtitle: "\(session.totalPoints ?? 0) points", coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng), metric: session.technologiesDetected.first)
            }
        }
        return items
    }

    static let empty = SocialMapSnapshot(
        timestamp: Date(),
        friends: [],
        photos: [],
        validations: [],
        sessions: [],
        coveragePoints: [],
        speedtests: [],
        photosCount: 0,
        validationsCount: 0,
        sessionsCount: 0,
        coveragePointsCount: 0,
        speedtestsCount: 0,
        rawCoveragePointsCount: 0,
        logicalCoveragePointsCount: 0
    )

    static let demo = SocialMapSnapshot(
        timestamp: Date(),
        friends: [],
        photos: [],
        validations: [],
        sessions: [],
        coveragePoints: [],
        speedtests: [
            SocialSpeedtestLive(id: "demo-speed-1", userId: nil, latitude: 48.8566, longitude: 2.3522, averageSpeed: 412, uploadAvg: 64, pingAvg: 18, timestamp: Date(), networkType: "CELLULAR", mobileOperator: "SignalQuest"),
            SocialSpeedtestLive(id: "demo-speed-2", userId: nil, latitude: 48.8666, longitude: 2.3422, averageSpeed: 228, uploadAvg: 42, pingAvg: 24, timestamp: Date(), networkType: "WIFI", mobileOperator: "iOS demo")
        ],
        photosCount: 0,
        validationsCount: 0,
        sessionsCount: 0,
        coveragePointsCount: 0,
        speedtestsCount: 2,
        rawCoveragePointsCount: 0,
        logicalCoveragePointsCount: 0
    )
}

/// Listes de carte au périmètre d'un marché entier (incidents opérateurs, sites
/// prévus) : la réponse ne dépend pas du cadrage et le serveur la déclare valable
/// 5 min (`max-age=300`), mais APIClient ignore le cache HTTP (isolation des
/// comptes). Sans ce cache, chaque déplacement de carte retéléchargeait la liste
/// entière : 115,8 Kio, 21 fois en 7 min (audit perf du 21/11). Seules les
/// réponses complètes y entrent, pour qu'une source en panne soit redemandée au
/// geste suivant ; `removeAll` (rechargement forcé) fait foi sur les lectures en vol.
private actor MapFeedCache {
    private struct Entry {
        let createdAt: Date
        let value: any Sendable
    }
    /// Peu de clés possibles (marché × opérateur × territoire × bandes) ; au-delà,
    /// on repart de zéro plutôt que de tenir un ordre d'accès.
    private static let entryLimit = 16
    private let ttl: TimeInterval
    private let now: @Sendable () -> Date
    private var entries: [String: Entry] = [:]
    private var generation = 0

    init(ttl: TimeInterval, now: @escaping @Sendable () -> Date = { Date() }) {
        self.ttl = ttl
        self.now = now
    }

    func currentGeneration() -> Int { generation }

    func value<T: Sendable>(_ type: T.Type, for key: String) -> T? {
        guard let entry = entries[key] else { return nil }
        let age = now().timeIntervalSince(entry.createdAt)
        guard ttl > 0, age >= 0, age <= ttl, let value = entry.value as? T else {
            entries[key] = nil
            return nil
        }
        return value
    }

    /// N'écrit rien si un `removeAll` est passé depuis le début de la lecture.
    func store<T: Sendable>(_ value: T, for key: String, generation readGeneration: Int) {
        guard ttl > 0, readGeneration == generation else { return }
        if entries[key] == nil, entries.count >= Self.entryLimit { entries.removeAll() }
        entries[key] = Entry(createdAt: now(), value: value)
    }

    func removeAll() {
        generation &+= 1
        entries.removeAll()
    }
}

extension MapSnapshotServicing {
    func plannedSitesLayer(market: String, operatorName: String, territory: String?, bands: Set<Int>) async throws -> MapFeedResult<PlannedSiteLive> {
        MapFeedResult(sites: try await plannedSites(market: market, operatorName: operatorName, territory: territory, bands: bands))
    }
    /// Doublures : la liste du marché, que l'appelant filtre de toute façon par distance.
    func plannedSitesLayer(market: String, operatorName: String, near bounds: MapBounds) async throws -> MapFeedResult<PlannedSiteLive> {
        try await plannedSitesLayer(market: market, operatorName: operatorName, territory: nil, bands: [])
    }
    func outageSitesLayer(market: String, operatorName: String, territory: String?, bands: Set<Int>) async throws -> MapFeedResult<OutageSiteLive> {
        MapFeedResult(sites: try await outageSites(market: market, operatorName: operatorName, territory: territory, bands: bands))
    }
}
