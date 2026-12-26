import Foundation
import CryptoKit
import FirebaseMessaging
import UIKit
import UserNotifications
import os

private struct OutageNotificationReceiptResponse: Decodable {
    let ok: Bool?
}

struct PushRegistrationRecord: Codable, Equatable, Sendable {
    let ownerScopeId: String
    let token: String
    let deviceID: String
    let revocationSecret: String?
    let registeredAt: Date
}

enum PushOwnerScope {
    static func id(for userID: String) -> String {
        let digest = SHA256.hash(data: Data(userID.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return "user:\(digest)"
    }

    static var current: String? {
        LocalAccountScope.currentUserId.map(id(for:))
    }
}

/// Les deux jetons ont chacun leur file de reçus, dans des clés Keychain distinctes.
enum PushTokenKind: Sendable {
    case notification
    case voip
}

struct InstallationIdentity: Sendable {
    private enum Key {
        static let deviceID = "installation.device-id"
        static let fcmToken = "installation.fcm-token"

        static func pendingRevocations(_ kind: PushTokenKind) -> String {
            kind == .notification ? "push.pending-revocations.v2" : "push.voip-pending-revocations.v1"
        }

        static func registration(ownerScopeId: String, kind: PushTokenKind) -> String {
            let digest = SHA256.hash(data: Data(ownerScopeId.utf8))
                .map { String(format: "%02x", $0) }
                .joined()
            return kind == .notification ? "push.registration.v2.\(digest)" : "push.voip-registration.v1.\(digest)"
        }
    }

    private final class Storage: @unchecked Sendable {
        let store: TokenStore
        private let lock = NSLock()
        /// Identifiant de secours quand le Keychain ne répond pas : valable pour
        /// ce processus seulement, jamais écrit à la place de l'identifiant d'installation.
        var transientDeviceID: String?

        init(store: TokenStore) {
            self.store = store
        }

        func withLock<T>(_ body: (TokenStore) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body(store)
        }
    }

    private let storage: Storage

    init(store: TokenStore = KeychainStore(service: "fr.signalquest.ios.installation")) {
        storage = Storage(store: store)
    }

    func deviceID() -> String {
        storage.withLock { store in
            let stored: String?
            do {
                stored = try store.string(for: Key.deviceID)
            } catch {
                if let transient = storage.transientDeviceID { return transient }
                let transient = UUID().uuidString.lowercased()
                storage.transientDeviceID = transient
                return transient
            }
            if let existing = stored, !existing.isEmpty {
                return existing
            }
            let created = UUID().uuidString.lowercased()
            try? store.set(created, for: Key.deviceID, accessibility: .afterFirstUnlock)
            return created
        }
    }

    func saveFCMToken(_ token: String) {
        storage.withLock { store in
            try? store.set(token, for: Key.fcmToken, accessibility: .afterFirstUnlock)
        }
    }

    func storedFCMToken() -> String? {
        storage.withLock { store in
            (try? store.string(for: Key.fcmToken)) ?? nil
        }
    }

    func clearFCMToken() {
        storage.withLock { store in
            try? store.remove(Key.fcmToken)
        }
    }

    func saveRegistration(_ record: PushRegistrationRecord, kind: PushTokenKind = .notification) -> Bool {
        guard record.ownerScopeId.hasPrefix("user:"),
              !record.token.isEmpty,
              !record.deviceID.isEmpty,
              let data = try? JSONEncoder.signalQuest.encode(record),
              let json = String(data: data, encoding: .utf8) else { return false }
        return storage.withLock { store in
            do {
                try store.set(
                    json,
                    for: Key.registration(ownerScopeId: record.ownerScopeId, kind: kind),
                    accessibility: .afterFirstUnlock
                )
                removePendingLocked(matchingToken: record.token, store: store, kind: kind)
                return true
            } catch {
                return false
            }
        }
    }

    func registration(ownerScopeId: String, kind: PushTokenKind = .notification) -> PushRegistrationRecord? {
        guard ownerScopeId.hasPrefix("user:") else { return nil }
        return storage.withLock { store in
            // Keychain muet (iPhone pas encore déverrouillé) : rien n'est lu, donc rien n'est effacé.
            guard let json = (try? store.string(for: Key.registration(ownerScopeId: ownerScopeId, kind: kind))) ?? nil else {
                return nil
            }
            guard let data = json.data(using: .utf8),
                  let record = try? JSONDecoder.signalQuest.decode(PushRegistrationRecord.self, from: data),
                  record.ownerScopeId == ownerScopeId,
                  !record.token.isEmpty,
                  !record.deviceID.isEmpty else {
                try? store.remove(Key.registration(ownerScopeId: ownerScopeId, kind: kind))
                return nil
            }
            return record
        }
    }

    func removeRegistration(ownerScopeId: String, kind: PushTokenKind = .notification) {
        guard ownerScopeId.hasPrefix("user:") else { return }
        storage.withLock { store in
            try? store.remove(Key.registration(ownerScopeId: ownerScopeId, kind: kind))
        }
    }

    func enqueuePendingRevocation(_ record: PushRegistrationRecord, kind: PushTokenKind = .notification) {
        guard let secret = record.revocationSecret, !secret.isEmpty else { return }
        storage.withLock { store in
            var pending = pendingRevocationsLocked(store: store, kind: kind)
            pending.removeAll { $0.ownerScopeId == record.ownerScopeId || $0.token == record.token }
            pending.append(record)
            savePendingRevocationsLocked(pending, store: store, kind: kind)
        }
    }

    func pendingRevocations(kind: PushTokenKind = .notification) -> [PushRegistrationRecord] {
        storage.withLock { pendingRevocationsLocked(store: $0, kind: kind) }
    }

    func completePendingRevocation(_ record: PushRegistrationRecord, kind: PushTokenKind = .notification) {
        storage.withLock { store in
            var pending = pendingRevocationsLocked(store: store, kind: kind)
            pending.removeAll { $0.ownerScopeId == record.ownerScopeId && $0.token == record.token }
            savePendingRevocationsLocked(pending, store: store, kind: kind)
        }
    }

    private func pendingRevocationsLocked(store: TokenStore, kind: PushTokenKind) -> [PushRegistrationRecord] {
        guard let json = (try? store.string(for: Key.pendingRevocations(kind))) ?? nil else { return [] }
        guard let data = json.data(using: .utf8),
              let records = try? JSONDecoder.signalQuest.decode([PushRegistrationRecord].self, from: data) else {
            try? store.remove(Key.pendingRevocations(kind))
            return []
        }
        return records.filter {
            $0.ownerScopeId.hasPrefix("user:") &&
                !$0.token.isEmpty &&
                !$0.deviceID.isEmpty &&
                !($0.revocationSecret?.isEmpty ?? true)
        }
    }

    private func savePendingRevocationsLocked(_ records: [PushRegistrationRecord], store: TokenStore, kind: PushTokenKind) {
        guard !records.isEmpty else {
            try? store.remove(Key.pendingRevocations(kind))
            return
        }
        guard let data = try? JSONEncoder.signalQuest.encode(records),
              let json = String(data: data, encoding: .utf8) else { return }
        try? store.set(json, for: Key.pendingRevocations(kind), accessibility: .afterFirstUnlock)
    }

    private func removePendingLocked(matchingToken token: String, store: TokenStore, kind: PushTokenKind) {
        var pending = pendingRevocationsLocked(store: store, kind: kind)
        pending.removeAll { $0.token == token }
        savePendingRevocationsLocked(pending, store: store, kind: kind)
    }
}

private struct DevicePushRegistration: Encodable {
    let fcmToken: String
    let platform: String
    let deviceId: String
    let environment: String
    let locale: String
    let timeZone: String
}

struct DevicePushRegistrationResponse: Decodable {
    let success: Bool?
    let ownerScope: String?
    let revocationSecret: String?
    let deviceId: String?
    let environment: String?

    func verifiedSecret(ownerScopeId: String, deviceID: String, environment expectedEnvironment: String) -> String? {
        guard success == true,
              ownerScope == ownerScopeId,
              deviceId == deviceID,
              environment == expectedEnvironment,
              let revocationSecret, !revocationSecret.isEmpty else { return nil }
        return revocationSecret
    }
}

private struct DevicePushRevocation: Encodable {
    let fcmToken: String
    let platform: String?
    let deviceId: String?
    let environment: String?
    let revocationSecret: String?
}

struct E2EEV2NotificationScope: Equatable, Sendable {
    let ownerScopeId: String
    let sessionId: String

    func matches(ownerScopeId: String?, sessionId: String?) -> Bool {
        self.ownerScopeId == ownerScopeId && self.sessionId == sessionId
    }

    var isCurrent: Bool {
        matches(ownerScopeId: PushOwnerScope.current, sessionId: LocalAccountScope.currentSessionId)
    }

    static func capture() -> E2EEV2NotificationScope? {
        guard let ownerScopeId = PushOwnerScope.current,
              let sessionId = LocalAccountScope.currentSessionId else { return nil }
        let scope = E2EEV2NotificationScope(ownerScopeId: ownerScopeId, sessionId: sessionId)
        return scope.isCurrent ? scope : nil
    }

    static func publishIfCurrent(
        isCurrent: () -> Bool,
        publish: () async -> Bool,
        cancel: () -> Void
    ) async -> Bool {
        guard isCurrent() else { return false }
        let published = await publish()
        guard isCurrent() else {
            cancel()
            return false
        }
        return published
    }

    /// Une notification chiffrée, posée par l'app (`e2ee-v2:…`) ou par
    /// l'extension, qui garde l'identifiant APNs mais marque son type.
    static func isEncryptedNotification(identifier: String, userInfo: [AnyHashable: Any]) -> Bool {
        identifier.hasPrefix("e2ee-v2:") || userInfo["type"] as? String == "e2ee_v2_envelope"
    }

    static func clearPostedNotifications() {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { notifications in
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: notifications
                .filter { isEncryptedNotification(identifier: $0.request.identifier, userInfo: $0.request.content.userInfo) }
                .map(\.request.identifier))
        }
        center.getPendingNotificationRequests { requests in
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: requests
                .map(\.identifier).filter { $0.hasPrefix("e2ee-v2:") })
        }
    }
}

