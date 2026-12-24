import Foundation
import UserNotifications

/// « Me le rappeler » : une notification locale programmée sur l'iPhone, qui sonne même
/// hors ligne (MSG-3). Le serveur garde la liste des rappels ; l'appareil garde de quoi
/// les programmer, par compte, et les recale au retour au premier plan.
///
/// iOS ne garde que 64 notifications en attente par app : on programme les plus proches
/// (`maxScheduled`), les autres attendent dans le dépôt local.
enum MessageReminderNotifications {
    static let type = "message_reminder"
    private static let identifierPrefix = "message-reminder:"
    private static let storeKey = "messageReminders.local.v1"
    /// Une part des 64 places reste libre pour les autres notifications locales.
    static let maxScheduled = 40
    private static let previewLimit = 140

    /// Un rappel à programmer. `reason` et `messageText` restent vides pour un message chiffré ou
    /// d'une conversation protégée. Le texte affiché se calcule à la programmation, avec le
    /// réglage de confidentialité du moment.
    struct Entry: Codable, Equatable, Sendable {
        let reminderId: String
        let ownerScopeId: String
        let conversationId: String
        let messageId: String
        let fireDate: Date
        let name: String
        let reason: String?
        let messageText: String?
        let hidesContent: Bool
    }

    struct Presentation: Equatable, Sendable {
        let title: String
        let body: String
    }

    static func identifier(reminderId: String) -> String { identifierPrefix + reminderId }

    /// Rappel d'une conversation chiffrée : le serveur n'en sait rien, il reste sur cet appareil.
    private static let deviceOnlyPrefix = "device-only:"
    static func makeDeviceOnlyId() -> String { deviceOnlyPrefix + UUID().uuidString }
    static func isDeviceOnly(_ reminderId: String) -> Bool { reminderId.hasPrefix(deviceOnlyPrefix) }

    // MARK: - Texte

    /// Un message chiffré ou d'une conversation protégée ne montre jamais son contenu ni son motif :
    /// « Rappel : un message de <nom> » (sans le nom en mode « Tout masquer »). Sinon, le motif
    /// du rappel, à défaut le début du message.
    static func presentation(
        name: String,
        reason: String?,
        messageText: String?,
        hidesContent: Bool,
        privacy: E2EEV2NotificationPrivacy
    ) -> Presentation {
        if hidesContent {
            let body = privacy == .hidden
                ? String(localized: "Rappel : un message")
                : SQElision.apply(String(localized: "Rappel : un message de \(name)"), name: name)
            return Presentation(title: "SignalQuest", body: body)
        }
        let text = preview(reason) ?? preview(messageText) ?? SQElision.apply(String(localized: "Un message de \(name)"), name: name)
        return Presentation(title: String(localized: "Rappel : \(name)"), body: text)
    }

    static func presentation(for entry: Entry, privacy: E2EEV2NotificationPrivacy) -> Presentation {
        presentation(name: entry.name, reason: entry.reason, messageText: entry.messageText,
                     hidesContent: entry.hidesContent, privacy: privacy)
    }

    static func preview(_ text: String?) -> String? {
        guard let text else { return nil }
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return flat.isEmpty ? nil : String(flat.prefix(previewLimit))
    }

    // MARK: - Plan

    /// Les rappels à venir du compte, les plus proches d'abord, dans la limite d'iOS.
    static func plan(entries: [Entry], owner: String, now: Date, limit: Int = maxScheduled) -> [Entry] {
        Array(
            entries
                .filter { $0.ownerScopeId == owner && $0.fireDate > now }
                .sorted { $0.fireDate < $1.fireDate }
                .prefix(max(0, limit))
        )
    }

    /// Ce qu'il faut ajouter à la file d'iOS (rappel absent, ou dont le texte a changé avec le réglage
    /// de confidentialité), et ce qui n'y a plus sa place (rappel supprimé, ou plus lointain).
    static func changes(
        wanted: [Entry], pending: [String: Presentation], privacy: E2EEV2NotificationPrivacy
    ) -> (add: [Entry], remove: [String]) {
        let wantedIdentifiers = Set(wanted.map { identifier(reminderId: $0.reminderId) })
        let add = wanted.filter {
            pending[identifier(reminderId: $0.reminderId)] != presentation(for: $0, privacy: privacy)
        }
        let remove = pending.keys
            .filter { $0.hasPrefix(identifierPrefix) && !wantedIdentifiers.contains($0) }
            .sorted()
        return (add, remove)
    }

