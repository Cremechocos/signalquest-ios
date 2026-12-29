import Foundation

/// Statut de présence sociale, aligné sur le contrat backend
/// (`/api/social/presence`) et le client Android. `invisible` masque la présence
/// sans couper les autres partages ; `offline` est publié best-effort à l'arrêt.
enum SocialPresenceStatus: String, Codable, Sendable, CaseIterable {
    case online
    case away
    case dnd
    case offline
    case invisible

    /// Libellé humain (fiche ami, réglages).
    var label: String {
        switch self {
        case .online: return String(localized: "En ligne")
        case .away: return String(localized: "Absent")
        case .dnd: return String(localized: "Ne pas déranger")
        case .offline: return String(localized: "Hors ligne")
        case .invisible: return "Invisible"
        }
    }
}

/// Présence servie avec un ami, un membre de conversation ou une position : trois réponses, une règle.
protocol ServedPresence {
    var status: String? { get }
    var lastSeenAt: Date? { get }
    var isOnline: Bool? { get }
}

extension SocialPresence: ServedPresence {}
extension FriendPresence: ServedPresence {}

extension ServedPresence {
    /// Ce qu'on montre de quelqu'un, même règle qu'Android (25/12) : rien hors ligne ou invisible, sinon son
    /// statut. « Absent » et « Ne pas déranger » restent réglés après le départ : le serveur ne les efface
    /// pas, donc ils ne valent qu'avec une visite de moins de deux minutes.
    func shownStatus(now: Date = Date()) -> SocialPresenceStatus? {
        let served = status.flatMap { SocialPresenceStatus(rawValue: $0.lowercased()) }
        switch served {
        case .offline, .invisible: return nil
        case .away, .dnd: return isOnline == true || wasSeenRecently(now: now) ? served : nil
        case .online, nil: return isOnline == true ? .online : nil
        }
    }

    func wasSeenRecently(now: Date = Date()) -> Bool {
        guard let lastSeenAt else { return false }
        let age = now.timeIntervalSince(lastSeenAt)
        return age > -60 && age < 120
    }
}

/// Mode de partage de la position en direct avec les amis. Réglage **local**
/// (comme Android `social_live_mode`), jamais transmis au backend : il pilote
/// seulement QUAND l'app publie, pas ce que le serveur re-sert.
enum LiveShareMode: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Position publiée uniquement pendant que la carte des amis est ouverte
    /// (défaut). Économe, aucune permission « Toujours » requise.
    case mapOpenOnly = "map_open_only"
    /// Position publiée en continu tant que l'app est ouverte au premier plan,
    /// même quand la carte des amis est fermée. Ne fonctionne PAS app fermée :
    /// la boucle de présence se suspend en arrière-plan (aucune autorisation
    /// « Toujours » n'est demandée), sauf pendant un Drive Test qui garde l'app
    /// active.
    case foregroundLive = "foreground_live"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .mapOpenOnly: return String(localized: "Carte ouverte seulement")
        case .foregroundLive: return String(localized: "Continu (app ouverte)")
        }
    }

    var detail: String {
        switch self {
        case .mapOpenOnly:
            return String(localized: "Ta position n'est partagée que lorsque tu consultes la carte des amis.")
        case .foregroundLive:
            return String(localized: "Ta position reste partagée en continu tant que SignalQuest est ouverte, même sans consulter la carte des amis, ou pendant un Drive Test actif. Le partage se met en pause dès que l'app passe en arrière-plan.")
        }
    }
}

/// Persistance locale du mode de partage (UserDefaults). Défaut : carte-ouverte.
enum LiveShareModeStore {
    private static var key: String {
        "social_live_mode.\(LocalAccountScope.storageNamespace)"
    }

    static func load() -> LiveShareMode {
        guard let raw = UserDefaults.standard.string(forKey: key),
              let mode = LiveShareMode(rawValue: raw) else {
            return .mapOpenOnly
        }
        return mode
    }

    static func save(_ mode: LiveShareMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: key)
    }
}

/// Ce que le membre montre en direct à ses amis.
enum FriendsShare: String, Codable, CaseIterable, Sendable {
    case location, radio
}

/// Réponses données sur cet appareil. Le réglage suit le compte ; la réponse ne vaut qu'ici.
struct FriendsShareAnswers: Codable, Equatable, Sendable {
    private(set) var confirmed: Set<FriendsShare> = []
    private(set) var declined: Set<FriendsShare> = []

    mutating func confirm(_ shares: Set<FriendsShare>) {
        confirmed.formUnion(shares)
        declined.subtract(shares)
    }

    mutating func decline(_ shares: Set<FriendsShare>) {
        declined.formUnion(shares)
        confirmed.subtract(shares)
    }

    /// Ne garde que les réponses aux partages encore activés. Vrai si une réponse est tombée.
    mutating func keep(_ shares: Set<FriendsShare>) -> Bool {
        let before = self
        confirmed.formIntersection(shares)
        declined.formIntersection(shares)
        return self != before
    }
}

enum FriendsShareAnswersStore {
    private static var key: String { "friends_share_answers.\(LocalAccountScope.storageNamespace)" }

    static func load() -> FriendsShareAnswers {
        UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(FriendsShareAnswers.self, from: $0) } ?? FriendsShareAnswers()
    }

    static func save(_ answers: FriendsShareAnswers) {
        UserDefaults.standard.set(try? JSONEncoder().encode(answers), forKey: key)
    }
}