enum E2EEV2NotificationPrivacyStore {
    static func get(ownerScopeId: String? = PushOwnerScope.current) -> E2EEV2NotificationPrivacy {
        guard let ownerScopeId else { return .hidden }
        return E2EEV2NotificationPrivacy(
            rawValue: UserDefaults.standard.string(forKey: key(ownerScopeId)) ?? ""
        ) ?? .full
    }

    @discardableResult
    static func set(_ value: E2EEV2NotificationPrivacy, ownerScopeId: String? = PushOwnerScope.current) -> Bool {
        guard let ownerScopeId else { return false }
        let previous = get(ownerScopeId: ownerScopeId)
        UserDefaults.standard.set(value.rawValue, forKey: key(ownerScopeId))
        if ownerScopeId == PushOwnerScope.current {
            if previous != value {
                guard E2EEV2NotificationContextEvents.revoke() else {
                    UserDefaults.standard.set(previous.rawValue, forKey: key(ownerScopeId))
                    return false
                }
                E2EEV2NotificationScope.clearPostedNotifications()
            }
            E2EEV2NotificationContextEvents.requestRefresh(.preferences)
        }
        return true
    }

    /// Plus d'avis à accepter (choix d'Alexandre, 09/11) : le contenu complet est
    /// actif par défaut, et se change dans Réglages › Notifications.
    static func isNoticeAcknowledged(ownerScopeId: String? = PushOwnerScope.current) -> Bool {
        ownerScopeId != nil
    }

    @discardableResult
    static func acknowledgeNotice(
        privacy: E2EEV2NotificationPrivacy,
        ownerScopeId: String? = PushOwnerScope.current
    ) -> Bool {
        guard let ownerScopeId, ownerScopeId == PushOwnerScope.current else { return false }
        let previous = get(ownerScopeId: ownerScopeId)
        let previouslyAcknowledged = isNoticeAcknowledged(ownerScopeId: ownerScopeId)
        UserDefaults.standard.set(privacy.rawValue, forKey: key(ownerScopeId))
        UserDefaults.standard.set(true, forKey: "e2ee-v2-preview-notice-v1.\(ownerScopeId)")
        guard E2EEV2NotificationContextEvents.revoke() else {
            UserDefaults.standard.set(previous.rawValue, forKey: key(ownerScopeId))
            UserDefaults.standard.set(previouslyAcknowledged, forKey: "e2ee-v2-preview-notice-v1.\(ownerScopeId)")
            return false
        }
        E2EEV2NotificationScope.clearPostedNotifications()
        E2EEV2NotificationContextEvents.requestRefresh(.preferences)
        return true
    }

    private static func key(_ ownerScopeId: String) -> String {
        "e2ee-v2-notification-privacy.\(ownerScopeId)"
    }
}

enum PushRecipientDecision: Equatable {
    case acceptTargeted
    case acceptPublic
    case rejectNoActiveAccount
    case rejectMissingTarget
    case rejectWrongAccount
}

enum PushRecipientPolicy {
    static func evaluate(
        _ info: [AnyHashable: Any],
        currentOwnerScopeId: String? = PushOwnerScope.current
    ) -> PushRecipientDecision {
        let declaredOwner = string(info, "recipientOwnerScope")
        if let declaredOwner {
            guard let currentOwnerScopeId else { return .rejectNoActiveAccount }
            return declaredOwner == currentOwnerScopeId ? .acceptTargeted : .rejectWrongAccount
        }

        guard isAccountBound(info) else { return .acceptPublic }
        return currentOwnerScopeId == nil ? .rejectNoActiveAccount : .rejectMissingTarget
    }

    static func accepts(
        _ info: [AnyHashable: Any],
        currentOwnerScopeId: String? = PushOwnerScope.current
    ) -> Bool {
        switch evaluate(info, currentOwnerScopeId: currentOwnerScopeId) {
        case .acceptTargeted, .acceptPublic: true
        case .rejectNoActiveAccount, .rejectMissingTarget, .rejectWrongAccount: false
        }
    }

    /// Diffusions publiques du serveur : le même contenu pour tous, rien du compte.
    private static let publicTypes: Set<String> = ["anfr_update", "anfr_map_update", "data_update"]

    /// Même règle que le serveur : tout type est lié au compte, sauf les diffusions
    /// publiques. Une notification locale sans type ni identifiant (appel chiffré à
    /// déverrouiller, alerte de couverture CarPlay) ne vise aucun compte.
    private static func isAccountBound(_ info: [AnyHashable: Any]) -> Bool {
        if string(info, "conversationId", "conversation_id", "messageId", "message_id",
                  "callId", "call_id", "sessionId", "session_id") != nil {
            return true
        }
        guard let type = string(info, "type")?.lowercased() else { return false }
        return !publicTypes.contains(type)
    }

