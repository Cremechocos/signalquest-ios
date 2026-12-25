import Foundation
import CoreLocation

struct SocialMapSnapshot: Codable, Equatable {
    let timestamp: Date?
    let friends: [SocialFriendLive]
    let photos: [SocialPhotoLive]
    let validations: [SocialValidationLive]
    let sessions: [SocialSessionLive]
    let coveragePoints: [SocialCoveragePointLive]
    let speedtests: [SocialSpeedtestLive]
    let photosCount: Int
    let validationsCount: Int
    let sessionsCount: Int
    let coveragePointsCount: Int
    let speedtestsCount: Int
    let rawCoveragePointsCount: Int?
    let logicalCoveragePointsCount: Int?
}

struct SocialPresence: Codable, Equatable {
    let status: String?
    let customStatus: String?
    let lastSeenAt: Date?
    let isOnline: Bool?
}

struct SocialLiveLocation: Codable, Equatable {
    let lat: Double
    let lng: Double
    let accuracy: Double?
    let heading: Double?
    let speed: Double?
    let updatedAt: Date?
}

struct SocialRadioSnapshot: Codable, Equatable {
    let technology: String?
    let rsrp: Double?
    let rsrq: Double?
    let snr: Double?
    let pci: Int?
    let enb: String?
    let gnb: String?
    let cellId: String?
    let band: Int?
    let `operator`: String?
    let city: String?
    let updatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case technology, rsrp, rsrq, snr, pci, enb, gnb, cellId, band, city, updatedAt
        case `operator` = "operator"
    }
}

struct SocialPrivacySettings: Codable, Equatable {
    let shareLiveLocationWithFriends: Bool?
    let shareRadioDataWithFriends: Bool?
    let shareSessionsWithFriends: Bool?
    let sharePhotosOnFriendMap: Bool?
    let lastSeenVisibility: String?
    let messageRequestPolicy: String?
}

struct SocialFriendLive: Codable, Identifiable, Equatable {
    let id: String
    let name: String?
    let avatarUrl: URL?
    let presence: SocialPresence?
    let location: SocialLiveLocation?
    let radio: SocialRadioSnapshot?
    let privacy: SocialPrivacySettings?

    enum CodingKeys: String, CodingKey { case id, name, avatarUrl, presence, location, radio, privacy }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        name = c.decodeFlexibleString(forKey: .name)
        avatarUrl = c.decodeLossyURL(forKey: .avatarUrl)
        presence = try c.decodeIfPresent(SocialPresence.self, forKey: .presence)
        location = try c.decodeIfPresent(SocialLiveLocation.self, forKey: .location)
        radio = try c.decodeIfPresent(SocialRadioSnapshot.self, forKey: .radio)
        privacy = try c.decodeIfPresent(SocialPrivacySettings.self, forKey: .privacy)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(avatarUrl, forKey: .avatarUrl)
        try c.encodeIfPresent(presence, forKey: .presence)
        try c.encodeIfPresent(location, forKey: .location)
        try c.encodeIfPresent(radio, forKey: .radio)
        try c.encodeIfPresent(privacy, forKey: .privacy)
    }

    /// Init mémberwise (le `init(from:)` custom empêche sa synthèse) — utilisé par
    /// les tests et l'injection de démo QA.
    init(
        id: String,
        name: String?,
        avatarUrl: URL?,
        presence: SocialPresence?,
        location: SocialLiveLocation?,
        radio: SocialRadioSnapshot?,
        privacy: SocialPrivacySettings?
    ) {
        self.id = id
        self.name = name
        self.avatarUrl = avatarUrl
        self.presence = presence
        self.location = location
        self.radio = radio
        self.privacy = privacy
    }
}

extension SocialFriendLive {
    /// Statut de présence dérivé (backend `presence.status` + `isOnline`).
    var presenceStatus: SocialPresenceStatus {
        if let raw = presence?.status?.lowercased(),
           let status = SocialPresenceStatus(rawValue: raw) {
            // « Absent » de la veille : sans visite ni position récente, il ne dit plus rien.
            if status == .away || status == .dnd, presence?.wasSeenRecently() != true, hasStaleLocation() { return .offline }
            return status
        }
        return presence?.isOnline == true ? .online : .offline
    }

    /// Vrai quand la dernière position remonte à plus de `maxAge` (défaut 3 min,
    /// = TTL serveur). Un ami « périmé » est rendu estompé sur la carte.
    func hasStaleLocation(maxAge: TimeInterval = 180, now: Date = Date()) -> Bool {
        guard location != nil else { return false }
        guard let updatedAt = location?.updatedAt else { return true }
        return now.timeIntervalSince(updatedAt) > maxAge
    }

    /// Au-delà de 15 minutes, une position conservée en cache ne doit plus être
    /// présentée comme une localisation actuelle, même si le flux est interrompu.
    func hasExpiredLocation(maxAge: TimeInterval = 15 * 60, now: Date = Date()) -> Bool {
        guard location != nil else { return false }
        guard let updatedAt = location?.updatedAt else { return true }
        return now.timeIntervalSince(updatedAt) > maxAge
    }
}

struct SocialPhotoLive: Codable, Identifiable, Equatable {
    let id: String
    let userId: String?
    let siteId: String?
    let lat: Double?
    let lng: Double?
    let imageUrl: URL?
    let thumbnailUrl: URL?
    let uploadedAt: Date?
    let description: String?

    enum CodingKeys: String, CodingKey { case id, userId, siteId, lat, lng, latitude, longitude, imageUrl, thumbnailUrl, uploadedAt, description }

    init(id: String, userId: String?, siteId: String?, lat: Double?, lng: Double?, imageUrl: URL?, thumbnailUrl: URL?, uploadedAt: Date?, description: String?) {
        self.id = id
        self.userId = userId
        self.siteId = siteId
        self.lat = lat
        self.lng = lng
        self.imageUrl = imageUrl
        self.thumbnailUrl = thumbnailUrl
        self.uploadedAt = uploadedAt
        self.description = description
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        userId = c.decodeFlexibleString(forKey: .userId)
        siteId = c.decodeFlexibleString(forKey: .siteId)
        lat = (try? c.decodeIfPresent(Double.self, forKey: .lat)) ?? (try? c.decodeIfPresent(Double.self, forKey: .latitude))
        lng = (try? c.decodeIfPresent(Double.self, forKey: .lng)) ?? (try? c.decodeIfPresent(Double.self, forKey: .longitude))
        imageUrl = c.decodeLossyURL(forKey: .imageUrl)
        thumbnailUrl = c.decodeLossyURL(forKey: .thumbnailUrl)
        uploadedAt = try c.decodeIfPresent(Date.self, forKey: .uploadedAt)
        description = c.decodeFlexibleString(forKey: .description)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(userId, forKey: .userId)
        try c.encodeIfPresent(siteId, forKey: .siteId)
        try c.encodeIfPresent(lat, forKey: .lat)
        try c.encodeIfPresent(lng, forKey: .lng)
        try c.encodeIfPresent(imageUrl, forKey: .imageUrl)
        try c.encodeIfPresent(thumbnailUrl, forKey: .thumbnailUrl)
        try c.encodeIfPresent(uploadedAt, forKey: .uploadedAt)
        try c.encodeIfPresent(description, forKey: .description)
    }
}

struct SocialValidationLive: Codable, Identifiable, Equatable {
    let id: String
    let userId: String?
    let siteId: String?
    let lat: Double?
    let lng: Double?
    let type: String?
    let value: String?
    let pci: String?
    let cellId: String?
    let `operator`: String?
    let createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, userId, siteId, lat, lng, type, value, pci, cellId, createdAt
        case `operator` = "operator"
    }
}

struct SocialSessionLive: Codable, Identifiable, Equatable {
    let id: String
    let userId: String?
    let lat: Double?
    let lng: Double?
    let startTime: Date?
    let endTime: Date?
    let isActive: Bool?
    let totalPoints: Int?
    let distance: Double?
    let technologiesDetected: [String]
}

struct SocialCoveragePointLive: Codable, Identifiable, Equatable {
    let id: String
    let pointGroupId: String?
    let userId: String?
    let sessionId: String?
    let lat: Double
    let lng: Double
    let rsrp: Double?
    let technology: String?
    let band: Int?
    let timestamp: Date?
}

struct SocialSpeedtestLive: Codable, Identifiable, Equatable {
    let id: String
    let userId: String?
    let latitude: Double?
    let longitude: Double?
    let averageSpeed: Double
    let uploadAvg: Double?
    let pingAvg: Double?
    let timestamp: Date?
    let networkType: String?
    let mobileOperator: String?

    enum CodingKeys: String, CodingKey {
        case id, userId, latitude, longitude, lat, lng, averageSpeed, downloadSpeed, uploadAvg, pingAvg, timestamp, networkType, mobileOperator
    }

