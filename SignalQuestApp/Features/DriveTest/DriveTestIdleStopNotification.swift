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

/// Avis de batterie faible pendant un trajet (TRJ-8) : à 10 % puis à 5 %, quand le trajet se clôt.
struct DriveTestBatteryEvent: Equatable {
    enum Kind: Equatable {
        case warning
        case stopped
    }

    let id = UUID()
    let kind: Kind
    let message: String
}

enum DriveTestBatteryNotification {
    static func warningMessage(percent: Int) -> String {
        String(localized: "Batterie à \(percent) %. Le trajet s’arrêtera à 5 % si l’iPhone n’est pas en charge.")
    }

    /// `kept` : le trajet a été enregistré ; un trajet vide ne l'est jamais, et la phrase le dit.
    static func stoppedMessage(kept: Bool) -> String {
        kept
            ? String(localized: "Batterie très faible : le trajet est arrêté et enregistré.")
            : String(localized: "Batterie très faible : le trajet est arrêté. Il ne contenait rien à enregistrer.")
    }

    /// Seulement app hors de l'écran, et si l'autorisation existe déjà : on ne la demande pas ici.
    @MainActor
    static func postIfNeeded(title: String, body: String) async {
        guard UIApplication.shared.applicationState != .active else { return }
        let status = await MessageReminderNotifications.authorizationStatus()
        guard MessageReminderNotifications.isAllowed(status) else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        // Même catégorie que les alertes de couverture : seule celle-ci passe à l'écran du véhicule.
        content.categoryIdentifier = CarPlayNotificationCategories.coverageAlert
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "drivetest.battery.\(UUID().uuidString)", content: content, trigger: nil)
        )
    }
}