    private static func string(_ info: [AnyHashable: Any], _ keys: String...) -> String? {
        for key in keys {
            if let value = info[key] as? String {
                let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !normalized.isEmpty { return normalized }
            }
        }
        return nil
    }
}

/// Registers the device for remote notifications. The backend supports Firebase
/// Cloud Messaging — we forward whichever token we have (APNs for now, FCM
/// once the firebase-ios-sdk Swift Package is wired in) via
/// `/api/user/fcm-token`.
final class PushNotificationService: NSObject, @unchecked Sendable {
    private let api: APIClient
    /// Les routes vont à la fenêtre au premier plan (TRX-08).
    private let routing: WindowRouting
    private let identity: InstallationIdentity
    private let deviceID: String
    private let notificationContextBridge: E2EEV2NotificationContextBridge
    private var notificationContextObserver: NSObjectProtocol?
    private let logger = Logger(subsystem: "fr.signalquest.ios", category: "Push")
    /// Protégé par un verrou : `didRegister` est appelé sur un thread système
    /// (callback APNs) tandis que `unregister` est appelé depuis une tâche async.
    private let lastToken = OSAllocatedUnfairLock<String?>(initialState: nil)
    /// Les notifications étaient refusées au dernier contrôle : reconnaît l'accord donné
    /// ensuite dans les Réglages d'iOS (APL-6).
    private let wasDenied = OSAllocatedUnfairLock<Bool>(initialState: false)
    /// Contrôle au retour au premier plan en cours : les appelants simultanés l'attendent ensemble.
    private let foregroundTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

    /// Un seul routeur, pour les tests.
    convenience init(
        api: APIClient,
        router: AppRouter,
        identity: InstallationIdentity = InstallationIdentity()
    ) {
        self.init(api: api, routing: WindowRouting(initial: router), identity: identity)
    }

    init(
        api: APIClient,
        routing: WindowRouting,
        identity: InstallationIdentity = InstallationIdentity()
    ) {
        self.api = api
        self.routing = routing
        self.identity = identity
        deviceID = identity.deviceID()
        notificationContextBridge = E2EEV2NotificationContextBridge(api: api)
        super.init()
        notificationContextObserver = NotificationCenter.default.addObserver(
            forName: E2EEV2NotificationContextEvents.refresh, object: nil, queue: nil
        ) { [weak self] notification in
            let reason = (notification.userInfo?["reason"] as? String)
                .flatMap(E2EEV2NotificationContextRefreshReason.init(rawValue:)) ?? .foreground
            Task { [weak self] in await self?.refreshE2eeV2NotificationContext(reason: reason) }
        }
    }

    deinit {
        if let notificationContextObserver { NotificationCenter.default.removeObserver(notificationContextObserver) }
    }

    func refreshE2eeV2NotificationContext(reason: E2EEV2NotificationContextRefreshReason = .foreground) async {
        _ = await notificationContextBridge.refreshRuntime(reason: reason)
    }

    @discardableResult
    func acknowledgeOutageNotification(_ info: [AnyHashable: Any], state: String) async -> Bool {
        guard let receipt = OutageNotificationReceiptPayload.parse(info, state: state) else { return false }
        return await acknowledgeOutageNotification(id: receipt.id, payload: receipt.payload)
    }

    @discardableResult
    func acknowledgeOutageNotification(
        id: String,
        payload: OutageNotificationReceiptPayload
    ) async -> Bool {
        do {
            let _: OutageNotificationReceiptResponse = try await api.requestJSON(
                "/api/community-outages/notifications/\(id)/receipt",
                method: .post,
                body: payload,
                authenticated: false
            )
            return true
        } catch {
            return false
        }
    }

    func handleE2eeV2Envelope(_ envelopeId: String) async -> Bool {
        guard envelopeId.range(
            of: #"^[A-Za-z0-9][A-Za-z0-9_-]{15,127}$"#,
            options: .regularExpression
        ) != nil,
        let scope = E2EEV2NotificationScope.capture() else { return false }
        let identifier = "e2ee-v2:\(scope.ownerScopeId):\(scope.sessionId):\(envelopeId)"
        let placeholderPosted = await postE2eeV2LocalNotification(
            identifier: identifier,
            scope: scope,
            conversationId: nil,
            presentation: E2EEV2NotificationPresentationPolicy.placeholder,
            playSound: true
        )
        guard scope.isCurrent else { return false }
        guard E2EEV2ServerGate.autoActive,
              let request = E2EEV2OpaqueNotificationRequest(envelopeId: envelopeId, recipientOwnerScope: scope.ownerScopeId),
              let contextStore = E2EEV2NotificationContextStore.configured() else { return placeholderPosted }
        // Le même processeur que l'extension : enveloppe lue par la route servie
        // (GET …/envelopes/{id}/fetch, E.3), vérifiée contre le miroir écrit par
        // l'app, aperçu selon la confidentialité choisie.
        #if DEBUG
        let allowLocalHTTP = true
        #else
        let allowLocalHTTP = false
        #endif
        let result = await E2EEV2NotificationProcessor.processRuntime(
            request: request,
            apiBaseURL: api.config.apiBaseURL,
            allowLocalHTTP: allowLocalHTTP,
            dependencies: .init(
                loadContext: { try contextStore.load() },
                isCurrent: { try contextStore.isCurrent($0) },
                loadConversation: { try contextStore.conversation($0) },
                claimShown: { try contextStore.claimShown(conversationId: $0, deviceId: $1, counter: $2, floor: $3) },
                fetch: { try await E2EEV2NotificationNetwork.fetch($0) }
            )
        )
        guard scope.isCurrent else { return false }
        guard case .preview(let prepared) = result else {
            return placeholderPosted // le placeholder générique reste visible
        }
        return await postE2eeV2LocalNotification(
            identifier: identifier,
            scope: scope,
            conversationId: prepared.conversationId,
            presentation: prepared.presentation,
            playSound: false
        )
    }

    private func postE2eeV2LocalNotification(
        identifier: String,
        scope: E2EEV2NotificationScope,
        conversationId: String?,
        presentation: E2EEV2NotificationPresentation,
        playSound: Bool
    ) async -> Bool {
        guard scope.isCurrent else { return false }
        let content = UNMutableNotificationContent()
        content.title = presentation.title
        content.body = presentation.body
        content.sound = playSound ? .default : nil
        // Les actions ne viennent qu'avec une conversation vérifiée : le contenu v2 n'est
        // disponible qu'après vérification et déchiffrement local par un appareil approuvé.
        content.threadIdentifier = conversationId ?? "e2ee-v2"
        var info: [String: Any] = [
            "type": "e2ee_v2_envelope",
            "privacy": presentation.privacy.rawValue,
            "recipientOwnerScope": scope.ownerScopeId,
            "e2eeNotificationSessionId": scope.sessionId,
        ]
        if let conversationId {
            info["conversationId"] = conversationId
            // « Répondre » chiffre sur l'appareil ; une conversation protégée n'a que
            // « Marquer comme lu », comme dans l'extension.
            info["isE2EE"] = "1"
            content.categoryIdentifier = MessageNotificationCategory.v2Category(conversationId: conversationId)
        }
        content.userInfo = info
        let center = UNUserNotificationCenter.current()
        return await E2EEV2NotificationScope.publishIfCurrent(
            isCurrent: {
                scope.isCurrent && (conversationId == nil ||
                    E2EEV2NotificationPrivacyStore.get(ownerScopeId: scope.ownerScopeId) == presentation.privacy)
            },
            publish: {
                do {
                    try await center.add(
                        UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
                    )
                    return true
                } catch {
                    return false
                }
            },
            cancel: {
                center.removeDeliveredNotifications(withIdentifiers: [identifier])
                center.removePendingNotificationRequests(withIdentifiers: [identifier])
            }
        )
    }

