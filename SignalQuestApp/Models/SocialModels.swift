import Foundation

struct SocialFeedPage: Codable, Equatable {
    let items: [UnifiedSocialFeedItem]
    let nextCursor: String?
    let stories: [SocialStory]
    let trendingHashtags: [TrendingHashtag]
    let suggestedUsers: [SocialFeedAuthor]
    let requestId: String?
    /// Rayon de « Autour » appliqué par le serveur (`filter=nearby` seulement) : l'état
    /// vide l'affiche tel quel, sans le coder en dur (plan Fil Communauté, B4).
    var nearRadiusKm: Double? = nil
}

extension SocialFeedPage {
    /// social-quotes r3 §B-2 et §B-4 : un repartage sans `sourceId` n'est pas affiché (on n'agirait
    /// pas sur un mauvais id), et un même post n'apparaît qu'une fois : sa première carte reste.
    static func displayable(_ items: [UnifiedSocialFeedItem]) -> [UnifiedSocialFeedItem] {
        // Post déjà montré → l'une de ses cartes était-elle un repartage ?
        var seen: [String: Bool] = [:]
        return items.filter { item in
            let isRepost = item.isRepostEntry
            if isRepost, (item.sourceId ?? "").isEmpty { return false }
            guard isRepost || item.sourceType == "post" else { return true }
            if let earlierIsRepost = seen[item.backendPostId] {
                // Deux cartes ordinaires d'un même post : rien ne change par rapport à avant.
                return !(earlierIsRepost || isRepost)
            }
            seen[item.backendPostId] = isRepost
            return true
        }
    }

    /// Page suivante (§B-4) : ses cartes absentes de l'écran, sans un post déjà montré par un repartage.
    static func appendable(_ next: [UnifiedSocialFeedItem], after current: [UnifiedSocialFeedItem]) -> [UnifiedSocialFeedItem] {
        let shownIds = Set(current.map(\.id))
        return displayable(current + next).filter { !shownIds.contains($0.id) }
    }

    private enum CodingKeys: String, CodingKey {
        case items, nextCursor, stories, trendingHashtags, suggestedUsers, requestId, nearRadiusKm
    }

    // init(from:) en EXTENSION pour préserver l'init memberwise (utilisé pour le
    // mode démo et les mises à jour locales du feed). Décodage tolérant : un post
    // malformé ne vide pas tout le feed (décodage par élément), et les sections non
    // demandées selon `include=` (stories/trends/suggestions) peuvent être absentes
    // sans faire échouer tout l'appel — au lieu du `keyNotFound` fatal (ROB-02).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = Self.displayable(c.decodeLossyElementArray([UnifiedSocialFeedItem].self, forKey: .items))
        // IOS-018 : un curseur numérique ne fait plus échouer toute la page.
        nextCursor = c.decodeFlexibleString(forKey: .nextCursor)
        stories = c.decodeLossyElementArray([SocialStory].self, forKey: .stories)
        trendingHashtags = c.decodeLossyElementArray([TrendingHashtag].self, forKey: .trendingHashtags)
        suggestedUsers = c.decodeLossyElementArray([SocialFeedAuthor].self, forKey: .suggestedUsers)
        requestId = try c.decodeIfPresent(String.self, forKey: .requestId)
        nearRadiusKm = try? c.decodeIfPresent(Double.self, forKey: .nearRadiusKm)
    }
}

/// Un hashtag servi par `GET /api/social/hashtags/search` (contrat social-hashtag-mention-search
/// §A) : en minuscules, sans `#`. Chaque champ se décode à part ; sans `tag`, l'entrée est ignorée.
struct HashtagSearchResult: Decodable, Equatable {
    let tag: String
    let postCount: Int?
    let recentPostCount: Int?
    let isTrending: Bool
    let isFollowed: Bool
    /// Entrée de la liste de départ commune (D-H3, r2 §A-4) : servie quand aucun hashtag public
    /// ne correspond, compteurs à 0.
    let isStarter: Bool

    init(tag: String, postCount: Int? = nil, recentPostCount: Int? = nil, isTrending: Bool = false,
         isFollowed: Bool = false, isStarter: Bool = false) {
        self.tag = tag; self.postCount = postCount; self.recentPostCount = recentPostCount
        self.isTrending = isTrending; self.isFollowed = isFollowed; self.isStarter = isStarter
    }

    private enum CodingKeys: String, CodingKey { case tag, postCount, recentPostCount, isTrending, isFollowed, isStarter }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decode(String.self, forKey: .tag)
        let tag = raw.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard !tag.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .tag, in: c, debugDescription: "empty tag")
        }
        self.init(
            tag: tag,
            postCount: (try? c.decodeIfPresent(Int.self, forKey: .postCount)) ?? nil,
            recentPostCount: (try? c.decodeIfPresent(Int.self, forKey: .recentPostCount)) ?? nil,
            isTrending: ((try? c.decodeIfPresent(Bool.self, forKey: .isTrending)) ?? nil) ?? false,
            isFollowed: ((try? c.decodeIfPresent(Bool.self, forKey: .isFollowed)) ?? nil) ?? false,
            isStarter: ((try? c.decodeIfPresent(Bool.self, forKey: .isStarter)) ?? nil) ?? false
        )
    }
}

/// Réponse de la recherche de hashtags : une entrée illisible se perd seule.
struct HashtagSearchResponse: Decodable {
    let hashtags: [HashtagSearchResult]

    private enum CodingKeys: String, CodingKey { case hashtags }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hashtags = c.decodeLossyArray([HashtagSearchResult].self, forKey: .hashtags)
    }
}

struct TrendingHashtag: Codable, Identifiable, Equatable {
    let tag: String
    let postCount: Int
    var id: String { tag }
}

struct SocialAuthorLiveRadio: Codable, Equatable, Hashable {
    let technology: String?
    let updatedAt: Date?
}

struct SocialFeedAuthor: Codable, Identifiable, Equatable {
    let id: String
    let name: String?
    let handle: String?
    let avatarUrl: URL?
    let isFriend: Bool?
    let isFollowing: Bool?
    let liveRadio: SocialAuthorLiveRadio?
    /// Badges affichés à côté du nom. Deux origines côté serveur, indiscernables
    /// ici et c'est voulu : ceux accordés par l'équipe (officiel, vérifié…) et
    /// celui dérivé de l'abonnement actif, que le serveur recalcule à chaque
    /// lecture plutôt que de le stocker.
    let badges: [SocialUserBadge]
    /// `author.spotlight` (D13) : bandeau, encre et badge animé dans le fil ; `nil` pour un
    /// auteur qui n'est pas Premium actif.
    var spotlight: ProfileSpotlight? = nil

    var displayName: String {
        MemberIdentity.displayName(name, handle: handle)
    }

    enum CodingKeys: String, CodingKey { case id, name, handle, avatarUrl, isFriend, isFollowing, liveRadio, badges, spotlight }

    init(
        id: String,
        name: String?,
        handle: String?,
        avatarUrl: URL?,
        isFriend: Bool?,
        isFollowing: Bool?,
        liveRadio: SocialAuthorLiveRadio?,
        badges: [SocialUserBadge] = [],
        spotlight: ProfileSpotlight? = nil
    ) {
        self.id = id
        self.name = name
        self.handle = handle
        self.avatarUrl = avatarUrl
        self.isFriend = isFriend
        self.isFollowing = isFollowing
        self.liveRadio = liveRadio
        self.badges = badges
        self.spotlight = spotlight
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        name = c.decodeFlexibleString(forKey: .name)
        handle = c.decodeFlexibleString(forKey: .handle)
        avatarUrl = c.decodeLossyURL(forKey: .avatarUrl)
        isFriend = try c.decodeIfPresent(Bool.self, forKey: .isFriend)
        isFollowing = try c.decodeIfPresent(Bool.self, forKey: .isFollowing)
        liveRadio = try c.decodeIfPresent(SocialAuthorLiveRadio.self, forKey: .liveRadio)
        badges = c.decodeLossyArray([SocialUserBadge].self, forKey: .badges)
        spotlight = try? c.decodeIfPresent(ProfileSpotlight.self, forKey: .spotlight)
    }
}

/// Hashable pour pouvoir pousser un profil via `navigationDestination(item:)`.
extension SocialFeedAuthor: Hashable {}

/// Un badge d'auteur. Le catalogue fait autorité côté serveur
/// (`packages/core/social/badges.ts`) ; iOS n'en connaît que les genres qu'il
/// sait rendre, et ignore les autres — ajouter un badge au catalogue ne doit
/// pas exiger une mise à jour de l'app.
struct SocialUserBadge: Codable, Identifiable, Equatable, Hashable {
    let kind: String
    let note: String?

    var id: String { kind }

    enum CodingKeys: String, CodingKey { case kind, note }

    init(kind: String, note: String? = nil) {
        self.kind = kind
        self.note = note
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = c.decodeFlexibleString(forKey: .kind) ?? ""
        note = c.decodeFlexibleString(forKey: .note)
    }
}

struct SocialPostAttachment: Codable, Identifiable, Equatable {
    let id: String
    let kind: String
    let url: URL?
    let thumbnailUrl: URL?
    let altText: String?
    let metadata: [String: JSONValue]?
}

extension SocialPostAttachment {
    /// Image affichable : ni vidéo ni audio, avec au moins une URL. Les cartes
    /// du fil et la feuille de détail s'appuient toutes sur cette règle, pour
    /// qu'une vidéo ne parte jamais dans un chargeur d'image.
    var isDisplayableImage: Bool {
        let lowered = kind.lowercased()
        guard !lowered.contains("video"), !lowered.contains("audio"),
              let source = url ?? thumbnailUrl else { return false }
        // Une miniature JPEG ne transforme pas le document original en photo.
        // Les anciens médias sans type MIME ni extension restent autorisés.
        if case .string(let mime)? = metadata?["contentType"] {
            let type = mime.lowercased().split(separator: ";").first?.trimmingCharacters(in: .whitespaces)
            if let type, !type.isEmpty, type != "application/octet-stream", !type.hasPrefix("image/") { return false }
        }
        switch source.pathExtension.lowercased() {
        case "pdf", "doc", "docx", "xls", "xlsx", "zip", "mp4", "mov", "mp3", "m4a", "webm": return false
        default: return true
        }
    }