    init(
        id: String,
        userId: String?,
        latitude: Double?,
        longitude: Double?,
        averageSpeed: Double,
        uploadAvg: Double?,
        pingAvg: Double?,
        timestamp: Date?,
        networkType: String?,
        mobileOperator: String?
    ) {
        self.id = id
        self.userId = userId
        self.latitude = latitude
        self.longitude = longitude
        self.averageSpeed = averageSpeed
        self.uploadAvg = uploadAvg
        self.pingAvg = pingAvg
        self.timestamp = timestamp
        self.networkType = networkType
        self.mobileOperator = mobileOperator
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        userId = c.decodeFlexibleString(forKey: .userId)
        latitude = (try? c.decodeIfPresent(Double.self, forKey: .latitude)) ?? (try? c.decodeIfPresent(Double.self, forKey: .lat))
        longitude = (try? c.decodeIfPresent(Double.self, forKey: .longitude)) ?? (try? c.decodeIfPresent(Double.self, forKey: .lng))
        averageSpeed = (try? c.decodeIfPresent(Double.self, forKey: .averageSpeed))
            ?? (try? c.decodeIfPresent(Double.self, forKey: .downloadSpeed))
            ?? 0
        uploadAvg = try c.decodeIfPresent(Double.self, forKey: .uploadAvg)
        pingAvg = try c.decodeIfPresent(Double.self, forKey: .pingAvg)
        timestamp = try c.decodeIfPresent(Date.self, forKey: .timestamp)
        networkType = c.decodeFlexibleString(forKey: .networkType)
        mobileOperator = c.decodeFlexibleString(forKey: .mobileOperator)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(userId, forKey: .userId)
        try c.encodeIfPresent(latitude, forKey: .latitude)
        try c.encodeIfPresent(longitude, forKey: .longitude)
        try c.encode(averageSpeed, forKey: .averageSpeed)
        try c.encodeIfPresent(uploadAvg, forKey: .uploadAvg)
        try c.encodeIfPresent(pingAvg, forKey: .pingAvg)
        try c.encodeIfPresent(timestamp, forKey: .timestamp)
        try c.encodeIfPresent(networkType, forKey: .networkType)
        try c.encodeIfPresent(mobileOperator, forKey: .mobileOperator)
    }
}

/// Statut d'activation d'un site prévisionnel, croisé côté backend avec le
/// référentiel ANFR — identique au contrat Android (`activation.status`).
/// `active` : toutes les technos prévues sont en service. `upgradePending` :
/// site en service mais une bande prévue (ex. 5G 3500) pas encore allumée.
/// `declared` : station enregistrée sans émetteur actif. `planned` : pas
/// (encore) construit. Toute valeur inconnue retombe sur `.planned`.
enum PlannedActivationStatus: String, Equatable, Sendable, CaseIterable {
    case active
    case upgradePending
    case declared
    case planned

    init(apiValue: String?) {
        switch apiValue?.lowercased() {
        case "active": self = .active
        case "upgrade_pending", "upgradepending": self = .upgradePending
        case "declared": self = .declared
        default: self = .planned
        }
    }

    /// Le site émet déjà (au moins partiellement) sur le terrain.
    var isOnAir: Bool { self == .active || self == .upgradePending }
}

struct PlannedSiteActivation: Decodable, Equatable, Sendable {
    let status: PlannedActivationStatus
    let matchType: String?
    let activeTechnologies: [String]
    let plannedTechnologies: [String]
    let confirmedTechnologies: [String]
    let pendingTechnologies: [String]
    /// Distance (m) entre le point prévisionnel et l'antenne ANFR appariée.
    let distanceM: Double?
    /// Dernière mise en service connue de l'antenne appariée (date jour-seul).
    let lastInServiceDate: Date?
    /// Support et station ANFR appariés (même station, ou le plus proche si
    /// `matchType` vaut `proximity`) : ils donnent l'adresse postale du site.
    let supId: String?
    let anfrStationId: String?

    enum CodingKeys: String, CodingKey {
        case status, matchType, activeTechnologies, plannedTechnologies, confirmedTechnologies, pendingTechnologies, distanceM, lastInServiceDate
        case supId, anfrStationId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = PlannedActivationStatus(apiValue: try? c.decodeIfPresent(String.self, forKey: .status))
        matchType = c.decodeFlexibleString(forKey: .matchType)
        activeTechnologies = c.decodeLossyArray([String].self, forKey: .activeTechnologies)
        plannedTechnologies = c.decodeLossyArray([String].self, forKey: .plannedTechnologies)
        confirmedTechnologies = c.decodeLossyArray([String].self, forKey: .confirmedTechnologies)
        pendingTechnologies = c.decodeLossyArray([String].self, forKey: .pendingTechnologies)
        distanceM = (try? c.decodeIfPresent(Double.self, forKey: .distanceM)) ?? nil
        lastInServiceDate = (try? c.decodeIfPresent(Date.self, forKey: .lastInServiceDate)) ?? nil
        supId = c.decodeFlexibleString(forKey: .supId)
        anfrStationId = c.decodeFlexibleString(forKey: .anfrStationId)
    }
}

struct PlannedSiteLive: Decodable, MapFeedSite, Equatable, Sendable {
    let id: String
    let sourceId: String?
    let `operator`: String?
    let lat: Double?
    let lon: Double?
    let codeSite: String?
    let idStation: String?
    let plannedKey: String?
    let referenceId: String?
    let departement: String?
    let commune: String?
    let market: String?
    let insee: String?
    let date5g: Date?
    let sourceUpdatedAt: Date?
    let technologies: [String]
    /// Croisement ANFR (active / upgrade en attente / déclarée / prévue), comme Android.
    let activation: PlannedSiteActivation?

    enum CodingKeys: String, CodingKey {
        case sourceId
        case `operator` = "operator"
        case lat, lon, codeSite, idStation, plannedKey, referenceId, departement, commune, market, insee, date5g, sourceUpdatedAt, technologies, activation
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sourceId = try c.decodeIfPresent(String.self, forKey: .sourceId)
        `operator` = try c.decodeIfPresent(String.self, forKey: .operator)
        lat = try c.decodeIfPresent(Double.self, forKey: .lat)
        lon = try c.decodeIfPresent(Double.self, forKey: .lon)
        codeSite = c.decodeFlexibleString(forKey: .codeSite)
        idStation = c.decodeFlexibleString(forKey: .idStation)
        plannedKey = c.decodeFlexibleString(forKey: .plannedKey)
        referenceId = c.decodeFlexibleString(forKey: .referenceId)
        departement = c.decodeFlexibleString(forKey: .departement)
        commune = try c.decodeIfPresent(String.self, forKey: .commune)
        market = c.decodeFlexibleString(forKey: .market)
        insee = c.decodeFlexibleString(forKey: .insee)
        // Décodage TOLÉRANT : un format de date inattendu ne doit jamais faire
        // échouer tout le tableau de sites prévisionnels (cf. bug couche vide).
        date5g = (try? c.decodeIfPresent(Date.self, forKey: .date5g)) ?? nil
        sourceUpdatedAt = (try? c.decodeIfPresent(Date.self, forKey: .sourceUpdatedAt)) ?? nil
        if let array = try? c.decodeIfPresent([String].self, forKey: .technologies) {
            technologies = array
        } else if let object = try? c.decodeIfPresent([String: Bool].self, forKey: .technologies) {
            technologies = object.filter(\.value).map(\.key).sorted()
        } else {
            technologies = []
        }
        activation = try? c.decodeIfPresent(PlannedSiteActivation.self, forKey: .activation)
        id = plannedKey ?? referenceId ?? idStation ?? codeSite ?? UUID().uuidString
    }
}

struct PlannedSitesResponse: Decodable, Equatable {
    let sites: [PlannedSiteLive]
    let availability: MapFeedAvailability
    private enum CodingKeys: String, CodingKey { case sites }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // IOS-018 : clé exigée, puis élément par élément : un site mal formé ne vide plus la couche.
        guard c.contains(.sites) else {
            throw DecodingError.keyNotFound(CodingKeys.sites, .init(codingPath: c.codingPath, debugDescription: "sites"))
        }
        sites = c.decodeLossyArray([PlannedSiteLive].self, forKey: .sites)
        availability = try MapFeedAvailability(from: decoder)
    }
}

/// État d'un service réseau sur un site en panne (ex. « Data 4G » → « HS »).
struct OutageService: Equatable, Sendable {
    let label: String
    /// Statut brut backend : "HS" (hors service), "DE" (dégradé), "OK".
    let status: String
}

/// Une date de flux opérateur (ISO, « jour seul »…) rendue lisible dans la langue de l'app ; la
/// chaîne reçue si elle n'est pas reconnue, nil si elle est vide.
enum OutageFeedDate {
    static func display(_ raw: String?) -> String? {
        guard let raw else { return nil }
        return SignalFormatters.date(raw, includingTime: raw.contains("T") || raw.contains(":"))
    }
}

struct OutageSiteLive: Decodable, MapFeedSite, Equatable, Sendable {
    let id: String
    let sourceId: String?
    let `operator`: String?
    let siteId: String?
    let lat: Double?
    let lon: Double?
    let commune: String?
    let departement: String?
    /// Région servie par le flux d'incidents, affichée après le département dans la fiche.
    let region: String?
    /// "down" | "maintenance" | "degraded" (contrat `/api/android/map/incidents`).
    let issueType: String?
    let reason: String?
    let detail: String?
    let startedAt: String?
    let estimatedEnd: String?
    /// Services impactés (voix/data 2G→5G) avec leur statut, pour la sheet.
    let services: [OutageService]
    /// `${sourceId}:${code_site_op}` : la clé que portent les pannes rattachées
    /// (`operatorIncident.key`). Indépendante d'`id`, qui peut venir d'un autre champ.
    let incidentKey: String?
    /// Pannes communautaires ouvertes rattachées (OUTAGE-MERGE r1).
    let community: IncidentCommunity?
    /// Support trouvé à 120 m ou moins (OUTAGE-MERGE r1 §5). Absent = non trouvé.
    let support: IncidentSupport?
    /// Adresse approchée, seulement sans `support` (OUTAGE-MERGE r1.2).
    let approxAddress: IncidentApproxAddress?

    /// Libellé court affiché en métrique du marqueur.
    var status: String? { reason ?? issueType }