    /// Au lancement et à chaque connexion : enregistre l'appareil si
    /// l'utilisateur a DÉJÀ autorisé les notifications, sans jamais poser la
    /// question (TRX-01). Elle vient d'une feuille d'explication après une
    /// action qui lui donne un sens (`NotificationPrimingCoordinator`), ou de
    /// Réglages › Notifications.
    @MainActor
    func registerIfAuthorized() async {
        Task { [weak self] in await self?.refreshE2eeV2NotificationContext() }
        await retryPendingRevocations()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(CarPlayNotificationCategories.all().union(MessageNotificationCategory.declared()))
        let status = await center.notificationSettings().authorizationStatus
        wasDenied.withLock { $0 = status == .denied }
        switch status {
        case .authorized, .provisional, .ephemeral:
            await registerForRemoteNotifications()
        default:
            return
        }
    }

    /// Ce qu'il faut faire au retour au premier plan selon l'autorisation (APL-6).
    enum ForegroundRegistration: Equatable {
        case nothing
        case register
        /// Autorisées depuis les Réglages d'iOS après un refus : comme l'accord dans l'app, « Messages privés » s'allume.
        case registerAndEnableMessages
    }

    static func foregroundRegistration(status: UNAuthorizationStatus, wasDenied: Bool) -> ForegroundRegistration {
        switch status {
        case .authorized, .provisional, .ephemeral: wasDenied ? .registerAndEnableMessages : .register
        default: .nothing
        }
    }

    /// Au retour dans l'app : enregistre l'appareil si les notifications ont été autorisées
    /// entre-temps (Réglages d'iOS). Idempotent : le jeton n'est renvoyé qu'une fois par heure.
    @MainActor
    func registerAfterForeground() async {
        guard !AppEnvironment.usesDemoData else { return }
        let task = foregroundTask.withLock { current -> Task<Void, Never> in
            if let current { return current }
            let created = Task { @MainActor [weak self] in
                await self?.applyForegroundRegistration()
                self?.foregroundTask.withLock { $0 = nil }
            }
            current = created
            return created
        }
        await task.value
    }

