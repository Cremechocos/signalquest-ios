import BackgroundTasks
import Foundation
import OSLog
import UIKit

/// Envois en attente relancés en arrière-plan (plan 3, vague 1) : iOS réveille
/// l'app quand le réseau est là, sans attendre qu'on la rouvre.
///
/// Deux tâches, déclarées dans l'Info.plist (`BGTaskSchedulerPermittedIdentifiers`,
/// modes `fetch` et `processing`) :
/// - un rafraîchissement court, qu'iOS place selon l'usage de l'app ;
/// - un traitement qui attend le réseau, pour les envois plus longs (photos).
///
/// Les deux vident les mêmes files que le retour au premier plan, avec les
/// mêmes règles (`PendingQueueFlusher`).
enum PendingQueueBackgroundTasks {
    static let refreshIdentifier = "fr.signalquest.ios.pending.refresh"
    static let processingIdentifier = "fr.signalquest.ios.pending.processing"
    static let identifiers = [refreshIdentifier, processingIdentifier]
    /// Identifiant de tâche et issue seulement : jamais de contenu envoyé.
    private static let logger = Logger(subsystem: "fr.signalquest.ios", category: "background-tasks")

    /// Avant la fin du lancement, comme iOS l'exige. Un identifiant absent de
    /// l'Info.plist ferait planter l'app : un test garde les deux listes alignées.
    static func register() {
        for identifier in identifiers {
            _ = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
                // Appelé sur la file principale (`using: .main`) : la tâche ne
                // quitte jamais l'acteur principal.
                nonisolated(unsafe) let task = task
                MainActor.assumeIsolated { run(task) }
            }
        }
    }

    /// Renseigné par `AppServices` : vrai tant qu'une file garde un envoi. Sans lui
    /// (ou s'il doute), le réveil reste demandé, comme avant.
    @MainActor static var pendingWorkProbe: (@MainActor () async -> Bool)?
    @MainActor static var submitWake: () -> Void = { submitRequests() }
    @MainActor static var cancelWake: () -> Void = { cancelRequests() }
    /// Une demande plus récente prime : une sonde partie avant elle ne retire pas son réveil.
    @MainActor private static var generation = 0

    /// Au passage en arrière-plan. Une demande remplace la précédente de même
    /// identifiant : les réarmer à chaque fois ne les accumule pas. Le réveil est
    /// demandé tout de suite (l'app peut être suspendue d'une seconde à l'autre),
    /// puis retiré si plus aucune file ne garde d'envoi.
    @MainActor
    @discardableResult
    static func schedule() -> Task<Void, Never> {
        guard let probe = pendingWorkProbe else {
            submitWake()
            return Task {}
        }
        submitWake()
        generation &+= 1
        let asked = generation
        return Task { @MainActor in
            if await !probe(), asked == generation { cancelWake() }
        }
    }

    /// Une file vient de se remplir alors que l'app n'est pas au premier plan
    /// (réponse depuis une notification, envoi relancé par une push) : le réveil
    /// est redemandé. Au premier plan, le passage en arrière-plan s'en charge.
    @MainActor
    static func queueDidFill() {
        guard UIApplication.shared.applicationState == .background else { return }
        schedule()
    }

    private static func submitRequests() {
        let refresh = BGAppRefreshTaskRequest(identifier: refreshIdentifier)
        refresh.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(refresh)

        let processing = BGProcessingTaskRequest(identifier: processingIdentifier)
        processing.requiresNetworkConnectivity = true
        try? BGTaskScheduler.shared.submit(processing)
    }

    private static func cancelRequests() {
        for identifier in identifiers { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
    }

    @MainActor
    private static func run(_ task: BGTask) {
        // Réarmé tout de suite, puis retiré à la fin si plus rien n'attend.
        schedule()
        let flush = AppServicesHolder.services.pendingQueues.flush()
        // Temps écoulé : les files s'arrêtent entre deux envois, rien n'est perdu.
        task.expirationHandler = { flush.cancel() }
        let identifier = task.identifier
        logger.info("début \(identifier, privacy: .public)")
        Task { @MainActor in
            await flush.value
            let rearmed = schedule()
            // Une fois la tâche rendue, iOS peut suspendre l'app : le réveil inutile est retiré avant.
            // Temps écoulé, on rend la main tout de suite ; le réveil reste demandé.
            if !flush.isCancelled { await rearmed.value }
            task.setTaskCompleted(success: !flush.isCancelled)
            logger.info("fin \(identifier, privacy: .public) interrompue=\(flush.isCancelled, privacy: .public)")
        }
    }
}