    enum CodingKeys: String, CodingKey {
        case sourceId
        // Clés `/api/android/map/incidents` : lat/lon minuscules, code_site_op,
        // issueType. On garde des replis (Lat/Lon majuscules, sup_id…) pour rester
        // robuste si la source bascule sur `/api/sites-hs`.
        case id, siteId, sup_id, codeSite, code_site_op
        case lat, latitude, Lat, lon, lng, longitude, Lon
        case commune, departement, region, issueType, raison, reason, detail, debut, fin_prev, status, updatedAt
        case community, site, approxAddress
        case voix2g = "2Gvoix", voix3g = "3Gvoix", voix4g = "4Gvoix"
        case data3g = "3Gdata", data4g = "4Gdata", data5g = "5Gdata"
        case `operator` = "operator"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sourceId = try c.decodeIfPresent(String.self, forKey: .sourceId)
        siteId = c.decodeFlexibleString(forKey: .code_site_op)
            ?? c.decodeFlexibleString(forKey: .siteId)
            ?? c.decodeFlexibleString(forKey: .sup_id)
            ?? c.decodeFlexibleString(forKey: .codeSite)
        let rawID = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? siteId ?? UUID().uuidString
        let codeSiteOp = c.decodeFlexibleString(forKey: .code_site_op)
        incidentKey = sourceId.flatMap { source in
            codeSiteOp.flatMap { source.isEmpty || $0.isEmpty ? nil : "\(source):\($0)" }
        }
        community = (try? c.decodeIfPresent(IncidentCommunity.self, forKey: .community)) ?? nil
        let support = (try? c.decodeIfPresent(IncidentSupport.self, forKey: .site)) ?? nil
        self.support = support
        approxAddress = support == nil ? ((try? c.decodeIfPresent(IncidentApproxAddress.self, forKey: .approxAddress)) ?? nil) : nil
        // Operator site codes are not globally unique across feed sources.
        id = sourceId.flatMap { $0.isEmpty ? nil : $0 + ":" + rawID } ?? rawID
        `operator` = try c.decodeIfPresent(String.self, forKey: .operator)
        lat = (try? c.decodeIfPresent(Double.self, forKey: .lat))
            ?? (try? c.decodeIfPresent(Double.self, forKey: .latitude))
            ?? (try? c.decodeIfPresent(Double.self, forKey: .Lat))
        lon = (try? c.decodeIfPresent(Double.self, forKey: .lon))
            ?? (try? c.decodeIfPresent(Double.self, forKey: .lng))
            ?? (try? c.decodeIfPresent(Double.self, forKey: .longitude))
            ?? (try? c.decodeIfPresent(Double.self, forKey: .Lon))
        commune = try c.decodeIfPresent(String.self, forKey: .commune)
        departement = c.decodeFlexibleString(forKey: .departement)
        region = c.decodeFlexibleString(forKey: .region)
        issueType = c.decodeFlexibleString(forKey: .issueType)
        reason = c.decodeFlexibleString(forKey: .raison)
            ?? c.decodeFlexibleString(forKey: .reason)
            ?? c.decodeFlexibleString(forKey: .status)
        detail = c.decodeFlexibleString(forKey: .detail)
        startedAt = c.decodeFlexibleString(forKey: .debut)
        estimatedEnd = c.decodeFlexibleString(forKey: .fin_prev)

        let serviceFields: [(CodingKeys, String)] = [
            (.voix2g, "Voix 2G"), (.voix3g, "Voix 3G"), (.voix4g, "Voix 4G"),
            (.data3g, "Data 3G"), (.data4g, "Data 4G"), (.data5g, "Data 5G")
        ]
        services = serviceFields.compactMap { key, label in
            guard let raw = c.decodeFlexibleString(forKey: key)?.uppercased() else { return nil }
            // "NE" = non équipé ; on ne l'affiche pas.
            guard raw != "NE" else { return nil }
            return OutageService(label: label, status: raw)
        }
    }
}

struct OutageSitesResponse: Decodable, Equatable {
    let sites: [OutageSiteLive]
    let availability: MapFeedAvailability
    private enum CodingKeys: String, CodingKey { case sites }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // IOS-018 : clé exigée, puis élément par élément : un site mal formé ne vide plus la couche.
        guard c.contains(.sites) else {
            throw DecodingError.keyNotFound(CodingKeys.sites, .init(codingPath: c.codingPath, debugDescription: "sites"))
        }
        sites = c.decodeLossyArray([OutageSiteLive].self, forKey: .sites)
        availability = try MapFeedAvailability(from: decoder)
    }
}

/// Panne d'opérateur visée par une alerte (`zone_antenna_issue`, `favorite_antenna_issue`).
///
/// Le serveur la désigne par `code_site_op`, le code INTERNE de l'opérateur (« SI014946 »), jamais
/// par un numéro de site : la chercher parmi les antennes finissait sur « Site introuvable ». Elle
/// se retrouve dans le flux des pannes, le même que la couche de la carte.
struct OperatorOutageRequest: Equatable, Sendable {
    let codeSiteOp: String?
    /// Absents des alertes de zone envoyées avant le 21/12.
    let operatorKey: String?
    let market: String?
    /// Le site en panne, sinon la zone surveillée. nil quand la charge n'en porte aucun.
    let position: Coordinates?

    /// Sans opérateur, le même code peut exister chez un autre : la panne trouvée doit être voisine.
    static let maxDistanceWithoutOperator: CLLocationDistance = 50_000

    var feedMarket: String {
        market ?? (dromRegion == nil ? "FR" : "DROM")
    }
    var feedTerritory: String? {
        feedMarket.uppercased() == "DROM" ? dromRegion?.department : nil
    }
    private var dromRegion: DromRegion? {
        position.flatMap { DromRegion.from(latitude: $0.latitude, longitude: $0.longitude) }
    }

    func match(in outages: [OutageSiteLive]) -> OutageSiteLive? {
        guard let codeSiteOp else { return nil }
        let candidates = outages.filter { $0.siteId == codeSiteOp }
        guard let position else {
            return operatorKey != nil || candidates.count == 1 ? candidates.first : nil
        }
        let here = CLLocation(latitude: position.latitude, longitude: position.longitude)
        let ranked = candidates.map { outage in
            (outage, distance: outage.lat.flatMap { lat in
                outage.lon.map { here.distance(from: CLLocation(latitude: lat, longitude: $0)) }
            } ?? .infinity)
        }
        guard let nearest = ranked.min(by: { $0.distance < $1.distance }) else { return nil }
        return operatorKey != nil || nearest.distance <= Self.maxDistanceWithoutOperator ? nearest.0 : nil
    }

    /// Une position lue dans la charge, en texte ; 0/0 et les valeurs hors bornes n'en sont pas une.
    static func position(latitude: String?, longitude: String?) -> Coordinates? {
        guard let latitude = latitude.flatMap(Double.init), let longitude = longitude.flatMap(Double.init),
              (-90...90).contains(latitude), (-180...180).contains(longitude),
              latitude != 0 || longitude != 0 else { return nil }
        return Coordinates(latitude: latitude, longitude: longitude)
    }

    /// La position du lien carte d'une ligne de cloche (`/carte?lat=…&lng=…`) : celle du site.
    static func position(fromMapLink link: String?) -> Coordinates? {
        let query = link.flatMap(URLComponents.init(string:))?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        return position(latitude: value("lat"), longitude: value("lng") ?? value("lon"))
    }
}

/// Un incident déclaré par un OPÉRATEUR pour un site précis
/// (`GET /api/network-incidents/site`).
///
/// Distinct d'`OutageSiteLive`, qui porte la même matière lue par EMPRISE pour la couche carte :
/// celui-ci vient de la route par site, la seule qui réponde quand on ouvre une fiche antenne sans
/// avoir chargé la couche. Il porte en plus ce que `OutageSiteLive` ne peut pas dire — COMMENT
/// l'incident a été rapproché du pylône (`matchMethod`, `matchDistanceMeters`), parce que le
/// rapprochement est approximatif par construction et que la fiche doit pouvoir le nuancer.
///
/// ⚠️ Jamais fondu avec `CommunityOutage` : un opérateur qui déclare sa propre panne est une
/// parole de première main ; un signalement d'utilisateur est une observation à corroborer.
struct SiteOperatorIncident: Decodable, Identifiable, Equatable {
    /// Même clé que `SiteOutage.operatorIncidentKey` côté serveur : un incident se reconnaît
    /// d'une lecture à l'autre, ce qui permet de ne pas le compter deux fois.
    let incidentKey: String
    let `operator`: String
    /// « down » | « maintenance » | « degraded ».
    let issueType: String
    /// Le libellé de l'opérateur, tel qu'il l'écrit. Jamais retraduit — c'est sa parole.
    let raison: String?
    let detail: String?
    /// Dates telles que le flux les publie : formats hétérogènes d'un opérateur à l'autre, d'où
    /// le `String` brut que `OutageDetailSheet.formattedDate` sait déjà absorber.
    let startedAt: String?
    let expectedEndAt: String?
    let commune: String?
    let affectsVoice: Bool
    let affectsData: Bool
    /// `site_key` (égalité de code de site) ou `geo_120m` (rapprochement par distance).
    let matchMethod: String
    let matchDistanceMeters: Int?

    var id: String { incidentKey }

    /// Rapproché par la seule distance : la fiche doit le DIRE. Le code de site d'un opérateur
    /// n'est pas le `sup_id` de l'ANFR, si bien qu'en ville un incident peut désigner le pylône
    /// voisin. Le taire ferait passer une approximation pour une déclaration nominative.
    var isGeoMatch: Bool { matchMethod == "geo_120m" }
}

/// Réponse de `GET /api/network-incidents/site`.
///
/// `supported` et `available` disent deux choses différentes, et les confondre ferait afficher
/// « aucun incident » là où l'on ne sait rien : `supported = false` veut dire que le marché n'a
/// AUCUN flux d'incidents opérateurs (47 marchés sur 49) ; `available = false` veut dire que le
/// flux existe mais n'a pas pu être lu.
struct SiteOperatorIncidentsResponse: Decodable, Equatable {
    let supported: Bool
    let available: Bool
    let incidents: [SiteOperatorIncident]