/// Préférence locale de présence, synchronisée best-effort par la boucle live.
/// Le serveur reste la source de vérité lorsqu'il répond au lancement.
enum SocialPresencePreferenceStore {
    private static var statusKey: String {
        "social_presence_status.\(LocalAccountScope.storageNamespace)"
    }
    private static var customStatusKey: String {
        "social_presence_custom_status.\(LocalAccountScope.storageNamespace)"
    }

    static func loadStatus() -> SocialPresenceStatus {
        guard let raw = UserDefaults.standard.string(forKey: statusKey),
              let status = SocialPresenceStatus(rawValue: raw),
              status != .offline else {
            return .online
        }
        return status
    }

    static func loadCustomStatus() -> String? {
        guard let raw = UserDefaults.standard.string(forKey: customStatusKey) else { return nil }
        return String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100)).nilIfBlank
    }

    static func save(status: SocialPresenceStatus, customStatus: String?) {
        if status != .offline { UserDefaults.standard.set(status.rawValue, forKey: statusKey) }
        let normalized = customStatus.map {
            String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        }
        if let normalized, !normalized.isEmpty {
            UserDefaults.standard.set(normalized, forKey: customStatusKey)
        } else {
            UserDefaults.standard.removeObject(forKey: customStatusKey)
        }
    }
}

private extension String {
    var nilIfBlank: String? { isEmpty ? nil : self }
}

// MARK: - Corps des requêtes d'émission

/// Coordonnées jointes à `POST /api/social/presence`. `accuracy`/`heading`/`speed`
/// omis quand indisponibles (le backend les traite comme null).
struct PresenceLocationPayload: Encodable, Sendable {
    let lat: Double
    let lng: Double
    let accuracy: Double?
    let heading: Double?
    let speed: Double?
    var observedAt: Date? = nil

    private enum CodingKeys: String, CodingKey { case lat, lng, accuracy, heading, speed, observedAt }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(lat, forKey: .lat)
        try values.encode(lng, forKey: .lng)
        try values.encodeIfPresent(accuracy, forKey: .accuracy)
        try values.encodeIfPresent(heading, forKey: .heading)
        try values.encodeIfPresent(speed, forKey: .speed)
        try values.encodeIfPresent(observedAt.map(ObservationTimestamp.string), forKey: .observedAt)
    }
}

/// `POST /api/social/presence`. Le serveur met à jour la présence + `lastSeenAt`,
/// puis stocke la position UNIQUEMENT si `shareLiveLocationWithFriends` est actif
/// (sinon il purge la position obsolète). On envoie tout de même le toggle miroir
/// côté client pour ne pas transmettre de coordonnées quand le partage est coupé.
struct PresencePublishRequest: Encodable, Sendable {
    /// nil : seul le texte change. Le statut affiché ici peut être plus ancien qu'un choix fait ailleurs.
    let status: String?
    let customStatus: String?
    let location: PresenceLocationPayload?
    /// Envoi de l'app (cadence, retour, départ), pas un choix du membre : le serveur ne remplace alors
    /// jamais un « Invisible » choisi sur un autre appareil. Un choix part sans ce champ.
    var automatic = false

    private enum CodingKeys: String, CodingKey { case status, customStatus, location, automatic }
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(status, forKey: .status)
        // nil signifie un effacement explicite après chargement/choix utilisateur.
        // Le départ hors ligne conserve le texte enregistré du profil.
        // Un envoi automatique ne le renvoie pas : il a pu changer sur un autre appareil.
        if status != SocialPresenceStatus.offline.rawValue, !automatic {
            try container.encode(customStatus, forKey: .customStatus)
        }
        if automatic { try container.encode(true, forKey: .automatic) }
        try container.encodeIfPresent(location, forKey: .location)
    }
}

/// `POST /api/social/radio-snapshot`. iOS n'expose pas le signal radio brut
/// (RSRP/RSRQ…) : on ne transmet que la technologie et l'opérateur résolus par
/// `NetworkPathMonitor`, plus lat/lng pour que le serveur résolve la ville.
/// Gated serveur par `shareRadioDataWithFriends` (403 sinon).
struct RadioSnapshotPublishRequest: Encodable, Sendable {
    let technology: String?
    let `operator`: String?
    let lat: Double?
    let lng: Double?
    var observedAt: Date? = nil
    var locationObservedAt: Date? = nil

    enum CodingKeys: String, CodingKey {
        case technology
        case `operator`
        case lat
        case lng
        case observedAt
        case locationObservedAt
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(technology, forKey: .technology)
        try values.encodeIfPresent(`operator`, forKey: .operator)
        try values.encodeIfPresent(lat, forKey: .lat)
        try values.encodeIfPresent(lng, forKey: .lng)
        try values.encodeIfPresent(observedAt.map(ObservationTimestamp.string), forKey: .observedAt)
        try values.encodeIfPresent(locationObservedAt.map(ObservationTimestamp.string), forKey: .locationObservedAt)
    }

}

/// Réponse de `POST /api/social/presence`. `observed`/`nextIntervalMs` pilotent le
/// « boost à la demande » : cadence rapide tant qu'un ami regarde ma position,
/// lente sinon. Champs absents sur un backend antérieur → l'app retombe sur ses
/// cadences par défaut (rétro-compatible).
struct PresenceAck: Decodable, Sendable {
    let ok: Bool?
    let observed: Bool?
    let nextIntervalMs: Int?
    let locationAccepted: Bool?
}

struct RadioSnapshotAck: Decodable, Sendable {
    let ok: Bool?
    let accepted: Bool?
}
