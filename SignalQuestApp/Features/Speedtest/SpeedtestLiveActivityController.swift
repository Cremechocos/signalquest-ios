import Foundation
import ActivityKit

/// Pilote la Live Activity « speedtest en cours » (iOS 16.2+ pour l'API
/// `ActivityContent` non dépréciée). On ne STOCKE pas l'`Activity` (non Sendable) :
/// on la (re)trouve via `Activity.activities` à l'intérieur du `Task`, ce qui
/// évite tout envoi de valeur non-Sendable hors de l'isolation MainActor.
///
/// Prend en charge les rafales : `runIndex`/`runTotal` portent « test i / N ».
@MainActor
final class SpeedtestLiveActivityController {

    private let queue = SpeedtestActivityQueue()

    // PERF-LA-01 : throttle des pushes ActivityKit (le moteur speedtest émet ~7/s).
    private var lastPushDate: Date?
    private var lastPhaseLabel: String?
    /// Contenu déclaré périmé passé ce délai sans mise à jour (MES-06) : une app
    /// tuée en pleine mesure ne laisse plus un état présenté comme actuel.
    static let staleAfter: TimeInterval = 5 * 60

    /// Une mesure ne survit pas à son processus : toute activité encore affichée
    /// au lancement vient d'une app tuée en plein test et resterait figée dans
    /// l'Île dynamique jusqu'à sa fin forcée par iOS, des heures plus tard (MES-06).
    static func endLeftoversFromPreviousLaunch() {
        guard #available(iOS 16.2, *) else { return }
        let leftovers = Set(Activity<SpeedtestActivityAttributes>.activities.map { $0.id })
        Task {
            for activity in Activity<SpeedtestActivityAttributes>.activities where leftovers.contains(activity.id) {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    /// Vrai si les Live Activities sont autorisées (réglages système) et l'API dispo.
    var isAvailable: Bool {
        guard #available(iOS 16.2, *) else { return false }
        return ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// Démarre (ou réutilise) la Live Activity. Réutilise une activité existante
    /// plutôt que d'en empiler une seconde.
    func start(serverName: String, network: String, runIndex: Int = 1, runTotal: Int = 1) {
        guard #available(iOS 16.2, *) else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        lastPushDate = nil; lastPhaseLabel = nil   // nouveau test : la 1re mise à jour pousse
        let state = SpeedtestActivityAttributes.ContentState(
            phaseLabel: runTotal > 1 ? String(localized: "Test \(runIndex)/\(runTotal)") : String(localized: "Démarrage"),
            downloadMbps: 0, uploadMbps: 0, pingMs: 0, progress: 0.04,
            runIndex: runIndex, runTotal: runTotal, finished: false
        )
        if let activityID = queue.activityID, Activity<SpeedtestActivityAttributes>.activities.contains(where: { $0.id == activityID }) {
            push(state)
            return
        }
        let attributes = SpeedtestActivityAttributes(serverName: serverName, network: network)
        queue.activityID = try? Activity.request(
            attributes: attributes,
            content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(Self.staleAfter))
        ).id
    }

    func update(
        phaseLabel: String,
        downloadMbps: Double,
        uploadMbps: Double,
        pingMs: Double,
        progress: Double,
        runIndex: Int = 1,
        runTotal: Int = 1
    ) {
        guard #available(iOS 16.2, *) else { return }
        // Ne pousse à ActivityKit que sur changement de phase ou toutes les ~800 ms :
        // SpringBoard re-render l'écran verrouillé + l'Île dynamique à chaque push, et
        // ~7 pushes/s en continu (rafale Drive Test) chauffent l'appareil. La jauge du
        // panneau SwiftUI ne passe pas par ici → elle reste à pleine cadence.
        let now = Date()
        if phaseLabel == lastPhaseLabel, let last = lastPushDate, now.timeIntervalSince(last) < 0.8 {
            return
        }
        lastPushDate = now
        lastPhaseLabel = phaseLabel
        push(SpeedtestActivityAttributes.ContentState(
            phaseLabel: phaseLabel,
            downloadMbps: downloadMbps, uploadMbps: uploadMbps, pingMs: pingMs,
            progress: progress, runIndex: runIndex, runTotal: runTotal, finished: false
        ))
    }

    /// Termine la Live Activity en affichant le résultat final un court instant.
    /// `phaseLabel` remplace le libellé de fin ; `keepsVisible` laisse l'état final
    /// sur l'écran verrouillé (arrêt qu'il faut pouvoir lire plus tard).
    func end(downloadMbps: Double = 0, uploadMbps: Double = 0, pingMs: Double = 0, runIndex: Int = 1, runTotal: Int = 1,
             phaseLabel: String? = nil, keepsVisible: Bool = false) {
        guard #available(iOS 16.2, *) else { return }
        lastPushDate = nil; lastPhaseLabel = nil
        let content = ActivityContent(
            state: SpeedtestActivityAttributes.ContentState(
                phaseLabel: phaseLabel ?? (runTotal > 1 ? String(localized: "Rafale terminée") : String(localized: "Terminé")),
                downloadMbps: downloadMbps, uploadMbps: uploadMbps, pingMs: pingMs,
                progress: 1, runIndex: runIndex, runTotal: runTotal, finished: true
            ),
            staleDate: nil
        )
        queue.enqueue(finishing: true) { id in
            for activity in Activity<SpeedtestActivityAttributes>.activities where activity.id == id {
                await activity.end(content, dismissalPolicy: keepsVisible ? .default : .after(.now + 4))
            }
        }
    }

    /// Termine immédiatement toute activité résiduelle (annulation, erreur).
    func cancel() {
        guard #available(iOS 16.2, *) else { return }
        lastPushDate = nil; lastPhaseLabel = nil
        queue.enqueue(finishing: true) { id in
            for activity in Activity<SpeedtestActivityAttributes>.activities where activity.id == id {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    @available(iOS 16.2, *)
    private func push(_ state: SpeedtestActivityAttributes.ContentState) {
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(Self.staleAfter))
        queue.enqueue(finishing: false) { id in
            for activity in Activity<SpeedtestActivityAttributes>.activities where activity.id == id {
                await activity.update(content)
            }
        }
    }
}

@MainActor
final class SpeedtestActivityQueue {
    // Chaque pilote ne touche qu’à sa propre activité. Capturer l’identifiant
    // avant de suspendre évite de terminer la mesure suivante par accident.
    var activityID: String?
    private(set) var lastOperation: Task<Void, Never>?

    func enqueue(finishing: Bool, operation: @escaping @MainActor (String) async -> Void) {
        guard let id = activityID else { return }
        if finishing { activityID = nil }
        let previous = lastOperation
        lastOperation = Task {
            await previous?.value
            await operation(id)
        }
    }
}