    static let unsupported = SiteOperatorIncidentsResponse(supported: false, available: false, incidents: [])

    init(supported: Bool, available: Bool, incidents: [SiteOperatorIncident]) {
        self.supported = supported
        self.available = available
        self.incidents = incidents
    }

    enum CodingKeys: String, CodingKey {
        case supported, available, incidents
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        supported = (try? c.decode(Bool.self, forKey: .supported)) ?? false
        available = (try? c.decode(Bool.self, forKey: .available)) ?? false
        // Perdre toute la réponse parce qu'un incident du flux est mal formé effacerait aussi les
        // incidents valides qui l'accompagnent — même politique tolérante qu'ailleurs.
        incidents = c.decodeLossyArray([SiteOperatorIncident].self, forKey: .incidents)
    }
}

struct CoveragePointsResponse: Decodable, Equatable {
    let points: [CoverageHeatPoint]
}

/// Photo publique d'un membre, placée sur la carte (coords résolues côté backend
/// via le site). `operator` = opérateur DE LA PHOTO (sert le filtre opérateur) ;
/// `isFriend` indique si l'auteur fait partie des amis (mode « Amis »).
struct MapPublicPhoto: Decodable, Identifiable, Equatable {
    let id: String
    let siteId: String?
    let lat: Double
    let lng: Double
    let thumbnailUrl: URL?
    let `operator`: String?
    let authorId: String?
    let uploadedAt: Date?
    let isFriend: Bool

    enum CodingKeys: String, CodingKey {
        case id, siteId, lat, lng, thumbnailUrl, authorId, uploadedAt, isFriend
        case `operator` = "operator"
    }

    init(id: String, siteId: String?, lat: Double, lng: Double, thumbnailUrl: URL?, operator: String?, authorId: String?, uploadedAt: Date?, isFriend: Bool) {
        self.id = id
        self.siteId = siteId
        self.lat = lat
        self.lng = lng
        self.thumbnailUrl = thumbnailUrl
        self.`operator` = `operator`
        self.authorId = authorId
        self.uploadedAt = uploadedAt
        self.isFriend = isFriend
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        siteId = c.decodeFlexibleString(forKey: .siteId)
        lat = (try? c.decode(Double.self, forKey: .lat)) ?? 0
        lng = (try? c.decode(Double.self, forKey: .lng)) ?? 0
        thumbnailUrl = c.decodeLossyURL(forKey: .thumbnailUrl)
        `operator` = c.decodeFlexibleString(forKey: .operator)
        authorId = c.decodeFlexibleString(forKey: .authorId)
        uploadedAt = (try? c.decodeIfPresent(Date.self, forKey: .uploadedAt)) ?? nil
        isFriend = (try? c.decodeIfPresent(Bool.self, forKey: .isFriend)) ?? false
    }
}

struct MapPublicPhotosResponse: Decodable, Equatable {
    let photos: [MapPublicPhoto]
}

struct CoverageHeatPoint: Decodable, Identifiable, Equatable {
    let id: String
    let latitude: Double
    let longitude: Double
    let signalStrength: Double?
    /// RSRQ et SINR bruts (contrat quality-scale-v3) : l'app les filtre elle-même
    /// avec les plages du contrat ; absents des serveurs qui ne les servent pas.
    let rsrq: Double?
    let snr: Double?
    let technology: String?
    let networkType: String?
    let band: Int?
    let frequency: String?
    let timestamp: Date?
    /// 'ios' = point de couverture génération-seule (sans RSRP) — exclu de la couche
    /// SIGNAL/RSRP côté client (n'apparaît que sur la couche génération).
    let source: String?
}

struct AndroidMapTile: Codable, Equatable, Hashable, Sendable {
    let z: Int
    let x: Int
    let y: Int
}

struct AndroidMapCluster: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let lat: Double
    let lng: Double
    let count: Int
    let avgRsrp: Double?
    let tech: String?
    /// 'ios' = cluster de couverture génération-seule (sans RSRP) ; sinon 'android'.
    /// Exclu de la couche RSRP/qualité (comme les points).
    let source: String?
    let latestTimestamp: Date?
    /// Médianes du cluster (contrat quality-scale-v3), sur les seuls points qui
    /// ont la valeur ; absentes quand aucun n'en a. `medianRsrp` remplace la
    /// moyenne `avgRsrp`, gardée pour les serveurs qui ne la servent pas encore.
    let medianRsrp: Double?
    let medianRsrq: Double?
    let medianSnr: Double?
    /// Grappe d'antennes : nombre de sites par opérateur (clé du registre),
    /// servi par les tuiles en mode serveur. Absent sur la couverture.
    let operatorCounts: [String: Int]?

    enum CodingKeys: String, CodingKey {
        case id, lat, lng, count, avgRsrp, tech, source, latestTimestamp, medianRsrp, medianRsrq, medianSnr, operatorCounts
    }

    init(id: String, lat: Double, lng: Double, count: Int, avgRsrp: Double? = nil, tech: String? = nil, source: String? = nil,
         latestTimestamp: Date? = nil, medianRsrp: Double? = nil, medianRsrq: Double? = nil, medianSnr: Double? = nil,
         operatorCounts: [String: Int]? = nil) {
        self.id = id
        self.lat = lat
        self.lng = lng
        self.count = count
        self.avgRsrp = avgRsrp
        self.tech = tech
        self.source = source
        self.latestTimestamp = latestTimestamp
        self.medianRsrp = medianRsrp
        self.medianRsrq = medianRsrq
        self.medianSnr = medianSnr
        self.operatorCounts = operatorCounts
    }

    /// Le RSRP qui colore le cluster : la médiane, sinon l'ancienne moyenne.
    var colorRsrp: Double? { medianRsrp ?? avgRsrp }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeFlexibleString(forKey: .id) ?? UUID().uuidString
        lat = (try? c.decode(Double.self, forKey: .lat)) ?? 0
        lng = (try? c.decode(Double.self, forKey: .lng)) ?? 0
        count = (try? c.decode(Int.self, forKey: .count)) ?? 0
        avgRsrp = try? c.decodeIfPresent(Double.self, forKey: .avgRsrp)
        tech = c.decodeFlexibleString(forKey: .tech)
        source = c.decodeFlexibleString(forKey: .source)
        latestTimestamp = try? c.decodeIfPresent(Date.self, forKey: .latestTimestamp)
        medianRsrp = try? c.decodeIfPresent(Double.self, forKey: .medianRsrp)
        medianRsrq = try? c.decodeIfPresent(Double.self, forKey: .medianRsrq)
        medianSnr = try? c.decodeIfPresent(Double.self, forKey: .medianSnr)
        operatorCounts = try? c.decodeIfPresent([String: Int].self, forKey: .operatorCounts)
    }

    /// Le serveur numérote les clusters par cellule À L'INTÉRIEUR d'une tuile
    /// (« 0:0 » … « 2:2 ») : le même identifiant revient dans chaque tuile.
    /// Préfixé par sa tuile, il reste unique sur toute la carte ; sinon le
    /// dédoublonnage par identifiant ne gardait qu'un cluster par cellule.
    func scoped(to tile: AndroidMapTile) -> AndroidMapCluster {
        AndroidMapCluster(id: "\(tile.z)/\(tile.x)/\(tile.y):\(id)", lat: lat, lng: lng, count: count,
                          avgRsrp: avgRsrp, tech: tech, source: source, latestTimestamp: latestTimestamp,
                          medianRsrp: medianRsrp, medianRsrq: medianRsrq, medianSnr: medianSnr,
                          operatorCounts: operatorCounts)
    }
}

struct AndroidAntennaTileResponse: Decodable, Equatable, Sendable {
    let tile: AndroidMapTile
    let market: String?
    let clusters: [AndroidMapCluster]
    let markers: [AndroidAntennaMarker]
    /// COMMUNITY-TILES r2 : présent seulement quand la tuile compte les sites ajoutés par les
    /// membres (`community=1`). Un serveur d'avant ne le renvoie pas.
    var community: AndroidAntennaTileCommunity? = nil
    /// Les sites ajoutés qui ressortent seuls de cette tuile (`recordType: "custom_site"`) ;
    /// ceux d'une grappe sont déjà comptés dans `clusters`.
    var customSites: [AndroidCustomSiteMarker] = []

    /// La tuile compte déjà les sites ajoutés : le calque à part n'a plus rien à y montrer.
    var includesCommunitySites: Bool { community?.included == true }
}

/// Le bilan communautaire d'une tuile d'antennes (COMMUNITY-TILES r2, § 1).
struct AndroidAntennaTileCommunity: Decodable, Equatable, Sendable {
    let included: Bool
    let count: Int
    let validatedCount: Int

    enum CodingKeys: String, CodingKey { case included, count, validatedCount }

    init(included: Bool, count: Int = 0, validatedCount: Int = 0) {
        self.included = included
        self.count = count
        self.validatedCount = validatedCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        included = (try? c.decodeIfPresent(Bool.self, forKey: .included)) ?? false
        count = (try? c.decodeIfPresent(Int.self, forKey: .count)) ?? 0
        validatedCount = (try? c.decodeIfPresent(Int.self, forKey: .validatedCount)) ?? 0
    }
}

// Décodeur en extension : l'initialiseur memberwise utilisé par les tests reste disponible.
extension AndroidAntennaTileResponse {
    enum CodingKeys: String, CodingKey { case tile, market, clusters, markers, community }

    /// Un point de la tuile selon son `recordType` : un support (absent, ou proposition
    /// canadienne, lue ainsi depuis toujours), un site ajouté, ou un type inconnu, ignoré.
    private enum Point: Decodable {
        case antenna(AndroidAntennaMarker)
        case customSite(AndroidCustomSiteMarker)
        case unknown

