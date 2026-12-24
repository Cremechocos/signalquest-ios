import Foundation

// Contrat aligné sur l'app Android (source de vérité) :
// - GET  /api/gamification/v2/home        → { profile, season, radar[], quests[], … }
//   `?locale=en` traduit `season.name`, `quests` et `radar` (map-nextjs #2230) ; un
//   serveur plus ancien ignore le paramètre : les textes restent ceux qu'il sert.
//   `quests` contient aussi les quêtes commencées de périodes passées (une ligne par `scopeKey`).
// - POST /api/gamification/v2/quest-claim → body { questKey, scopeKey },
//   réponse { alreadyClaimed, award: { pointsAwarded, totalPoints, level } }
// On ne décode ICI que ce dont l'UI iOS a besoin (saison + quêtes), de façon
// tolérante : tous les champs sont optionnels ou munis d'une valeur par défaut,
// un champ manquant ne doit jamais faire échouer l'écran.

struct GamificationV2Season: Decodable, Equatable {
    let code: String?
    let name: String?

    enum CodingKeys: String, CodingKey { case code, name }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = c.decodeFlexibleString(forKey: .code)
        name = c.decodeFlexibleString(forKey: .name)
    }
}

struct GamificationV2Quest: Decodable, Identifiable, Equatable {
    let key: String
    /// Périmètre de la quête (jour/semaine/saison courante) — exigé par le
    /// backend lors du claim, au même titre que la clé.
    let scopeKey: String?
    let title: String?
    let description: String?
    /// `daily` / `weekly` / `seasonal` / `event` / `local` (Android : cadenceLabel).
    let cadence: String?
    let progressValue: Int
    let targetValue: Int
    /// `active` / `completed` / `claimed`.
    let status: String?
    let rewardXp: Int

    var id: String { "\(key)#\(scopeKey ?? "")" }
    var isCompleted: Bool { status == "completed" }
    var isClaimed: Bool { status == "claimed" }
    /// Réclamable = terminée mais récompense pas encore encaissée.
    var isClaimable: Bool { isCompleted && !isClaimed }
    var progress: Double {
        guard targetValue > 0 else { return 0 }
        // Une quête réclamée/terminée est pleine même si le backend a remis
        // le compteur de progression à zéro pour la période suivante.
        if isClaimed || isCompleted { return 1 }
        return min(1, Double(progressValue) / Double(targetValue))
    }

    enum CodingKeys: String, CodingKey {
        case key, scopeKey, title, description, cadence
        case progressValue, targetValue, status, rewardXp
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.decodeFlexibleString(forKey: .key) ?? UUID().uuidString
        scopeKey = c.decodeFlexibleString(forKey: .scopeKey)
        title = c.decodeFlexibleString(forKey: .title)
        description = c.decodeFlexibleString(forKey: .description)
        cadence = c.decodeFlexibleString(forKey: .cadence)
        progressValue = (try? c.decodeIfPresent(Int.self, forKey: .progressValue)) ?? 0
        targetValue = max(1, (try? c.decodeIfPresent(Int.self, forKey: .targetValue)) ?? 1)
        status = c.decodeFlexibleString(forKey: .status)
        rewardXp = (try? c.decodeIfPresent(Int.self, forKey: .rewardXp)) ?? 0
    }

    /// Copie marquée « réclamée » — mise à jour optimiste après un claim réussi.
    func markedClaimed() -> GamificationV2Quest {
        GamificationV2Quest(
            key: key, scopeKey: scopeKey, title: title, description: description,
            cadence: cadence, progressValue: progressValue, targetValue: targetValue,
            status: "claimed", rewardXp: rewardXp
        )
    }

    init(
        key: String, scopeKey: String?, title: String?, description: String?,
        cadence: String?, progressValue: Int, targetValue: Int, status: String?, rewardXp: Int
    ) {
        self.key = key
        self.scopeKey = scopeKey
        self.title = title
        self.description = description
        self.cadence = cadence
        self.progressValue = progressValue
        self.targetValue = max(1, targetValue)
        self.status = status
        self.rewardXp = rewardXp
    }
}

struct GamificationV2Home: Decodable, Equatable {
    let season: GamificationV2Season?
    /// Liste complète des quêtes de la période (l'UI groupe par cadence).
    let quests: [GamificationV2Quest]
    /// Sélection « radar » : quêtes de la période en cours, même pas encore commencées.
    let radar: [GamificationV2Quest]