    /// Texte alternatif saisi par l'auteur, nil s'il est vide.
    var trimmedAltText: String? {
        let alt = altText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return alt.isEmpty ? nil : alt
    }
}

extension UnifiedSocialFeedItem {
    /// Pièces jointes qui sont des images, dans l'ordre du serveur.
    var imageAttachments: [SocialPostAttachment] {
        attachments.filter(\.isDisplayableImage)
    }
}

struct CreatePostAttachment: Codable, Equatable, Sendable {
    let kind: String
    let url: URL?
    let thumbnailUrl: URL?
    let altText: String?
    let metadata: [String: JSONValue]?
}

struct SocialUploadResponse: Codable, Equatable {
    let upload: CreatePostAttachment
    let requestId: String?
}

struct SocialReactionSummary: Codable, Identifiable, Equatable {
    let emoji: String
    let count: Int
    let reactedByMe: Bool?
    var id: String { emoji }
}

struct SocialStory: Codable, Identifiable, Equatable {
    let id: String
    let author: SocialFeedAuthor
    let text: String?
    let mediaUrl: URL?
    let thumbnailUrl: URL?
    let mediaKind: String?
    let background: String?
    let metadata: [String: JSONValue]?
    let visibility: String?
    let status: String?
    let durationSeconds: Int?
    let createdAt: Date?
    let expiresAt: Date?
    let viewedByMe: Bool?
    let isMine: Bool?
}

/// Réponse de `GET /api/social/network-pulse` : agrégat réseau autour d'une
/// position (RSRP moyen, débit médian, meilleur opérateur de la zone).
/// Part d'une technologie dans les mesures de la zone.
struct NetworkPulseTechnology: Decodable, Equatable {
    let technology: String
    let sampleCount: Int
    /// Part [0,1] du total des mesures de couverture.
    let share: Double
}

/// Un opérateur du podium de la zone.
struct NetworkPulseOperator: Decodable, Equatable {
    let operatorKey: String
    let label: String
    let avgRsrpDbm: Int?
    let medianDownloadMbps: Int?
    let sampleCount: Int

    init(operatorKey: String, label: String, avgRsrpDbm: Int?, medianDownloadMbps: Int?, sampleCount: Int) {
        self.operatorKey = operatorKey
        self.label = label
        self.avgRsrpDbm = avgRsrpDbm
        self.medianDownloadMbps = medianDownloadMbps
        self.sampleCount = sampleCount
    }

    private enum CodingKeys: String, CodingKey {
        case operatorKey, label, avgRsrpDbm, medianDownloadMbps, sampleCount, measurementsCount
    }

    /// Le serveur en service n'envoie que `measurementsCount` par opérateur, sans
    /// signal ni débit : exiger `sampleCount` vidait toute la liste (lot F, F-33).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        operatorKey = try c.decode(String.self, forKey: .operatorKey)
        label = (try? c.decode(String.self, forKey: .label)) ?? operatorKey
        avgRsrpDbm = try? c.decode(Int.self, forKey: .avgRsrpDbm)
        medianDownloadMbps = try? c.decode(Int.self, forKey: .medianDownloadMbps)
        sampleCount = (try? c.decode(Int.self, forKey: .sampleCount))
            ?? (try? c.decode(Int.self, forKey: .measurementsCount)) ?? 0
    }
}

/// Comparaison aux 30 jours précédant la fenêtre courante.
struct NetworkPulseTrend: Decodable, Equatable {
    let baselineMedianDownloadMbps: Int
    /// Écart en % : positif = mieux que d'habitude.
    let deltaPercent: Int
    let baselineSampleCount: Int
}

struct NetworkPulseReference: Decodable, Equatable {
    let scope: String
    let label: String
    let medianDownloadMbps: Int
    let sampleCount: Int
}

struct NetworkPulse: Decodable, Equatable {
    let avgRsrpDbm: Int?
    let medianDownloadMbps: Int?
    let measurementsCount: Int
    let bestOperator: String?
    let radiusMeters: Int?
    /// Fenêtre agrégée par le serveur, en jours. Le serveur en service agrège
    /// 365 jours (`periodDays`).
    let windowDays: Int
    /// Date de la mesure la plus récente. Source de la fraîcheur affichée.
    let lastMeasuredAt: Date?
    let operators: [NetworkPulseOperator]
    let technologies: [NetworkPulseTechnology]
    let trend: NetworkPulseTrend?
    let reference: NetworkPulseReference?

    /// Rien à afficher tant qu'aucune mesure n'a été agrégée dans la zone.
    var hasData: Bool { measurementsCount > 0 }

    /// « 7 derniers jours » … « 12 derniers mois » : la fenêtre en mots, pas « 365 jours ».
    var windowLabel: String {
        switch windowDays {
        case ...7: return String(localized: "7 derniers jours")
        case ...30: return String(localized: "30 derniers jours")
        case ...90: return String(localized: "3 derniers mois")
        default: return String(localized: "12 derniers mois")
        }
    }

    /// Le pouls décrit-il vraiment l'instant présent ? Sert à n'animer la pastille
    /// « live » que lorsqu'elle dit quelque chose de vrai.
    var isLive: Bool {
        isLive(at: Date())
    }

    func isLive(at now: Date) -> Bool {
        guard windowDays <= 7, let last = lastMeasuredAt else { return false }
        let age = now.timeIntervalSince(last)
        return age >= 0 && age < 3 * 3600
    }

    init(
        avgRsrpDbm: Int?,
        medianDownloadMbps: Int?,
        measurementsCount: Int,
        bestOperator: String?,
        radiusMeters: Int?,
        windowDays: Int = 365,
        lastMeasuredAt: Date? = nil,
        operators: [NetworkPulseOperator] = [],
        technologies: [NetworkPulseTechnology] = [],
        trend: NetworkPulseTrend? = nil,
        reference: NetworkPulseReference? = nil
    ) {
        self.avgRsrpDbm = avgRsrpDbm
        self.medianDownloadMbps = medianDownloadMbps
        self.measurementsCount = measurementsCount
        self.bestOperator = bestOperator
        self.radiusMeters = radiusMeters
        self.windowDays = windowDays
        self.lastMeasuredAt = lastMeasuredAt
        self.operators = operators
        self.technologies = technologies
        self.trend = trend
        self.reference = reference
    }

    enum CodingKeys: String, CodingKey {
        case avgRsrpDbm, medianDownloadMbps, measurementsCount, bestOperator, radiusMeters
        case windowDays, periodDays, lastMeasuredAt, operators, technologies, trend, reference
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Le backend arrondit déjà, mais on tolère un nombre à virgule par sûreté.
        func intFlex(_ key: CodingKeys) -> Int? {
            if let i = try? c.decode(Int.self, forKey: key) { return i }
            if let d = try? c.decode(Double.self, forKey: key) { return Int(d.rounded()) }
            return nil
        }
        avgRsrpDbm = intFlex(.avgRsrpDbm)
        medianDownloadMbps = intFlex(.medianDownloadMbps)
        measurementsCount = intFlex(.measurementsCount) ?? 0
        // Tolérant comme les autres champs : un bestOperator renvoyé en nombre ne
        // doit pas faire échouer tout le décodage du pouls réseau (ROB-06).
        bestOperator = c.decodeFlexibleString(forKey: .bestOperator)
        radiusMeters = intFlex(.radiusMeters)
        // Défaut 365 : un serveur qui n'enverrait pas le champ agrège l'année, comme
        // avant. Mieux vaut annoncer une fenêtre large que laisser croire au direct.
        // Le serveur en service l'appelle `periodDays` (365 jours).
        windowDays = intFlex(.windowDays) ?? intFlex(.periodDays) ?? 365
        // `SQDateParsing` est le décodeur de dates partagé du repo : il essaie ISO
        // avec puis sans fraction, etc. Pas de formateur ad hoc ici.
        lastMeasuredAt = ((try? c.decodeIfPresent(String.self, forKey: .lastMeasuredAt)) ?? nil)
            .flatMap(SQDateParsing.parse)
        operators = (try? c.decode([NetworkPulseOperator].self, forKey: .operators)) ?? []
        technologies = (try? c.decode([NetworkPulseTechnology].self, forKey: .technologies)) ?? []
        trend = try? c.decode(NetworkPulseTrend.self, forKey: .trend)
        reference = try? c.decode(NetworkPulseReference.self, forKey: .reference)
    }

    static let demo = NetworkPulse(
        avgRsrpDbm: -85, medianDownloadMbps: 120, measurementsCount: 42,
        bestOperator: "Orange", radiusMeters: 3000, windowDays: 7,
        lastMeasuredAt: Date().addingTimeInterval(-900),
        operators: [
            NetworkPulseOperator(operatorKey: "ORANGE", label: "Orange", avgRsrpDbm: -82, medianDownloadMbps: 145, sampleCount: 120),
            NetworkPulseOperator(operatorKey: "SFR", label: "SFR", avgRsrpDbm: -88, medianDownloadMbps: 110, sampleCount: 74),
        ],
        technologies: [
            NetworkPulseTechnology(technology: "5G", sampleCount: 120, share: 0.62),
            NetworkPulseTechnology(technology: "4G", sampleCount: 74, share: 0.38),
        ],
        trend: NetworkPulseTrend(baselineMedianDownloadMbps: 105, deltaPercent: 14, baselineSampleCount: 260),
        reference: NetworkPulseReference(scope: "city", label: "Lyon", medianDownloadMbps: 98, sampleCount: 61)
    )
}