    static func request(for entry: Entry, privacy: E2EEV2NotificationPrivacy) -> UNNotificationRequest {
        let shown = presentation(for: entry, privacy: privacy)
        let content = UNMutableNotificationContent()
        content.title = shown.title
        content.body = shown.body
        content.sound = .default
        content.userInfo = [
            "type": type,
            "conversationId": entry.conversationId,
            "messageId": entry.messageId,
            "recipientOwnerScope": entry.ownerScopeId,
        ]
        // L'instant est fixé avec son fuseau : un voyage ne décale pas le rappel.
        var components = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: entry.fireDate
        )
        components.timeZone = Calendar.current.timeZone
        return UNNotificationRequest(
            identifier: identifier(reminderId: entry.reminderId),
            content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        )
    }

    // MARK: - Dépôt local

    static func load(defaults: UserDefaults = .standard) -> [Entry] {
        guard let data = defaults.data(forKey: storeKey),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries
    }

    static func save(_ entries: [Entry], defaults: UserDefaults = .standard) {
        if entries.isEmpty {
            defaults.removeObject(forKey: storeKey)
        } else if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: storeKey)
        }
    }

    /// Les rappels à venir d'une conversation, gardés sur cet appareil.
    static func upcoming(
        conversationId: String, owner: String, now: Date = Date(), defaults: UserDefaults = .standard
    ) -> [Entry] {
        plan(entries: load(defaults: defaults).filter { $0.conversationId == conversationId },
             owner: owner, now: now, limit: .max)
    }

    // MARK: - Programmation

    /// Pose un rappel, ou remplace celui qui a le même identifiant.
    static func schedule(
        _ entry: Entry,
        defaults: UserDefaults = .standard,
        center: UNUserNotificationCenter = .current()
    ) async {
        var entries = load(defaults: defaults).filter { $0.reminderId != entry.reminderId }
        entries.append(entry)
        save(entries, defaults: defaults)
        await resync(defaults: defaults, center: center)
    }

    /// Annule un rappel supprimé : le suivant, resté dans le dépôt, prend sa place.
    static func cancel(
        reminderId: String,
        defaults: UserDefaults = .standard,
        center: UNUserNotificationCenter = .current()
    ) async {
        save(load(defaults: defaults).filter { $0.reminderId != reminderId }, defaults: defaults)
        center.removePendingNotificationRequests(withIdentifiers: [identifier(reminderId: reminderId)])
        await resync(defaults: defaults, center: center)
    }

    /// Les rappels d'un compte qui quitte l'appareil : dépôt et notifications en attente.
    static func erase(
        ownerScopeId: String, defaults: UserDefaults = .standard, center: UNUserNotificationCenter = .current()
    ) {
        let all = load(defaults: defaults)
        let gone = all.filter { $0.ownerScopeId == ownerScopeId }
        guard !gone.isEmpty else { return }
        save(all.filter { $0.ownerScopeId != ownerScopeId }, defaults: defaults)
        center.removePendingNotificationRequests(withIdentifiers: gone.map { identifier(reminderId: $0.reminderId) })
    }

    /// Ceux d'une conversation que le serveur ne liste plus (supprimés depuis un autre appareil).
    static func cancelMissing(
        conversationId: String,
        keeping reminderIds: Set<String>,
        defaults: UserDefaults = .standard,
        center: UNUserNotificationCenter = .current()
    ) async {
        let all = load(defaults: defaults)
        let kept = all.filter {
            $0.conversationId != conversationId || reminderIds.contains($0.reminderId) || isDeviceOnly($0.reminderId)
        }
        guard kept.count != all.count else { return }
        save(kept, defaults: defaults)
        await resync(defaults: defaults, center: center)
    }

    /// Recale la file d'iOS sur le dépôt : au retour au premier plan, et après chaque changement
    /// (rappel posé ou supprimé, réglage de confidentialité).
    static func resync(
        owner: String? = PushOwnerScope.current,
        now: Date = Date(),
        defaults: UserDefaults = .standard,
        center: UNUserNotificationCenter = .current()
    ) async {
        guard let owner else { return }
        // Un rappel passé a sonné : il quitte le dépôt.
        let entries = load(defaults: defaults).filter { $0.fireDate > now }
        save(entries, defaults: defaults)
        let wanted = plan(entries: entries, owner: owner, now: now)
        let pending = await pendingReminders(center: center)
        let privacy = E2EEV2NotificationPrivacyStore.get(ownerScopeId: owner)
        let diff = changes(wanted: wanted, pending: pending, privacy: privacy)
        if !diff.remove.isEmpty { center.removePendingNotificationRequests(withIdentifiers: diff.remove) }
        for entry in diff.add {
            // Relu à chaque ajout : un rappel supprimé pendant l'attente ne revient pas.
            guard load(defaults: defaults).contains(entry) else { continue }
            try? await center.add(request(for: entry, privacy: privacy))
        }
    }

    /// Déconnexion : les rappels du compte partent de l'iPhone, en attente comme déjà livrés.
    static func removeAll(defaults: UserDefaults = .standard, center: UNUserNotificationCenter = .current()) async {
        let entries = load(defaults: defaults)
        save([], defaults: defaults)
        let pending = await pendingReminders(center: center).keys
        let identifiers = Set(entries.map { identifier(reminderId: $0.reminderId) }).union(pending)
        guard !identifiers.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: Array(identifiers))
        center.removeDeliveredNotifications(withIdentifiers: Array(identifiers))
    }

    private static func pendingReminders(center: UNUserNotificationCenter) async -> [String: Presentation] {
        await withCheckedContinuation { continuation in
            center.getPendingNotificationRequests { requests in
                let reminders = requests.filter { $0.identifier.hasPrefix(identifierPrefix) }
                continuation.resume(returning: Dictionary(
                    reminders.map { ($0.identifier, Presentation(title: $0.content.title, body: $0.content.body)) },
                    uniquingKeysWith: { first, _ in first }
                ))
            }
        }
    }

    // MARK: - Autorisation

    static func authorizationStatus(center: UNUserNotificationCenter = .current()) async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    static func isAllowed(_ status: UNAuthorizationStatus) -> Bool {
        switch status {
        case .authorized, .provisional, .ephemeral: true
        default: false
        }
    }

    /// Pose la question système quand elle n'a jamais été posée : le geste « Ajouter le rappel »
    /// lui donne son sens. Ne change aucun réglage du compte. Renvoie l'état après la question.
    static func requestAuthorizationIfNeeded(center: UNUserNotificationCenter = .current()) async -> UNAuthorizationStatus {
        let status = await authorizationStatus(center: center)
        guard status == .notDetermined else { return status }
        _ = try? await center.requestAuthorization(options: [.alert, .badge, .sound, .providesAppNotificationSettings])
        return await authorizationStatus(center: center)
    }
}