    @MainActor
    private func applyForegroundRegistration() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        let previouslyDenied = wasDenied.withLock { value -> Bool in
            let previous = value
            value = status == .denied
            return previous
        }
        switch Self.foregroundRegistration(status: status, wasDenied: previouslyDenied) {
        case .nothing:
            return
        case .register:
            await registerForRemoteNotifications()
        case .registerAndEnableMessages:
            await registerForRemoteNotifications()
            await enableMessagePushAfterGrant()
        }
    }

    /// Pose la question système, puis enregistre l'appareil si c'est accepté.
    /// Réservé à un geste explicite : « Activer les notifications ».
    @MainActor
    func requestAuthorizationAndRegister() async {
        Task { [weak self] in await self?.refreshE2eeV2NotificationContext() }
        await retryPendingRevocations()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // Les catégories sont posées AVANT la demande d'autorisation, et non
        // après : iOS les consulte à la livraison, y compris pour une
        // notification arrivée juste après l'accord. Sans `.allowInCarPlay`
        // (porté par ces catégories), rien n'atteint l'écran du véhicule — même
        // une notification qui s'affiche parfaitement sur l'iPhone.
        //
        // ⚠️ Côté serveur, le payload APNs doit porter le `category`
        // correspondant, sinon la déclaration ici reste sans effet.
        center.setNotificationCategories(CarPlayNotificationCategories.all().union(MessageNotificationCategory.declared()))
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .badge, .sound, .providesAppNotificationSettings])
            logger.info("Notification permission granted=\(granted, privacy: .public)")
            if granted {
                await registerForRemoteNotifications()
                await enableMessagePushAfterGrant()
            }
        } catch {
            logger.error("Permission error: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// « Messages privés » est créé coupé côté serveur, et tous les pushs de message en
    /// dépendent : accepter les notifications depuis l'app l'allume, sinon la promesse de
    /// la feuille (« te prévenir quand on te répond ») n'est pas tenue (IOS-015, choix
    /// d'Alexandre du 23/11). Seulement au moment de l'accord : un réglage coupé ensuite
    /// dans Réglages n'est jamais rallumé ici.
    static var messagePushAfterGrant: NotificationPreferences {
        var patch = NotificationPreferences.empty
        patch.notifyMessagesPush = true
        return patch
    }

    @MainActor
    private func enableMessagePushAfterGrant() async {
        guard !AppEnvironment.usesDemoData, LocalAccountScope.sessionSnapshot() != nil else { return }
        do {
            _ = try await UserService(api: api).updateNotificationPreferences(Self.messagePushAfterGrant)
        } catch {
            logger.error("Message push preference not saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    @MainActor
    private func registerForRemoteNotifications() async {
        UIApplication.shared.registerForRemoteNotifications()
        // Un changement de compte ne provoque pas nécessairement une rotation du
        // token FCM, donc le delegate peut ne pas être rappelé. On relit le token
        // courant à chaque session authentifiée pour l'associer explicitement au
        // bon propriétaire côté serveur.
        if AppDelegate.isFirebaseConfigured,
           let token = try? await Messaging.messaging().token(),
           !token.isEmpty {
            didRegister(fcmToken: token)
        }
    }

    /// Enregistre le token de registration FCM (remonté par `MessagingDelegate`).
    /// C'est ce token — et non le token APNs brut — que `firebase-admin` côté
    /// backend sait cibler pour livrer les notifications.
    func didRegister(fcmToken token: String) {
        // Jeton APNs des notifications chiffrées (E.1) : relu chez Firebase, qui
        // l'a forcément reçu avant de dériver le jeton FCM. Le swizzling de
        // Firebase, derrière l'adaptateur SwiftUI, ne rappelle pas toujours
        // `didRegisterForRemoteNotificationsWithDeviceToken` : aucun appareil v2
        // iOS n'avait d'`apnsToken` en prod le 09/11 (10 sur 10, VoIP seul).
        if AppDelegate.isFirebaseConfigured, let apns = Messaging.messaging().apnsToken, !apns.isEmpty {
            E2EEV2CallPushTokens.apnsToken = E2EEV2CallPushTokens.hex(apns)
        }
        lastToken.withLock { $0 = token }
        identity.saveFCMToken(token)
        Task {
            guard let expectedOwnerScopeId = PushOwnerScope.current else {
                logger.info("FCM token kept locally until an authenticated account is active")
                return
            }
            // Résidu de l'audit perf (D1) : au lancement, le rappel de Firebase et la
            // relecture du jeton arrivent ensemble, d'où deux POST identiques. Une même
            // empreinte n'est renvoyée qu'une fois par heure ; tout envoi qui n'aboutit
            // pas libère la place.
            let fingerprint = Self.registrationFingerprint(
                owner: expectedOwnerScopeId, token: token, deviceID: deviceID,
                environment: api.config.environment.rawValue,
                locale: AccountLocaleSync.appLocale, timeZone: TimeZone.current.identifier
            )
            guard Self.reserveRegistration(fingerprint) else {
                logger.info("FCM token already registered for this session")
                return
            }
            var registered = false
            defer { if !registered { Self.releaseRegistration(fingerprint) } }
            do {
                await retryPendingRevocations()
                let response: DevicePushRegistrationResponse = try await api.requestJSON(
                    "/api/user/fcm-token",
                    body: DevicePushRegistration(
                        fcmToken: token,
                        platform: "ios",
                        deviceId: deviceID,
                        environment: api.config.environment.rawValue,
                        locale: AccountLocaleSync.appLocale, // langue de l’app (fr/en), comme /api/locale
                        timeZone: TimeZone.current.identifier
                    )
                )
                guard let secret = response.verifiedSecret(
                    ownerScopeId: expectedOwnerScopeId,
                    deviceID: deviceID,
                    environment: api.config.environment.rawValue
                ) else {
                    logger.error("Push registration rejected: owner, device, environment or revocation receipt missing")
                    return
                }
                let record = PushRegistrationRecord(
                    ownerScopeId: expectedOwnerScopeId,
                    token: token,
                    deviceID: deviceID,
                    revocationSecret: secret,
                    registeredAt: Date()
                )
                guard identity.saveRegistration(record) else {
                    logger.error("Push registration could not be persisted securely")
                    _ = await revokeUsingStoredSecret(record)
                    return
                }
                guard PushOwnerScope.current == expectedOwnerScopeId else {
                    identity.enqueuePendingRevocation(record)
                    identity.removeRegistration(ownerScopeId: expectedOwnerScopeId)
                    await retryPendingRevocations()
                    return
                }
                registered = true
                logger.info("FCM token registered with backend")
            } catch {
                logger.error("Token registration failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Empreinte d'un envoi du jeton FCM : compte, jeton, appareil, environnement,
    /// langue et fuseau. Un changement de l'un d'eux repart toujours.
    static func registrationFingerprint(
        owner: String, token: String, deviceID: String, environment: String, locale: String, timeZone: String
    ) -> String {
        [owner, token, deviceID, environment, locale, timeZone].joined(separator: "|")
    }

    private static let registrationGate = OSAllocatedUnfairLock<[String: Date]>(initialState: [:])
    static let registrationWindow: TimeInterval = 3_600

    /// `false` si la même empreinte est partie (ou part) depuis moins d'une heure.
    static func reserveRegistration(_ fingerprint: String, now: Date = Date()) -> Bool {
        registrationGate.withLock { sent in
            if let at = sent[fingerprint], now.timeIntervalSince(at) < registrationWindow { return false }
            sent[fingerprint] = now
            return true
        }
    }

    static func releaseRegistration(_ fingerprint: String) {
        registrationGate.withLock { $0[fingerprint] = nil }
    }

    /// Déconnexion : le prochain compte, ou le même, renvoie son jeton aussitôt.
    static func resetRegistrations() {
        registrationGate.withLock { $0.removeAll() }
    }

    func didFailToRegister(error: Error) {
        logger.error("APNs registration failed: \(error.localizedDescription, privacy: .public)")
    }

    /// Called on logout/account deletion so this device stops receiving pushes for
    /// the previous account. Unregisters locally and best-effort revokes the token
    /// server-side, then clears the badge.
    /// `serverReachable` faux (appareil hors ligne) : la révocation va tout de suite dans la file
    /// rejouable, sans attendre un serveur qui ne répondra pas.
    func unregister(serverReachable: Bool = true) async {
        let ownerScopeId = PushOwnerScope.current
        // Le cycle d'authentification possède ce snapshot. L'invalider ici ferait
        // échouer la garde de `AuthSessionViewModel.logout()` avant même
        // `AuthService.logout()`, laissant le compte visuellement connecté.
        E2EEV2NotificationContextEvents.revoke()
        Self.resetRegistrations()
        // Le jeton d'appel suit le même chemin : déconnexion, suppression du compte et session fermée par le
        // serveur passent toutes par ici. Les deux retraits partent ensemble, files de reçus distinctes.
        let voipRevocation = Task { @MainActor in
            await AppDelegate.sharedCallManager?.unregisterVoIPToken(serverReachable: serverReachable)
        }
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        E2EEV2NotificationScope.clearPostedNotifications()
        // Les rappels de messages programmés sur l'iPhone partent avec le compte (MSG-3).
        await MessageReminderNotifications.removeAll()
        let inMemoryToken = lastToken.withLock { value -> String? in
            let current = value
            value = nil
            return current
        }
        let token = inMemoryToken ?? identity.storedFCMToken()
        let storedRegistration = ownerScopeId.flatMap { identity.registration(ownerScopeId: $0) }
        await MainActor.run {
            UIApplication.shared.unregisterForRemoteNotifications()
            UNUserNotificationCenter.current().setBadgeCountCompat(0)
        }
        if let token {
            do {
                guard serverReachable else { throw URLError(.notConnectedToInternet) }
                let _: SuccessResponse = try await api.requestJSON(
                    "/api/user/fcm-token",
                    method: .delete,
                    body: DevicePushRevocation(
                        fcmToken: token,
                        platform: "ios",
                        deviceId: deviceID,
                        environment: api.config.environment.rawValue,
                        revocationSecret: nil
                    ),
                    responseDeadline: Self.signOutDeadline
                )
                if let ownerScopeId { identity.removeRegistration(ownerScopeId: ownerScopeId) }
            } catch {
                if let storedRegistration, storedRegistration.token == token {
                    identity.enqueuePendingRevocation(storedRegistration)
                    if let ownerScopeId { identity.removeRegistration(ownerScopeId: ownerScopeId) }
                }
                logger.error("Push unregister deferred: \(error.localizedDescription, privacy: .public)")
            }
        }
        identity.clearFCMToken()
        let firebaseConfigured = await MainActor.run { AppDelegate.isFirebaseConfigured }
        if firebaseConfigured {
            try? await Messaging.messaging().deleteToken()
        }
        await retryPendingRevocations(deadline: Self.signOutDeadline)
        await voipRevocation.value
    }

    /// Délai maximal des appels serveur d'une déconnexion : hors ligne, la
    /// déconnexion locale ne les attend pas ; la révocation reste rejouable.
    static let signOutDeadline: Duration = .seconds(3)

    /// Push `e2ee_device_added` (révision 21) : le `seq` annoncé est attendu,
    /// puis l'app relit son propre compte. `false` pour tout autre push.
    @discardableResult
    private static func expectAddedDevice(_ info: [AnyHashable: Any]) -> Bool {
        guard let seq = E2EEAutoNewDeviceAlerts.pushSeq(info) else { return false }
        if let session = LocalAccountScope.sessionSnapshot() {
            E2EEAutoNewDeviceAlerts().expect(seq: seq, ownerNamespace: session.ownerNamespace)
            // Un moment de la carte « Protège ton compte » (contrat 2FA r3.4, §6), après le filtre de compte.
            SecurityPromptCoordinator.arm(ownerScopeId: session.ownerScopeId)
            NotificationCenter.default.post(name: E2EEAutoNewDeviceAlerts.pushReceived, object: nil)
        }
        return true
    }

    func acceptsPush(_ info: [AnyHashable: Any]) -> Bool {
        let decision = PushRecipientPolicy.evaluate(info)
        guard decision == .acceptTargeted || decision == .acceptPublic else {
            logger.error("Push ignored by recipient policy: \(String(describing: decision), privacy: .public)")
            return false
        }
        if Self.string(info, "type") == "e2ee_v2_envelope",
           let sessionId = Self.string(info, "e2eeNotificationSessionId") {
            guard let ownerScopeId = Self.string(info, "recipientOwnerScope"),
                  E2EEV2NotificationScope(ownerScopeId: ownerScopeId, sessionId: sessionId).isCurrent else {
                return false
            }
        }
        return true
    }

    private func retryPendingRevocations(deadline: Duration = .seconds(10)) async {
        for record in identity.pendingRevocations() {
            guard record.revocationSecret?.isEmpty == false else {
                identity.completePendingRevocation(record)
                continue
            }
            if await revokeUsingStoredSecret(record, deadline: deadline) {
                identity.completePendingRevocation(record)
            } else {
                logger.info("Pending push revocation will be retried later")
            }
        }
    }

    private func revokeUsingStoredSecret(_ record: PushRegistrationRecord, deadline: Duration = .seconds(10)) async -> Bool {
        guard let secret = record.revocationSecret, !secret.isEmpty else { return false }
        do {
            let _: SuccessResponse = try await api.requestJSON(
                "/api/user/fcm-token",
                method: .delete,
                body: DevicePushRevocation(
                    fcmToken: record.token,
                    platform: nil,
                    deviceId: nil,
                    environment: nil,
                    revocationSecret: secret
                ),
                authenticated: false,
                responseDeadline: deadline
            )
            return true
        } catch {
            return false
        }
    }
}

extension PushNotificationService: UNUserNotificationCenterDelegate {
    // Variantes à completion handler, jamais les variantes `async` : ces dernières
    // rendaient la main à iOS depuis le pool coopératif de Swift, et UIKit
    // s'arrêtait sur une assertion (`_performBlockAfterCATransactionCommitSynchronizes`).
    // Toucher une notification faisait planter l'app, en particulier app fermée.
    // Le traitement reste asynchrone ; seul l'accusé de fin repasse par le fil
    // principal (`MainQueueCompletion`).
    /// Un message v2 est arrivé pendant que l'app est ouverte (notification
    /// opaque, sans conversation) : de quoi relever la conversation affichée.
    static let e2eeV2EnvelopeReceived = Notification.Name("SignalQuest.E2EEV2EnvelopeReceived")
    /// Push `message_*` reçu au premier plan : la liste de Messages se met à jour.
    static let inboxMessageReceived = Notification.Name("SignalQuest.InboxMessageReceived")

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let info = notification.request.content.userInfo
        guard acceptsPush(info) else { return completionHandler([]) }
        // Rappel posé par l'app : il sonne même depuis la conversation qu'il vise, et ne touche
        // ni la liste des messages ni les badges.
        if Self.string(info, "type")?.lowercased() == MessageReminderNotifications.type {
            return completionHandler([.banner, .sound])
        }
        // L'écran d'appel dit déjà la fin de l'appel, et la cloche l'appel manqué : une bannière
        // qui n'ouvre rien ne s'y ajoute pas (MSG-7).
        if let type = Self.string(info, "type")?.lowercased(), type == "call_cancelled" || type == "call_rejected" {
            return completionHandler([])
        }
        if let receipt = OutageNotificationReceiptPayload.parse(info, state: "received") {
            Task { [weak self, receipt] in
                _ = await self?.acknowledgeOutageNotification(id: receipt.id, payload: receipt.payload)
            }
        }
        if Self.string(info, "type")?.lowercased() == "e2ee_v2_device_approval",
           Self.e2eeDeviceApprovalID(info) == nil {
            center.removeDeliveredNotifications(withIdentifiers: [notification.request.identifier])
            return completionHandler([])
        }
        // Demande « C'est moi » app ouverte : l'écran vient de la liste relue (§5.3).
        if Self.string(info, "type")?.lowercased() == "e2ee_history_request" {
            NotificationCenter.default.post(name: E2EEAutoHistoryRequestCoordinator.requestsChanged, object: nil)
        }
        // Appareil ajouté au compte, app ouverte : l'alerte vient du journal relu (révision 21).
        Self.expectAddedDevice(info)
        // Message v2 reçu app ouverte : la notification ne nomme pas la
        // conversation (§2.6) ; l'écran ouvert sur une conversation v2 se relève.
        if Self.string(info, "type")?.lowercased() == "e2ee_v2_envelope" {
            NotificationCenter.default.post(name: Self.e2eeV2EnvelopeReceived, object: nil)
            Task { @MainActor in await AppServicesHolder.services.refreshInboxBadge(force: true) }
        }
        // Message v1 reçu app ouverte : la liste des conversations se recharge.
        if Self.string(info, "type")?.lowercased().hasPrefix("message_") == true {
            NotificationCenter.default.post(name: Self.inboxMessageReceived, object: nil)
            Task { @MainActor in await AppServicesHolder.services.refreshInboxBadge(force: true) }
        }
        // La conversation est déjà à l'écran : ni bannière ni son pour elle,
        // la synchro l'affiche déjà (SOC-24).
        if let conversationId = Self.string(info, "conversationId", "conversation_id"),
           conversationId == OpenConversationTracker.conversationId {
            return completionHandler([])
        }
        Task { @MainActor in await AppServicesHolder.services.refreshNotificationBadge(force: true) }
        completionHandler([.banner, .sound, .badge])
    }

    /// Cible du lien « Réglages de notifications » exposé par iOS grâce à l'option
    /// `.providesAppNotificationSettings`. Sans cette implémentation, le lien
    /// n'ouvrait l'app nulle part (UXP-09). Il mène à l'écran Notifications de
    /// l'app, où se règle ce que SignalQuest envoie.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            openSettingsFor notification: UNNotification?) {
        // Ce lien vient des Réglages d'iOS : y renvoyer faisait une boucle
        // (TRX-21). Il ouvre désormais l'écran Notifications de l'app.
        Task { @MainActor [weak self] in
            self?.routing.active.routeToNotificationSettings()
        }
    }

    /// Handles a notification tap. We extract the identifiers off the (non-Sendable)
    /// payload here, then hand only `String?` values to the MainActor router so a
    /// tap reliably deep-links instead of doing nothing.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let completion = MainQueueCompletion(handler: completionHandler)
        let info = response.notification.request.content.userInfo
        let identifier = response.notification.request.identifier
        guard acceptsPush(info) else {
            center.removeDeliveredNotifications(withIdentifiers: [identifier])
            return completion()
        }
        let receipt = OutageNotificationReceiptPayload.parse(info, state: "opened")
        let type = Self.routedType(info)
        let conversationId = Self.string(info, "conversationId", "conversation_id")
        let postId = Self.string(info, "postId", "post_id")
        let userId = Self.string(info, "userId", "user_id", "actorId", "actor_id")
        // Mention, réaction ou rappel : le message visé (MSG-6), et celui des actions rapides.
        let messageId = Self.string(info, "messageId", "message_id")
        // Message programmé qui n'est pas parti : lui seul est dans la charge, pas sa conversation.
        let scheduledId = Self.string(info, "scheduledId")
        // Une alerte d'antenne près d'un lieu porte le code du site sous `antennaId`.
        let siteId = Self.string(info, "siteId", "site_id", "antennaId")
        let reportId = Self.string(info, "reportId", "report_id")
        let targetId = Self.string(info, "targetId", "target_id")
        // Panne communautaire : le fan-out serveur envoie `outageId` à côté de `siteId`. Sans
        // cette extraction, le tap ouvrait la fiche du SITE — la panne, elle, restait à retrouver.
        let outageId = Self.string(info, "outageId", "outage_id")
        let bugId = Self.string(info, "bugId", "bug_id")
        // Site suivi : son marché, pour retrouver un site hors de France.
        let market = Self.string(info, "market")
        let operatorKey = Self.string(info, "operator")
        // Réponse à son message dans un fil de site (`site_thread_reply`) : la réponse elle-même.
        let commentId = Self.string(info, "commentId") ?? Self.string(info, "replyId")
        // Bilan mensuel prêt (`recap.ready`) : le mois `yyyy-mm`, contrôlé par le routeur.
        let month = Self.string(info, "month")
        // Décision de modération (MOD-1) : la décision visée.
        let decisionId = Self.string(info, "decisionId", "decision_id")
        // Panne d'opérateur : le site (`lat`/`lon`), sinon la zone surveillée.
        let outagePosition = OperatorOutageRequest.position(latitude: Self.string(info, "lat"), longitude: Self.string(info, "lon"))
            ?? OperatorOutageRequest.position(latitude: Self.string(info, "zoneLat"), longitude: Self.string(info, "zoneLon"))
        // Mise à jour ANFR : relevé (`date`) et zone surveillée, tous facultatifs.
        let anfrFocus = ANFRFocus.parse(
            date: Self.string(info, "date"), latitude: Self.string(info, "zoneLat"),
            longitude: Self.string(info, "zoneLon"), radiusMeters: Self.string(info, "zoneRadiusMeters")
        )
        let e2eeDeviceApprovalId = Self.e2eeDeviceApprovalID(info)
        if type?.lowercased() == "e2ee_v2_device_approval", e2eeDeviceApprovalId == nil {
            center.removeDeliveredNotifications(withIdentifiers: [identifier])
            return completion()
        }
        // « Nouvel appareil » touché : l'alerte vient du journal relu, rien à router.
        if Self.expectAddedDevice(info) {
            return completion()
        }
        // « C'est moi » : l'app au premier plan relit ses demandes, rien à router.
        if type?.lowercased() == "e2ee_history_request" {
            Task { @MainActor in
                NotificationCenter.default.post(name: E2EEAutoHistoryRequestCoordinator.requestsChanged, object: nil)
                completion()
            }
            return
        }
        let action = response.actionIdentifier
        if action == MessageNotificationCategory.replyAction || action == MessageNotificationCategory.markReadAction {
            let reply = (response as? UNTextInputNotificationResponse)?.userText
            let encrypted = MessageNotificationCategory.isEncrypted(info)
            let v2 = type?.lowercased() == "e2ee_v2_envelope"
            Task { [weak self] in
                await self?.performMessageAction(
                    action, conversationId: conversationId, messageId: messageId, reply: reply, encrypted: encrypted, v2: v2
                )
                completion()
            }
            return
        }
        Task { [weak self] in
            if let receipt {
                _ = await self?.acknowledgeOutageNotification(id: receipt.id, payload: receipt.payload)
            }
            await MainActor.run {
                self?.routing.active.handle(
                    type: type,
                    conversationId: conversationId,
                    postId: postId,
                    userId: userId,
                    siteId: siteId,
                    reportId: reportId,
                    targetId: targetId,
                    outageId: outageId,
                    e2eeDeviceApprovalId: e2eeDeviceApprovalId,
                    bugId: bugId,
                    anfrFocus: anfrFocus,
                    market: market,
                    operatorKey: operatorKey,
                    commentId: commentId,
                    month: month,
                    decisionId: decisionId,
                    outagePosition: outagePosition,
                    messageId: messageId,
                    scheduledId: scheduledId
                )
                AppServicesHolder.services.syncIconBadge()
            }
            completion()
            Task { @MainActor in await AppServicesHolder.services.refreshNotificationBadge(force: true) }
        }
    }
}

extension PushNotificationService {
    /// « Répondre » et « Marquer comme lu » depuis une notification de message
    /// (plan 3, vague 2). La réponse passe par la file d'envoi des messages :
    /// sans réseau, elle repart plus tard, comme depuis la conversation.
    @MainActor
    func performMessageAction(
        _ action: String, conversationId: String?, messageId: String?, reply: String?, encrypted: Bool, v2: Bool = false
    ) async {
        guard let conversationId else { return }
        let messages = AppServicesHolder.services.messages
        if action == MessageNotificationCategory.replyAction, encrypted {
            // v1 : jamais de réponse rapide. v2 : chiffrée sur l'appareil, comme depuis le fil.
            guard v2, let text = reply?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
            await replyEncrypted(text, conversationId: conversationId)
        } else if action == MessageNotificationCategory.replyAction {
            guard let text = reply?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
            // La conversation à jour quand le réseau répond ; sinon l'identifiant
            // suffit à la file, et le serveur refuse tout texte en clair dans
            // une conversation chiffrée.
            let conversation = (try? await messages.conversation(id: conversationId))
                ?? MessageConversation.replyTarget(id: conversationId)
            guard conversation.e2eeEnabled != true else { return }
            // Une conversation protégée ne reçoit pas de réponse rapide : le rappel
            // (sans nom) mène au fil. Une éphémère garde la durée de ses messages.
            let policy = await ConversationSecretPolicyCache.resolved(conversationId: conversationId, service: messages)
            guard policy?.isProtectedFromOutsideApp != true else {
                await Self.postReplyFailureNotice(conversationId: conversationId, conversationTitle: nil)
                return
            }
            let clientRequestId = "ios-message-\(UUID().uuidString.lowercased())"
            let ttlSeconds = policy?.backgroundSendTTLSeconds ?? 0
            do {
                _ = try await messages.sendText(
                    text, in: conversation, replyToId: nil, idempotencyKey: clientRequestId,
                    ttlSeconds: ttlSeconds
                )
            } catch where error.isAutoEncryptionRequired {
                // Après la bascule : la conversation passe en auto et la réponse part en v2.
                let result = await AppServicesHolder.services.resendAfterAutoEncryption(
                    text, conversationId: conversationId, ttlSeconds: ttlSeconds, clientRequestId: clientRequestId
                )
                if result.map(Self.replyNeedsFailureNotice) ?? true {
                    await Self.postReplyFailureNotice(
                        conversationId: conversationId,
                        conversationTitle: conversation.displayTitle(excluding: LocalAccountScope.currentUserId)
                    )
                }
            } catch where error.isPermanentRequestFailure {
                // Refus définitif (exclu du groupe, conversation supprimée) : rien ne repartira,
                // et l'écran verrouillé ne dit pas que la réponse est perdue (U04).
                await Self.postReplyFailureNotice(
                    conversationId: conversationId,
                    conversationTitle: conversation.displayTitle(excluding: LocalAccountScope.currentUserId)
                )
            } catch {
                // Réseau ou serveur : la file d'envoi reprend la réponse plus tard.
                PendingQueueBackgroundTasks.queueDidFill()
            }
        }
        // Répondre vaut lecture, comme dans les messageries courantes.
        if let messageId {
            try? await messages.markRead(conversationId: conversationId, lastMessageId: messageId)
        } else if action == MessageNotificationCategory.markReadAction || v2 {
            // Notification v2 : pas d'identifiant de message v1 à donner.
            try? await messages.markReadToLatest(conversationId: conversationId)
        }
        await AppServicesHolder.services.refreshInboxBadge(force: true)
    }

    /// Réponse dans une conversation chiffrée v2. Chiffrer demande ses membres à jour : sans
    /// réseau, rien ne part, et l'écran verrouillé le dit plutôt que de garder un texte en clair.
    @MainActor
    private func replyEncrypted(_ text: String, conversationId: String) async {
        let services = AppServicesHolder.services
        guard let conversation = try? await services.messages.conversation(id: conversationId),
              EncryptedConversationSurfaces.isV2(conversation) else {
            await Self.postReplyFailureNotice(conversationId: conversationId, conversationTitle: nil)
            return
        }
        let title = conversation.displayTitle(excluding: LocalAccountScope.currentUserId)
        let policy = await ConversationSecretPolicyCache.resolved(conversationId: conversationId, service: services.messages)
        guard policy?.isProtectedFromOutsideApp != true else {
            await Self.postReplyFailureNotice(conversationId: conversationId, conversationTitle: nil)
            return
        }
        let result = await services.sendV2TextOutsideThread(
            text, to: conversation, ttlSeconds: policy?.backgroundSendTTLSeconds ?? 0
        )
        if Self.replyNeedsFailureNotice(result) {
            await Self.postReplyFailureNotice(conversationId: conversationId, conversationTitle: title)
        }
    }

    /// Réseau ou époque à synchroniser : la reprise renvoie la réponse seule (QA-066).
    /// Tout autre refus (membre à vérifier ou à mettre à jour, demande en attente) attend
    /// l'utilisateur : le texte revient dans le fil ou son brouillon, et l'écran verrouillé le dit.
    nonisolated static func replyNeedsFailureNotice(_ result: E2EEV2MessageSendResultV2) -> Bool {
        switch E2EEV2PendingSendDisposition(result) {
        case .delivered, .transient: return false
        case .awaitingUpdate, .refused: return true
        }
    }
}

extension PushNotificationService {
    /// Contenu du rappel local « Ta réponse n'a pas pu être envoyée » ; il mène au fil
    /// comme une notification de message. Il porte le compte courant, que le délégué
    /// exige pour toute notification liée à une conversation ; sans compte actif, rien à poster.
    nonisolated static func replyFailureContent(
        conversationId: String,
        conversationTitle: String?,
        ownerScopeId: String? = PushOwnerScope.current
    ) -> UNMutableNotificationContent? {
        guard let ownerScopeId else { return nil }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Réponse non envoyée")
        if let title = conversationTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            content.body = String(localized: "Ta réponse à \(title) n’a pas pu être envoyée.")
        } else {
            content.body = String(localized: "Ta réponse n’a pas pu être envoyée.")
        }
        content.userInfo = [
            "type": "message_new",
            "conversationId": conversationId,
            "recipientOwnerScope": ownerScopeId
        ]
        content.sound = .default
        return content
    }

    private static func postReplyFailureNotice(conversationId: String, conversationTitle: String?) async {
        guard let content = replyFailureContent(conversationId: conversationId, conversationTitle: conversationTitle) else { return }
        let request = UNNotificationRequest(
            identifier: "reply-failure-\(conversationId)",
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(request)
    }
}

extension MessageNotificationCategory {
    /// Catégories déclarées par l'app, avec ses libellés. Répondre demande le
    /// déverrouillage : un téléphone posé sur la table n'écrit pas à la place
    /// de son propriétaire.
    static func declared() -> Set<UNNotificationCategory> {
        let reply = UNTextInputNotificationAction(
            identifier: replyAction,
            title: String(localized: "Répondre"),
            options: [.authenticationRequired],
            textInputButtonTitle: String(localized: "Envoyer"),
            textInputPlaceholder: String(localized: "Message…")
        )
        let markRead = UNNotificationAction(identifier: markReadAction, title: String(localized: "Marquer comme lu"), options: [])
        return [
            UNNotificationCategory(identifier: plain, actions: [reply, markRead], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: encrypted, actions: [markRead], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: encryptedReply, actions: [reply, markRead], intentIdentifiers: [], options: [])
        ]
    }
}

/// Accusé de fin rendu à iOS sur le fil principal, quel que soit le fil où le
/// traitement s'achève (voir le délégué des notifications ci-dessus).
private struct MainQueueCompletion: @unchecked Sendable {
    let handler: () -> Void

    func callAsFunction() {
        if Thread.isMainThread {
            handler()
        } else {
            DispatchQueue.main.async { self.handler() }
        }
    }
}

extension PushNotificationService {
    /// Une notification de message de cette conversation, de celles qui se lisent en ouvrant
    /// le fil. Le rappel d'un message reste, il vise un message précis (MSG-2).
    static func isReadableMessageNotification(_ info: [AnyHashable: Any], conversationId: String) -> Bool {
        guard MessageNotificationCategory.conversationId(in: info) == conversationId else { return false }
        switch string(info, "type")?.lowercased() {
        case "message_new", "message_mention", "message_reaction", "e2ee_v2_envelope": return true
        default: return false
        }
    }

    /// Retire du centre de notifications d'iOS celles d'une conversation qu'on vient de lire.
    static func removeDeliveredMessageNotifications(conversationId: String) {
        UNUserNotificationCenter.current().getDeliveredNotifications { notifications in
            let identifiers = notifications
                .filter { isReadableMessageNotification($0.request.content.userInfo, conversationId: conversationId) }
                .map(\.request.identifier)
            guard !identifiers.isEmpty else { return }
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
        }
    }

    /// Un push qui change le nombre de conversations non lues (MSG-1).
    static func isInboxMessagePush(_ info: [AnyHashable: Any]) -> Bool {
        switch string(info, "type")?.lowercased() {
        case "message_new", "message_mention", "message_reaction", "e2ee_v2_envelope": return true
        default: return false
        }
    }

    /// Message reçu app suspendue : le badge de l'icône se recale sur le serveur. Une seule source,
    /// `AppServices.syncIconBadge`, que la relecture de la liste appelle.
    @MainActor
    static func refreshInboxBadgeAfterMessagePush() async {
        await AppServicesHolder.services.refreshInboxBadge(force: true)
    }
}

private extension PushNotificationService {
    static func string(_ info: [AnyHashable: Any], _ keys: String...) -> String? {
        for key in keys {
            if let value = info[key] as? String, !value.isEmpty { return value }
        }
        return nil
    }

    static func e2eeDeviceApprovalID(_ info: [AnyHashable: Any]) -> String? {
        guard let type = string(info, "type")?.lowercased(),
              let approvalId = string(info, "approvalId", "approval_id"),
              let expiresAt = string(info, "expiresAt", "expires_at") else { return nil }
        return E2EEV2DeviceApprovalContract.pushApprovalID([
            "type": type,
            "approvalId": approvalId,
            "expiresAt": expiresAt,
        ])
    }
}

/// Conversation affichée à l'écran, lue par le délégué des notifications quel
/// que soit son fil d'exécution (SOC-24).
enum OpenConversationTracker {
    private static let state = OSAllocatedUnfairLock<String?>(initialState: nil)

    static var conversationId: String? { state.withLock { $0 } }

    static func opened(_ id: String) {
        state.withLock { $0 = id }
        // La conversation est lue : ses bannières n'ont plus lieu de rester (MSG-2).
        PushNotificationService.removeDeliveredMessageNotifications(conversationId: id)
    }

    /// Ne vide que si c'est bien elle : une autre conversation a pu s'ouvrir
    /// entre-temps (navigation empilée).
    static func closed(_ id: String) {
        state.withLock { current in if current == id { current = nil } }
    }
}

extension PushNotificationService {
    /// Type suivi au toucher. La carte ANFR mensuelle part en push `data_update` +
    /// `updateType: "anfr"` (ANFR-MONTHLY §7, lisible par les builds Android en
    /// circulation) : elle ouvre la même carte que sa ligne de cloche `anfr_map_update`.
    /// L'extrait ISED (`updateType: "ised"`, ISED-ANNOUNCE v1) suit `ised_map_update`.
    static func routedType(_ info: [AnyHashable: Any]) -> String? {
        let type = string(info, "type")
        if type?.lowercased() == "data_update" {
            switch string(info, "updateType")?.lowercased() {
            case "anfr": return "anfr_map_update"
            case "ised": return "ised_map_update"
            default: break
            }
        }
        return type
    }
}