struct SocialSignalSummary: Codable, Equatable {
    let type: String?
    let technology: String?
    let rsrp: Double?
    let rsrq: Double?
    let sinr: Double?
    let band: String?
    let cellId: String?
    let pci: Int?
    let `operator`: String?
    let servingOperator: String?
    let simOperator: String?
    let isRoaming: Bool?
    let observedPlmn: String?
    let simPlmn: String?
    let city: String?
    let capturedAt: Date?
    let downloadMbps: Double?
    let uploadMbps: Double?
    let pingMs: Double?
    let jitterMs: Double?
    let maxDownloadMbps: Double?
    let distanceMeters: Double?
    let durationSeconds: Double?
    let detectedTechs: [String]
    let averageSignalDbm: Double?
    let minSignalDbm: Double?
    let maxSignalDbm: Double?
    let pointsCount: Int?
    let siteLabel: String?
    /// Nom du support identifié (enrichissement serveur), quand il en a un.
    let siteName: String?
    let identifierType: String?
    let identifierValue: String?
    let identifierSource: String?
    let validationCount: Int?
    let ratingStars: Int?
    let ratingTrend: String?
    let frequency: String?
    let earfcn: Int?
    let arfcn: Int?
    let sectors: [Int]?
    let deviceModel: String?
    let serverName: String?
    let latitude: Double?
    let longitude: Double?
    /// Speedtest fait dans une zone privée : position et identifiants réservés à l'auteur.
    let detailsHidden: Bool?
    /// Servi à l'auteur seul sur le résumé d'un speedtest (§B-2) : false = test privé ou hors carte.
    var testPublicOnMap: Bool? = nil
    let detailsHiddenReason: String?
    /// Tracé d'une session (au plus 64 points, dans l'ordre du trajet) ; vide sinon.
    let mapPoints: [SocialMapPoint]

    /// iPhone à l'étranger : le réseau visité est inconnu, seule la SIM a un nom (choix d'Alexandre du 25/12).
    var roamsWithoutNetwork: Bool {
        isRoaming == true && (servingOperator ?? `operator`) == nil && simOperator?.isEmpty == false
    }
    /// L'opérateur à écrire : le réseau, sinon la SIM d'un tel test.
    var displayOperator: String? { servingOperator ?? `operator` ?? (roamsWithoutNetwork ? simOperator : nil) }
    /// La SIM d'origine, montrée seulement quand elle voyage ; « itinérance » quand son nom est déjà écrit.
    var roamingNote: String? {
        guard isRoaming == true, let simOperator else { return nil }
        return roamsWithoutNetwork ? String(localized: "itinérance") : String(localized: "SIM \(simOperator)")
    }

    enum CodingKeys: String, CodingKey {
        case detailsHidden, detailsHiddenReason, mapPoints, testPublicOnMap
        case type, technology, rsrp, rsrq, sinr, band, cellId, pci, city, capturedAt, downloadMbps, uploadMbps, pingMs, jitterMs, maxDownloadMbps, distanceMeters, durationSeconds, detectedTechs, averageSignalDbm, minSignalDbm, maxSignalDbm, pointsCount, siteLabel, siteName, identifierType, identifierValue, identifierSource, validationCount, ratingStars, ratingTrend, frequency, earfcn, arfcn, sectors, deviceModel, serverName, latitude, longitude, servingOperator, simOperator, isRoaming, observedPlmn, simPlmn
        case `operator` = "operator"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        technology = try c.decodeIfPresent(String.self, forKey: .technology)
        rsrp = try c.decodeIfPresent(Double.self, forKey: .rsrp)
        rsrq = try c.decodeIfPresent(Double.self, forKey: .rsrq)
        sinr = try c.decodeIfPresent(Double.self, forKey: .sinr)
        band = c.decodeFlexibleString(forKey: .band)
        cellId = c.decodeFlexibleString(forKey: .cellId)
        pci = try c.decodeIfPresent(Int.self, forKey: .pci)
        `operator` = try c.decodeIfPresent(String.self, forKey: .operator)
        servingOperator = try c.decodeIfPresent(String.self, forKey: .servingOperator)
        simOperator = try c.decodeIfPresent(String.self, forKey: .simOperator)
        isRoaming = try c.decodeIfPresent(Bool.self, forKey: .isRoaming)
        observedPlmn = try c.decodeIfPresent(String.self, forKey: .observedPlmn)
        simPlmn = try c.decodeIfPresent(String.self, forKey: .simPlmn)
        city = try c.decodeIfPresent(String.self, forKey: .city)
        capturedAt = try c.decodeIfPresent(Date.self, forKey: .capturedAt)
        downloadMbps = try c.decodeIfPresent(Double.self, forKey: .downloadMbps)
        uploadMbps = try c.decodeIfPresent(Double.self, forKey: .uploadMbps)
        pingMs = try c.decodeIfPresent(Double.self, forKey: .pingMs)
        jitterMs = try c.decodeIfPresent(Double.self, forKey: .jitterMs)
        maxDownloadMbps = try c.decodeIfPresent(Double.self, forKey: .maxDownloadMbps)
        distanceMeters = try c.decodeIfPresent(Double.self, forKey: .distanceMeters)
        durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds)
        detectedTechs = c.decodeLossyArray([String].self, forKey: .detectedTechs)
        averageSignalDbm = try c.decodeIfPresent(Double.self, forKey: .averageSignalDbm)
        minSignalDbm = try c.decodeIfPresent(Double.self, forKey: .minSignalDbm)
        maxSignalDbm = try c.decodeIfPresent(Double.self, forKey: .maxSignalDbm)
        pointsCount = try c.decodeIfPresent(Int.self, forKey: .pointsCount)
        siteLabel = try c.decodeIfPresent(String.self, forKey: .siteLabel)
        siteName = try c.decodeIfPresent(String.self, forKey: .siteName)
        identifierType = try c.decodeIfPresent(String.self, forKey: .identifierType)
        identifierValue = c.decodeFlexibleString(forKey: .identifierValue)
        identifierSource = try c.decodeIfPresent(String.self, forKey: .identifierSource)
        validationCount = try c.decodeIfPresent(Int.self, forKey: .validationCount)
        ratingStars = try c.decodeIfPresent(Int.self, forKey: .ratingStars)
        ratingTrend = try c.decodeIfPresent(String.self, forKey: .ratingTrend)
        frequency = c.decodeFlexibleString(forKey: .frequency)
        earfcn = try c.decodeIfPresent(Int.self, forKey: .earfcn)
        arfcn = try c.decodeIfPresent(Int.self, forKey: .arfcn)
        sectors = try c.decodeIfPresent([Int].self, forKey: .sectors)
        deviceModel = try c.decodeIfPresent(String.self, forKey: .deviceModel)
        serverName = try c.decodeIfPresent(String.self, forKey: .serverName)
        latitude = try c.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try c.decodeIfPresent(Double.self, forKey: .longitude)
        detailsHidden = try? c.decodeIfPresent(Bool.self, forKey: .detailsHidden)
        testPublicOnMap = (try? c.decodeIfPresent(Bool.self, forKey: .testPublicOnMap)) ?? nil
        detailsHiddenReason = try? c.decodeIfPresent(String.self, forKey: .detailsHiddenReason)
        mapPoints = c.decodeLossyArray([SocialMapPoint].self, forKey: .mapPoints)
    }
}

/// Point du tracé d'une session dans le fil (contrat social-session-preview).
struct SocialMapPoint: Codable, Equatable {
    let latitude: Double
    let longitude: Double
    /// Signal du point en dBm et sa techno (« 4G », « Aucun »…), servis pour les
    /// sessions (contrat session-signal-trace v1, #957) ; absents ailleurs.
    var signalStrength: Double? = nil
    var technology: String? = nil
    /// Série du point (`sessionPost.series[].seriesKey`) et son réseau, demandés à Backend
    /// le 21/12 pour les trajets à plusieurs SIM ; absents tant qu'ils ne sont pas servis.
    var seriesKey: String? = nil
    var operatorKey: String? = nil
}

/// Droits servis pour le lecteur (contrat social-post-author-options §A). Ils disent quoi
/// AFFICHER ; le serveur reste l'arbitre (403 malgré `true` traité comme avant). Une clé
/// absente ou mal formée retombe sur la règle locale.
struct SocialPostPermissions: Codable, Equatable {
    var canDelete: Bool?
    var canEdit: Bool?
    var canChangeVisibility: Bool?
    var canPin: Bool?
    var canMuteNotifications: Bool?
    var canChangeLocation: Bool?
    var canReport: Bool?
    var canShare: Bool?
    /// social-quotes r3 §C : citer ce post, le repartager (ou retirer son repartage).
    var canQuote: Bool?
    var canRepost: Bool?

    private enum CodingKeys: String, CodingKey {
        case canDelete, canEdit, canChangeVisibility, canPin, canMuteNotifications, canChangeLocation, canReport, canShare
        case canQuote, canRepost
    }

    init(canDelete: Bool? = nil, canEdit: Bool? = nil, canChangeVisibility: Bool? = nil, canPin: Bool? = nil,
         canMuteNotifications: Bool? = nil, canChangeLocation: Bool? = nil, canReport: Bool? = nil, canShare: Bool? = nil) {
        self.canDelete = canDelete; self.canEdit = canEdit; self.canChangeVisibility = canChangeVisibility
        self.canPin = canPin; self.canMuteNotifications = canMuteNotifications
        self.canChangeLocation = canChangeLocation; self.canReport = canReport; self.canShare = canShare
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func flag(_ key: CodingKeys) -> Bool? { (try? c.decodeIfPresent(Bool.self, forKey: key)) ?? nil }
        self.init(canDelete: flag(.canDelete), canEdit: flag(.canEdit), canChangeVisibility: flag(.canChangeVisibility),
                  canPin: flag(.canPin), canMuteNotifications: flag(.canMuteNotifications),
                  canChangeLocation: flag(.canChangeLocation), canReport: flag(.canReport), canShare: flag(.canShare))
        canQuote = flag(.canQuote)
        canRepost = flag(.canRepost)
    }
}