    enum CodingKeys: String, CodingKey { case season, quests, radar }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        season = try? c.decodeIfPresent(GamificationV2Season.self, forKey: .season)
        quests = c.decodeLossyArray([GamificationV2Quest].self, forKey: .quests)
        radar = c.decodeLossyArray([GamificationV2Quest].self, forKey: .radar)
    }

    init(season: GamificationV2Season?, quests: [GamificationV2Quest], radar: [GamificationV2Quest]) {
        self.season = season
        self.quests = quests
        self.radar = radar
    }

    /// Quêtes affichables, dédupliquées par id. `quests` ne contient que celles déjà commencées,
    /// périodes passées comprises ; `radar`, celles du moment, même à zéro. Une quête d'une
    /// période passée n'y reste que si sa récompense attend encore d'être réclamée.
    func displayQuests(now: Date = Date()) -> [GamificationV2Quest] {
        var seen = Set<String>()
        return (quests + radar).filter { quest in
            seen.insert(quest.id).inserted && (quest.isClaimable || quest.isInCurrentPeriod(seasonCode: season?.code, now: now))
        }
    }
}

/// Périodes des quêtes, calculées comme `questScopeKey` du serveur (packages/db/gamification-v2.ts) :
/// jour et semaine se lisent en UTC, la saison par son code. Une clé inconnue compte comme courante.
enum GamificationQuestPeriod {
    /// Saisons du serveur (`GAMIFICATION_V2_SEASONS`), pour le seul cas où `/home` n'envoie pas la sienne.
    /// « Horizon 2027 » commence le 1er janvier 2027 à 0 h, heure de Paris : 2026-12-31 à 23 h UTC.
    private static let seasons: [(code: String, startsAt: TimeInterval)] = [
        ("2026-s1-reseau-exploration", 1_777_593_600),  // 2026-05-01T00:00:00Z
        ("2027-s1-horizon", 1_798_758_000),             // 2026-12-31T23:00:00Z
    ]

    static func seasonCode(at date: Date) -> String {
        let t = date.timeIntervalSince1970
        return (seasons.last { $0.startsAt <= t } ?? seasons[0]).code
    }

    /// `nil` : cadence inconnue ou absente.
    static func currentScopeKey(cadence: String?, seasonCode: String?, now: Date) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        switch cadence {
        case "daily":
            let parts = calendar.dateComponents([.year, .month, .day], from: now)
            return String(format: "daily:%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        case "weekly":
            let year = calendar.component(.year, from: now)
            guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) else { return nil }
            let day = Int((now.timeIntervalSince(start) / 86_400).rounded(.down))
            let startWeekday = calendar.component(.weekday, from: start) - 1  // getUTCDay : dimanche = 0
            return String(format: "weekly:%04d-%02d", year, (day + startWeekday) / 7 + 1)
        case "seasonal", "event":
            return "season:" + (seasonCode?.isEmpty == false ? seasonCode! : Self.seasonCode(at: now))
        case "local":
            return "local:nearby"
        default:
            return nil
        }
    }
}

extension GamificationV2Quest {
    /// Faux seulement pour une ligne dont le `scopeKey` n'est plus celui de la période en cours.
    func isInCurrentPeriod(seasonCode: String?, now: Date) -> Bool {
        guard let scopeKey, !scopeKey.isEmpty,
              let current = GamificationQuestPeriod.currentScopeKey(cadence: cadence, seasonCode: seasonCode, now: now)
        else { return true }
        return scopeKey == current
    }
}

struct GamificationV2QuestClaim: Decodable {
    let alreadyClaimed: Bool
    let pointsAwarded: Int

    enum CodingKeys: String, CodingKey { case alreadyClaimed, award }
    private struct Award: Decodable {
        let pointsAwarded: Int?
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        alreadyClaimed = (try? c.decodeIfPresent(Bool.self, forKey: .alreadyClaimed)) ?? false
        let award = try? c.decodeIfPresent(Award.self, forKey: .award)
        pointsAwarded = award?.pointsAwarded ?? 0
    }
}

protocol GamificationV2Servicing: Sendable {
    func home() async throws -> GamificationV2Home
    @discardableResult
    func claim(questKey: String, scopeKey: String?) async throws -> GamificationV2QuestClaim
}

final class GamificationV2Service: GamificationV2Servicing {
    private let api: APIClient
    init(api: APIClient) { self.api = api }

    /// `?locale=` : la langue de l'app, pas celle de l'iPhone ni de la région.
    static func localeQuery(language: String) -> [URLQueryItem] {
        [URLQueryItem(name: "locale", value: language.hasPrefix("fr") ? "fr" : "en")]
    }

    func home() async throws -> GamificationV2Home {
        try await home(language: AccountLocaleSync.appLocale)
    }

    func home(language: String) async throws -> GamificationV2Home {
        try await api.request(
            APIEndpoint(path: "/api/gamification/v2/home", query: Self.localeQuery(language: language)), as: GamificationV2Home.self)
    }

    @discardableResult
    func claim(questKey: String, scopeKey: String?) async throws -> GamificationV2QuestClaim {
        struct Body: Encodable {
            let questKey: String
            let scopeKey: String?
        }
        return try await api.requestJSON(
            "/api/gamification/v2/quest-claim",
            body: Body(questKey: questKey, scopeKey: scopeKey)
        )
    }
}