        private enum Keys: String, CodingKey { case recordType }

        init(from decoder: Decoder) throws {
            let kind = try decoder.container(keyedBy: Keys.self).decodeFlexibleString(forKey: .recordType)
            switch kind {
            case nil, "canada_site_proposal": self = .antenna(try AndroidAntennaMarker(from: decoder))
            case "custom_site": self = .customSite(try AndroidCustomSiteMarker(from: decoder))
            default: self = .unknown
            }
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let tile = try c.decode(AndroidMapTile.self, forKey: .tile)
        let points = try c.decode([Point].self, forKey: .markers)
        self.init(tile: tile,
                  market: try c.decodeIfPresent(String.self, forKey: .market),
                  clusters: try c.decode([AndroidMapCluster].self, forKey: .clusters).map { $0.scoped(to: tile) },
                  markers: points.compactMap { if case .antenna(let marker) = $0 { return marker } else { return nil } },
                  community: (try? c.decodeIfPresent(AndroidAntennaTileCommunity.self, forKey: .community)) ?? nil,
                  customSites: points.compactMap { if case .customSite(let site) = $0 { return site } else { return nil } })
    }
}

struct AndroidAntennaMarker: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let supId: String?
    let anfrCode: String?
    let lat: Double
    let lng: Double
    let `operator`: String?
    let operators: [String]
    let sharingType: String?
    let crozonLeader: String?
    let zbLeader: String?
    let technologies: [String]
    let azimuts: [Double]
    /// Azimuts par opérateur, présent uniquement sur un support PARTAGÉ vu en
    /// « Tous ». Sans lui, `azimuts` ne porte que ceux du premier opérateur
    /// fusionné : la carte montrait donc les secteurs d'un seul, sans le dire.
    /// Absent des tuiles servies avant le déploiement → vide, rendu inchangé.
    let azimutsByOperator: [String: [Double]]
    /// Opérateurs du support qui émettent en 5G. `technologies` fusionné dit
    /// seulement qu'il y a de la 5G quelque part sur le pylône, pas à qui elle
    /// appartient. Vide sur un site mono-opérateur ou un backend antérieur.
    let operators5G: [String]
    /// Systèmes de chaque opérateur d'un support partagé (TECH-BY-OP, servi le
    /// 08/11). Clé absente = inconnu ; vide sur un support à un seul opérateur
    /// ou un backend antérieur.
    let technologiesByOperator: [String: [String]]
    let bands: [Int]
    let address: String?
    let isZTD: Bool
    /// Nombre de photos/validations publiques sur le site (ajouté par le backend
    /// au zoom ≥ 13). Sert le badge « photos disponibles » sur le marqueur.
    let photoCount: Int
    let validationCount: Int
    /// eNB / gNB du site identifiés par la communauté (backend, zoom ≥ 13), pour le filtre.
    let hasEnb: Bool
    let hasGnb: Bool
    /// La coche du point (#1745, zoom ≥ 13) : eNB, eNB et gNB, ou gNB seul ; absente → aucune.
    let identification: AntennaIdentification?

    /// Hauteur et nature du support, telles que les tuiles les portent déjà.
    ///
    /// Sans elles, la fiche s'ouvrait sans aucune hauteur et calculait sa ligne
    /// de visée sur une valeur par défaut de 25 m, le temps que l'appel détail
    /// réponde. Le profil était donc faux au premier affichage.
    let supportHeightMeters: Double?
    let supportNature: String?
    /// Systèmes radio déclarés (« LTE 800 », « 5G NR 3500 ») : ils donnent la
    /// bande la plus basse, celle qui sert au calcul de Fresnel.
    let radioSystems: [String]
    /// Dernière mise en service ANFR (`derniere_mise_en_service`) : filtre « Mise en service »
    /// de la carte (IOS-037, comme Android).
    let commissionedAt: Date?
    /// Canada (ISED) : puissance d'émission maximale en watts (seule valeur normalisée,
    /// `tx_power_max` mêle dBm et W), gain d'antenne maximal en dBi et hauteur de structure.
    let caTxPowerW: Double?
    let caAntennaGainDbi: Double?
    let caStructureHeightMeters: Double?

    enum CodingKeys: String, CodingKey {
        case id, supId, anfrCode, lat, lng, `operator`, operators, sharingType, crozonLeader, zbLeader, technologies, azimuts, azimutsByOperator, operators5G, technologiesByOperator, bands, address, isZTD, photoCount, validationCount, hasEnb, hasGnb, identification
        case commissionedAt = "derniere_mise_en_service"
        case txPowerMaxW
        case txAntennaGainMax = "tx_antenna_gain_max"
        case structureHeight = "structure_height"
        case hauteurAntenne = "hauteur_antenne"
        // Le backend n'émet PAS de clé `address` : il envoie les composants ANFR
        // séparément. Sans eux, l'adresse d'un site venu des tuiles restait vide.
        case adrLbAdd1 = "adr_lb_add1"
        case adrLbLieu = "adr_lb_lieu"
        case adrNmCp = "adr_nm_cp"
        case commune
        case supportInfo = "support_info"
        case emrLbSysteme = "emr_lb_systeme"
    }

    private struct SupportInfo: Decodable {
        let hauteur: String?
        let nature: String?

        enum CodingKeys: String, CodingKey { case hauteur, nature }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            hauteur = c.decodeFlexibleString(forKey: .hauteur)
            nature = c.decodeFlexibleString(forKey: .nature)
        }

        /// « 52,2 » → 52,2. La virgule décimale est celle de l'ANFR.
        var meters: Double? {
            guard let hauteur else { return nil }
            return Double(hauteur.replacingOccurrences(of: ",", with: ".").filter { $0.isNumber || $0 == "." })
        }

        /// Nature du support, SEULEMENT si c'est un libellé.
        ///
        /// Les tuiles métropolitaines renvoient « Monument religieux », mais les
        /// DROM renvoient le code ANFR brut (« 23 ») et le Canada le code de
        /// structure ISED (« T »). Les afficher tels quels donnerait « Ce 23
        /// mesure 38 m » dans la fiche, et choisirait la mauvaise silhouette. La
        /// fiche détaillée, elle, résout les libellés : on l'attend plutôt que
        /// d'inventer.
        var resolvedNature: String? {
            guard let nature = nature?.trimmingCharacters(in: .whitespaces), nature.count > 3 else { return nil }
            return nature.contains(where: { $0.isLetter }) ? nature : nil
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeFlexibleString(forKey: .id) ?? c.decodeFlexibleString(forKey: .supId) ?? UUID().uuidString
        supId = c.decodeFlexibleString(forKey: .supId)
        anfrCode = c.decodeFlexibleString(forKey: .anfrCode)
        lat = (try? c.decode(Double.self, forKey: .lat)) ?? 0
        lng = (try? c.decode(Double.self, forKey: .lng)) ?? 0
        `operator` = c.decodeFlexibleString(forKey: .operator)
        operators = c.decodeLossyArray([String].self, forKey: .operators)
        sharingType = c.decodeFlexibleString(forKey: .sharingType)
        crozonLeader = c.decodeFlexibleString(forKey: .crozonLeader)
        zbLeader = c.decodeFlexibleString(forKey: .zbLeader)
        technologies = c.decodeLossyArray([String].self, forKey: .technologies)
        azimuts = c.decodeLossyArray([Double].self, forKey: .azimuts)
        azimutsByOperator = ((try? c.decodeIfPresent([String: [Double]].self, forKey: .azimutsByOperator)) ?? nil) ?? [:]
        operators5G = c.decodeLossyArray([String].self, forKey: .operators5G)
        technologiesByOperator = ((try? c.decodeIfPresent([String: [String]].self, forKey: .technologiesByOperator)) ?? nil) ?? [:]
        bands = c.decodeLossyArray([Int].self, forKey: .bands)
        address = Self.composedAddress(from: c)
        isZTD = (try? c.decodeIfPresent(Bool.self, forKey: .isZTD)) ?? false
        photoCount = (try? c.decodeIfPresent(Int.self, forKey: .photoCount)) ?? 0
        validationCount = (try? c.decodeIfPresent(Int.self, forKey: .validationCount)) ?? 0
        hasEnb = (try? c.decodeIfPresent(Bool.self, forKey: .hasEnb)) ?? false
        hasGnb = (try? c.decodeIfPresent(Bool.self, forKey: .hasGnb)) ?? false
        identification = AntennaIdentification(served: c.decodeFlexibleString(forKey: .identification))
        let support = (try? c.decodeIfPresent(SupportInfo.self, forKey: .supportInfo)) ?? nil
        supportHeightMeters = support?.meters
        supportNature = support?.resolvedNature
        radioSystems = c.decodeLossyArray([String].self, forKey: .emrLbSysteme)
        commissionedAt = c.decodeFlexibleString(forKey: .commissionedAt).flatMap(Self.commissioningDate)
        caTxPowerW = Self.number(c, .txPowerMaxW)
        caAntennaGainDbi = Self.number(c, .txAntennaGainMax)
        caStructureHeightMeters = Self.number(c, .structureHeight) ?? Self.number(c, .hauteurAntenne)
    }

    private static func number(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
        guard let raw = c.decodeFlexibleString(forKey: key),
              let value = Double(raw.replacingOccurrences(of: ",", with: ".")), value.isFinite else { return nil }
        return value
    }

    /// Une date ISO complète, ou un jour seul (« 2024-03-12 », minuit UTC, comme Android).
    static func commissioningDate(_ raw: String) -> Date? {
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = full.date(from: raw) { return date }
        full.formatOptions = [.withInternetDateTime]
        if let date = full.date(from: raw) { return date }
        let day = ISO8601DateFormatter()
        day.formatOptions = [.withFullDate]
        return day.date(from: String(raw.prefix(10)))
    }

