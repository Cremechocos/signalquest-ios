import Foundation
import UIKit
import UserNotifications

/// Arrêt automatique d'un trajet resté 30 minutes à l'arrêt (AG5-1) : ce qu'on en dit.
enum DriveTestIdleStopNotification {
    static let identifier = "drivetest.idleStop"

    /// Phrase affichée à l'écran et dans la notification. `kept` : le trajet a été enregistré ;
    /// un trajet vide (ni test, ni distance) ne l'est jamais, et la phrase le dit.
    static func message(kept: Bool) -> String {
        kept
            ? String(localized: "30 minutes sans bouger : le trajet est arrêté et enregistré. Pour continuer, lance un nouveau trajet.")
            : String(localized: "30 minutes sans bouger : le trajet est arrêté. Il ne contenait rien à enregistrer.")
    }

    /// Seulement app hors de l'écran, et si l'autorisation existe déjà : on ne la demande pas ici.
    @MainActor
    static func postIfNeeded(kept: Bool) async {
        guard UIApplication.shared.applicationState != .active else { return }
        let status = await MessageReminderNotifications.authorizationStatus()
        guard MessageReminderNotifications.isAllowed(status) else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Drive Test arrêté")
        content.body = message(kept: kept)
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        )
    }
}