/// `quote` d'un post (social-quotes r3 §A-3). Règle d'ouverture : un état inconnu, ou un post
/// absent, se lit comme indisponible ; un post disponible sans `sourceId` ne s'affiche pas.
indirect enum SocialQuotedPost: Equatable, Sendable {
    case available(UnifiedSocialFeedItem)
    case unavailable
    /// Dans un encart seulement : le post cité est lui-même une citation.
    case omitted

    private enum Keys: String, CodingKey { case state, post }

    static func decode<K: CodingKey>(from container: KeyedDecodingContainer<K>, forKey key: K) -> SocialQuotedPost? {
        guard container.contains(key), (try? container.decodeNil(forKey: key)) != true else { return nil }
        guard let box = try? container.nestedContainer(keyedBy: Keys.self, forKey: key) else { return .unavailable }
        switch (try? box.decodeIfPresent(String.self, forKey: .state)) ?? nil {
        case "omitted":
            return .omitted
        case "available":
            guard let post = try? box.decode(UnifiedSocialFeedItem.self, forKey: .post) else { return .unavailable }
            // Invariant iOS (§A-3) : toucher l'encart ouvre `sourceId` ; sans lui, pas d'encart.
            guard let sourceId = post.sourceId, !sourceId.isEmpty else { return nil }
            return .available(post)
        default:
            return .unavailable
        }
    }

    /// Post à ouvrir au toucher de l'encart.
    var openablePostId: String? {
        if case .available(let post) = self { return post.sourceId }
        return nil
    }
}

/// `repostedBy` d'un élément de repartage (§B-2).
struct SocialRepostAttribution: Decodable, Equatable, Sendable {
    let repostId: String
    let author: SocialFeedAuthor
    let createdAt: Date?

    enum CodingKeys: String, CodingKey { case repostId, author, createdAt }

    init(repostId: String, author: SocialFeedAuthor, createdAt: Date?) {
        self.repostId = repostId
        self.author = author
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        repostId = c.decodeFlexibleString(forKey: .repostId) ?? ""
        author = try c.decode(SocialFeedAuthor.self, forKey: .author)
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? nil
    }
}

struct UnifiedSocialFeedItem: Codable, Identifiable, Equatable {
    let id: String
    let kind: String
    let sourceType: String?
    let sourceId: String?
    let createdAt: Date?
    let score: Double?
    let author: SocialFeedAuthor
    let text: String
    var visibility: String?
    let status: String?
    let targetType: String?
    let targetId: String?
    let placeLabel: String?
    let latitude: Double?
    let longitude: Double?
    let metadata: [String: JSONValue]?
    let attachments: [SocialPostAttachment]
    let signal: SocialSignalSummary?
    let hashtags: [String]
    var reactions: [SocialReactionSummary]
    var commentsCount: Int
    var repostsCount: Int
    var favoritesCount: Int
    var likedByMe: Bool
    var favoritedByMe: Bool
    var repostedByMe: Bool
    var notificationsMutedByMe: Bool?
    /// Le backend renvoie ces deux champs depuis toujours ; le modèle les
    /// ignorait silencieusement, si bien qu'iOS ne pouvait ni savoir qu'un post
    /// lui appartenait, ni afficher son état d'épinglage.
    let isMine: Bool?
    var pinnedAt: Date?
    /// Sondage attaché, servi par le backend et jusqu'ici ignoré.
    var poll: FeedPoll?
    /// Post écrit par le serveur (activité, photo, avis, panne, synchro) :
    /// son texte et ses chiffres ne se modifient pas. Absent avant #694.
    let generated: Bool?
    /// Clé et arguments du texte d'un post automatique (#695) : `text` reste le
    /// repli français quand l'app ne sait pas écrire la phrase.
    let textKey: String?
    let textArgs: [String: JSONValue]?
    /// Post de fin de trajet (DT-POST-1 r2) : résumé lu par le fil dans l'analyse figée, au
    /// moment de servir. Absent sur un autre post et sur un serveur antérieur au 12/11.
    let session: SocialSessionPostBlock?
    /// Droits du lecteur sur ce post (contrat social-post-author-options §A, servi le 26/11).
    /// Absent d'un serveur antérieur : la règle locale (`canManage`) reste le repli.
    var permissions: SocialPostPermissions?
    /// Dernière modification du TEXTE par l'auteur (D-5) ; nil tant qu'il n'a pas changé.
    var editedAt: Date?
    /// Lieu montré aux autres en haut du post (§B-2) : `city` ou `none`, valeur effective.
    var locationPrecision: String?
    /// Post cité (social-quotes r3 §A-3) : nil quand ce post ne cite rien. Hors `CodingKeys` :
    /// servi, jamais renvoyé ni mis en cache, comme `session`.
    var quote: SocialQuotedPost?
    /// Repartage servi dans le fil (`reposts=1`, §B-2) : qui l'a fait remonter et quand. nil sur
    /// tout autre élément.
    var repostedBy: SocialRepostAttribution?

    /// Texte du serveur dans la langue de l'app, quand sa clé est connue (F8).
    var feedText: String? { FeedTextKey(key: textKey, args: textArgs)?.text }
    /// Ce qu'affiche une carte sans fiche dédiée : la phrase traduite, sinon `text`.
    var displayText: String { feedText ?? text }

    /// Élément `repost-…` (§B-2) : la carte du post d'origine, remontée par un repartage.
    var isRepostEntry: Bool { repostedBy != nil || id.hasPrefix("repost-") }

    /// Date de rang dans le fil (§B-2) : celle du repartage, sinon celle du post.
    var orderDate: Date? { repostedBy?.createdAt ?? createdAt }

    /// Speedtest ou panne : jamais de bouton Repartager (règle P2-18, planche du 30/11) ;
    /// on relaie un débit en mesurant, une panne en la confirmant. Citer reste possible.
    var isMeasureOrOutage: Bool { ["speedtest", "outage"].contains(cardKind) }

    /// Citer (§C) : `permissions.canQuote`, sinon la règle locale (post public, actif, hors zone privée).
    var allowsQuote: Bool {
        guard isShareable, visibility != "private" else { return false }
        if let canQuote = permissions?.canQuote { return canQuote }
        return sourceType == "post" && visibility == "public" && (status ?? "active") == "active"
    }

    /// Bouton Repartager (§C) : `permissions.canRepost`, jamais sur un speedtest ou une panne.
    var allowsRepost: Bool {
        guard !isMeasureOrOutage else { return false }
        // Un changement de visibilité ne doit pas bloquer le retrait d’un
        // repartage existant. Sans permissions, seul un post public se relaie.
        if repostedByMe { return permissions?.canRepost ?? true }
        guard isShareable, visibility != "private" else { return false }
        return permissions?.canRepost ?? (visibility == "public" && (status ?? "active") == "active")
    }

    /// Vrai si l'utilisateur peut éditer, supprimer ou épingler ce post.
    /// L'autorité reste le SERVEUR (403 sinon) : ceci ne fait que masquer des
    /// actions vouées à échouer.
    ///
    /// IOS-043 : le serveur ne sert `isMine` que sur les stories, jamais sur les
    /// publications du fil ; sans repli, ses propres posts n'offraient ni Modifier
    /// ni Supprimer, mais « Signaler ». Faute de `isMine`, l'auteur décide, comme Android.
    var canManage: Bool {
        Self.isManaged(isMine: isMine, authorId: author.id, currentUserId: LocalAccountScope.currentUserId)
    }

    static func isManaged(isMine: Bool?, authorId: String, currentUserId: String?) -> Bool {
        if let isMine { return isMine }
        guard let currentUserId, !currentUserId.isEmpty else { return false }
        return authorId == currentUserId
    }
    /// Modifier : seulement un post écrit à la main (le serveur répond 403
    /// GENERATED_POST_READ_ONLY sur un post automatique).
    var canEdit: Bool { canManage && generated != true }

    // Droits servis d'abord (§A), règle locale en repli tant qu'un ancien serveur répond.
    var allowsEdit: Bool { permissions?.canEdit ?? canEdit }
    var allowsVisibilityChange: Bool { permissions?.canChangeVisibility ?? canManage }
    var allowsPin: Bool { permissions?.canPin ?? canManage }
    var allowsDelete: Bool { permissions?.canDelete ?? canManage }
    var allowsReport: Bool { permissions?.canReport ?? !canManage }
    var allowsShare: Bool { permissions?.canShare ?? isShareable }
    var allowsMuteNotifications: Bool { permissions?.canMuteNotifications ?? true }
    /// Le réglage du lieu n'existe que servi (§B) et seulement si le post porte un lieu.
    var allowsLocationChange: Bool { permissions?.canChangeLocation == true && hasLocation }

    /// Le post porte un lieu que les autres pourraient voir : commune, point ou tracé.
    var hasLocation: Bool {
        cardPlace != nil || latitude != nil || signal?.latitude != nil || !(signal?.mapPoints.isEmpty ?? true)
    }

    /// Mon post dont le lieu est masqué aux autres : l'en-tête le dit (« Lyon 3e, visible de toi seul »).
    var placeOnlyForMe: Bool { canManage && effectiveLocationPrecision == "none" && cardPlace != nil }

    /// Lieu montré aux autres, valeur effective (servie, sinon le défaut D-1).
    var effectiveLocationPrecision: String {
        locationPrecision ?? (signal?.type == "speedtest" && signal?.testPublicOnMap == false ? "none" : "city")
    }

    /// Lieu à afficher : jamais un identifiant de site. Avant #694, le serveur
    /// mettait le code du site (« ANFR-0381234 ») dans `placeLabel` des photos (F-02).
    var readablePlaceLabel: String? {
        guard let label = placeLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty,
              label != signal?.siteLabel else { return nil }
        for key in ["siteId", "enb"] {
            switch metadata?[key] {
            case .string(let id)? where id == label: return nil
            case .number(let number)? where abs(number) < 1e15 && String(Int(number)) == label: return nil
            default: continue
            }
        }
        return label
    }
    var isPinned: Bool { pinnedAt != nil }