    /// Adresse lisible reconstituée depuis les champs ANFR : rue (ou lieu-dit),
    /// puis code postal et commune. `nil` si rien d'exploitable — mieux vaut pas
    /// de ligne qu'une ligne vide dans la fiche.
    private static func composedAddress(from c: KeyedDecodingContainer<CodingKeys>) -> String? {
        if let direct = c.decodeFlexibleString(forKey: .address), !direct.isEmpty { return direct }
        let street = c.decodeFlexibleString(forKey: .adrLbAdd1) ?? c.decodeFlexibleString(forKey: .adrLbLieu)
        let city = [c.decodeFlexibleString(forKey: .adrNmCp), c.decodeFlexibleString(forKey: .commune)]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let parts = [street, city.isEmpty ? nil : city].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

struct AndroidSpeedtestTileResponse: Decodable, Equatable, Sendable {
    let tile: AndroidMapTile
    let clusters: [AndroidMapCluster]
    let markers: [AndroidSpeedtestMarker]
    var stats: AndroidSpeedtestStats?

    init(tile: AndroidMapTile, clusters: [AndroidMapCluster], markers: [AndroidSpeedtestMarker], stats: AndroidSpeedtestStats? = nil) {
        self.tile = tile
        self.clusters = clusters
        self.markers = markers
        self.stats = stats
    }

    enum CodingKeys: String, CodingKey { case tile, clusters, markers, stats }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let tile = try c.decode(AndroidMapTile.self, forKey: .tile)
        self.init(tile: tile,
                  clusters: try c.decode([AndroidMapCluster].self, forKey: .clusters).map { $0.scoped(to: tile) },
                  markers: try c.decode([AndroidSpeedtestMarker].self, forKey: .markers),
                  stats: try c.decodeIfPresent(AndroidSpeedtestStats.self, forKey: .stats))
    }
}

/// Pagination des tuiles speedtest (`stats.hasMore` / `nextOffset`). Le backend
/// plafonne chaque page à `limit` (5000) ; on enchaîne les offsets pour TOUT
/// récupérer, sans cluster ni cap d'affichage (comportement Android).
struct AndroidSpeedtestStats: Decodable, Equatable, Sendable {
    let returnedCount: Int?
    let hasMore: Bool?
    let nextOffset: Int?
    let truncated: Bool?
}

struct AndroidSpeedtestMarker: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let lat: Double
    let lng: Double
    let downloadMbps: Double
    let uploadMbps: Double?
    let pingMs: Double?
    let tech: String?
    let band: Int?
    let frequency: String?
    let timestamp: Date?
    let `operator`: String?
    /// Heure tronquée à l'heure par le serveur (lectures publiques, `timestampPrecision` "hour").
    var hourPrecision = false

    enum CodingKeys: String, CodingKey {
        case id, lat, lng, downloadMbps, uploadMbps, pingMs, tech, band, frequency, timestamp
        case `operator` = "operator"
    }
}

struct AndroidCoverageTileResponse: Decodable, Equatable, Sendable {
    let tile: AndroidMapTile
    let points: [AndroidCoveragePoint]
    let stats: AndroidCoverageStats?
    let clusters: [AndroidMapCluster]
    /// Clusters tirés de `grid` : le tableau brut `clusters` est alors servi vide.
    var fromGrid = false
}

extension AndroidCoverageTileResponse {
    enum CodingKeys: String, CodingKey { case tile, points, stats, clusters, grid }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let tile = try c.decode(AndroidMapTile.self, forKey: .tile)
        // `detail=grid` (N2-3a) sert `clusters: []` et la grille à côté : ses cellules
        // deviennent les mêmes clusters qu'en overview, rendus à l'identique.
        let grid = try c.decodeIfPresent(AndroidCoverageGrid.self, forKey: .grid)
        let clusters = try grid.map { $0.clusters(in: tile) }
            ?? c.decode([AndroidMapCluster].self, forKey: .clusters)
        self.init(tile: tile,
                  points: try c.decode([AndroidCoveragePoint].self, forKey: .points),
                  stats: try c.decodeIfPresent(AndroidCoverageStats.self, forKey: .stats),
                  clusters: clusters.map { $0.scoped(to: tile) },
                  fromGrid: grid != nil)
    }
}

/// Grille de couverture v1 (`detail=grid`, servie depuis le cache du serveur) :
/// la tuile découpée en `divisions` × `divisions` cellules web-mercator, chaque
/// cellule portant un groupe par techno × source × identité observée.
struct AndroidCoverageGrid: Decodable, Equatable, Sendable {
    struct Group: Decodable, Equatable, Sendable {
        /// Position moyenne des échantillons ; absente d'anciennes formes en cache.
        let lat: Double?
        let lng: Double?
        let tech: String
        let source: String
        let count: Int
        let measuredCount: Int?
        let avgRsrp: Double?
        /// Médianes de signal v3 (coverage-signal-medians-v1), brutes, chacune
        /// avec son nombre de points valables ; omises ensemble sans point valable
        /// et absentes d'une grille construite avant l'allumage du drapeau.
        let medianRsrp: Double?
        let rsrpCount: Int?
        let medianRsrq: Double?
        let rsrqCount: Int?
        let medianSnr: Double?
        let snrCount: Int?
        let latestTimestamp: Date?
    }
    struct Cell: Decodable, Equatable, Sendable {
        let id: String
        let row: Int
        let col: Int
        let groups: [Group]
    }
    let version: Int
    let projection: String
    let divisions: Int
    let cells: [Cell]

    /// Un cluster par cellule × techno × source, comme overview : les identités
    /// observées (PLMN) d'une même techno fusionnent, position pondérée par le
    /// nombre d'échantillons, RSRP par le nombre de mesures (les groupes iOS n'en
    /// ont pas). Sans position servie, le centre de la cellule.
    func clusters(in tile: AndroidMapTile) -> [AndroidMapCluster] {
        guard version == 1, projection == "web-mercator", divisions > 0 else { return [] }
        let scale = pow(2.0, Double(tile.z))
        return cells.flatMap { cell -> [AndroidMapCluster] in
            let center = (
                lat: atan(sinh(Double.pi * (1 - 2 * (Double(tile.y) + (Double(cell.row) + 0.5) / Double(divisions)) / scale))) * 180 / .pi,
                lng: (Double(tile.x) + (Double(cell.col) + 0.5) / Double(divisions)) / scale * 360 - 180
            )
            let keys = cell.groups.reduce(into: [String]()) { keys, group in
                let key = "\(group.tech)|\(group.source)"
                if !keys.contains(key) { keys.append(key) }
            }
            return keys.compactMap { key -> AndroidMapCluster? in
                let groups = cell.groups.filter { "\($0.tech)|\($0.source)" == key }
                let count = groups.reduce(0) { $0 + max(0, $1.count) }
                guard count > 0, let first = groups.first else { return nil }
                let located = groups.filter { $0.lat != nil && $0.lng != nil && $0.count > 0 }
                let weight = Double(located.reduce(0) { $0 + $1.count })
                let lat = weight > 0 ? located.reduce(0) { $0 + $1.lat! * Double($1.count) } / weight : center.lat
                let lng = weight > 0 ? located.reduce(0) { $0 + $1.lng! * Double($1.count) } / weight : center.lng
                let measured = groups.filter { $0.avgRsrp != nil }
                let measuredWeight = Double(measured.reduce(0) { $0 + max(1, $1.measuredCount ?? $1.count) })
                let avgRsrp = measured.isEmpty ? nil
                    : measured.reduce(0) { $0 + $1.avgRsrp! * Double(max(1, $1.measuredCount ?? $1.count)) } / measuredWeight
                return AndroidMapCluster(
                    id: "\(cell.id):\(key)", lat: lat, lng: lng, count: count, avgRsrp: avgRsrp,
                    tech: first.tech, source: first.source,
                    latestTimestamp: groups.compactMap(\.latestTimestamp).max(),
                    medianRsrp: Self.mergedMedian(groups.compactMap { group in
                        group.medianRsrp.map { ($0, group.rsrpCount ?? group.measuredCount ?? group.count) }
                    }),
                    medianRsrq: Self.mergedMedian(groups.compactMap { group in
                        group.medianRsrq.map { ($0, group.rsrqCount ?? 1) }
                    }),
                    medianSnr: Self.mergedMedian(groups.compactMap { group in
                        group.medianSnr.map { ($0, group.snrCount ?? 1) }
                    })
                )
            }
        }
    }

    /// Médiane d'une case qui réunit plusieurs identités observées : la médiane
    /// de leurs médianes, pondérée par leur nombre de points. Exacte avec un seul
    /// groupe, le cas courant ; une approximation sinon, le serveur ne servant
    /// pas les points. Quand les poids se partagent à égalité, la moyenne des deux
    /// médianes du milieu, comme `percentile_cont`. Brute : l'échelle l'arrondit.
    static func mergedMedian(_ parts: [(median: Double, count: Int)]) -> Double? {
        let sorted = parts.filter { $0.median.isFinite && $0.count > 0 }.sorted { $0.median < $1.median }
        let total = sorted.reduce(0) { $0 + $1.count }
        var cumulative = 0
        for (index, part) in sorted.enumerated() {
            cumulative += part.count
            if cumulative * 2 > total { return part.median }
            if cumulative * 2 == total, index + 1 < sorted.count {
                return (part.median + sorted[index + 1].median) / 2
            }
        }
        return sorted.last?.median
    }
}

struct AndroidCoveragePoint: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let lat: Double
    let lng: Double
    let rsrp: Double?
    let rsrq: Double?
    let snr: Double?
    let tech: String?
    let timestamp: Date?
    let band: Int?
    var bands: [Int]? = nil
    let groupId: String?
    let isPrimary: Bool?
    let cellType: String?
    /// Source de la session : "ios" = couverture génération-seule (sans RSRP), sinon
    /// "coverage"/"drive_test" (Android). Sert à exclure les points iOS de la couche
    /// SIGNAL/RSRP (ils n'apparaissent que sur la couche génération).
    let source: String?
}

