import Foundation

/// Quelle fenêtre relire à chaque cycle de la liste Sentinelle, et comment la fondre dans
/// les 24 h déjà en mémoire (TRB-4).
///
/// Le serveur ne sait servir que des fenêtres entières (`1h`, `24h`…), sans « depuis tel
/// instant » : relire 24 h de brut toutes les 20 s coûtait des centaines de Kio par box.
/// On relit donc la dernière heure à chaque cycle, qui couvre tout ce qui est arrivé depuis
/// la lecture précédente, et les 24 h entières seulement de loin en loin. Les points déjà
/// reçus ne sont jamais corrigés côté serveur : la fusion rend la même suite qu'une lecture
/// complète, à ceci près que la fenêtre de 24 h glisse au rythme des lectures complètes.
struct SentinelleSeriesPlanner: Equatable, Sendable {
    /// Entre deux lectures complètes de 24 h.
    static let fullReadInterval: TimeInterval = 5 * 60
    /// Au-delà, la dernière heure ne couvre plus ce qui a été manqué : lecture complète.
    static let maxIncrementalGap: TimeInterval = 50 * 60
    static let windowLength: TimeInterval = 24 * 3600

    private var fullReadAt: [String: Date] = [:]
    private var readAt: [String: Date] = [:]

    func window(for targetId: String, now: Date, forceFull: Bool = false) -> SentinelleWindow {
        guard !forceFull, let full = fullReadAt[targetId], let last = readAt[targetId],
              now.timeIntervalSince(full) < Self.fullReadInterval,
              now.timeIntervalSince(last) < Self.maxIncrementalGap else { return .h24 }
        return .h1
    }

    /// À appeler une fois la lecture reçue ET gardée ; `now` est l'instant de la requête.
    mutating func recordRead(targetId: String, window: SentinelleWindow, at now: Date) {
        readAt[targetId] = now
        if window == .h24 { fullReadAt[targetId] = now }
    }

    /// Oublie les box qui ne sont plus listées.
    mutating func retain(_ ids: Set<String>) {
        fullReadAt = fullReadAt.filter { ids.contains($0.key) }
        readAt = readAt.filter { ids.contains($0.key) }
    }

    /// Les points déjà reçus avant le premier point de `recent`, puis `recent`, bornés à
    /// 24 h avant le plus récent. Un `recent` vide ne change rien.
    static func merged(previous: [SentinelleSeriesPoint], recent: [SentinelleSeriesPoint]) -> [SentinelleSeriesPoint] {
        guard let first = recent.map(\.at).min() else { return previous }
        let all = previous.filter { $0.at < first } + recent
        guard let newest = all.map(\.at).max() else { return all }
        let cutoff = newest.addingTimeInterval(-windowLength)
        return all.filter { $0.at >= cutoff }
    }
}

/// Rythme des lectures de la liste (AG5-3).
enum SentinelleRefreshPolicy {
    /// Secondes à attendre avant la prochaine lecture : 0 = lire tout de suite (rien de
    /// chargé, ou données plus vieilles que l'intervalle).
    static func delayBeforeNextLoad(lastRefresh: Date?, now: Date, interval: TimeInterval) -> TimeInterval {
        guard let lastRefresh else { return 0 }
        let remaining = interval - now.timeIntervalSince(lastRefresh)
        return remaining > 0 ? min(remaining, interval) : 0
    }
}

/// Valeur rendue une seule fois : le lien de partage d'arrivée.
struct SentinelleOneShot: Equatable {
    private var taken = false

    mutating func take(_ value: String?) -> String? {
        guard !taken else { return nil }
        taken = true
        return value
    }
}