    /// Commune à montrer dans l'en-tête d'une carte : celle du résumé, sinon le lieu
    /// lisible, sinon la commune du site qu'une photo porte en metadata (revue q34, constats 5 et 7).
    var cardPlace: String? {
        if let city = signal?.city?.trimmingCharacters(in: .whitespacesAndNewlines), !city.isEmpty { return city }
        if let place = readablePlaceLabel { return place }
        if case .string(let commune)? = metadata?["siteCommune"] {
            let trimmed = commune.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    /// Type de carte à afficher. Un post de membre joint à un speedtest (stocké
    /// `telecom`) arrive en `validation` avec `targetType = speedtest` : c'est un
    /// speedtest, pas une identification d'antenne (revue q34, constat 3).
    var cardKind: String {
        let kind = kind.lowercased()
        if kind == "validation", targetType?.lowercased() == "speedtest" || signal?.type?.lowercased() == "speedtest" {
            return "speedtest"
        }
        return kind
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, sourceType, sourceId, createdAt, score, author, text, visibility, status, targetType, targetId, placeLabel, latitude, longitude, metadata, attachments, signal, hashtags, reactions, commentsCount, repostsCount, favoritesCount, likedByMe, favoritedByMe, repostedByMe, notificationsMutedByMe, isMine, pinnedAt, poll, generated, textKey, textArgs
        case permissions, editedAt, locationPrecision
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = (try? c.decode(String.self, forKey: .kind)) ?? "post"
        sourceType = try c.decodeIfPresent(String.self, forKey: .sourceType)
        sourceId = c.decodeFlexibleString(forKey: .sourceId)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        score = try c.decodeIfPresent(Double.self, forKey: .score)
        author = try c.decode(SocialFeedAuthor.self, forKey: .author)
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        visibility = try c.decodeIfPresent(String.self, forKey: .visibility)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        targetType = try c.decodeIfPresent(String.self, forKey: .targetType)
        targetId = c.decodeFlexibleString(forKey: .targetId)
        placeLabel = try c.decodeIfPresent(String.self, forKey: .placeLabel)
        latitude = try c.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try c.decodeIfPresent(Double.self, forKey: .longitude)
        metadata = try c.decodeIfPresent([String: JSONValue].self, forKey: .metadata)
        attachments = c.decodeLossyArray([SocialPostAttachment].self, forKey: .attachments)
        // Un résumé ou un sondage mal formé se perd seul, pas tout le post (F-31).
        signal = (try? c.decodeIfPresent(SocialSignalSummary.self, forKey: .signal)) ?? nil
        hashtags = c.decodeLossyArray([String].self, forKey: .hashtags)
        reactions = c.decodeLossyArray([SocialReactionSummary].self, forKey: .reactions)
        commentsCount = (try? c.decode(Int.self, forKey: .commentsCount)) ?? 0
        repostsCount = (try? c.decode(Int.self, forKey: .repostsCount)) ?? 0
        favoritesCount = (try? c.decode(Int.self, forKey: .favoritesCount)) ?? 0
        likedByMe = (try? c.decode(Bool.self, forKey: .likedByMe)) ?? false
        favoritedByMe = (try? c.decode(Bool.self, forKey: .favoritedByMe)) ?? false
        repostedByMe = (try? c.decode(Bool.self, forKey: .repostedByMe)) ?? false
        notificationsMutedByMe = try c.decodeIfPresent(Bool.self, forKey: .notificationsMutedByMe)
        isMine = try c.decodeIfPresent(Bool.self, forKey: .isMine)
        pinnedAt = try c.decodeIfPresent(Date.self, forKey: .pinnedAt)
        poll = (try? c.decodeIfPresent(FeedPoll.self, forKey: .poll)) ?? nil
        generated = try? c.decodeIfPresent(Bool.self, forKey: .generated)
        // Une clé mal formée ne coûte que la traduction : `text` reste.
        textKey = (try? c.decodeIfPresent(String.self, forKey: .textKey)) ?? nil
        textArgs = (try? c.decodeIfPresent([String: JSONValue].self, forKey: .textArgs)) ?? nil
        // Champs du contrat social-post-author-options : chacun se perd seul s'il est mal formé.
        permissions = (try? c.decodeIfPresent(SocialPostPermissions.self, forKey: .permissions)) ?? nil
        editedAt = (try? c.decodeIfPresent(Date.self, forKey: .editedAt)) ?? nil
        locationPrecision = ((try? c.decodeIfPresent(String.self, forKey: .locationPrecision)) ?? nil)
            .flatMap { ["city", "none"].contains($0) ? $0 : nil }
        // Un bloc illisible ou d'une source inconnue ne coûte que le résumé : la carte générique reste.
        let extra = try decoder.container(keyedBy: SessionKeys.self)
        session = (try? extra.decodeIfPresent(SocialSessionPostBlock.self, forKey: .session)) ?? nil
        quote = SocialQuotedPost.decode(from: extra, forKey: .quote)
        repostedBy = (try? extra.decodeIfPresent(SocialRepostAttribution.self, forKey: .repostedBy)) ?? nil
    }

    /// Hors `CodingKeys` : ces blocs sont servis, jamais renvoyés ni mis en cache.
    private enum SessionKeys: String, CodingKey { case session, quote, repostedBy }
}

/// Bloc `session` d'un post de fin de trajet (DT-POST-1 r2 §3.2). Les chiffres sont ceux de la
/// page Trajet, au chiffre près : l'app ne recalcule rien, elle formate.
struct SocialSessionPostBlock: Decodable, Equatable {
    enum Source: String { case driveTest = "drive_test", coverage }

    let id: String
    let source: Source
    let distanceMeters: Int?
    let durationSeconds: Int?
    let logicalPoints: Int?
    /// `ready`, `not_computed`, `unavailable` ou `live` ; seul `ready` porte des séries.
    let analysisStatus: String?
    /// Vide hors `ready` : la carte montre alors l'en-tête seul, sans message.
    let series: [Series]
    let speedtests: Speedtests?
    let annotations: [Annotation]

    struct Series: Decodable, Equatable, Identifiable {
        let id: String
        let seriesKey: String?
        let operatorKey: String?
        let operatorRank: Int?
        let score: Int?
        let level: String?
        /// `OK`, `WITH_HOLES` ou `UNRELIABLE`.
        let headlineCode: String?
        let holes: Int?
        let operatorDisplay: SessionSeriesOperatorDisplay?
        /// Entiers 0–100, tronqués par le serveur comme dans l'analyse.
        let pct5g: Int?
        let coveragePct: Int?
        let goodSignalPct: Int?

        var isUnreliable: Bool { headlineCode == "UNRELIABLE" }

        private enum CodingKeys: String, CodingKey {
            case seriesKey, operatorKey, operatorRank, score, level, headlineCode, holes, operatorDisplay, pct5g, coveragePct, goodSignalPct
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            seriesKey = c.decodeFlexibleString(forKey: .seriesKey)
            operatorKey = c.decodeFlexibleString(forKey: .operatorKey)
            operatorRank = try? c.decodeIfPresent(Int.self, forKey: .operatorRank)
            score = try? c.decodeIfPresent(Int.self, forKey: .score)
            level = c.decodeFlexibleString(forKey: .level)
            headlineCode = c.decodeFlexibleString(forKey: .headlineCode)
            holes = try? c.decodeIfPresent(Int.self, forKey: .holes)
            operatorDisplay = (try? c.decodeIfPresent(SessionSeriesOperatorDisplay.self, forKey: .operatorDisplay)) ?? nil
            pct5g = Self.percent(c, .pct5g)
            coveragePct = Self.percent(c, .coveragePct)
            goodSignalPct = Self.percent(c, .goodSignalPct)
            id = seriesKey ?? [operatorKey ?? "unknown", operatorRank.map(String.init) ?? ""].joined(separator: "#")
        }

        private static func percent(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int? {
            guard let value = try? c.decodeIfPresent(Int.self, forKey: key), (0...100).contains(value) else { return nil }
            return value
        }

        /// Même forme que la série de la page Trajet, pour réutiliser ses libellés.
        var operatorLabel: String {
            guard let key = operatorKey, !key.isEmpty else { return String(localized: "Réseau inconnu") }
            let name = SQBrand.operatorName(key) ?? key
            return operatorRank.map { "\(name) (\($0))" } ?? name
        }
    }

    struct Speedtests: Decodable, Equatable {
        /// Tests au débit valide.
        let count: Int
        let downloadMedianMbps: Double?
        let uploadMedianMbps: Double?
        /// Tests de la liste du trajet pour ce lecteur (DT-TESTS-1) ; nil : serveur plus ancien.
        var total: Int? = nil

        /// Nombre écrit sur la carte : celui de la liste, dès qu'il est servi.
        var shownCount: Int { total ?? count }
    }

    struct Annotation: Decodable, Equatable {
        /// Type choisi par le membre (« tunnel »), affiché tel quel.
        let type: String
        let count: Int
    }

    private struct Analysis: Decodable {
        let series: [Failable]
    }

    private struct Failable: Decodable {
        let value: Series?
        init(from decoder: Decoder) throws { value = try? Series(from: decoder) }
    }

    private enum CodingKeys: String, CodingKey {
        case id, source, distanceMeters, durationSeconds, logicalPoints, analysisStatus, analysis, speedtests, annotations
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = c.decodeFlexibleString(forKey: .id) else {
            throw DecodingError.keyNotFound(CodingKeys.id, .init(codingPath: c.codingPath, debugDescription: "session.id"))
        }
        // Énumération fermée : une source inconnue retombe sur la carte générique.
        guard let raw = c.decodeFlexibleString(forKey: .source), let source = Source(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(forKey: .source, in: c, debugDescription: "session.source")
        }
        self.id = id
        self.source = source
        distanceMeters = Self.count(c, .distanceMeters)
        durationSeconds = Self.count(c, .durationSeconds)
        logicalPoints = Self.count(c, .logicalPoints)
        analysisStatus = c.decodeFlexibleString(forKey: .analysisStatus)
        let analysis = analysisStatus == "ready" ? (try? c.decodeIfPresent(Analysis.self, forKey: .analysis)) ?? nil : nil
        var seen = Set<String>()
        series = (analysis?.series ?? []).compactMap(\.value).filter { seen.insert($0.id).inserted }
        speedtests = (try? c.decodeIfPresent(Speedtests.self, forKey: .speedtests)) ?? nil
        annotations = c.decodeLossyArray([Annotation].self, forKey: .annotations)
            .filter { $0.count > 0 && !$0.type.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func count(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int? {
        guard let value = try? c.decodeIfPresent(Int.self, forKey: key), value >= 0 else { return nil }
        return value
    }
}

/// Sondage à créer avec une publication.
struct CreatePostPoll: Codable, Equatable, Sendable {
    let question: String?
    let options: [String]
    let allowMultiple: Bool

    /// Bornes du serveur, appliquées AVANT l'envoi : un 400 sur un sondage
    /// coûte tout le post, pièce jointe comprise.
    static let minimumOptions = 2
    static let maximumOptions = 4

    /// Normalise et valide. `nil` si le sondage n'est pas envoyable — les
    /// options vides sont retirées, pas rejetées : une ligne laissée en blanc
    /// dans le formulaire est une omission, pas une erreur.
    static func make(question: String, options: [String], allowMultiple: Bool) -> CreatePostPoll? {
        let cleaned = options
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { String($0.prefix(80)) }
        guard cleaned.count >= minimumOptions, cleaned.count <= maximumOptions else { return nil }
        // Deux options identiques rendraient le résultat ininterprétable.
        guard Set(cleaned.map { $0.lowercased() }).count == cleaned.count else { return nil }
        let trimmedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        return CreatePostPoll(
            question: trimmedQuestion.isEmpty ? nil : String(trimmedQuestion.prefix(160)),
            options: cleaned,
            allowMultiple: allowMultiple
        )
    }
}

struct CreatePostRequest: Codable, Equatable, Sendable {
    let text: String
    let visibility: String
    let targetType: String?
    let targetId: String?
    let placeLabel: String?
    let latitude: Double?
    let longitude: Double?
    let metadata: [String: JSONValue]?
    let attachments: [CreatePostAttachment]?
    let attachRadio: Bool?
    /// Sondage attaché. Le serveur impose 2 à 4 options, chacune 1 à 80
    /// caractères, et une question facultative de 160 au plus.
    let poll: CreatePostPoll?
    var clientRequestId: String? = nil
    /// Lieu montré aux autres, `city` ou `none` (§B-2) ; absent d'un envoi gardé en file
    /// avant le 26/11, le serveur applique alors son défaut.
    var locationPrecision: String? = nil
    /// Citation (social-quotes r3 §A-1) : l'id brut du post cité ; absent d'un post ordinaire.
    var quotedPostId: String? = nil
}

struct CreatePostResponse: Codable {
    let post: UnifiedSocialFeedItem?
    let requestId: String?
}

struct ReactionResponse: Codable {
    // Le backend renvoie : `reactions` (avec reactedByMe par emoji), et pour
    // favori/repost les clés `favorited`/`favoritesCount` et `reposted`/`repostsCount`.
    // Il N'envoie PAS likedByMe/favoritedByMe/repostedByMe → on dérive l'état de like
    // depuis `reactions`.
    let reactions: [SocialReactionSummary]?
    let favorited: Bool?
    let favoritesCount: Int?
    let reposted: Bool?
    let repostsCount: Int?
    let requestId: String?
}

extension UnifiedSocialFeedItem {
    /// Identifiant backend du post. Le feed unifié préfixe les ids ("post-…",
    /// "photo-…") alors que les routes d'action attendent l'id brut.
    var backendPostId: String {
        if sourceType == "post", let sourceId, !sourceId.isEmpty { return sourceId }
        if id.hasPrefix("post-") { return String(id.dropFirst("post-".count)) }
        return id
    }

    /// Post en zone privée de son auteur (feed-text-keys v4, §4) : servi à lui seul, il ne se
    /// partage à personne, ni en conversation, ni hors de l'app. Champ absent ou autre valeur :
    /// partage inchangé.
    var isShareable: Bool {
        metadata?["authorOnlyReason"] != .string("private_zone")
    }
}

// MARK: - Profil public

struct SocialUserProfileStats: Codable, Equatable {
    let points: Int?
    let gamificationPoints: Int?
    let level: Int?
    let validations: Int?
    let photos: Int?
    let speedtests: Int?
    /// Niveau des missions, seul niveau affiché partout depuis le 29/09 (son propre
    /// profil, Android, Web) ; `level` est l'ancien niveau stocké.
    var missionsLevel: Int? = nil
    /// Trajets que la personne a rendus publics (IOS-037, comme Android et le Web) ;
    /// `nil` quand elle masque ses chiffres, ou d'un serveur plus ancien : la case n'apparaît pas.
    var publicSessions: Int? = nil
    /// Avancement dans le niveau des missions, en POURCENTAGE de 0 à 100 comme partout côté
    /// serveur (`resolveMissionsLevel`, /api/gamification/profile) ; `nil` quand les chiffres
    /// sont masqués ou d'un serveur qui ne le sert pas encore : l'anneau reste une piste neutre.
    var levelProgress: Double? = nil

    /// Avancement de 0 à 1 pour l'anneau, borné.
    var levelFraction: Double? {
        guard let levelProgress, levelProgress.isFinite else { return nil }
        return min(1, max(0, levelProgress / 100))
    }

    /// IOS-023 : les points affichés sont ceux de la gamification, comme son propre
    /// profil (/api/user/stats), les classements et Android ; `points` (ancien
    /// compteur) ne sert plus que de repli quand le serveur ne sert pas l'autre.
    var displayedPoints: Int? { gamificationPoints ?? points }

    /// IOS-031 : même principe pour le niveau ; `level` ne sert que de repli.
    var displayedLevel: Int? { missionsLevel ?? level }
}

/// Photo récente d'un profil (6 au plus). Le serveur ne sert que des photos approuvées et
/// visibles, la règle de GET /api/photos/[id] : une vignette n'ouvre jamais une photo introuvable.
/// Publiques, elles restent quand le membre masque ses chiffres.
struct SocialProfilePhoto: Codable, Equatable, Identifiable {
    let id: String
    let thumbnailUrl: URL?
    let siteId: String?

    init(id: String, thumbnailUrl: URL?, siteId: String? = nil) {
        self.id = id
        self.thumbnailUrl = thumbnailUrl
        self.siteId = siteId
    }

    enum CodingKeys: String, CodingKey { case id, thumbnailUrl, siteId }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        thumbnailUrl = c.decodeLossyURL(forKey: .thumbnailUrl)
        siteId = c.decodeFlexibleString(forKey: .siteId)
    }
}

/// Profil public renvoyé par GET /api/users/[id]/profile.
/// `handle` et `bio` sont décodés si la route les expose un jour.
struct SocialUserProfile: Codable, Equatable {
    let id: String
    let name: String?
    let handle: String?
    let bio: String?
    let avatarUrl: URL?
    let createdAt: Date?
    /// Badges SOCIAUX. Champ distinct de `badges` côté serveur, qui porte les
    /// succès de GAMIFICATION — deux systèmes, un même mot. Les confondre
    /// casserait le web et Android, qui lisent déjà le premier.
    let accountBadges: [SocialUserBadge]
    /// Pays et réseaux mesurés. Voir `SocialProfileNetworks` : ce n'est pas un
    /// opérateur déclaré.
    let networks: SocialProfileNetworks?
    let isSelf: Bool
    let isFriend: Bool
    var isFollowing: Bool
    var followersCount: Int
    let followingCount: Int
    let canMessage: Bool?
    let stats: SocialUserProfileStats?
    /// Réglages de visibilité exposés par le serveur ; absents d'un serveur plus ancien.
    let privacy: SocialUserProfilePrivacy?
    /// Vrai quand le membre masque ses chiffres : les compteurs et `stats`
    /// restent servis pour les versions installées, l'app ne les montre pas.
    /// Toujours faux sur son propre profil.
    let statsHidden: Bool
    /// Cloche du profil (SOCIAL-BELL-1). `nil` : champ absent, fonctionnalité non servie,
    /// la cloche reste masquée et aucun appel n'est fait.
    var postNotifications: PostNotificationLevel?
    /// Photos récentes ; vide d'un serveur plus ancien.
    var recentPhotos: [SocialProfilePhoto] = []
    /// Profil mis en valeur (D13) : bannière et couleur ; `nil` hors Premium actif.
    var spotlight: ProfileSpotlight?
    /// Demande d'ami en attente entre ce membre et moi, et si c'est moi qui l'ai envoyée.
    /// Faux tous les deux d'un serveur plus ancien.
    var hasPendingRequest = false
    var pendingRequestSentByMe = false

    enum FriendRequestState { case none, sent, received }

    var friendRequest: FriendRequestState {
        guard hasPendingRequest, !isFriend, !isSelf else { return .none }
        return pendingRequestSentByMe ? .sent : .received
    }

    var displayName: String {
        MemberIdentity.displayName(name, handle: handle)
    }

    /// Vrai quand le membre masque ses listes Abonnés / Abonnements : les
    /// compteurs restent affichés mais ne mènent plus à la liste.
    var followListsHidden: Bool { privacy?.hideFollowLists == true }

    /// Chiffres affichables : toujours sur son propre profil.
    var showsStats: Bool { isSelf || !statsHidden }

    enum CodingKeys: String, CodingKey {
        case id, name, handle, bio, avatarUrl, createdAt, isSelf, isFriend
        case isFollowing, followersCount, followingCount, canMessage, stats
        case accountBadges, networks, privacy, statsHidden, postNotifications, recentPhotos, spotlight
        case hasPendingRequest, pendingRequestSentByMe
    }

    init(
        id: String,
        name: String?,
        handle: String?,
        bio: String?,
        avatarUrl: URL?,
        createdAt: Date?,
        isSelf: Bool,
        isFriend: Bool,
        isFollowing: Bool,
        followersCount: Int,
        followingCount: Int,
        canMessage: Bool?,
        stats: SocialUserProfileStats?,
        accountBadges: [SocialUserBadge] = [],
        networks: SocialProfileNetworks? = nil,
        privacy: SocialUserProfilePrivacy? = nil,
        statsHidden: Bool = false,
        postNotifications: PostNotificationLevel? = nil,
        recentPhotos: [SocialProfilePhoto] = [],
        spotlight: ProfileSpotlight? = nil
    ) {
        self.id = id
        self.name = name
        self.handle = handle
        self.bio = bio
        self.avatarUrl = avatarUrl
        self.createdAt = createdAt
        self.isSelf = isSelf
        self.isFriend = isFriend
        self.isFollowing = isFollowing
        self.followersCount = followersCount
        self.followingCount = followingCount
        self.canMessage = canMessage
        self.stats = stats
        self.accountBadges = accountBadges
        self.networks = networks
        self.privacy = privacy
        self.statsHidden = statsHidden
        self.postNotifications = postNotifications
        self.recentPhotos = recentPhotos
        self.spotlight = spotlight
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.decodeFlexibleString(forKey: .name)
        handle = c.decodeFlexibleString(forKey: .handle)
        bio = c.decodeFlexibleString(forKey: .bio)
        avatarUrl = c.decodeLossyURL(forKey: .avatarUrl)
        createdAt = try? c.decodeIfPresent(Date.self, forKey: .createdAt)
        isSelf = (try? c.decode(Bool.self, forKey: .isSelf)) ?? false
        isFriend = (try? c.decode(Bool.self, forKey: .isFriend)) ?? false
        isFollowing = (try? c.decode(Bool.self, forKey: .isFollowing)) ?? false
        followersCount = (try? c.decode(Int.self, forKey: .followersCount)) ?? 0
        followingCount = (try? c.decode(Int.self, forKey: .followingCount)) ?? 0
        canMessage = try? c.decodeIfPresent(Bool.self, forKey: .canMessage)
        stats = try? c.decodeIfPresent(SocialUserProfileStats.self, forKey: .stats)
        accountBadges = c.decodeLossyArray([SocialUserBadge].self, forKey: .accountBadges)
        networks = try? c.decodeIfPresent(SocialProfileNetworks.self, forKey: .networks)
        privacy = try? c.decodeIfPresent(SocialUserProfilePrivacy.self, forKey: .privacy)
        statsHidden = (try? c.decodeIfPresent(Bool.self, forKey: .statsHidden)) ?? false
        postNotifications = (try? c.decodeIfPresent(String.self, forKey: .postNotifications)).flatMap { $0 }
            .map(PostNotificationLevel.init(served:))
        recentPhotos = c.decodeLossyArray([SocialProfilePhoto].self, forKey: .recentPhotos)
        spotlight = try? c.decodeIfPresent(ProfileSpotlight.self, forKey: .spotlight)
        hasPendingRequest = (try? c.decodeIfPresent(Bool.self, forKey: .hasPendingRequest)) ?? false
        pendingRequestSentByMe = (try? c.decodeIfPresent(Bool.self, forKey: .pendingRequestSentByMe)) ?? false
    }
}

// MARK: - Profil mis en valeur (D13)

/// Profil mis en valeur d'un membre Premium (contrat Abonnements §3, `profile.spotlight`, D13) :
/// `spotlight` du profil public et `author.spotlight` des publications, `nil` hors Premium actif.
/// Le serveur a déjà résolu la bannière (photo retirée, « Mes mesures » sous le seuil) : l'app
/// n'en refait rien. Dégradations, comme Android, sans rien inventer : une couleur inconnue prend
/// l'encre neutre, une série corrompue ou trop courte, un genre inconnu ou une photo sans adresse
/// donnent « aucune bannière » ; plus de 24 valeurs, les 24 dernières.
struct ProfileSpotlight: Codable, Hashable, Sendable {
    enum Accent: String, CaseIterable, Sendable {
        case gold, slate, plum, fir, brick, ink
    }

    enum Banner: Hashable, Sendable {
        /// 5 à 24 valeurs dans [0, 1], ordre chronologique : l'allure des débits, sans lieu ni date.
        case measures([Double])
        case photo(URL)
        case empty
    }

    let accent: Accent
    let banner: Banner

    static let seriesMinimum = 5
    static let seriesMaximum = 24

    init(accent: Accent, banner: Banner) {
        self.accent = accent
        self.banner = banner
    }

    private enum CodingKeys: String, CodingKey { case accent, banner }
    private enum BannerKeys: String, CodingKey { case kind, series, photoUrl }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accent = (try? c.decode(String.self, forKey: .accent)).flatMap(Accent.init(rawValue:)) ?? .ink
        guard let b = try? c.nestedContainer(keyedBy: BannerKeys.self, forKey: .banner) else {
            banner = .empty
            return
        }
        switch try? b.decode(String.self, forKey: .kind) {
        case "measures":
            banner = Self.series(try? b.decode([Double].self, forKey: .series)).map(Banner.measures) ?? .empty
        case "photo":
            banner = b.decodeLossyURL(forKey: .photoUrl).map(Banner.photo) ?? .empty
        default:
            banner = .empty
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(accent.rawValue, forKey: .accent)
        var b = c.nestedContainer(keyedBy: BannerKeys.self, forKey: .banner)
        switch banner {
        case .measures(let series):
            try b.encode("measures", forKey: .kind)
            try b.encode(series, forKey: .series)
        case .photo(let url):
            try b.encode("photo", forKey: .kind)
            try b.encode(url.absoluteString, forKey: .photoUrl)
        case .empty:
            try b.encode("none", forKey: .kind)
        }
    }

    /// Une série hors bornes n'est jamais « réparée » : elle ne dessine rien.
    static func series(_ raw: [Double]?) -> [Double]? {
        guard let raw, raw.count >= seriesMinimum,
              raw.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { return nil }
        return Array(raw.suffix(seriesMaximum))
    }
}


/// Niveau de la cloche d'un profil suivi (SOCIAL-BELL-1, choix d'Alexandre du 24/11).
enum PostNotificationLevel: String, Codable, CaseIterable, Sendable {
    case all
    case postsReposts = "posts_reposts"
    case posts
    case off

    /// Une valeur inconnue s'affiche « Désactivées » et n'est jamais renvoyée (contrat).
    init(served raw: String) {
        self = PostNotificationLevel(rawValue: raw) ?? .off
    }

    /// Libellés validés par Alexandre (SOCIAL-BELL-1, A3), communs aux trois plateformes.
    var label: String {
        switch self {
        case .all: String(localized: "Tous ses posts")
        case .postsReposts: String(localized: "Posts et republications")
        case .posts: String(localized: "Ses posts seulement")
        case .off: String(localized: "Désactivées")
        }
    }

    var subtitle: String? {
        self == .all ? String(localized: "Posts, republications et activité automatique (badges, speedtests…)") : nil
    }
}

/// `profile.privacy` : ce que le membre a choisi de ne pas montrer.
struct SocialUserProfilePrivacy: Codable, Equatable {
    let hideFollowLists: Bool

    enum CodingKeys: String, CodingKey { case hideFollowLists }

    init(hideFollowLists: Bool) { self.hideFollowLists = hideFollowLists }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hideFollowLists = (try? c.decodeIfPresent(Bool.self, forKey: .hideFollowLists)) ?? false
    }
}

/// Les deux listes d'un membre : ceux qui le suivent, ceux qu'il suit.
enum SocialFollowListKind: String, CaseIterable, Hashable, Sendable {
    case followers
    case following
}

/// Une ligne de GET /api/users/{id}/followers|following. Les drapeaux sont vus
/// du LECTEUR : `following` = je le suis, `followsMe` = il me suit.
/// Nom, pseudo et avatar peuvent manquer ; une clé absente prend sa valeur par défaut.
struct SocialFollowPerson: Codable, Identifiable, Equatable, Hashable {
    let id: String
    let name: String?
    let handle: String?
    let avatarUrl: URL?
    var following: Bool
    let followsMe: Bool
    let friend: Bool

    /// Repli « Quelqu’un » : une ligne sans nom ni nom d’utilisateur reste lisible et touchable.
    var displayName: String {
        MemberIdentity.displayName(name, handle: handle)
    }

    enum CodingKeys: String, CodingKey { case id, name, handle, avatarUrl, following, followsMe, friend }

    init(id: String, name: String?, handle: String?, avatarUrl: URL?,
         following: Bool = false, followsMe: Bool = false, friend: Bool = false) {
        self.id = id
        self.name = name
        self.handle = handle
        self.avatarUrl = avatarUrl
        self.following = following
        self.followsMe = followsMe
        self.friend = friend
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.decodeFlexibleString(forKey: .name)
        handle = c.decodeFlexibleString(forKey: .handle)
        avatarUrl = c.decodeLossyURL(forKey: .avatarUrl)
        following = (try? c.decodeIfPresent(Bool.self, forKey: .following)) ?? false
        followsMe = (try? c.decodeIfPresent(Bool.self, forKey: .followsMe)) ?? false
        friend = (try? c.decodeIfPresent(Bool.self, forKey: .friend)) ?? false
    }

    /// Profil minimal pour ouvrir la fiche du membre avec un en-tête déjà rempli.
    var asAuthor: SocialFeedAuthor {
        SocialFeedAuthor(id: id, name: name, handle: handle, avatarUrl: avatarUrl,
                         isFriend: friend, isFollowing: following, liveRadio: nil)
    }
}

/// Une page des listes Abonnés / Abonnements. `nextCursor` nil = fin de liste.
/// Un élément illisible (sans `id`) est écarté sans faire échouer la page.
struct SocialFollowPage: Decodable, Equatable {
    let people: [SocialFollowPerson]
    let nextCursor: String?

    enum CodingKeys: String, CodingKey { case people, nextCursor }

    init(people: [SocialFollowPerson], nextCursor: String?) {
        self.people = people
        self.nextCursor = nextCursor
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        people = c.decodeLossyArray([SocialFollowPerson].self, forKey: .people)
        nextCursor = c.decodeFlexibleString(forKey: .nextCursor)
    }
}


/// Pays et réseaux réellement MESURÉS par un membre (`profile.networks`).
///
/// ⚠️ Ce n'est PAS son opérateur, et l'UI ne doit pas le présenter comme tel.
/// Mesuré sur un compte réel : 52 % Orange, 48 % SFR — deux SIM, ou quelqu'un
/// qui teste plusieurs réseaux. En déduire un abonnement serait inventer une
/// identité ; en revanche, dire ce qu'il couvre est vrai par construction.
struct SocialProfileNetworks: Codable, Equatable {
    /// Code marché ISO (« FR », « CA », « DROM »…).
    let countryCode: String?
    /// Vrai quand le pays est DÉCLARÉ, faux quand il est déduit des mesures.
    let countryIsDeclared: Bool
    let operators: [SocialProfileOperatorShare]
    let sampleSize: Int

    enum CodingKeys: String, CodingKey { case countryCode, countryIsDeclared, operators, sampleSize }

    init(countryCode: String?, countryIsDeclared: Bool, operators: [SocialProfileOperatorShare], sampleSize: Int) {
        self.countryCode = countryCode
        self.countryIsDeclared = countryIsDeclared
        self.operators = operators
        self.sampleSize = sampleSize
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        countryCode = c.decodeFlexibleString(forKey: .countryCode)
        countryIsDeclared = (try? c.decodeIfPresent(Bool.self, forKey: .countryIsDeclared)) ?? false
        operators = c.decodeLossyArray([SocialProfileOperatorShare].self, forKey: .operators)
        sampleSize = (try? c.decodeIfPresent(Int.self, forKey: .sampleSize)) ?? 0
    }

    /// Drapeau du pays, dérivé du code à deux lettres. Les marchés qui ne sont
    /// pas un pays (« DROM ») retombent sur celui de leur métropole.
    var flag: String? {
        guard let code = countryCode?.uppercased() else { return nil }
        let iso = code == "DROM" ? "FR" : code
        guard iso.count == 2, iso.allSatisfy({ $0.isLetter }) else { return nil }
        let base: UInt32 = 127_397
        var flag = ""
        for scalar in iso.unicodeScalars {
            guard let value = UnicodeScalar(base + scalar.value) else { return nil }
            flag.unicodeScalars.append(value)
        }
        return flag
    }

    var countryLabel: String? {
        guard let code = countryCode?.uppercased() else { return nil }
        if code == "DROM" { return String(localized: "France (outre-mer)") }
        // Le système connaît les noms de pays dans la langue de l'utilisateur :
        // pas de table à maintenir, et « CA » devient « Canada » ou « Kanada »
        // selon la locale.
        return Locale.current.localizedString(forRegionCode: code) ?? code
    }
}

struct SocialProfileOperatorShare: Codable, Equatable, Identifiable {
    let key: String
    let count: Int
    /// Part entre 0 et 1.
    let share: Double
    /// Réseau HÔTE quand `key` désigne un MVNO, `nil` quand `key` est déjà un MNO.
    ///
    /// Le regroupement est fait sur la marque que la personne LIT sur son
    /// téléphone (« Lebara »), pas sur l'hôte. La couverture et les
    /// identifications, elles, restent rattachées à l'hôte côté serveur : deux
    /// vérités à deux étages, qui ne s'opposent pas. Ce champ sert à teinter la
    /// marque de la couleur de son hôte et à le mentionner.
    let hostKey: String?
    /// Libellé de marque fourni par le serveur (« Lebara »), `nil` pour un MNO.
    let brandLabel: String?

    var id: String { key }

    /// Vrai quand cette part est une marque MVNO adossée à un réseau hôte.
    var isMvno: Bool { hostKey != nil }

    enum CodingKeys: String, CodingKey { case key, count, share, hostKey, brandLabel }

    init(key: String, count: Int, share: Double, hostKey: String? = nil, brandLabel: String? = nil) {
        self.key = key
        self.count = count
        self.share = share
        self.hostKey = hostKey
        self.brandLabel = brandLabel
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.decodeFlexibleString(forKey: .key) ?? ""
        count = (try? c.decodeIfPresent(Int.self, forKey: .count)) ?? 0
        share = (try? c.decodeIfPresent(Double.self, forKey: .share)) ?? 0
        hostKey = c.decodeFlexibleString(forKey: .hostKey)
        brandLabel = c.decodeFlexibleString(forKey: .brandLabel)
    }

    var label: String { key.capitalized }
    var percentLabel: String { "\(Int((share * 100).rounded())) %" }
}

struct SocialUserProfileResponse: Codable {
    let profile: SocialUserProfile
}

/// Réponse du toggle POST /api/social/follows/[userId].
/// `followersCount` = abonnés du profil ciblé, `followingCount` = MES abonnements.
struct SocialFollowResult: Codable, Equatable {
    let following: Bool
    let followersCount: Int?
    let followingCount: Int?
    let requestId: String?
    /// Toujours « off » après un abonnement ou un désabonnement (SOCIAL-BELL-1) ; absent si non servi.
    var postNotifications: String? = nil
}

/// Réponse de PUT /api/social/follows/[userId]/notifications.
struct PostNotificationsResult: Decodable, Equatable {
    let following: Bool
    let postNotifications: String
}

/// Résultat de GET /api/users/search (tableau JSON brut).
struct SocialUserSearchResult: Codable, Identifiable, Equatable {
    let id: String
    let name: String?
    let handle: String?
    let avatarUrl: URL?
    let isFriend: Bool?

    var displayName: String {
        MemberIdentity.displayName(name, handle: handle)
    }

    enum CodingKeys: String, CodingKey { case id, name, handle, avatarUrl, isFriend }

    init(id: String, name: String?, handle: String?, avatarUrl: URL?, isFriend: Bool?) {
        self.id = id
        self.name = name
        self.handle = handle
        self.avatarUrl = avatarUrl
        self.isFriend = isFriend
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.decodeFlexibleString(forKey: .name)
        handle = c.decodeFlexibleString(forKey: .handle)
        avatarUrl = c.decodeLossyURL(forKey: .avatarUrl)
        isFriend = try? c.decodeIfPresent(Bool.self, forKey: .isFriend)
    }
}

// MARK: - Speedtest partageable (composer)

/// Sous-ensemble de GET /api/user/speedtests utilisé pour joindre
/// le dernier speedtest à un post (targetType=speedtest).
struct SocialShareableSpeedtest: Codable, Identifiable, Equatable {
    let id: String
    let downloadSpeed: Double?
    /// Réception moyenne. Selon la plateforme d'origine, `downloadSpeed` porte la
    /// moyenne (iOS) ou le pic ; l'affichage lit celle-ci d'abord.
    var averageSpeed: Double? = nil
    let uploadSpeed: Double?
    let ping: Double?
    let networkType: String?
    let mobileOperator: String?
    let timestamp: Date?
    /// Heure de mesure (MEASURED-AT-1 r1) ; `timestamp` reste l'heure d'arrivée,
    /// qui ordonne et pagine la liste (décision A d'Alexandre, 09/11).
    var measuredAt: Date? = nil
    /// MVNO-1 r3 (servi depuis le 10/11) : l'opérateur en parties ; absent d'un serveur antérieur.
    var operatorDisplay: SpeedtestServedOperatorDisplay? = nil
    /// Commune du test, servie à son auteur (contrat social-post-author-options §B-2, 26/11) :
    /// le composeur dit ce qu'un post montrera avant de publier.
    var city: String? = nil
    /// Test public ET sur la carte des débits : il y reste même si le post masque son lieu.
    var isSharedOnMap: Bool? = nil
    /// Marché du test : « LTE » pour un test canadien, américain ou coréen (décision du 04/12).
    var marketCode: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, downloadSpeed, averageSpeed, uploadSpeed, ping, networkType, mobileOperator, timestamp, measuredAt, operatorDisplay
        case city, isSharedOnMap, marketCode
    }

    /// La réception à afficher : la moyenne quand le serveur la donne.
    var downloadAverageMbps: Double? { averageSpeed ?? downloadSpeed }
    /// La date à AFFICHER, commune aux trois clients : `measuredAt ?? timestamp`.
    var displayedDate: Date? { measuredAt ?? timestamp }

    init(
        id: String,
        downloadSpeed: Double?,
        uploadSpeed: Double?,
        ping: Double?,
        networkType: String?,
        mobileOperator: String?,
        timestamp: Date?
    ) {
        self.id = id
        self.downloadSpeed = downloadSpeed
        self.uploadSpeed = uploadSpeed
        self.ping = ping
        self.networkType = networkType
        self.mobileOperator = mobileOperator
        self.timestamp = timestamp
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        downloadSpeed = try? c.decodeIfPresent(Double.self, forKey: .downloadSpeed)
        averageSpeed = try? c.decodeIfPresent(Double.self, forKey: .averageSpeed)
        uploadSpeed = try? c.decodeIfPresent(Double.self, forKey: .uploadSpeed)
        ping = try? c.decodeIfPresent(Double.self, forKey: .ping)
        networkType = c.decodeFlexibleString(forKey: .networkType)
        mobileOperator = c.decodeFlexibleString(forKey: .mobileOperator)
        operatorDisplay = (try? c.decodeIfPresent(SpeedtestServedOperatorDisplay.self, forKey: .operatorDisplay)) ?? nil
        city = ((try? c.decodeIfPresent(String.self, forKey: .city)) ?? nil)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        isSharedOnMap = (try? c.decodeIfPresent(Bool.self, forKey: .isSharedOnMap)) ?? nil
        marketCode = c.decodeFlexibleString(forKey: .marketCode)
        // Heure de Paris sans fuseau : voir `SQDateParsing.parseParisWallClock`.
        if let raw = try? c.decodeIfPresent(String.self, forKey: .timestamp) {
            timestamp = SQDateParsing.parseParisWallClock(raw)
        } else {
            timestamp = try? c.decodeIfPresent(Date.self, forKey: .timestamp)
        }
        if let raw = try? c.decodeIfPresent(String.self, forKey: .measuredAt) {
            measuredAt = SQDateParsing.parseParisWallClock(raw)
        } else {
            measuredAt = try? c.decodeIfPresent(Date.self, forKey: .measuredAt)
        }
    }
}

struct UserSpeedtestsResponse: Codable {
    let speedtests: [SocialShareableSpeedtest]
    /// Servi quand la requête porte `limit` : `hasMore` dit s'il reste une page.
    var meta: Meta? = nil

    struct Meta: Codable { let hasMore: Bool? }
}