struct AndroidCommunitySiteTileResponse: Decodable, Equatable, Sendable {
    let tile: AndroidMapTile
    let clusters: [AndroidMapCluster]
    let markers: [AndroidCommunitySiteMarker]

    enum CodingKeys: String, CodingKey {
        case tile, clusters, markers
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let tile = (try? c.decode(AndroidMapTile.self, forKey: .tile)) ?? AndroidMapTile(z: 0, x: 0, y: 0)
        self.tile = tile
        clusters = c.decodeLossyArray([AndroidMapCluster].self, forKey: .clusters).map { $0.scoped(to: tile) }
        markers = c.decodeLossyArray([AndroidCommunitySiteMarker].self, forKey: .markers)
    }
}

/// Site probable / cellule observée par la communauté
/// (GET /api/android/map/tiles/community-sites/{z}/{x}/{y}).
struct AndroidCommunitySiteMarker: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let candidateKey: String?
    /// "community_probable" ou "observed_cell".
    let candidateKind: String?
    let marketCode: String?
    let operatorKey: String?
    let networkGroupKey: String?
    let radioNodeType: String?
    let enb: String?
    let gnb: String?
    /// Identité radio complète. Sans elle on ne peut pas pré-remplir un site à
    /// partir d'une cellule : l'eNB seul ne suffit ni à décrire la porteuse, ni
    /// à retrouver l'opérateur par PLMN.
    let cellId: String?
    let ci: String?
    let pci: Int?
    let tac: String?
    let earfcn: Int?
    let nrarfcn: Int?
    let band: Int?
    let mcc: Int?
    let mnc: Int?
    let firstObservedAt: Date?
    let lat: Double
    let lng: Double
    let radiusMeters: Double?
    let confidenceScore: Double?
    let confidenceLevel: String?
    let observationCount: Int?
    let distinctUserCount: Int?
    /// Précision GPS médiane des mesures : dit à quel point le centroïde est sûr.
    let medianAccuracyMeters: Double?
    let lastObservedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, candidateKey, candidateKind, marketCode, operatorKey, networkGroupKey
        case radioNodeType, enb, gnb, lat, lng, radiusMeters, confidenceScore
        case confidenceLevel, observationCount, distinctUserCount, lastObservedAt
        case cellId, ci, pci, tac, earfcn, nrarfcn, band, mcc, mnc, firstObservedAt
        case medianAccuracyMeters
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeFlexibleString(forKey: .id)
            ?? c.decodeFlexibleString(forKey: .candidateKey)
            ?? UUID().uuidString
        candidateKey = c.decodeFlexibleString(forKey: .candidateKey)
        candidateKind = c.decodeFlexibleString(forKey: .candidateKind)
        marketCode = c.decodeFlexibleString(forKey: .marketCode)
        operatorKey = c.decodeFlexibleString(forKey: .operatorKey)
        networkGroupKey = c.decodeFlexibleString(forKey: .networkGroupKey)
        radioNodeType = c.decodeFlexibleString(forKey: .radioNodeType)
        enb = c.decodeFlexibleString(forKey: .enb)
        gnb = c.decodeFlexibleString(forKey: .gnb)
        lat = (try? c.decode(Double.self, forKey: .lat)) ?? 0
        lng = (try? c.decode(Double.self, forKey: .lng)) ?? 0
        radiusMeters = (try? c.decodeIfPresent(Double.self, forKey: .radiusMeters)) ?? nil
        confidenceScore = (try? c.decodeIfPresent(Double.self, forKey: .confidenceScore)) ?? nil
        confidenceLevel = c.decodeFlexibleString(forKey: .confidenceLevel)
        observationCount = (try? c.decodeIfPresent(Int.self, forKey: .observationCount)) ?? nil
        distinctUserCount = (try? c.decodeIfPresent(Int.self, forKey: .distinctUserCount)) ?? nil
        lastObservedAt = (try? c.decodeIfPresent(Date.self, forKey: .lastObservedAt)) ?? nil
        cellId = c.decodeFlexibleString(forKey: .cellId)
        ci = c.decodeFlexibleString(forKey: .ci)
        pci = (try? c.decodeIfPresent(Int.self, forKey: .pci)) ?? nil
        tac = c.decodeFlexibleString(forKey: .tac)
        earfcn = (try? c.decodeIfPresent(Int.self, forKey: .earfcn)) ?? nil
        nrarfcn = (try? c.decodeIfPresent(Int.self, forKey: .nrarfcn)) ?? nil
        band = (try? c.decodeIfPresent(Int.self, forKey: .band)) ?? nil
        mcc = (try? c.decodeIfPresent(Int.self, forKey: .mcc)) ?? nil
        mnc = (try? c.decodeIfPresent(Int.self, forKey: .mnc)) ?? nil
        firstObservedAt = (try? c.decodeIfPresent(Date.self, forKey: .firstObservedAt)) ?? nil
        medianAccuracyMeters = (try? c.decodeIfPresent(Double.self, forKey: .medianAccuracyMeters)) ?? nil
    }

    /// Initialiseur mémberwise, que Swift ne synthétise pas ici : le type porte un
    /// `init(from decoder:)` sur mesure. Nécessaire pour fabriquer un marqueur à partir d'un
    /// relevé du journal quand on crée un site communautaire.
    init(
        id: String,
        candidateKey: String? = nil,
        candidateKind: String? = nil,
        marketCode: String? = nil,
        operatorKey: String? = nil,
        networkGroupKey: String? = nil,
        radioNodeType: String? = nil,
        enb: String? = nil,
        gnb: String? = nil,
        cellId: String? = nil,
        ci: String? = nil,
        pci: Int? = nil,
        tac: String? = nil,
        earfcn: Int? = nil,
        nrarfcn: Int? = nil,
        band: Int? = nil,
        mcc: Int? = nil,
        mnc: Int? = nil,
        firstObservedAt: Date? = nil,
        lat: Double,
        lng: Double,
        radiusMeters: Double? = nil,
        confidenceScore: Double? = nil,
        confidenceLevel: String? = nil,
        observationCount: Int? = nil,
        distinctUserCount: Int? = nil,
        medianAccuracyMeters: Double? = nil,
        lastObservedAt: Date? = nil
    ) {
        self.id = id
        self.candidateKey = candidateKey
        self.candidateKind = candidateKind
        self.marketCode = marketCode
        self.operatorKey = operatorKey
        self.networkGroupKey = networkGroupKey
        self.radioNodeType = radioNodeType
        self.enb = enb
        self.gnb = gnb
        self.cellId = cellId
        self.ci = ci
        self.pci = pci
        self.tac = tac
        self.earfcn = earfcn
        self.nrarfcn = nrarfcn
        self.band = band
        self.mcc = mcc
        self.mnc = mnc
        self.firstObservedAt = firstObservedAt
        self.lat = lat
        self.lng = lng
        self.radiusMeters = radiusMeters
        self.confidenceScore = confidenceScore
        self.confidenceLevel = confidenceLevel
        self.observationCount = observationCount
        self.distinctUserCount = distinctUserCount
        self.medianAccuracyMeters = medianAccuracyMeters
        self.lastObservedAt = lastObservedAt
    }

}

/// Sites ajoutés à la main par les membres
/// (GET /api/android/map/tiles/custom-sites/{z}/{x}/{y}).
///
/// Distincts des `AndroidCommunitySiteMarker`, qui sont *déduits* des mesures :
/// ici quelqu'un a pointé un pylône, l'a nommé, parfois photographié, et y a
/// attaché les identifiants radio relevés. C'est la seule couche d'antennes qui
/// existe dans les pays sans open data (Bosnie, Portugal, Espagne…), d'où son
/// affichage sur TOUS les marchés.
struct AndroidCustomSiteTileResponse: Decodable, Equatable, Sendable {
    let tile: AndroidMapTile
    let markers: [AndroidCustomSiteMarker]

    enum CodingKeys: String, CodingKey {
        case tile, markers
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tile = (try? c.decode(AndroidMapTile.self, forKey: .tile)) ?? AndroidMapTile(z: 0, x: 0, y: 0)
        markers = c.decodeLossyArray([AndroidCustomSiteMarker].self, forKey: .markers)
    }
}

/// Identifiants radio relevés sur un site personnalisé. Tous optionnels : un
/// membre peut n'avoir noté que l'eNB, ou rien du tout.
struct AndroidCustomSiteRadio: Decodable, Equatable, Sendable {
    let enb: String?
    let gnb: String?
    let cellId: String?
    let pci: Int?
    let tac: String?
    let earfcn: Int?
    let nrarfcn: Int?
    let band: Int?
    let mcc: Int?
    let mnc: Int?
    let operatorName: String?
    let technology: String?

    enum CodingKeys: String, CodingKey {
        case enb, gnb, cellId, pci, tac, earfcn, nrarfcn, band, mcc, mnc
        case operatorName = "operator"
        case technology
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // `decodeFlexibleString` : le backend émet ces champs tantôt en nombre,
        // tantôt en chaîne selon la saisie du membre.
        enb = c.decodeFlexibleString(forKey: .enb)
        gnb = c.decodeFlexibleString(forKey: .gnb)
        cellId = c.decodeFlexibleString(forKey: .cellId)
        pci = (try? c.decodeIfPresent(Int.self, forKey: .pci)) ?? nil
        tac = c.decodeFlexibleString(forKey: .tac)
        earfcn = (try? c.decodeIfPresent(Int.self, forKey: .earfcn)) ?? nil
        nrarfcn = (try? c.decodeIfPresent(Int.self, forKey: .nrarfcn)) ?? nil
        band = (try? c.decodeIfPresent(Int.self, forKey: .band)) ?? nil
        mcc = (try? c.decodeIfPresent(Int.self, forKey: .mcc)) ?? nil
        mnc = (try? c.decodeIfPresent(Int.self, forKey: .mnc)) ?? nil
        operatorName = c.decodeFlexibleString(forKey: .operatorName)
        technology = c.decodeFlexibleString(forKey: .technology)
    }

    /// PLMN « 218-90 », quand les deux moitiés sont là.
    var plmn: String? {
        guard let mcc, let mnc else { return nil }
        return String(format: "%03d-%02d", mcc, mnc)
    }

    var isEmpty: Bool {
        enb == nil && gnb == nil && cellId == nil && pci == nil && tac == nil
            && earfcn == nil && nrarfcn == nil && band == nil && plmn == nil
            && operatorName == nil && technology == nil
    }
}

struct AndroidCustomSiteMarker: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let lat: Double
    let lng: Double
    let name: String?
    /// Type déclaré : "PYLONE", "TOIT", "CHATEAU_EAU"… (majuscules côté backend).
    let type: String?
    let description: String?
    let createdByUserId: String?
    let createdByDisplayName: String?
    let createdAt: Date?
    let photoCount: Int
    let primaryPhotoUrl: String?
    /// "validated" dès qu'une identification non automatique existe, sinon "pending".
    let validationStatus: String?
    /// Clé registre de l'opérateur propriétaire de l'infra, quand le backend
    /// l'émet. Plus fiable que `radio.operator`, qui peut être un nom libre.
    let operatorKey: String?
    let radio: AndroidCustomSiteRadio?
    /// Tous les réseaux du site : propriétaire, hébergés, radios relevées. Vide : serveur d'avant.
    var operators: [String] = []
    /// Générations connues du site (« 4G », « 5G »), radios par opérateur comprises
    /// (COMMUNITY-TILES r2, § 3 et § 7). Vide : inconnues, ou serveur d'avant.
    var technologies: [String] = []

    enum CodingKeys: String, CodingKey {
        case id, lat, lng, name, type, description, createdByUserId
        case createdByDisplayName, createdAt, photoCount, primaryPhotoUrl
        case validationStatus, radio
        case operatorKey, infraOwnerOperator
        case operators, technologies
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeFlexibleString(forKey: .id) ?? UUID().uuidString
        lat = (try? c.decode(Double.self, forKey: .lat)) ?? 0
        lng = (try? c.decode(Double.self, forKey: .lng)) ?? 0
        name = c.decodeFlexibleString(forKey: .name)
        type = c.decodeFlexibleString(forKey: .type)
        description = c.decodeFlexibleString(forKey: .description)
        createdByUserId = c.decodeFlexibleString(forKey: .createdByUserId)
        createdByDisplayName = c.decodeFlexibleString(forKey: .createdByDisplayName)
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? nil
        photoCount = (try? c.decodeIfPresent(Int.self, forKey: .photoCount)) ?? 0
        primaryPhotoUrl = c.decodeFlexibleString(forKey: .primaryPhotoUrl)
        validationStatus = c.decodeFlexibleString(forKey: .validationStatus)
        operatorKey = c.decodeFlexibleString(forKey: .operatorKey)
            ?? c.decodeFlexibleString(forKey: .infraOwnerOperator)
        radio = (try? c.decodeIfPresent(AndroidCustomSiteRadio.self, forKey: .radio)) ?? nil
        operators = c.decodeLossyArray([String].self, forKey: .operators)
        technologies = c.decodeLossyArray([String].self, forKey: .technologies)
    }

    var isValidated: Bool {
        validationStatus?.caseInsensitiveCompare("validated") == .orderedSame
    }

    /// Libellé humain du type déclaré. Le backend stocke des constantes en
    /// majuscules sans accents : les afficher telles quelles donnerait
    /// « CHATEAU_EAU » au milieu d'une fiche en français.
    var typeLabel: String? {
        guard let raw = type?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        switch raw.uppercased() {
        case "PYLONE", "PYLON": return String(localized: "Pylône")
        case "TOIT", "ROOFTOP", "TOITURE": return String(localized: "Toit-terrasse")
        case "CHATEAU_EAU", "WATER_TOWER": return String(localized: "Château d'eau")
        case "MAT", "MAST": return String(localized: "Mât")
        case "EGLISE", "CHURCH": return String(localized: "Clocher")
        case "SILO": return "Silo"
        case "IMMEUBLE", "BUILDING": return String(localized: "Immeuble")
        case "AUTRE", "OTHER": return String(localized: "Autre")
        default:
            // Type inconnu : on rend la constante lisible plutôt que de la masquer.
            return raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

struct AndroidCoverageStats: Decodable, Equatable, Sendable {
    let avgRsrp: Double?
    let sampleCount: Int
    let returnedCount: Int?
    let returnedClusters: Int?
    let totalClusters: Int?
    let limit: Int?
    let offset: Int?
    let hasMore: Bool?
    let truncated: Bool?
    let representation: String?
    var appliedBandFilter: CoverageAppliedBandFilter? = nil
}

struct MapDisplayItem: Identifiable, Equatable {
    enum Kind: String {
        case friend
        case photo
        case validation
        case session
        case coverage
        case speedtest
        /// Incident publié par un OPÉRATEUR (`/api/android/map/incidents`), et
        /// aussi le FILTRE « Pannes » — le seul, qui commande les deux couches.
        case outage
        /// Panne signalée par la COMMUNAUTÉ. Genre de MARQUEUR, jamais une case à
        /// cocher : elle suit le filtre `.outage` comme les incidents opérateurs.
        /// Distincte quand même, parce que ce qui fait la valeur de la
        /// fonctionnalité est justement de savoir qui affirme la panne — d'où une
        /// forme (creuse tant qu'elle n'est pas corroborée) et une feuille à part.
        case communityOutage
        case planned
        case antenna
        case communitySite
        case customSite
    }

    let id: String
    let kind: Kind
    let title: String
    let subtitle: String
    let coordinate: CLLocationCoordinate2D
    let metric: String?
    let backendId: String?
    let details: MapItemDetails?
    /// Point de couverture d'un trajet : la fiche lit sa mesure entière.
    let tripPoint: TripPointDetail?

    init(
        id: String,
        kind: Kind,
        title: String,
        subtitle: String,
        coordinate: CLLocationCoordinate2D,
        metric: String?,
        backendId: String? = nil,
        details: MapItemDetails? = nil,
        tripPoint: TripPointDetail? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.coordinate = coordinate
        self.metric = metric
        self.backendId = backendId
        self.details = details
        self.tripPoint = tripPoint
    }

    static func == (lhs: MapDisplayItem, rhs: MapDisplayItem) -> Bool {
        lhs.id == rhs.id &&
        lhs.kind == rhs.kind &&
        lhs.title == rhs.title &&
        lhs.subtitle == rhs.subtitle &&
        lhs.coordinate.latitude == rhs.coordinate.latitude &&
        lhs.coordinate.longitude == rhs.coordinate.longitude &&
        lhs.metric == rhs.metric &&
        lhs.backendId == rhs.backendId &&
        lhs.details == rhs.details &&
        lhs.tripPoint == rhs.tripPoint
    }
}

/// Mesure d'un trajet touchée sur la carte, et le téléphone qui l'a faite.
struct TripPointDetail: Equatable {
    let measurement: SessionMeasurement
    /// Servi au seul propriétaire du trajet.
    let deviceModel: String?
}

struct MapItemDetails: Equatable {
    let downloadMbps: Double?
    let uploadMbps: Double?
    let pingMs: Double?
    let rsrp: Double?
    let rsrq: Double?
    let snr: Double?
    let avgRsrp: Double?
    let tech: String?
    let band: Int?
    let timestamp: Date?
    let operatorName: String?
    let clusterCount: Int?
    let sampleCount: Int?
    let returnedClusters: Int?
    let totalClusters: Int?
    let representation: String?
    let groupId: String?
    let isPrimary: Bool?
    let cellType: String?
    let note: String?

    init(
        downloadMbps: Double? = nil,
        uploadMbps: Double? = nil,
        pingMs: Double? = nil,
        rsrp: Double? = nil,
        rsrq: Double? = nil,
        snr: Double? = nil,
        avgRsrp: Double? = nil,
        tech: String? = nil,
        band: Int? = nil,
        timestamp: Date? = nil,
        operatorName: String? = nil,
        clusterCount: Int? = nil,
        sampleCount: Int? = nil,
        returnedClusters: Int? = nil,
        totalClusters: Int? = nil,
        representation: String? = nil,
        groupId: String? = nil,
        isPrimary: Bool? = nil,
        cellType: String? = nil,
        note: String? = nil
    ) {
        self.downloadMbps = downloadMbps
        self.uploadMbps = uploadMbps
        self.pingMs = pingMs
        self.rsrp = rsrp
        self.rsrq = rsrq
        self.snr = snr
        self.avgRsrp = avgRsrp
        self.tech = tech
        self.band = band
        self.timestamp = timestamp
        self.operatorName = operatorName
        self.clusterCount = clusterCount
        self.sampleCount = sampleCount
        self.returnedClusters = returnedClusters
        self.totalClusters = totalClusters
        self.representation = representation
        self.groupId = groupId
        self.isPrimary = isPrimary
        self.cellType = cellType
        self.note = note
    }
}

struct CoverageAppliedBandFilter: Decodable, Equatable, Sendable {
    let version: Int
    let bands: [Int]
    let match: String
    func matches(_ selected: Set<Int>) -> Bool {
        version == 1 && match == "any" && bands == selected.sorted()
    }
}
