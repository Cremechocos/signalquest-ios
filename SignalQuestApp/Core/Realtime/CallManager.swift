import Foundation
import CallKit
import PushKit
import AVFAudio
import UIKit
import CryptoKit
import UserNotifications
import Intents
import Network
import os

enum CallTerminationAction: String, Codable, Equatable {
    case reject
    case leave
}

struct PendingCallTermination: Codable, Equatable {
    let ownerScopeId: String
    let callId: String
    let action: CallTerminationAction
    let createdAt: Date
}

/// Dernier jeton VoIP accepté par le serveur pour ce compte, cette session locale et
/// cet appareil. Chaque lancement le renvoyait (audit perf, D1 : 1 947 POST iOS en
/// 7 jours) : il ne part plus que s'il a changé, ou une fois par jour, pour qu'un
/// serveur qui l'aurait perdu le retrouve. Seule une empreinte est gardée, pas le jeton.
struct VoIPTokenSyncRecord {
    static let maximumAge: TimeInterval = 24 * 60 * 60

    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = "call.voip-token-sync.v1") {
        self.defaults = defaults
        self.key = key
    }

    static func fingerprint(token: String, deviceID: String, environment: String, session: LocalAccountSession) -> String {
        let material = [token, deviceID, environment, session.ownerScopeId, session.sessionId].joined(separator: "\n")
        return SHA256.hash(data: Data(material.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// `receiptHeld` faux : l'appareil n'a pas encore de reçu de révocation pour ce jeton (iPhone mis à
    /// jour). Un envoi de plus part alors, une seule fois : si le serveur n'en donne pas, `markSynced`
    /// le note (`receiptIssued: false`) et l'envoi ne se répète pas avant la fin des 24 h.
    func isSynced(_ fingerprint: String, now: Date = Date(), receiptHeld: Bool = true) -> Bool {
        guard let stored = defaults.dictionary(forKey: key),
              stored["fingerprint"] as? String == fingerprint,
              let at = stored["at"] as? Double else { return false }
        let age = now.timeIntervalSince1970 - at
        guard age >= 0 && age < Self.maximumAge else { return false }
        return receiptHeld || stored["noReceipt"] as? Bool == true
    }

    func markSynced(_ fingerprint: String, now: Date = Date(), receiptIssued: Bool = true) {
        var entry: [String: Any] = ["fingerprint": fingerprint, "at": now.timeIntervalSince1970]
        if !receiptIssued { entry["noReceipt"] = true }
        defaults.set(entry, forKey: key)
    }

    func clear() { defaults.removeObject(forKey: key) }
}

/// Reçu de révocation du jeton VoIP : le serveur en rend un à chaque inscription, et le dernier seul
/// vaut. Gardé au Keychain (`PushTokenKind.voip`, files distinctes de celles des notifications), il
/// permet de retirer le jeton sans session quand la déconnexion a eu lieu sans réseau : l'iPhone
/// cesse alors de sonner pour un compte qu'il a quitté. Les envois, retraits et rejeux passent un à un
/// par une même file : un rejeu ne croise jamais une inscription.
@MainActor
final class VoIPTokenReceipts {
    enum Revocation: Equatable, Sendable {
        /// Jeton retiré (200).
        case done
        /// Reçu refusé (401) : il ne servira jamais, on l'abandonne.
        case rejected
        /// Réseau ou serveur en panne : à rejouer plus tard.
        case retryLater
    }

    enum Registration: Equatable, Sendable {
        /// Inscrit ; `receipt` faux si le serveur n'a rendu aucun reçu exploitable (serveur ancien ou de secours).
        case registered(receipt: Bool)
        case failed
        /// La session a changé pendant l'envoi : le nouveau compte inscrit lui-même le jeton.
        case sessionChanged
    }

    struct Transport {
        var register: (_ token: String) async throws -> DevicePushRegistrationResponse
        var revokeWithSession: (_ token: String) async throws -> Void
        var revokeWithReceipt: (_ token: String, _ secret: String, _ deadline: Duration) async -> Revocation
    }

    private let identity: InstallationIdentity
    private let transport: Transport
    private let deviceID: String
    private let environment: String
    private let session: () -> LocalAccountSession?
    private var tail: Task<Void, Never>?

    init(
        identity: InstallationIdentity,
        transport: Transport,
        deviceID: String,
        environment: String,
        session: @escaping () -> LocalAccountSession?
    ) {
        self.identity = identity
        self.transport = transport
        self.deviceID = deviceID
        self.environment = environment
        self.session = session
    }

    /// Identifiant de compte du serveur (`user:` + SHA-256), pas celui de la session locale.
    static func ownerScopeId(of session: LocalAccountSession) -> String {
        PushOwnerScope.id(for: String(session.ownerScopeId.dropFirst("user:".count)))
    }

    /// Le compte connecté garde un reçu pour ce jeton.
    func holdsReceipt(for token: String) -> Bool {
        guard let current = session() else { return false }
        return identity.registration(ownerScopeId: Self.ownerScopeId(of: current), kind: .voip)?.token == token
    }

    func register(token: String, now: Date = Date()) async -> Registration {
        await serialized { await self.performRegister(token: token, now: now) }
    }

    /// Retrait à la déconnexion : d'abord la suppression normale (session valide) ; si elle échoue, ou si
    /// l'appareil est hors ligne, le reçu part en attente et se rejoue plus tard.
    func unregister(token: String?, serverReachable: Bool, deadline: Duration) async {
        // Le compte est lu à l'appel : la file peut attendre une inscription, la session aura alors changé.
        let closing = session()
        // L'app peut être fermée juste après la déconnexion : le reçu s'écrit en attente avant tout le reste.
        queueReceipt(of: closing)
        await serialized {
            await self.performUnregister(token: token, closing: closing, serverReachable: serverReachable, deadline: deadline)
        }
    }

    /// Rejeu des retraits en attente, avec ou sans compte connecté.
    func retryPendingRevocations(deadline: Duration = .seconds(10)) async {
        await serialized { await self.performReplay(deadline: deadline) }
    }

    private func serialized<T: Sendable>(_ operation: @escaping @MainActor () async -> T) async -> T {
        let previous = tail
        let task = Task { @MainActor () -> T in
            await previous?.value
            return await operation()
        }
        tail = Task { _ = await task.value }
        return await task.value
    }

    /// Le même compte est toujours connecté. Son identifiant de session locale peut tourner sans
    /// déconnexion (clé de chiffrement créée ou remplacée) : il ne compte pas ici, sinon l'iPhone
    /// retirerait le jeton d'un compte bien connecté.
    private func isStillConnected(_ started: LocalAccountSession) -> Bool {
        session()?.ownerScopeId == started.ownerScopeId
    }

    private func performRegister(token: String, now: Date) async -> Registration {
        let started = session()
        let response: DevicePushRegistrationResponse
        do {
            response = try await transport.register(token)
        } catch {
            return .failed
        }
        guard let started else { return .registered(receipt: false) }
        let owner = Self.ownerScopeId(of: started)
        // Reçu absent, ou qui ne désigne pas ce compte, cet appareil et cet environnement : rien à garder.
        guard let secret = response.verifiedSecret(ownerScopeId: owner, deviceID: deviceID, environment: environment) else {
            guard isStillConnected(started) else { return .sessionChanged }
            // Ce compte vient de réinscrire ce jeton : son ancien retrait en attente n'a plus lieu d'être.
            for record in identity.pendingRevocations(kind: .voip) where record.token == token && record.ownerScopeId == owner {
                identity.completePendingRevocation(record, kind: .voip)
            }
            return .registered(receipt: false)
        }
        let record = PushRegistrationRecord(
            ownerScopeId: owner, token: token, deviceID: deviceID, revocationSecret: secret, registeredAt: now
        )
        guard isStillConnected(started) else {
            // Le jeton appartient au compte qui vient de partir : son reçu le retirera si personne ne le reprend.
            // Le reçu d'avant ne vaut plus rien : il ne doit pas prendre sa place dans la file.
            identity.removeRegistration(ownerScopeId: owner, kind: .voip)
            identity.enqueuePendingRevocation(record, kind: .voip)
            await performReplay(deadline: .seconds(10))
            return .sessionChanged
        }
        // Une inscription réussie du même jeton efface l'attente : sinon un rejeu le retirerait aussitôt.
        guard identity.saveRegistration(record, kind: .voip) else { return .registered(receipt: false) }
        guard isStillConnected(started) else {
            identity.enqueuePendingRevocation(record, kind: .voip)
            identity.removeRegistration(ownerScopeId: owner, kind: .voip)
            await performReplay(deadline: .seconds(10))
            return .sessionChanged
        }
        return .registered(receipt: true)
    }

    private func performUnregister(
        token: String?, closing: LocalAccountSession?, serverReachable: Bool, deadline: Duration
    ) async {
        // Une inscription a pu finir entre-temps et rendre un reçu plus récent.
        queueReceipt(of: closing)
        let owner = closing.map(Self.ownerScopeId(of:))
        let queued = identity.pendingRevocations(kind: .voip).filter { $0.ownerScopeId == owner }
        if serverReachable, let target = token ?? queued.first?.token,
           (try? await transport.revokeWithSession(target)) != nil {
            for record in queued where record.token == target {
                identity.completePendingRevocation(record, kind: .voip)
            }
        }
        await performReplay(deadline: deadline)
    }

    /// Le reçu du compte qui s'en va passe dans la file des retraits à rejouer. Sans reçu gardé, rien ne change.
    private func queueReceipt(of closing: LocalAccountSession?) {
        guard let owner = closing.map(Self.ownerScopeId(of:)) else { return }
        if let stored = identity.registration(ownerScopeId: owner, kind: .voip) {
            identity.enqueuePendingRevocation(stored, kind: .voip)
        }
        identity.removeRegistration(ownerScopeId: owner, kind: .voip)
    }

    private func performReplay(deadline: Duration) async {
        for record in identity.pendingRevocations(kind: .voip) {
            guard let secret = record.revocationSecret, !secret.isEmpty else {
                identity.completePendingRevocation(record, kind: .voip)
                continue
            }
            switch await transport.revokeWithReceipt(record.token, secret, deadline) {
            case .done, .rejected: identity.completePendingRevocation(record, kind: .voip)
            case .retryLater: break
            }
        }
    }
}

/// Small account-scoped outbox for a hang-up performed while offline. Call IDs
/// are opaque and bounded; stale entries expire locally even if the server TTL
/// has already closed the room.
final class CallTerminationRetryStore {
    static let maximumAge: TimeInterval = 24 * 60 * 60
    static let maximumCount = 32

    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = "call-termination-outbox-v1") {
        self.defaults = defaults
        self.key = key
    }

    func enqueue(
        ownerScopeId: String,
        callId: String,
        action: CallTerminationAction,
        now: Date = Date()
    ) {
        guard validOwner(ownerScopeId), validCallId(callId) else { return }
        var records = validRecords(now: now)
        if let existing = records.first(where: {
            $0.ownerScopeId == ownerScopeId && $0.callId == callId
        }) {
            records.removeAll { $0.ownerScopeId == ownerScopeId && $0.callId == callId }
            records.append(.init(
                ownerScopeId: ownerScopeId,
                callId: callId,
                // Once a participant has joined, leave is the only safe replay.
                action: existing.action == .leave || action == .leave ? .leave : .reject,
                createdAt: min(existing.createdAt, now)
            ))
        } else {
            records.append(.init(
                ownerScopeId: ownerScopeId,
                callId: callId,
                action: action,
                createdAt: now
            ))
        }
        persist(Array(records.sorted { $0.createdAt < $1.createdAt }.suffix(Self.maximumCount)))
    }

    func pending(ownerScopeId: String, now: Date = Date()) -> [PendingCallTermination] {
        guard validOwner(ownerScopeId) else { return [] }
        let records = validRecords(now: now)
        persist(records)
        return records.filter { $0.ownerScopeId == ownerScopeId }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func remove(ownerScopeId: String, callId: String, now: Date = Date()) {
        persist(validRecords(now: now).filter {
            !($0.ownerScopeId == ownerScopeId && $0.callId == callId)
        })
    }

    private func validRecords(now: Date) -> [PendingCallTermination] {
        guard let data = defaults.data(forKey: key),
              let records = try? JSONDecoder().decode([PendingCallTermination].self, from: data) else {
            return []
        }
        return records.filter {
            validOwner($0.ownerScopeId) && validCallId($0.callId) &&
                $0.createdAt <= now.addingTimeInterval(5 * 60) &&
                now.timeIntervalSince($0.createdAt) <= Self.maximumAge
        }
    }

    private func persist(_ records: [PendingCallTermination]) {
        guard !records.isEmpty else {
            defaults.removeObject(forKey: key)
            return
        }
        if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: key) }
    }

    private func validOwner(_ value: String) -> Bool {
        value.hasPrefix("user:") && value.count > "user:".count
    }

    private func validCallId(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 128
    }
}

struct CallLifecyclePolicy {
    static let ringingStatuses: Set<String> = ["pending", "ringing"]
    static let maximumParticipants = 8

    static func isRinging(_ status: String?, pending: Bool? = nil) -> Bool {
        // Un transfert vers un nouveau participant garde l'appel global ACTIVE,
        // tout en renvoyant `pending: true` pour ce destinataire.
        if pending == true { return true }
        guard let status else { return false }
        return ringingStatuses.contains(status.lowercased())
    }

    static func terminationAction(
        isOutgoing: Bool,
        isAnswered: Bool,
        serverStatus: String? = nil
    ) -> CallTerminationAction {
        // Dans un groupe, l'appel global devient ACTIVE dès qu'une personne
        // répond, tandis que les autres destinataires peuvent encore sonner.
        // `/reject` n'accepte que RINGING ; un destinataire transféré/encore en
        // sonnerie sur un appel ACTIVE doit donc passer par `/end` (alias leave).
        isOutgoing || isAnswered || serverStatus?.lowercased() == "active" ? .leave : .reject
    }

    static func canStartCall(participantCount: Int) -> Bool {
        (2...maximumParticipants).contains(participantCount)
    }

    /// Le sondage de la sonnerie (`/pending`) ne ferme qu'un appel entrant que
    /// personne n'a décroché ni n'est en train de décrocher : pendant `/answer`,
    /// le serveur ne le liste déjà plus (APL-4).
    static func reconciliationMayClose(_ call: CallManager.ActiveCall) -> Bool {
        !call.isOutgoing && !call.isAnswered && !call.isAnswering && !call.isEnding
    }

    /// Annulation annoncée par le serveur : elle coupe un appel entrant qui sonne
    /// encore et qui porte cet identifiant, jamais un appel décroché ou sortant (APL-1).
    static func closesOnRemoteCancellation(_ call: CallManager.ActiveCall?, callId: String) -> Bool {
        guard let call, call.callId == callId else { return false }
        return reconciliationMayClose(call)
    }

    /// Après la création d'un appel sortant : l'écran n'a pas été fermé entre-temps,
    /// sinon l'autre sonnerait pour un appel déjà raccroché (APL-5).
    static func outgoingCallIsStillWanted(_ call: CallManager.ActiveCall?, uuid: UUID) -> Bool {
        guard let call else { return false }
        return call.id == uuid && !call.isEnding
    }

    /// Mode d'un appel lancé depuis une conversation. Dans une conversation
    /// chiffrée, l'appel n'est chiffré de bout en bout qu'une fois le contrat v2
    /// (époques, cryptor LiveKit) négocié. D'ici là, il part protégé pendant le
    /// transport seulement, jamais en silence : après confirmation, avec la
    /// mention « Appel non chiffré de bout en bout » à l'écran, comme les appels
    /// venus d'Android et du web (décision du 30/09, E2E-02).
    enum OutgoingCallMode: Equatable {
        case standard
        case endToEnd
        case confirmTransportOnly
        /// §10.0 : une conversation v2 n'appelle que chiffré. Tant que l'appel
        /// chiffré n'est pas prêt, il est indisponible, jamais en transport seul.
        case unavailable
    }

    static func outgoingCallMode(conversationE2EE: Bool, conversationV2: Bool, verifiedV2: Bool) -> OutgoingCallMode {
        guard conversationE2EE || conversationV2 else { return .standard }
        if verifiedV2 { return .endToEnd }
        return conversationV2 ? .unavailable : .confirmTransportOnly
    }

    /// Stable mapping so the same backend call cannot create several CallKit
    /// entries when PushKit delivery and foreground reconciliation race.
    static func callKitUUID(callId: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data(callId.utf8)))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // namespace-style UUID version
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 variant
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

/// Un appel chiffré garde l'époque de son descripteur : l'index de clé des
/// médias n'est pas pilotable sur tous les SDK. Quand la conversation passe à
/// une époque plus récente (membre ou appareil retiré), l'appel prend fin et
/// peut être relancé sous la nouvelle clé (spec §10.3).
enum E2EEV2CallEpochPolicy {
    static func endsCall(
        conversationId: String?,
        callEpochNumber: Int?,
        requiresE2EE: Bool,
        advance: E2EEV2EpochEvents.Advance
    ) -> Bool {
        guard requiresE2EE, let conversationId, conversationId == advance.conversationId,
              let callEpochNumber else { return false }
        return advance.epochNumber > callEpochNumber
    }
}

/// À qui sonne un appel entrant. PushKit impose de le rapporter à CallKit, mais
/// un iPhone sans session, ou dont la session est celle d'un autre compte que le
/// destinataire annoncé, le ferme aussitôt au lieu de sonner (APL-12, SEC-3).
enum IncomingCallRecipient {
    /// `sessionIsReadable` : faux avant le premier déverrouillage après un redémarrage. Le compte
    /// n'est alors pas lisible : l'appel sonne, comme avant, plutôt que d'être perdu.
    static func shouldRing(declaredOwnerScope: String?, currentOwnerScopeId: String?, sessionIsReadable: Bool) -> Bool {
        guard let currentOwnerScopeId else { return !sessionIsReadable }
        guard let declaredOwnerScope else { return true }
        return declaredOwnerScope == currentOwnerScopeId
    }
}

/// Échec du rapport d'un appel entrant à CallKit.
enum IncomingCallReportFailure {
    /// `CXErrorCodeIncomingCallErrorFilteredByDoNotDisturb` (CXError.h).
    private static let filteredByDoNotDisturbCode = 3

    /// Un mode Concentration a filtré l'appel : il devient un appel manqué, que
    /// l'appelant ne doit pas lire comme « refusé » (APL-9). Un contact bloqué
    /// (`FilteredByBlockList`) garde le refus d'aujourd'hui.
    static func isFilteredByFocus(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == CXErrorDomainIncomingCall && nsError.code == filteredByDoNotDisturbCode
    }
}

/// Discrétion d'un appel (spec du chiffrement §10.5, IOS-CALL-5).
enum CallDiscretionPolicy {
    /// Un appel d'une conversation chiffrée ne va pas dans l'historique
    /// d'appels d'iOS, que iCloud synchronise.
    static func isDiscreet(requiresE2EE: Bool?, conversation: CallConversationDirectory.Entry?) -> Bool {
        requiresE2EE == true || conversation?.isEncrypted == true
    }

    /// Nom affiché par CallKit. Pour un appel chiffré de bout en bout, il vient
    /// de l'appareil seul : la notification n'en porte plus, et le serveur ne
    /// doit pas pouvoir le choisir.
    static func displayName(
        payloadName: String?,
        requiresE2EE: Bool?,
        conversation: CallConversationDirectory.Entry?
    ) -> String {
        if requiresE2EE == true { return conversation?.title ?? fallbackName }
        let trimmed = payloadName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? conversation?.title ?? fallbackName : trimmed
    }

    static var fallbackName: String { String(localized: "Appel SignalQuest") }

    /// Décision du 06/10 (spec v0.4.36, §10.5) : les appels chiffrés vont eux
    /// aussi dans les Récents de l'app Téléphone, comme les autres. La discrétion
    /// ne porte plus que sur la notification, sans nom.
    static func includesCallsInRecents(discreet: Bool) -> Bool { true }

    static func configuration(_ base: CXProviderConfiguration, discreet: Bool) -> CXProviderConfiguration {
        base.includesCallsInRecents = includesCallsInRecents(discreet: discreet)
        return base
    }
}

/// Identifiant d'appel vu par CallKit, et donc par les Récents de Téléphone :
/// la conversation, jamais un nom. Le nom affiché passe par `localizedCallerName`.
/// Toucher l'entrée dans Récents rouvre la conversation et relance l'appel.
enum CallRecentsHandle {
    static let prefix = "sq-conversation:"

    static func value(conversationId: String?) -> String? {
        guard let conversationId, !conversationId.isEmpty else { return nil }
        return prefix + conversationId
    }

    static func conversationId(fromHandleValue value: String?) -> String? {
        guard let value, value.hasPrefix(prefix) else { return nil }
        let id = String(value.dropFirst(prefix.count))
        // Même forme que les identifiants opaques du serveur.
        guard id.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,127}\z"#, options: .regularExpression) != nil else { return nil }
        return id
    }

    /// Appui dans Récents : `INStartCallIntent` (iOS 13+), ou ses formes audio/vidéo.
    /// Les deux formes dépréciées restent lues (et leurs deux avertissements acceptés,
    /// IOS-009) : rien ne garantit qu'une entrée de Récents ne les envoie plus.
    static func callBack(from activity: NSUserActivity) -> (conversationId: String, video: Bool)? {
        let intent = activity.interaction?.intent
        let contact: INPerson?
        let video: Bool
        if let call = intent as? INStartCallIntent {
            contact = call.contacts?.first
            video = call.callCapability == .videoCall
        } else if let call = intent as? INStartVideoCallIntent {
            contact = call.contacts?.first
            video = true
        } else if let call = intent as? INStartAudioCallIntent {
            contact = call.contacts?.first
            video = false
        } else {
            return nil
        }
        guard let id = conversationId(fromHandleValue: contact?.personHandle?.value) else { return nil }
        return (id, video)
    }
}

enum IncomingCallE2EEExpectation: Equatable {
    case unresolved
    case legacy
    case required(E2EEV2SignedCallDescriptor)
    case invalid

    /// Le serveur peut rendre le chiffrement obligatoire, jamais le retirer :
    /// `/pending` ne fait pas redescendre un appel que sa notification
    /// annonçait chiffré (spec §10.0).
    static func merged(known: Bool?, server: Bool) -> Bool {
        known == true || server
    }

    /// §10.0 : une conversation que cet appareil sait v2 n'accepte que des
    /// appels chiffrés, même si la notification ou le serveur ne le disent pas.
    static func requiresEncryption(announced: Bool?, knownV2: Bool) -> Bool? {
        knownV2 ? true : announced
    }

    /// L'état « v2 » collant (§12) que garde l'appareil, lisible écran
    /// verrouillé après le premier déverrouillage. Illisible, il compte comme
    /// v2 : avant ce premier déverrouillage, aucun appel n'aboutit de toute façon.
    static func knownV2(
        conversationId: String?,
        ownerNamespace: String,
        stateStore: E2EEV2ConversationStateStore = E2EEV2ConversationStateStore()
    ) -> Bool {
        guard let conversationId, !conversationId.isEmpty else { return false }
        return (try? stateStore.isV2(conversationId: conversationId, ownerNamespace: ownerNamespace)) ?? true
    }

    /// Une notification invalide est traitée comme chiffrée : ni son nom ni
    /// l'historique d'appels.
    var requiresE2EE: Bool? {
        switch self {
        case .unresolved: return nil
        case .legacy: return false
        case .required, .invalid: return true
        }
    }
}

enum IncomingCallE2EEContract {
    /// PushKit must be handled synchronously, so the non-secret descriptor is
    /// validated directly from the APNs payload. Older payloads stay
    /// `unresolved` and are authenticated through `/pending` before answer.
    static func parse(_ payload: [AnyHashable: Any]) -> IncomingCallE2EEExpectation {
        let marker = payload["e2eeRequired"] as? Bool
        guard let rawDescriptor = payload["e2eeV2"], !(rawDescriptor is NSNull) else {
            if marker == true { return .invalid }
            return marker == false ? .legacy : .unresolved
        }
        // VoIP : `e2eeV2` en objet (E.4), lu strictement ; sa vérification
        // (appareil, époque, nonce) suit le report à CallKit.
        guard marker != false,
              JSONSerialization.isValidJSONObject(rawDescriptor),
              let data = try? JSONSerialization.data(withJSONObject: rawDescriptor),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data),
              let descriptor = E2EEV2SignedCallDescriptor.parse(value) else {
            return .invalid
        }
        return .required(descriptor)
    }
}

/// Bridges SignalQuest calls to the system via CallKit, and receives incoming
/// calls via PushKit VoIP pushes. CallKit gives us the native incoming-call
/// screen (even when the app is backgrounded or the device is locked) and the
/// proper audio-session lifecycle; LiveKit carries the media.
///
/// Backend contract required for end-to-end incoming calls:
///  - `POST /api/user/voip-token` `{ voipToken, platform: "ios" }` to store the
///    VoIP token (separate APNs topic `<bundleid>.voip`).
///  - On call initiation, the server sends a VoIP push whose payload contains at
///    least `callId`/`conversationId`/`caller`/`mode` so we can report it.
/// The outgoing path and the CallKit/LiveKit wiring work without that; only the
/// background incoming ring needs the server VoIP push.
@MainActor
final class CallManager: NSObject, ObservableObject {
    struct ActiveCall: Identifiable, Equatable {
        let id: UUID
        var callId: String?
        let conversationId: String?
        let handle: String
        let hasVideo: Bool
        var isOutgoing: Bool
        var serverStatus: String? = nil
        /// Passe à true quand un appel ENTRANT a été décroché — distingue
        /// « jamais répondu » (reject) de « répondu puis raccroché » (end). CALL-BUG-02.
        var isAnswered: Bool = false
        /// Vrai pendant les échanges réseau d'une réponse (vérification, `/answer`) :
        /// le sondage de la sonnerie ne ferme rien tant qu'elle est en cours (APL-4).
        var isAnswering: Bool = false
        var isEnding: Bool = false
        /// `nil` means a PushKit wake-up has not yet been reconciled with the
        /// authenticated `/pending` contract. Such a call cannot be answered.
        var requiresE2EE: Bool? = nil
        /// Descripteur signé d'un appel chiffré (D.11) : celui que cet appareil
        /// a signé, ou le premier reçu, vérifié avant de répondre.
        var e2eeDescriptor: E2EEV2SignedCallDescriptor? = nil
        /// Descripteur vérifié pendant sa fenêtre de sonnerie de 60 secondes
        /// (§10.1). Sans elle, la réponse revérifie avec cette fenêtre.
        var ringingVerified = false
        /// Connu pour un appel lancé depuis une conversation : `handle` n'est le
        /// nom d'une personne qu'en tête-à-tête.
        var isGroup: Bool? = nil
    }

    enum CallError: LocalizedError {
        case missingCredentials
        case e2eeUnavailable
        /// Spec §2.6 (v0.4.13) : une clé de l'appel (époque sans aperçu complet,
        /// ou signature sans copie lisible) n'est lisible qu'après le déverrouillage.
        case deviceLocked
        case untrustedE2EESession
        case connectionFailed(String)
        case connectionEnded
        var errorDescription: String? {
            switch self {
            case .missingCredentials: return String(localized: "Identifiants d'appel manquants.")
            case .e2eeUnavailable: return String(localized: "L’appel chiffré de bout en bout n’est pas disponible sur cet appareil.")
            case .deviceLocked: return String(localized: "Déverrouille ton appareil pour rejoindre l’appel chiffré.")
            case .untrustedE2EESession: return String(localized: "La vérification du chiffrement de l’appel a échoué.")
            case .connectionFailed(let m): return String(localized: "Connexion à l'appel impossible : \(m)")
            case .connectionEnded: return String(localized: "L'appel s'est terminé pendant la connexion.")
            }
        }
    }

    /// Fin d'appel à expliquer : l'écran d'appel reste ouvert avec ce message
    /// au lieu de se fermer sans rien dire (SOC-13).
    struct EndNotice: Equatable {
        let title: String
        let message: String?
        let handle: String
        let conversationId: String?
        let hasVideo: Bool
        let requiresE2EE: Bool
        /// Durée de l'appel quand quelqu'un avait décroché, dite sous le nom.
        var duration: TimeInterval? = nil
    }

    @Published private(set) var activeCall: ActiveCall? {
        // Le réseau partagé appartient à un appel : tout autre appel, ou plus
        // d'appel du tout, le coupe et efface les cartes reçues (D.11).
        didSet { if oldValue?.id != activeCall?.id { resetNetworkSharing() } }
    }
    @Published var showCallScreen = false
    /// Un appel (sonnerie, CallKit ou LiveKit) tient la session audio : les notes
    /// vocales n'y touchent pas tant qu'il dure.
    static var isCallInProgress: Bool { AppDelegate.sharedCallManager?.activeCall != nil }
    @Published private(set) var endNotice: EndNotice?
    /// Personne coupée dont on attend le retour (§10.6) : « Reconnexion de Léa… ».
    @Published private(set) var awaitedName: String?
    private var rejoinTask: Task<Void, Never>?
    /// Attente entre deux essais, écourtée quand le réseau revient.
    private var rejoinPause: Task<Void, Error>?
    private var departures: [String: Task<Void, Never>] = [:]
    /// « Partager mon réseau » (D.11) : volontaire, coupé par défaut, arrêté
    /// avec l'appel.
    @Published private(set) var isSharingNetwork = false
    /// Partage demandé, mais rien ne part : la connexion n'est pas cellulaire.
    @Published private(set) var isNetworkSharingWaitingForCellular = false
    /// Réseaux partagés par les autres participants, par identité LiveKit.
    @Published private(set) var peerNetworks: [String: PeerNetwork] = [:]

    struct PeerNetwork: Equatable {
        let packet: CallRadioPacket
        let receivedAt: Date
    }

    let liveKit = LiveKitClient()
    /// Lecture de la technologie et de l'opérateur, posée par `AppServices`.
    var networkSources: (path: NetworkPathMonitor, operator: NetworkOperatorServicing)?
    private var networkSharingTask: Task<Void, Never>?
    private var peerNetworkExpiryTask: Task<Void, Never>?

    private let callsService: CallsServicing
    private let api: APIClient
    /// Appels chiffrés v2 (§10) ; nil : aucun appel chiffré ne part ni n'aboutit.
    private let callRuntime: E2EEV2CallRuntime?
    private let pushRegistrar: E2EEV2CallPushRegistrar?
    private let terminationRetryStore: CallTerminationRetryStore
    private let provider: CXProvider
    private let callController = CXCallController()
    private var voipRegistry: PKPushRegistry?
    private var incomingReconciliationTask: Task<Void, Never>?
    /// Garde l'app active un court instant pendant le sondage d'une sonnerie, pour
    /// qu'un appel annulé soit retiré sans attendre le retour au premier plan.
    private let ringBackground = BackgroundTaskScope()
    /// Reprise d'un appel : la salle quittée, plus aucun son ne tient l'app éveillée, et iOS l'endormirait
    /// écran verrouillé avant la fin des 30 secondes (essai réel du 28/12).
    let rejoinBackground = BackgroundTaskScope()
    private let terminationBackground = BackgroundTaskScope()
    private var isReplayingTerminations = false
    /// Remplacé par les tests.
    var networkReturns: @Sendable (Duration) async -> Bool = { await CallManager.waitForNetwork(within: $0) }
    private var recentlyTerminatedCallIDs: [String: Date] = [:]
    private var epochObserver: NSObjectProtocol?
    private var pushTokenObserver: NSObjectProtocol?
    private let deviceID = InstallationIdentity().deviceID()
    private let voipReceipts: VoIPTokenReceipts
    private let logger = Logger(subsystem: "fr.signalquest.ios", category: "CallKit")

    init(
        callsService: CallsServicing,
        api: APIClient,
        callRuntime: E2EEV2CallRuntime? = nil,
        terminationRetryStore: CallTerminationRetryStore = CallTerminationRetryStore()
    ) {
        self.callsService = callsService
        self.api = api
        self.callRuntime = callRuntime
        pushRegistrar = callRuntime == nil ? nil : E2EEV2CallPushRegistrar(api: api)
        self.terminationRetryStore = terminationRetryStore
        voipReceipts = Self.makeVoIPReceipts(api: api, deviceID: deviceID)
        let config = CXProviderConfiguration()
        config.supportsVideo = true
        config.maximumCallsPerCallGroup = 1
        config.maximumCallGroups = 1
        config.supportedHandleTypes = [.generic]
        provider = CXProvider(configuration: config)
        super.init()
        provider.setDelegate(self, queue: nil)
        // CALL-RTC-01 : quand le média se termine côté distant (l'autre raccroche,
        // room fermée, ou réseau tombé), LiveKit le signale → on clôt l'appel.
        liveKit.onRemoteDisconnect = { [weak self] networkLost in self?.handleRemoteDisconnect(networkLost: networkLost) }
        liveKit.onE2EETrustLost = { [weak self] reason in self?.handleE2EETrustLost(reason) }
        liveKit.onRejoinNeeded = { [weak self] in self?.startRejoin() }
        liveKit.onParticipantLeft = { [weak self] userId in self?.watchDeparture(of: userId) }
        liveKit.onDataReceived = { [weak self] sender, data, topic in
            if topic == CallRadioPacket.topic { self?.receiveNetwork(from: sender, data: data) }
        }
        // Un nouveau jeton APNs fait repartir l'enregistrement des jetons v2.
        pushTokenObserver = NotificationCenter.default.addObserver(
            forName: E2EEV2CallPushTokens.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let registrar = self?.pushRegistrar else { return }
                Task { await registrar.register(voipToken: nil) }
            }
        }
        epochObserver = NotificationCenter.default.addObserver(
            forName: E2EEV2EpochEvents.didAdvance, object: nil, queue: .main
        ) { [weak self] note in
            // `Notification` n'est pas Sendable : on en extrait la valeur avant
            // de passer sur le MainActor.
            guard let advance = E2EEV2EpochEvents.advance(from: note) else { return }
            Task { @MainActor in self?.handleEpochAdvance(advance) }
        }
    }

    /// Registers for VoIP pushes. Safe to call multiple times.
    func registerForVoIPPushes() {
        guard voipRegistry == nil else { return }
        let registry = PKPushRegistry(queue: .main)
        registry.delegate = self
        registry.desiredPushTypes = [.voIP]
        voipRegistry = registry
    }

    // MARK: Outgoing

    /// Un appel chiffré peut partir d'ici : verrou d'appels ouvert, conversation
    /// v2 et clé de son époque courante vérifiée (§10.0).
    func canStartEncryptedCall(conversationId: String) -> Bool {
        callRuntime?.canStart(conversationId: conversationId) ?? false
    }

    func startOutgoingCall(
        conversationId: String,
        mode: String,
        displayName: String,
        requiresE2EE: Bool = false,
        isEncryptedConversation: Bool = false,
        isGroup: Bool? = nil
    ) {
        guard SQFeatures.callsEnabled, activeCall == nil else { return }
        // §10.0 : une conversation que cet appareil sait v2 n'appelle que
        // chiffré, quoi que dise le serveur ou l'écran qui relance l'appel.
        let requiresE2EE = requiresE2EE || (LocalAccountScope.currentUserId != nil && IncomingCallE2EEExpectation.knownV2(
            conversationId: conversationId, ownerNamespace: LocalAccountScope.storageNamespace
        ))
        updateDiscretion(isEncryptedConversation || CallDiscretionPolicy.isDiscreet(
            requiresE2EE: requiresE2EE,
            conversation: knownConversation(conversationId)
        ))
        endNotice = nil
        liveKit.prepareForCall()
        let uuid = UUID()
        let hasVideo = mode.lowercased() == "video"
        activeCall = ActiveCall(
            id: uuid,
            callId: nil,
            conversationId: conversationId,
            handle: displayName,
            hasVideo: hasVideo,
            isOutgoing: true,
            requiresE2EE: requiresE2EE,
            isGroup: isGroup
        )
        showCallScreen = true
        let action = CXStartCallAction(
            call: uuid,
            handle: CXHandle(type: .generic, value: CallRecentsHandle.value(conversationId: conversationId) ?? displayName)
        )
        action.isVideo = hasVideo
        callController.request(CXTransaction(action: action)) { [weak self] error in
            guard let error else { return }
            Task { @MainActor in
                guard let self, self.activeCall?.id == uuid else { return }
                self.logger.error("startCall request failed: \(error.localizedDescription, privacy: .public)")
                await self.tearDown(notice: self.failureNotice(
                    message: String(localized: "L’appel n’a pas pu démarrer. Réessaie dans un instant.")
                ))
            }
        }
    }

    // MARK: Micro

    /// Un appel décroché écran verrouillé ne peut pas afficher la demande
    /// d'accès au micro : elle est faite à l'avance, au premier plan, une seule
    /// fois (iOS ne la montre plus ensuite).
    static func requestMicrophoneAccessIfUndetermined() async {
        guard UIApplication.shared.applicationState == .active, microphoneAccessUndetermined else { return }
        _ = await VoiceNoteRecorder.requestPermission()
    }

    /// Micro jamais demandé (hors données de démo) : Messages explique pourquoi avant de le demander.
    static var microphoneAccessUndetermined: Bool {
        guard !AppEnvironment.usesDemoData else { return false }
        if #available(iOS 17.0, *) {
            return AVAudioApplication.shared.recordPermission == .undetermined
        }
        return AVAudioSession.sharedInstance().recordPermission == .undetermined
    }

    /// Retour au premier plan pendant un appel : relance du micro s'il n'avait
    /// pas pu démarrer.
    func sceneDidBecomeActive() {
        guard activeCall != nil else { return }
        liveKit.retryMicrophoneIfNeeded()
    }

    // MARK: Réseau partagé (D.11)

    func toggleNetworkSharing() {
        isSharingNetwork ? stopNetworkSharing() : startNetworkSharing()
    }

    /// Toutes les 2 s, tant que l'appel dure : la technologie et l'opérateur,
    /// sur un chemin cellulaire seulement (en Wi-Fi, l'adresse IP désignerait la
    /// box, pas un réseau mobile).
    private func startNetworkSharing() {
        guard let callID = activeCall?.id, let sources = networkSources else { return }
        isSharingNetwork = true
        networkSharingTask?.cancel()
        networkSharingTask = Task { [weak self] in
            var operatorName: String?
            var resolvedOnCellular = false
            while !Task.isCancelled {
                guard let self, self.activeCall?.id == callID else { break }
                sources.path.refreshNow()
                let status = sources.path.status
                if status.connection == .cellular, let technology = status.cellularTechnology,
                   let identity = self.liveKit.localIdentity {
                    if !resolvedOnCellular {
                        // D.11 : l'opérateur résolu par l'app (réseau qui porte la
                        // connexion) ; celui de la SIM seulement à défaut.
                        let detected = await sources.operator.resolve(viaVpn: VPNDetector.isActive())
                        operatorName = detected?.shortLabel ?? detected?.label ?? status.operatorName
                        resolvedOnCellular = true
                    }
                    let packet = CallRadioPacket(
                        livekitIdentity: identity,
                        technology: CallRadioPacket.technology(technology),
                        operatorName: operatorName
                    )
                    if let data = packet.encoded() {
                        try? await self.liveKit.publishData(data, topic: CallRadioPacket.topic)
                    }
                    if self.isNetworkSharingWaitingForCellular { self.isNetworkSharingWaitingForCellular = false }
                } else {
                    resolvedOnCellular = false
                    if !self.isNetworkSharingWaitingForCellular { self.isNetworkSharingWaitingForCellular = true }
                }
                try? await Task.sleep(for: CallRadioPacket.interval)
            }
        }
    }

    /// Nom à mettre sur la carte du réseau d'un participant : celui que l'appel
    /// connaît pour lui, ou celui de la conversation en tête-à-tête, jamais le
    /// titre d'un groupe.
    func peerNetworkName(for identity: String) -> String? {
        liveKit.remoteDisplayName(identity: identity)
            ?? (activeCall?.isGroup == false ? activeCall?.handle : nil)
    }

    func stopNetworkSharing() {
        networkSharingTask?.cancel()
        networkSharingTask = nil
        isSharingNetwork = false
        isNetworkSharingWaitingForCellular = false
    }

    private func resetNetworkSharing() {
        stopNetworkSharing()
        peerNetworkExpiryTask?.cancel()
        peerNetworkExpiryTask = nil
        if !peerNetworks.isEmpty { peerNetworks = [:] }
    }

    private func receiveNetwork(from sender: String?, data: Data) {
        guard activeCall != nil, let packet = CallRadioPacket.parse(data),
              let identity = CallRadioPacket.attribute(packet, resolvedSender: sender, isProven: { _ in false }),
              identity != liveKit.localIdentity else { return }
        peerNetworks[identity] = PeerNetwork(packet: packet, receivedAt: Date())
        guard peerNetworkExpiryTask == nil else { return }
        peerNetworkExpiryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                let now = Date()
                self.peerNetworks = self.peerNetworks.filter { now.timeIntervalSince($0.value.receivedAt) < CallRadioPacket.expiry }
                if self.peerNetworks.isEmpty { self.peerNetworkExpiryTask = nil; return }
            }
        }
    }

    /// User taps hang-up in the in-app call screen.
    func endActiveCall() {
        guard let call = activeCall else {
            endNotice = nil
            showCallScreen = false
            return
        }
        guard !call.isEnding else { return }
        activeCall?.isEnding = true
        let action = CXEndCallAction(call: call.id)
        callController.request(CXTransaction(action: action)) { [weak self] error in
            if let error {
                Task { @MainActor in
                    guard let self else { return }
                    self.logger.error("endCall request failed: \(error.localizedDescription, privacy: .public)")
                    await self.tearDownThenNotifyBackend(self.activeCall)
                }
            }
        }
    }

    func setMuted(_ muted: Bool) {
        guard let call = activeCall else { return }
        let action = CXSetMutedCallAction(call: call.id, muted: muted)
        callController.request(CXTransaction(action: action)) { _ in }
    }

    /// Réduit l'écran d'appel : l'appel continue, un bandeau permet d'y revenir.
    func minimizeCallScreen() {
        guard activeCall != nil else { return }
        showCallScreen = false
    }

    func restoreCallScreen() {
        guard let call = activeCall, call.isOutgoing || call.isAnswered else { return }
        showCallScreen = true
    }

    func dismissEndNotice() {
        endNotice = nil
        if activeCall == nil { showCallScreen = false }
    }

    /// « Rappeler » depuis l'écran de fin : même conversation, même mode.
    func redial() {
        guard activeCall == nil, let notice = endNotice, let conversationId = notice.conversationId else { return }
        startOutgoingCall(
            conversationId: conversationId,
            mode: notice.hasVideo ? "video" : "audio",
            displayName: notice.handle,
            requiresE2EE: notice.requiresE2EE
        )
    }

    #if DEBUG
    /// Banc local : suit un appel déjà rejoint, sans CallKit, qui raccroche tout seul au simulateur.
    func debugAdopt(_ call: ActiveCall) { activeCall = call }

    /// Banc local : retour du réseau, que le simulateur n'annonce pas.
    func debugNetworkReturned() {
        liveKit.rejoinNetworkReturned()
        rejoinPause?.cancel()
    }

    func presentQAEndNotice() {
        guard activeCall == nil else { return }
        endNotice = EndNotice(
            title: String(localized: "Pas de réponse"),
            message: nil,
            handle: "Camille",
            conversationId: "qa-conversation",
            hasVideo: false,
            requiresE2EE: false
        )
        showCallScreen = true
    }
    #endif

    /// Texte montré quand un appel échoue. Jamais le message brut du transport
    /// ni son nom : « Erreur : could not establish pc connection » (SOC-13).
    nonisolated static func failureMessage(for error: Error) -> String? {
        if error.isCancellation { return nil }
        if let callError = error as? CallError {
            switch callError {
            case .e2eeUnavailable, .untrustedE2EESession:
                return String(localized: "La vérification du chiffrement de l’appel a échoué. Aucun appel n’a été passé.")
            case .deviceLocked:
                return String(localized: "Appel chiffré manqué : ton appareil est resté verrouillé.")
            case .connectionEnded:
                return String(localized: "L’appel s’est terminé pendant la connexion.")
            case .missingCredentials, .connectionFailed:
                return String(localized: "Connexion à l’appel impossible. Vérifie ta connexion et réessaie.")
            }
        }
        // « Ne pas déranger », ou appels coupés par le membre : on lisait « l'élément a déjà été modifié ailleurs ».
        if case .http(409, "CALL_BLOCKED_DND", _, _, _)? = error as? APIError {
            return String(localized: "Cette personne ne reçoit pas d’appels en ce moment.")
        }
        return error.userFacingMessage
    }

    private func failureNotice(for error: Error) -> EndNotice? {
        guard let message = Self.failureMessage(for: error) else { return nil }
        return failureNotice(message: message)
    }

    /// Temps écoulé depuis que l'autre a décroché ; `nil` s'il n'a jamais décroché.
    private var connectedDuration: TimeInterval? {
        liveKit.talkingSince.map { Date().timeIntervalSince($0) }
    }

    private func failureNotice(message: String) -> EndNotice? {
        guard let call = activeCall else { return nil }
        return EndNotice(
            title: String(localized: "Appel impossible"),
            message: message,
            handle: call.handle,
            conversationId: call.conversationId,
            hasVideo: call.hasVideo,
            // Reçu ou passé : « Rappeler » ne retire jamais le chiffrement.
            requiresE2EE: call.requiresE2EE == true,
            duration: connectedDuration
        )
    }

    /// Le correspondant est déjà en appel, ou son téléphone sonne : le serveur l'a dit à la création, avant
    /// toute salle. « Rappeler » reste proposé.
    private func busyNotice(for call: ActiveCall) -> EndNotice {
        EndNotice(
            title: String(localized: "Occupé : cette personne a déjà un autre appel"),
            message: nil,
            handle: call.handle,
            conversationId: call.conversationId,
            hasVideo: call.hasVideo,
            requiresE2EE: call.requiresE2EE == true
        )
    }

    // MARK: Discrétion

    /// Conversation connue sur l'appareil, pour le nom et la discrétion d'un appel.
    private func knownConversation(_ conversationId: String?) -> CallConversationDirectory.Entry? {
        guard let conversationId, LocalAccountScope.currentUserId != nil else { return nil }
        return CallConversationDirectory.shared.entry(
            conversationId: conversationId,
            ownerScopeId: LocalAccountScope.currentOwnerScopeId
        )
    }

    /// Réglé avant de présenter un appel, gardé jusqu'au suivant. Pendant un
    /// appel, sa discrétion n'est jamais relâchée par un second appel refusé.
    private func updateDiscretion(_ discreet: Bool) {
        guard activeCall == nil || discreet else { return }
        let configuration = provider.configuration
        guard configuration.includesCallsInRecents != CallDiscretionPolicy.includesCallsInRecents(discreet: discreet) else { return }
        provider.configuration = CallDiscretionPolicy.configuration(configuration, discreet: discreet)
    }

    // MARK: Incoming

    /// Retire la notification de sonnerie d'un appel (`type: call_incoming`),
    /// tout de suite puis deux fois encore : elle peut arriver après la VoIP.
    nonisolated static func clearRingNotifications(callId: String) {
        let clear: @Sendable () -> Void = {
            UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
                let ids = delivered
                    .filter { isRingNotification($0.request.content.userInfo, callId: callId) }
                    .map(\.request.identifier)
                // Relu ici plutôt que capturé : le centre n'est pas `Sendable` (IOS-009).
                if !ids.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids) }
            }
        }
        clear()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: clear)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: clear)
    }

    nonisolated static func isRingNotification(_ userInfo: [AnyHashable: Any], callId: String) -> Bool {
        (userInfo["type"] as? String) == "call_incoming" && (userInfo["callId"] as? String) == callId
    }

    private func reportInvalidIncomingPush(
        uuid: UUID,
        handle: String,
        hasVideo: Bool,
        reason: CXCallEndedReason = .failed,
        completion: (() -> Void)?
    ) {
        updateDiscretion(true)
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: handle)
        update.localizedCallerName = handle
        update.hasVideo = hasVideo
        let completionBox = UnsafeMainActorBox(value: completion)
        provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
            let errorMessage = error?.localizedDescription
            Task { @MainActor in
                if let errorMessage {
                    self?.logger.error("invalid incoming payload report failed: \(errorMessage, privacy: .public)")
                } else {
                    self?.provider.reportCall(with: uuid, endedAt: Date(), reason: reason)
                }
                completionBox.value?()
            }
        }
    }

    func reportIncomingCall(
        uuid: UUID,
        callId: String?,
        conversationId: String?,
        handle: String,
        hasVideo: Bool,
        serverStatus: String? = nil,
        requiresE2EE: Bool? = nil,
        e2eeDescriptor: E2EEV2SignedCallDescriptor? = nil,
        completion: (() -> Void)?
    ) {
        let conversation = knownConversation(conversationId)
        let announced = requiresE2EE
        let requiresE2EE = IncomingCallE2EEExpectation.requiresEncryption(
            announced: announced,
            knownV2: LocalAccountScope.currentUserId != nil && IncomingCallE2EEExpectation.knownV2(
                conversationId: conversationId, ownerNamespace: LocalAccountScope.storageNamespace
            )
        )
        // Un appel que la notification ne disait pas chiffré prend lui aussi son
        // nom sur l'appareil.
        let handle = requiresE2EE == true && announced != true
            ? CallDiscretionPolicy.displayName(payloadName: handle, requiresE2EE: true, conversation: conversation)
            : handle
        updateDiscretion(CallDiscretionPolicy.isDiscreet(
            requiresE2EE: requiresE2EE,
            conversation: conversation
        ))
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: CallRecentsHandle.value(conversationId: conversationId) ?? handle)
        update.localizedCallerName = handle
        update.hasVideo = hasVideo
        let completionBox = UnsafeMainActorBox(value: completion)

        // Une push APNs peut arriver après un refus/raccrochage déjà traité.
        // Elle doit toujours être reportée à CallKit (contrat PushKit), puis
        // clôturée immédiatement sans recréer l'état applicatif ni une sonnerie.
        if let callId, wasRecentlyTerminated(callId) {
            provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
                let errorMessage = error?.localizedDescription
                Task { @MainActor in
                    if let errorMessage {
                        self?.logger.error("stale incoming report failed: \(errorMessage, privacy: .public)")
                    } else {
                        self?.provider.reportCall(with: uuid, endedAt: Date(), reason: .declinedElsewhere)
                    }
                    completionBox.value?()
                }
            }
            return
        }

        // PushKit peut relivrer le même appel alors que la réconciliation HTTP l'a
        // déjà présenté. On réutilise le même UUID CallKit, sans créer un second
        // appel système ni remplacer l'état actif.
        if let current = activeCall, let callId, current.callId == callId {
            provider.reportNewIncomingCall(with: current.id, update: update) { [weak self] error in
                let errorMessage = error?.localizedDescription
                Task { @MainActor in
                    if let errorMessage {
                        self?.logger.error("duplicate incoming report failed: \(errorMessage, privacy: .public)")
                    }
                    completionBox.value?()
                }
            }
            return
        }

        // CALL-RTC-04 : un appel est déjà actif → on NE touche PAS activeCall ni la
        // session LiveKit en cours. On satisfait quand même l'exigence PushKit (tout
        // push VoIP doit être suivi d'un reportNewIncomingCall, sinon l'app est tuée)
        // puis on décline immédiatement le nouvel UUID, sans impacter l'appel courant.
        if activeCall != nil {
            provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
                let errorMessage = error?.localizedDescription
                Task { @MainActor in
                    if let errorMessage {
                        self?.logger.error("2nd reportNewIncomingCall failed: \(errorMessage, privacy: .public)")
                    } else {
                        self?.provider.reportCall(with: uuid, endedAt: Date(), reason: .declinedElsewhere)
                    }
                    // PushKit doit être libéré dès que le report CallKit est
                    // terminé. La requête HTTP de refus est best-effort et ne doit
                    // jamais retenir le watchdog système.
                    completionBox.value?()
                    if let self, let callId {
                        await self.notifyBackendCallTerminated(
                            callId: callId,
                            action: CallLifecyclePolicy.terminationAction(
                                isOutgoing: false,
                                isAnswered: false,
                                serverStatus: serverStatus
                            )
                        )
                    }
                }
            }
            return
        }

        // Un appel reçu remplace l'écran de fin d'un appel précédent.
        if endNotice != nil {
            endNotice = nil
            showCallScreen = false
        }
        activeCall = ActiveCall(
            id: uuid,
            callId: callId,
            conversationId: conversationId,
            handle: handle,
            hasVideo: hasVideo,
            isOutgoing: false,
            serverStatus: serverStatus?.lowercased(),
            requiresE2EE: requiresE2EE,
            e2eeDescriptor: e2eeDescriptor
        )
        provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
            let errorMessage = error?.localizedDescription
            let filteredByFocus = error.map(IncomingCallReportFailure.isFilteredByFocus) ?? false
            Task { @MainActor in
                if let errorMessage {
                    // Échec du report du SEUL nouvel appel : nettoyage local (aucun
                    // appel n'était actif avant), pas de teardown d'une autre room.
                    self?.logger.error("reportNewIncomingCall failed: \(errorMessage, privacy: .public)")
                    self?.activeCall = nil
                    self?.showCallScreen = false
                    completionBox.value?()
                    if filteredByFocus, let callId {
                        // Mode Concentration : ni refus ni fin envoyés. L'appel s'éteint
                        // côté serveur comme un appel manqué, et l'appelant ne lit pas
                        // « refusé » (APL-9). Le sondage ne le représente pas.
                        self?.markRecentlyTerminated(callId)
                    } else if let self, let callId {
                        await self.notifyBackendCallTerminated(
                            callId: callId,
                            action: CallLifecyclePolicy.terminationAction(
                                isOutgoing: false,
                                isAnswered: false,
                                serverStatus: serverStatus
                            )
                        )
                    }
                } else if let callId {
                    // CallKit sonne vraiment : la notification « Appel entrant »
                    // du même appel, envoyée en secours, ferait doublon.
                    Self.clearRingNotifications(callId: callId)
                    self?.startIncomingReconciliation(callId: callId)
                    completionBox.value?()
                    self?.verifyRinging(callId: callId)
                } else {
                    completionBox.value?()
                }
            }
        }
    }

    /// Annulation annoncée par une notification (`call_cancelled`) : un appel entrant
    /// qui sonne encore s'arrête tout de suite, sans attendre le sondage (APL-1). Un
    /// appel pas encore présenté est retenu comme terminé : sa push VoIP, si elle
    /// arrive après, est refermée aussitôt.
    func handleCallCancelled(callId: String) async {
        guard CallLifecyclePolicy.closesOnRemoteCancellation(activeCall, callId: callId),
              let call = activeCall else {
            if activeCall?.callId != callId { markRecentlyTerminated(callId) }
            return
        }
        activeCall?.isEnding = true
        reportCallEnded(call.id, reason: .remoteEnded)
        await tearDown()
    }

    /// CALL-INCOMING-03 : filet anti-perte de push VoIP. À appeler au retour au premier
    /// plan (et après login) : demande au serveur les appels en attente et, si un appel
    /// « ringing »/« pending » n'est pas déjà actif, le présente via CallKit.
    func reconcilePendingIncomingCall() async {
        await retryPendingCallTerminations()
        let pending: [CallSession]
        do {
            pending = try await callsService.pending()
        } catch {
            logger.error("pending call reconciliation failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        let call = pending.first(where: {
            CallLifecyclePolicy.isRinging($0.status, pending: $0.isPending)
        })

        if let active = activeCall {
            guard CallLifecyclePolicy.reconciliationMayClose(active) else { return }
            if let call {
                if call.id == active.callId {
                    // Un autre membre du groupe peut avoir répondu : l'appel global
                    // passe alors ACTIVE pendant que cet appareil sonne encore. On
                    // conserve ce statut pour choisir leave plutôt que reject.
                    activeCall?.serverStatus = call.status?.lowercased()
                    activeCall?.requiresE2EE = IncomingCallE2EEExpectation.merged(
                        known: active.requiresE2EE, server: call.e2eeRequired
                    )
                    // Le premier descripteur reçu reste : un autre est refusé à la réponse.
                    if active.e2eeDescriptor == nil, let descriptor = call.e2eeV2 {
                        activeCall?.e2eeDescriptor = descriptor
                        verifyRinging(callId: call.id)
                    }
                    return
                }
                // `/pending` ne renvoie qu'un appel (le plus récent). Si un second
                // appel arrive sans push pendant que CallKit sonne déjà, décliner
                // ce nouveau call plutôt que de supprimer arbitrairement l'appel
                // système courant. Le prochain poll retrouvera l'appel initial.
                await notifyBackendCallTerminated(
                    callId: call.id,
                    action: CallLifecyclePolicy.terminationAction(
                        isOutgoing: false,
                        isAnswered: false,
                        serverStatus: call.status
                    )
                )
                return
            }
            // L'appel n'est plus en attente côté serveur : annulé par l'appelant,
            // refusé/répondu sur un autre appareil ou expiré. Fermer CallKit évite
            // une sonnerie fantôme.
            reportCallEnded(active.id, reason: .remoteEnded)
            await tearDown()
            return
        }

        guard let call, !wasRecentlyTerminated(call.id) else { return }
        reportIncomingCall(
            uuid: CallLifecyclePolicy.callKitUUID(callId: call.id),
            callId: call.id,
            conversationId: call.conversationId,
            handle: CallDiscretionPolicy.displayName(
                payloadName: call.displayName ?? call.participants?.first,
                requiresE2EE: call.e2eeRequired,
                conversation: knownConversation(call.conversationId)
            ),
            hasVideo: call.mode == "video",
            serverStatus: call.status,
            requiresE2EE: call.e2eeRequired,
            e2eeDescriptor: call.e2eeV2,
            completion: nil
        )
    }

    // MARK: Internals

    /// Se connecte au média LiveKit ET vérifie le succès. CALL-BUG-01 : on lève si les
    /// identifiants manquent ou si LiveKit termine en `.failed`, pour que l'appelant
    /// échoue proprement l'action CallKit au lieu de marquer l'appel « connecté ».
    private func connectLiveKit(for session: CallSession, video: Bool) async throws {
        guard let url = session.liveKitUrl, let token = session.liveKitToken, let room = session.liveKitRoom else {
            logger.error("Call session missing LiveKit credentials")
            throw CallError.missingCredentials
        }
        let e2eeSession: E2EEV2LiveKitSession?
        if session.e2eeRequired {
            // Le descripteur de la réponse est celui vérifié ou signé ici, à l'octet.
            guard let descriptor = session.e2eeV2, descriptor == activeCall?.e2eeDescriptor,
                  descriptor.descriptor.conversationId == activeCall?.conversationId,
                  let callRuntime else {
                throw CallError.untrustedE2EESession
            }
            do {
                e2eeSession = try await callRuntime.liveKitSession(for: descriptor, liveKitURL: url)
            } catch E2EEV2CallRuntime.SessionFailure.deviceLocked {
                throw CallError.deviceLocked
            } catch E2EEV2CallRuntime.SessionFailure.runtimeClosed {
                throw CallError.e2eeUnavailable
            } catch {
                throw CallError.untrustedE2EESession
            }
        } else {
            guard activeCall?.requiresE2EE != true else {
                throw CallError.untrustedE2EESession
            }
            e2eeSession = nil
        }
        await liveKit.connect(
            url: url,
            token: token,
            room: room,
            video: video,
            managesAudioSession: false,
            e2eeSession: e2eeSession
        )
        if case .failed(let message) = liveKit.state {
            logger.error("LiveKit connect failed: \(message, privacy: .public)")
            throw CallError.connectionFailed(message)
        }
        guard liveKit.state == .connected else { throw CallError.connectionEnded }
        watchAbsentPeople()
    }

    /// Descripteur signé ici pour un appel sortant chiffré (§10.1).
    private func outgoingDescriptor(for call: ActiveCall) throws -> E2EEV2SignedCallDescriptor? {
        guard call.requiresE2EE == true else { return nil }
        guard let conversationId = call.conversationId, let callRuntime else { throw CallError.e2eeUnavailable }
        switch callRuntime.prepareOutgoing(conversationId: conversationId) {
        case .prepared(let descriptor): return descriptor
        case .runtimeClosed, .localEpochUnavailable: throw CallError.e2eeUnavailable
        case .deviceLocked: throw CallError.deviceLocked
        }
    }

    /// Initiation d'un appel chiffré : une époque remplacée entre-temps ou un
    /// identifiant déjà pris font signer un nouveau descripteur, une fois.
    private func initiate(_ call: ActiveCall, conversationId: String) async throws -> CallSession {
        let mode = call.hasVideo ? "video" : "audio"
        var descriptor = try outgoingDescriptor(for: call)
        activeCall?.e2eeDescriptor = descriptor
        do {
            return try await callsService.initiate(conversationId: conversationId, mode: mode, e2ee: descriptor)
        } catch CallsServiceError.refused(let code)
            where descriptor != nil && ["E2EE_EPOCH_STALE", "CALL_ID_TAKEN", "CALL_NONCE_TAKEN"].contains(code) {
            if code == "E2EE_EPOCH_STALE" { await callRuntime?.synchronize(conversationId: conversationId) }
            guard let current = activeCall, current.id == call.id, !current.isEnding else { throw CallError.connectionEnded }
            descriptor = try outgoingDescriptor(for: current)
            activeCall?.e2eeDescriptor = descriptor
            return try await callsService.initiate(conversationId: conversationId, mode: mode, e2ee: descriptor)
        }
    }

    /// Sonnerie d'un appel chiffré : son descripteur est vérifié (§10.1) dès
    /// qu'il est connu. Refusé, l'appel ne sonne plus et le serveur l'apprend.
    private func verifyRinging(callId: String) {
        guard let call = activeCall, call.callId == callId, !call.isOutgoing,
              let descriptor = call.e2eeDescriptor, let conversationId = call.conversationId,
              let callRuntime else { return }
        Task { [weak self] in
            let verification = await callRuntime.verify(descriptor, conversationId: conversationId, callId: callId, ringing: true)
            guard let self, let current = self.activeCall, current.callId == callId,
                  current.e2eeDescriptor == descriptor, !current.isEnding else { return }
            if case .verified = verification { self.activeCall?.ringingVerified = true }
            guard !current.isAnswered else { return }
            switch verification {
            case .verified:
                return
            case .unavailable:
                // Appareils ou conversation illisibles pour l'instant : la
                // réponse revérifie, et refuse si rien n'a changé.
                return
            case .refused(let failure):
                self.logger.error("encrypted call descriptor refused: \(String(describing: failure), privacy: .public)")
                self.activeCall?.isEnding = true
                self.reportCallEnded(current.id, reason: .failed)
                await self.tearDownThenNotifyBackend(current)
            }
        }
    }

    private func reconcileE2EEForAnswer(_ call: ActiveCall) async throws -> ActiveCall {
        guard let callId = call.callId else { throw CallError.missingCredentials }
        let serverCall = try await callsService.pending().first(where: { $0.id == callId })
        guard let serverCall else { throw CallError.connectionEnded }
        // Relu après la réponse du serveur : un appel terminé entre-temps n'est
        // jamais ressuscité, et une fin en cours n'est jamais effacée.
        guard var reconciled = activeCall, reconciled.callId == callId, !reconciled.isEnding else {
            throw CallError.connectionEnded
        }
        reconciled.serverStatus = serverCall.status?.lowercased()
        reconciled.requiresE2EE = IncomingCallE2EEExpectation.merged(
            known: reconciled.requiresE2EE, server: serverCall.e2eeRequired
        )
        // Jamais un autre descripteur que celui déjà reçu pour cet appel.
        if let known = reconciled.e2eeDescriptor, let served = serverCall.e2eeV2, known != served {
            throw CallError.untrustedE2EESession
        }
        reconciled.e2eeDescriptor = reconciled.e2eeDescriptor ?? serverCall.e2eeV2
        activeCall = reconciled
        return reconciled
    }

    /// Avant de répondre à un appel chiffré, son descripteur est revérifié
    /// (§10.1) : appareil appelant, époque, nonce. Vrai pour un appel chiffré.
    private func verifiedForAnswer(_ call: ActiveCall, callId: String) async throws -> Bool {
        guard call.requiresE2EE == true else {
            guard call.requiresE2EE == false, call.e2eeDescriptor == nil else {
                throw CallError.untrustedE2EESession
            }
            return false
        }
        guard let conversationId = call.conversationId, let descriptor = call.e2eeDescriptor else {
            throw CallError.untrustedE2EESession
        }
        guard let callRuntime else { throw CallError.e2eeUnavailable }
        // La fenêtre de 12 heures ne vaut qu'après une sonnerie vérifiée dans
        // ses 60 secondes : jamais pour un descripteur qui ne l'a pas été.
        switch await callRuntime.verify(
            descriptor, conversationId: conversationId, callId: callId, ringing: !call.ringingVerified
        ) {
        case .verified:
            if activeCall?.callId == callId { activeCall?.ringingVerified = true }
            return true
        case .unavailable: throw CallError.e2eeUnavailable
        case .refused: throw CallError.untrustedE2EESession
        }
    }

    private func answerOnce(_ call: ActiveCall, callId: String) async throws -> CallSession {
        let encrypted = try await verifiedForAnswer(call, callId: callId)
        return try await callsService.answer(callId: callId, e2ee: encrypted)
    }

    /// Verrouillé : la clé de l'époque (aperçu qui n'est pas complet) ou la clé
    /// de signature (pas encore de copie lisible) attend le déverrouillage.
    nonisolated static func waitsForUnlock(_ error: Error) -> Bool {
        if case CallError.deviceLocked = error { return true }
        if case CallsServiceError.e2eeUnavailable(let reason) = error { return reason == "e2ee-device-locked" }
        return false
    }

    /// Marque l'appel « réponse en cours » le temps de ses échanges réseau : le
    /// sondage de la sonnerie ne le ferme pas entre-temps (APL-4). Rien n'est
    /// posé si l'appel a changé.
    private func whileAnswering<T>(_ uuid: UUID, _ work: () async throws -> T) async rethrows -> T {
        if activeCall?.id == uuid { activeCall?.isAnswering = true }
        defer { if activeCall?.id == uuid { activeCall?.isAnswering = false } }
        return try await work()
    }

    private func isStillAnswering(_ callId: String?) -> Bool {
        callId != nil && activeCall?.callId == callId && activeCall?.isEnding == false
    }

    /// On attend le déverrouillage tant que cet appel sonne encore ; l'écran de
    /// CallKit, seul visible téléphone verrouillé, et une notification le disent.
    private func waitForUnlockToAnswer(_ call: ActiveCall) async throws {
        let identifier = "e2ee-call-unlock-\(call.id.uuidString)"
        showUnlockHint(for: call, waiting: true)
        CallUnlockPrompt.show(identifier: identifier)
        defer {
            CallUnlockPrompt.dismiss(identifier: identifier)
            showUnlockHint(for: call, waiting: false)
        }
        let unlocked = await CallUnlockPrompt.waitForUnlock(stillWanted: { self.isStillAnswering(call.callId) })
        guard unlocked, isStillAnswering(call.callId) else { throw CallError.deviceLocked }
    }

    private func showUnlockHint(for call: ActiveCall, waiting: Bool) {
        guard activeCall?.id == call.id else { return }
        let update = CXCallUpdate()
        update.localizedCallerName = waiting
            ? String(localized: "\(call.handle) · Déverrouille pour rejoindre")
            : call.handle
        provider.reportCall(with: call.id, updated: update)
    }

    private func tearDown(notice: EndNotice? = nil) async {
        incomingReconciliationTask?.cancel()
        incomingReconciliationTask = nil
        ringBackground.end()
        resetNetworkSharing()
        rejoinTask?.cancel()
        rejoinTask = nil
        rejoinBackground.end()
        rejoinPause?.cancel()
        departures.values.forEach { $0.cancel() }
        departures.removeAll()
        awaitedName = nil
        if let callId = activeCall?.callId { markRecentlyTerminated(callId) }
        await liveKit.disconnect()
        activeCall = nil
        // Avec un message, l'écran reste ouvert sur la fin d'appel (SOC-13).
        endNotice = notice
        showCallScreen = notice != nil
    }

    /// Ferme l'appel d'abord, prévient le serveur ensuite : hors réseau, la requête
    /// patiente jusqu'à son délai, et l'écran d'appel ne doit pas l'attendre. La
    /// fin reste dans la file de reprise tant que le serveur ne l'a pas reçue (APL-2).
    private func tearDownThenNotifyBackend(_ call: ActiveCall?, notice: EndNotice? = nil) async {
        await tearDown(notice: notice)
        if let call { await notifyBackendCallTerminated(call) }
    }

    /// CALL-RTC-02 : retire de CallKit un appel déjà rapporté quand la fin n'est
    /// PAS pilotée par un CXEndCallAction (échec de connexion média, fin distante).
    /// À NE PAS appeler depuis providerDidReset (provider déjà purgé) ni après un
    /// CXEndCallAction (action.fulfill() suffit).
    private func reportCallEnded(_ id: UUID, reason: CXCallEndedReason) {
        provider.reportCall(with: id, endedAt: Date(), reason: reason)
    }

    /// Notifie le backend de la fin de l'appel — best-effort, sémantique reject vs
    /// end alignée sur CALL-BUG-02 (entrant jamais décroché = reject ; sortant ou
    /// décroché = end). Réutilisé par CXEndCallAction et providerDidReset.
    private func notifyBackendCallTerminated(_ call: ActiveCall) async {
        guard let callId = call.callId else { return }
        await notifyBackendCallTerminated(
            callId: callId,
            action: CallLifecyclePolicy.terminationAction(
                isOutgoing: call.isOutgoing,
                isAnswered: call.isAnswered,
                serverStatus: call.serverStatus
            )
        )
    }

    private func notifyBackendCallTerminated(
        callId: String,
        action: CallTerminationAction
    ) async {
        markRecentlyTerminated(callId)
        let ownerScopeId = LocalAccountScope.currentOwnerScopeId
        // Inscrite avant l'envoi : l'écran est déjà fermé, et une app suspendue
        // pendant une requête hors réseau ne doit pas perdre la fin (APL-2).
        terminationRetryStore.enqueue(
            ownerScopeId: ownerScopeId,
            callId: callId,
            action: action
        )
        do {
            try await performBackendCallTermination(callId: callId, action: action)
            terminationRetryStore.remove(ownerScopeId: ownerScopeId, callId: callId)
        } catch {
            logger.error("backend call termination failed: \(error.localizedDescription, privacy: .public)")
            retryTerminationWhenOnline()
        }
    }

    /// Raccroché hors réseau : l'autre attend encore notre retour. L'app reste éveillée pour le lui dire dès que le
    /// réseau revient ; au-delà du sursis d'iOS, la prochaine ouverture s'en charge (essai réel du 28/12).
    private func retryTerminationWhenOnline() {
        terminationBackground.begin(name: "call-termination")
        Task {
            if await networkReturns(.seconds(25)) { await retryPendingCallTerminations() }
            terminationBackground.end()
        }
    }

    /// Vrai dès que le réseau est là, faux s'il ne revient pas à temps.
    nonisolated static func waitForNetwork(within limit: Duration) async -> Bool {
        let monitor = NWPathMonitor()
        let states = AsyncStream<Bool> { states in
            monitor.pathUpdateHandler = { states.yield($0.status == .satisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "fr.signalquest.call.termination"))
        defer { monitor.cancel() }
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask { await states.contains(true) }
            group.addTask { try? await Task.sleep(for: limit, clock: .continuous); return false }
            defer { group.cancelAll() }
            return await group.next() ?? false
        }
    }

    private func performBackendCallTermination(
        callId: String,
        action: CallTerminationAction
    ) async throws {
        switch action {
        case .reject:
            do {
                try await callsService.reject(callId: callId)
            } catch {
                // The global call can race from RINGING to ACTIVE. `/end` is an
                // idempotent participant leave in both states.
                try await callsService.end(callId: callId)
            }
        case .leave:
            try await callsService.end(callId: callId)
        }
    }

    func retryPendingCallTerminations() async {
        // Le retour du réseau et celui dans l'app se croisent : une seule relance à la fois.
        guard !isReplayingTerminations else { return }
        isReplayingTerminations = true
        defer { isReplayingTerminations = false }
        let ownerScopeId = LocalAccountScope.currentOwnerScopeId
        for record in terminationRetryStore.pending(ownerScopeId: ownerScopeId) {
            do {
                try await performBackendCallTermination(
                    callId: record.callId,
                    action: record.action
                )
                terminationRetryStore.remove(ownerScopeId: ownerScopeId, callId: record.callId)
            } catch {
                logger.error("call termination replay failed: \(error.localizedDescription, privacy: .public)")
                return
            }
        }
    }

    /// CALL-RTC-01/02 : le média s'est terminé (l'autre a raccroché, room fermée,
    /// réseau tombé). On clôt l'appel CallKit natif (reportCall), on nettoie, puis
    /// on prévient le serveur : l'appel de la file de reprise est sans effet s'il
    /// l'a déjà clos.
    private func handleRemoteDisconnect(networkLost: Bool) {
        guard let call = activeCall else { return }
        // Personne n'a décroché (refus, sonnerie écoulée) : on le dit au lieu
        // de fermer l'écran comme si l'appel avait eu lieu (SOC-13). Un réseau
        // perdu passe avant : ce n'est pas l'autre qui n'a pas répondu (APL-3).
        let unanswered = !networkLost && call.isOutgoing && liveKit.remoteJoinedAt == nil
        let notice: EndNotice?
        if networkLost {
            notice = EndNotice(
                title: String(localized: "Connexion perdue"),
                message: String(localized: "Ton réseau s’est coupé pendant l’appel. Rappelle dès que tu as de nouveau du réseau."),
                handle: call.handle,
                conversationId: call.conversationId,
                hasVideo: call.hasVideo,
                requiresE2EE: call.requiresE2EE == true,
                duration: connectedDuration
            )
        } else if unanswered {
            notice = EndNotice(
                title: String(localized: "Pas de réponse"),
                message: nil,
                handle: call.handle,
                conversationId: call.conversationId,
                hasVideo: call.hasVideo,
                requiresE2EE: call.requiresE2EE == true
            )
        } else {
            notice = nil
        }
        reportCallEnded(call.id, reason: networkLost ? .failed : (unanswered ? .unanswered : .remoteEnded))
        Task { await tearDownThenNotifyBackend(call, notice: notice) }
    }

    // MARK: Reprise d'un appel chiffré (§10.6)

    private func isOngoing(_ callID: UUID) -> Bool { activeCall?.id == callID && activeCall?.isEnding == false }

    /// Notre réseau est coupé : quitter la salle, puis rejoindre le même appel, 30 secondes en tout. L'appel
    /// reste en cours pour CallKit, donc l'app reste occupée.
    private func startRejoin() {
        guard rejoinTask == nil, let call = activeCall, !call.isEnding else { return }
        guard let descriptor = call.e2eeDescriptor else { return handleRemoteDisconnect(networkLost: true) }
        departures.values.forEach { $0.cancel() }
        departures.removeAll()
        awaitedName = nil
        rejoinBackground.begin(name: "call-rejoin")
        rejoinTask = Task { [weak self] in
            await self?.rejoin(call.id, descriptor: descriptor)
            guard !Task.isCancelled, let self else { return }
            self.rejoinTask = nil
            self.rejoinBackground.end()
            // Même tunnel, même coupure : l'autre n'est pas encore revenu, et aucun départ ne l'annonce.
            if self.isOngoing(call.id) { self.liveKit.missingAfterRejoin().forEach(self.watchDeparture(of:)) }
        }
    }

    private func rejoin(_ callID: UUID, descriptor: E2EEV2SignedCallDescriptor) async {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                self?.liveKit.rejoinNetworkReturned()
                self?.rejoinPause?.cancel()
            }
        }
        monitor.start(queue: DispatchQueue(label: "fr.signalquest.call.rejoin"))
        defer { monitor.cancel() }
        // Une ancienne salle qui ne s'arrête pas ne retient pas l'appel au-delà des 30 secondes.
        let left = liveKit.rejoinBudget.remaining(at: .now)
        let ceiling = Task { [weak self] in
            do { try await Task.sleep(for: left, clock: .continuous) } catch { return }
            guard let self, self.isOngoing(callID) else { return }
            self.handleRemoteDisconnect(networkLost: true)
        }
        await liveKit.leaveForRejoin()
        ceiling.cancel()
        while isOngoing(callID), let pause = liveKit.nextRejoinPause() {
            if pause > .zero {
                let wait = Task { try await Task.sleep(for: pause, clock: .continuous) }
                rejoinPause = wait
                _ = try? await wait.value
            }
            // Réveillée après 30 secondes, l'app met fin à l'appel sans essayer.
            let limit = liveKit.rejoinBudget.attemptLimit(at: .now)
            guard isOngoing(callID), limit > .zero else { break }
            let outcome = await rejoinOnce(descriptor, limit: limit)
            guard isOngoing(callID) else { return }
            switch outcome {
            case .joined: return
            case .failed: continue
            case .untrusted: return handleE2EETrustLost(.verification)
            case .refused(let code):
                logger.info("Call rejoin refused: \(code, privacy: .public)")
                return handleRemoteDisconnect(networkLost: true)
            }
        }
        if isOngoing(callID) { handleRemoteDisconnect(networkLost: true) }
    }

    private enum RejoinAttempt { case joined, failed, untrusted, refused(String) }

    /// Un essai, route comprise. Il est vraiment fini au retour : deux à la fois s'éjecteraient sous la même identité.
    private func rejoinOnce(_ descriptor: E2EEV2SignedCallDescriptor, limit: Duration) async -> RejoinAttempt {
        let work = Task { () -> RejoinAttempt in
            switch await callsService.rejoin(descriptor) {
            case .retry: return .failed
            case .ended(let code): return .refused(code)
            case .joined(let session):
                guard let url = session.liveKitUrl, let token = session.liveKitToken, let room = session.liveKitRoom else {
                    return .refused("MISSING_CREDENTIALS")
                }
                guard !Task.isCancelled else { return .failed }
                switch await liveKit.rejoin(url: url, token: token, room: room) {
                case .joined: return .joined
                case .failed: return .failed
                case .untrusted: return .untrusted
                }
            }
        }
        let timer = Task {
            do { try await Task.sleep(for: limit, clock: .continuous) } catch { return }
            work.cancel()
        }
        defer { timer.cancel() }
        return await work.value
    }

    /// Décroché dans une salle vide : l'appelant a perdu son réseau pendant la sonnerie, et le serveur l'a déjà
    /// retiré. On l'attend comme une personne partie, au lieu de rester sur « Connexion… ».
    func watchAbsentPeople() {
        guard let call = activeCall, !call.isOutgoing, call.requiresE2EE == true, let callId = call.callId,
              liveKit.remoteParticipantCount == 0 else { return }
        Task { [weak self] in
            for _ in 0..<5 {
                guard let self, self.isOngoing(call.id), self.liveKit.remoteParticipantCount == 0 else { return }
                if let state = try? await self.callsService.liveState(callId: callId) {
                    let me = LocalAccountScope.currentUserId
                    return state.participants.filter { $0.userId != me && $0.status.lowercased() == "joined" }
                        .map(\.userId).filter { !self.liveKit.isInRoom(userId: $0) }.forEach(self.watchDeparture(of:))
                }
                try? await Task.sleep(for: .seconds(2), clock: .continuous)
            }
        }
    }

    private func displayName(of userId: String) -> String {
        liveKit.participantName?(userId) ?? String(localized: "Participant")
    }

    /// Une personne prouvée quitte la salle : le serveur dit si elle a raccroché ou perdu le réseau, à 2 puis
    /// 10 secondes. On l'attend 35 secondes ; ensuite l'appel à deux prend fin, un groupe continue s'il reste quelqu'un.
    private func watchDeparture(of userId: String) {
        guard rejoinTask == nil, let call = activeCall, !call.isEnding, let callId = call.callId else { return }
        departures[userId]?.cancel()
        // Liaison déjà perdue avant le départ : l'écran ne revient pas à « En appel » entre les deux.
        if liveKit.lostUserIds.union(liveKit.lostBeforeLeaving).contains(userId) { awaitedName = displayName(of: userId) }
        departures[userId] = Task { [weak self] in
            await self?.awaitReturn(of: userId, call: call, callId: callId)
            guard !Task.isCancelled else { return }
            self?.liveKit.stopAwaiting(userId)
            self?.departures[userId] = nil
            if self?.departures.isEmpty == true { self?.awaitedName = nil }
        }
    }

    private func awaitReturn(of userId: String, call: ActiveCall, callId: String) async {
        let start = ContinuousClock.now
        let patience = liveKit.patience(for: userId)
        var isGroup = false
        var readings = E2EEV2CallDeparture.readings[...]
        while start.duration(to: .now) < patience {
            do { try await Task.sleep(for: .seconds(1), clock: .continuous) } catch { return }
            guard isOngoing(call.id), !liveKit.isInRoom(userId: userId) else { return }
            guard let next = readings.first, start.duration(to: .now) >= next else { continue }
            readings.removeFirst()
            guard let state = try? await callsService.liveState(callId: callId) else { continue }
            guard !Task.isCancelled, isOngoing(call.id), !liveKit.isInRoom(userId: userId) else { return }
            isGroup = state.participants.count > 2
            switch E2EEV2CallDeparture.verdict(of: userId, in: state) {
            case .callEnded: return handleRemoteDisconnect(networkLost: false)
            case .left: return
            case .waiting: awaitedName = displayName(of: userId)
            }
        }
        // Un groupe continue tant qu'il reste quelqu'un, dans la salle, attendu, ou dont le téléphone sonne.
        if isGroup {
            for _ in 0..<E2EEV2CallDeparture.ringingReadings {
                guard liveKit.remoteParticipantCount == 0, departures.count == 1 else { return }
                let state = try? await callsService.liveState(callId: callId)
                guard state.map(E2EEV2CallDeparture.someoneRings) ?? true else { break }
                do { try await Task.sleep(for: E2EEV2CallDeparture.ringingPause, clock: .continuous) } catch { return }
            }
        }
        guard !Task.isCancelled, isOngoing(call.id), !liveKit.isInRoom(userId: userId) else { return }
        if isGroup, liveKit.remoteParticipantCount > 0 { return }
        activeCall?.isEnding = true
        let name = displayName(of: userId)
        reportCallEnded(call.id, reason: .remoteEnded)
        let notice = EndNotice(
            title: String(localized: "Connexion perdue"),
            message: String(localized: "\(name) n’a pas retrouvé le réseau à temps."),
            handle: call.handle,
            conversationId: call.conversationId,
            hasVideo: call.hasVideo,
            requiresE2EE: true,
            duration: connectedDuration
        )
        Task { await tearDownThenNotifyBackend(call, notice: notice) }
    }

    /// La conversation a changé de clé pendant un appel chiffré : il prend fin,
    /// et « Rappeler » le relance sous la nouvelle époque (spec §10.3).
    private func handleEpochAdvance(_ advance: E2EEV2EpochEvents.Advance) {
        guard let call = activeCall, !call.isEnding,
              advance.ownerNamespace == LocalAccountScope.storageNamespace,
              E2EEV2CallEpochPolicy.endsCall(
                  conversationId: call.conversationId,
                  callEpochNumber: call.e2eeDescriptor?.descriptor.epochNumber,
                  requiresE2EE: call.requiresE2EE == true,
                  advance: advance
              ) else { return }
        activeCall?.isEnding = true
        reportCallEnded(call.id, reason: .failed)
        let notice = EndNotice(
            title: String(localized: "Appel terminé"),
            message: String(localized: "L’appel a pris fin : la conversation a changé de clé."),
            handle: call.handle,
            conversationId: call.conversationId,
            hasVideo: call.hasVideo,
            requiresE2EE: true,
            duration: connectedDuration
        )
        // Le média s'arrête avant tout aller-retour réseau.
        Task {
            await tearDown(notice: notice)
            await notifyBackendCallTerminated(call)
        }
    }

    private func handleE2EETrustLost(_ reason: E2EEV2CallTrustLoss) {
        guard let call = activeCall, !call.isEnding else { return }
        activeCall?.isEnding = true
        reportCallEnded(call.id, reason: .failed)
        let notice: EndNotice?
        switch reason {
        case .verification:
            notice = failureNotice(message: String(localized: "L’appel a été coupé : la vérification du chiffrement a échoué."))
        case .joinProof:
            // Spec §10.4 : un participant sans preuve de jonction valide.
            notice = EndNotice(
                title: String(localized: "Appel chiffré impossible"),
                message: String(localized: "Un participant n’a pas pu prouver l’appareil avec lequel il a rejoint l’appel."),
                handle: call.handle,
                conversationId: call.conversationId,
                hasVideo: call.hasVideo,
                requiresE2EE: call.isOutgoing && call.requiresE2EE == true
            )
        case .reconnected:
            notice = EndNotice(
                title: String(localized: "Appel interrompu"),
                message: String(localized: "La connexion a été rétablie, mais un appel chiffré ne reprend pas après une reconnexion complète. Rappelle pour continuer."),
                handle: call.handle,
                conversationId: call.conversationId,
                hasVideo: call.hasVideo,
                requiresE2EE: call.isOutgoing && call.requiresE2EE == true,
                duration: connectedDuration
            )
        }
        // Le média s'arrête avant tout aller-retour réseau.
        Task {
            await tearDown(notice: notice)
            await notifyBackendCallTerminated(call)
        }
    }

    private func startIncomingReconciliation(callId: String) {
        incomingReconciliationTask?.cancel()
        // Un appel annulé par l'appelant doit cesser de sonner même écran verrouillé :
        // sans cette assertion, iOS suspend l'app et le sondage s'arrête (APL-1).
        ringBackground.begin(name: "call-ring-reconcile")
        incomingReconciliationTask = Task { [weak self] in
            // Une tâche annulée laisse l'assertion à celui qui l'a annulée.
            defer { if !Task.isCancelled { self?.ringBackground.end() } }
            // Le backend expire les sonneries à 45 s. Une vérification toutes les
            // trois secondes suffit à retirer rapidement une réponse autre appareil
            // sans polling agressif.
            for _ in 0..<15 {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard let self,
                      self.activeCall?.callId == callId,
                      self.activeCall?.isAnswered == false else { return }
                await self.reconcilePendingIncomingCall()
            }

            // Même si `/pending` reste bloqué sur `ringing` (ou si son expiration
            // serveur dérive), CallKit ne doit jamais sonner indéfiniment. La
            // fenêtre produit/backend est de 45 s : on clôt localement et on
            // rejoue un reject best-effort, idempotent pour l'utilisateur.
            guard let self,
                  let call = self.activeCall,
                  call.callId == callId,
                  CallLifecyclePolicy.reconciliationMayClose(call) else { return }
            self.activeCall?.isEnding = true
            self.reportCallEnded(call.id, reason: .unanswered)
            await self.tearDown()
            await self.notifyBackendCallTerminated(call)
        }
    }

    private func markRecentlyTerminated(_ callId: String) {
        let now = Date()
        recentlyTerminatedCallIDs = recentlyTerminatedCallIDs.filter { now.timeIntervalSince($0.value) < 90 }
        recentlyTerminatedCallIDs[callId] = now
        // Sur le disque aussi : un appel chiffré terminé ne se rejoint plus (v0.4.6).
        E2EEV2CallNonceLedger.shared.markTerminated(callId: callId, nowMs: Int64(now.timeIntervalSince1970 * 1_000))
    }

    private func wasRecentlyTerminated(_ callId: String) -> Bool {
        guard let date = recentlyTerminatedCallIDs[callId] else { return false }
        if Date().timeIntervalSince(date) < 90 { return true }
        recentlyTerminatedCallIDs[callId] = nil
        return false
    }

    private var lastVoipToken: String?
    /// CALL-VOIP-07 : vrai uniquement quand le dernier POST du token VoIP a
    /// échoué. On ne retente alors qu'au prochain foreground OU au retour réseau,
    /// au lieu de re-POSTer inutilement un token déjà synchronisé.
    private var voipTokenNeedsSync = false
    private let voipTokenSync = VoIPTokenSyncRecord()

    fileprivate func registerVoIPToken(_ token: String) async {
        lastVoipToken = token
        // PushKit livre le jeton dès le lancement, avant toute session : sans jeton
        // d'auth, le POST finirait en 401. `registerVoIPTokenForSession` l'enverra
        // à la connexion.
        guard api.credentials.accessToken() != nil else {
            voipTokenNeedsSync = true
            return
        }
        let fingerprint = LocalAccountScope.sessionSnapshot().map {
            VoIPTokenSyncRecord.fingerprint(token: token, deviceID: deviceID,
                                            environment: api.config.environment.rawValue, session: $0)
        }
        if let fingerprint,
           voipTokenSync.isSynced(fingerprint, receiptHeld: voipReceipts.holdsReceipt(for: token)) {
            voipTokenNeedsSync = false
        } else {
            switch await voipReceipts.register(token: token) {
            case .registered(let receipt):
                voipTokenNeedsSync = false
                if let fingerprint { voipTokenSync.markSynced(fingerprint, receiptIssued: receipt) }
            case .failed, .sessionChanged:
                // CALL-VOIP-04 : ne plus avaler l'échec silencieusement ; on marque le
                // token à resynchroniser et on le garde pour le ré-enregistrer au
                // prochain passage authentifié / foreground / retour réseau.
                voipTokenNeedsSync = true
                logger.error("VoIP token registration did not complete")
            }
        }
        // Appareil v2 : jetons liés à l'appareil, et session liée à lui (E.1).
        await pushRegistrar?.register(voipToken: token)
    }

    /// Ré-enregistre le dernier token VoIP UNIQUEMENT s'il reste à synchroniser
    /// (retour foreground / retour réseau). No-op si déjà à jour.
    func retryVoIPTokenRegistrationIfNeeded() async {
        guard voipTokenNeedsSync, let token = lastVoipToken else { return }
        await registerVoIPToken(token)
    }

    /// CALL-VOIP-04 : ré-associe le token VoIP à la SESSION authentifiée courante,
    /// SANS condition de needsSync. Indispensable car `registerForVoIPPushes` est
    /// gardé (registry déjà créé) → `didUpdate pushCredentials` n'est PAS re-livré
    /// à un 2e login dans le même process (install→1er login, ou changement de
    /// compte). No-op au tout premier login tant que le token n'a pas été livré
    /// (le `didUpdate` initial fera alors le POST).
    func registerVoIPTokenForSession() async {
        guard let token = lastVoipToken else {
            // Sans jeton VoIP encore livré, la session se lie quand même à
            // l'appareil v2 avec le jeton APNs (E.1, v0.4.19).
            await pushRegistrar?.register(voipToken: nil)
            return
        }
        await registerVoIPToken(token)
    }

    /// CALL-VOIP-05 : révoque le token VoIP côté serveur au logout (best-effort)
    /// pour qu'un autre compte sur cet appareil ne reçoive pas les pushes VoIP de
    /// l'ancien utilisateur. On GARDE `lastVoipToken` en mémoire (c'est le token de
    /// l'APPAREIL, pas du compte) : il sera ré-associé au prochain login via
    /// `registerVoIPTokenForSession`, sans attendre un nouveau `didUpdate`.
    /// `serverReachable` faux (appareil hors ligne) : le reçu part tout de suite en attente.
    func unregisterVoIPToken(serverReachable: Bool = true) async {
        // Révoqué ou non, le prochain compte connecté devra le renvoyer.
        voipTokenSync.clear()
        await voipReceipts.unregister(
            token: lastVoipToken, serverReachable: serverReachable, deadline: PushNotificationService.signOutDeadline
        )
    }

    /// Rejoue les retraits de jeton restés en attente : au lancement, au retour au premier plan et au
    /// retour du réseau, même sans compte connecté.
    func retryPendingVoIPRevocations() async {
        await voipReceipts.retryPendingRevocations()
    }

    private static func makeVoIPReceipts(api: APIClient, deviceID: String) -> VoIPTokenReceipts {
        let environment = api.config.environment.rawValue
        let transport = VoIPTokenReceipts.Transport(
            register: { token in
                try await api.requestJSON(
                    "/api/user/voip-token",
                    body: [
                        "voipToken": token,
                        "platform": "ios",
                        "deviceId": deviceID,
                        "environment": environment,
                    ]
                )
            },
            revokeWithSession: { token in
                let _: SuccessResponse = try await api.requestJSON(
                    "/api/user/voip-token",
                    method: .delete,
                    body: [
                        "voipToken": token,
                        "platform": "ios",
                        "deviceId": deviceID,
                        "environment": environment,
                    ],
                    responseDeadline: PushNotificationService.signOutDeadline
                )
            },
            revokeWithReceipt: { token, secret, deadline in
                do {
                    let _: SuccessResponse = try await api.requestJSON(
                        "/api/user/voip-token",
                        method: .delete,
                        body: ["voipToken": token, "revocationSecret": secret],
                        authenticated: false,
                        responseDeadline: deadline
                    )
                    return .done
                } catch APIError.http(let status, _, _, _, _) where status == 401 {
                    return .rejected
                } catch {
                    return .retryLater
                }
            }
        )
        return VoIPTokenReceipts(
            identity: InstallationIdentity(),
            transport: transport,
            deviceID: deviceID,
            environment: environment,
            session: { LocalAccountScope.sessionSnapshot() }
        )
    }

    nonisolated fileprivate static func string(_ info: [AnyHashable: Any], _ keys: String...) -> String? {
        for key in keys {
            if let value = info[key] as? String, !value.isEmpty { return value }
        }
        return nil
    }
}

// MARK: - CXProviderDelegate
/// Confines a non-Sendable system object (a CXAction or a PushKit completion
/// handler) so it can be ferried into a MainActor task. Safe because CallKit and
/// PushKit deliver on the main queue and we only ever touch the value on the
/// MainActor.
private struct UnsafeMainActorBox<T>: @unchecked Sendable {
    let value: T
}

// CallKit/PushKit deliver these callbacks on the main queue; we hop onto the
// MainActor — boxing the non-Sendable action/completion — to touch our state.
extension CallManager: CXProviderDelegate {
    nonisolated func providerDidReset(_ provider: CXProvider) {
        Task { @MainActor in
            // CALL-RTC-06 : le système a réinitialisé le provider (crash CallKit,
            // changement d'état système) → on nettoie, puis la fin part au serveur
            // (file de reprise comprise) pour ne pas laisser de session fantôme.
            await self.tearDownThenNotifyBackend(self.activeCall)
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        let box = UnsafeMainActorBox(value: action)
        Task { @MainActor in
            let action = box.value
            guard let call = self.activeCall, call.id == action.callUUID, let conversationId = call.conversationId else {
                action.fail(); return
            }
            // Le nom, pas l'identifiant de conversation, dans l'appel et dans Récents.
            let named = CXCallUpdate()
            named.remoteHandle = action.handle
            named.localizedCallerName = call.handle
            named.hasVideo = call.hasVideo
            self.provider.reportCall(with: action.callUUID, updated: named)
            var fulfilled = false
            do {
                let session = try await self.initiate(call, conversationId: conversationId)
                // Raccroché pendant la création : l'autre ne doit pas sonner, et la
                // salle n'est pas rejointe (APL-5).
                guard CallLifecyclePolicy.outgoingCallIsStillWanted(self.activeCall, uuid: action.callUUID) else {
                    action.fail()
                    if session.isBusy {
                        self.markRecentlyTerminated(session.id)
                    } else {
                        await self.notifyBackendCallTerminated(callId: session.id, action: .leave)
                    }
                    return
                }
                // Occupé : rien à rejoindre ni à terminer, le serveur referme l'appel
                // de lui-même. L'identifiant reste connu pour ignorer tout écho tardif.
                if session.isBusy {
                    self.markRecentlyTerminated(session.id)
                    let notice = self.busyNotice(for: call)
                    action.fulfill()
                    // CallKit n'a pas de motif « occupé » : un appel sortant que personne
                    // n'a pris, comme « Pas de réponse ».
                    self.reportCallEnded(action.callUUID, reason: .unanswered)
                    await self.tearDown(notice: notice)
                    return
                }
                self.activeCall?.callId = session.id
                self.activeCall?.requiresE2EE = session.e2eeRequired
                self.activeCall?.e2eeDescriptor = session.e2eeV2
                self.provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: nil)
                // Avant la connexion, comme pour une réponse : le micro en dépend.
                self.liveKit.prepareCallKitAudioSession()
                action.fulfill()
                fulfilled = true
                try await self.connectLiveKit(for: session, video: call.hasVideo)
                self.provider.reportOutgoingCall(with: action.callUUID, connectedAt: nil)
            } catch {
                self.logger.error("initiate failed: \(error.localizedDescription, privacy: .public)")
                // Déjà raccroché, ou remplacé par un autre appel : rien à fermer ici.
                guard CallLifecyclePolicy.outgoingCallIsStillWanted(self.activeCall, uuid: action.callUUID) else {
                    if !fulfilled { action.fail() }
                    return
                }
                let notice = self.failureNotice(for: error)
                let ended = self.activeCall
                if fulfilled { self.reportCallEnded(action.callUUID, reason: .failed) } else { action.fail() }
                await self.tearDownThenNotifyBackend(ended, notice: notice)
            }
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        let box = UnsafeMainActorBox(value: action)
        Task { @MainActor in
            let action = box.value
            guard let call = self.activeCall, let callId = call.callId else { action.fail(); return }
            var fulfilled = false
            do {
                var reconciled = try await self.whileAnswering(call.id) { try await self.reconcileE2EEForAnswer(call) }
                let session: CallSession
                do {
                    let current = reconciled
                    session = try await self.whileAnswering(call.id) { try await self.answerOnce(current, callId: callId) }
                } catch where Self.waitsForUnlock(error) {
                    // Décroché : CallKit le montre, et l'appel attend le
                    // déverrouillage plutôt que d'échouer (§2.6, v0.4.13).
                    self.liveKit.prepareCallKitAudioSession()
                    action.fulfill()
                    fulfilled = true
                    try await self.waitForUnlockToAnswer(reconciled)
                    // Relu après l'attente : un appel terminé ou décroché ailleurs
                    // entre-temps n'est jamais rejoint.
                    let waiting = reconciled
                    reconciled = try await self.whileAnswering(call.id) { try await self.reconcileE2EEForAnswer(waiting) }
                    let current = reconciled
                    session = try await self.whileAnswering(call.id) { try await self.answerOnce(current, callId: callId) }
                }
                guard self.isStillAnswering(callId) else {
                    // Raccroché pendant la réponse : le serveur l'a peut-être déjà
                    // rejoint, on le quitte (sans effet s'il ne l'est pas).
                    await self.notifyBackendCallTerminated(callId: callId, action: .leave)
                    if !fulfilled { action.fail() }
                    return
                }
                // L'autorisation serveur a déjà fait passer le participant à
                // `joined`; tout échec média ultérieur doit donc utiliser leave/end,
                // jamais reject (qui n'accepte que RINGING).
                self.activeCall?.isAnswered = true
                // Avant la connexion : CallKit n'ouvre le micro qu'une fois l'action accomplie, et un appel chiffré
                // n'est connecté qu'une fois ce micro chiffré. Dans l'autre ordre, chacun attendait l'autre et
                // l'appel échouait au bout de 10 secondes (premier appel réel, 28/12).
                if !fulfilled {
                    self.liveKit.prepareCallKitAudioSession()
                    action.fulfill()
                    fulfilled = true
                }
                do {
                    try await self.connectLiveKit(for: session, video: call.hasVideo)
                } catch where Self.waitsForUnlock(error) {
                    // La clé de l'époque n'est lue qu'ici : verrouillé, l'appel attend le déverrouillage (§2.6).
                    try await self.waitForUnlockToAnswer(reconciled)
                    try await self.connectLiveKit(for: session, video: call.hasVideo)
                }
                self.showCallScreen = true
            } catch {
                // Raccroché ou terminé ailleurs pendant la réponse : la fin s'en
                // occupe, sans écran d'échec.
                guard self.isStillAnswering(callId) else {
                    if !fulfilled { action.fail() }
                    return
                }
                self.logger.error("answer failed: \(error.localizedDescription, privacy: .public)")
                // CALL-RTC-02 : l'appel a déjà été rapporté à CallKit (entrant) ;
                // action.fail() ne le retire pas → on le clôt explicitement pour ne
                // pas laisser une entrée d'appel fantôme côté système.
                if let id = self.activeCall?.id { self.reportCallEnded(id, reason: .failed) }
                let notice = self.failureNotice(for: error)
                let ended = self.activeCall
                if !fulfilled { action.fail() }
                await self.tearDownThenNotifyBackend(ended, notice: notice)
            }
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        let box = UnsafeMainActorBox(value: action)
        Task { @MainActor in
            let action = box.value
            // Avant toute attente : une réponse en cours ne reprend plus cet appel.
            self.activeCall?.isEnding = true
            let call = self.activeCall
            await self.liveKit.disconnect()
            self.activeCall = nil
            self.endNotice = nil
            self.showCallScreen = false
            action.fulfill()
            // CALL-BUG-02 / CALL-RTC-06 : reject (entrant jamais décroché) vs end
            // (sortant ou décroché), factorisé dans notifyBackendCallTerminated.
            // Après la fermeture : hors réseau, la requête patiente, pas l'écran (APL-2).
            if let call { await self.notifyBackendCallTerminated(call) }
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        let box = UnsafeMainActorBox(value: action)
        Task { @MainActor in
            self.liveKit.setMuted(box.value.isMuted)
            box.value.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        Task { @MainActor in self.liveKit.audioSessionDidActivate(audioSession) }
    }

    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        Task { @MainActor in self.liveKit.audioSessionDidDeactivate(audioSession) }
    }
}

// MARK: - PKPushRegistryDelegate
extension CallManager: PKPushRegistryDelegate {
    nonisolated func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
        guard type == .voIP else { return }
        let token = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in await self.registerVoIPToken(token) }
    }

    nonisolated func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
        guard type == .voIP else { return }
        Task { @MainActor in
            // CALL-VOIP-06 : iOS a invalidé le token VoIP — on l'oublie pour ne pas
            // retenter d'enregistrer un token mort ; le prochain didUpdate en
            // fournira un neuf.
            self.lastVoipToken = nil
            self.voipTokenNeedsSync = false
            self.voipTokenSync.clear()
        }
    }

    nonisolated func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType, completion: @escaping () -> Void) {
        // Extract everything off the non-Sendable payload before crossing actors.
        let dict = payload.dictionaryPayload
        let callId = CallManager.string(dict, "callId", "call_id", "id")
        let conversationId = CallManager.string(dict, "conversationId", "conversation_id")
        let payloadName = CallManager.string(dict, "caller", "callerName", "handle", "title")
        let hasVideo = CallManager.string(dict, "mode", "type")?.lowercased() == "video"
        let e2eeExpectation = IncomingCallE2EEContract.parse(dict)
        let declaredOwnerScope = CallManager.string(dict, "recipientOwnerScope")
        // `callId` est l'identité canonique. Elle prime sur un UUID de push pour
        // qu'une relivraison APNs (ou un producteur qui régénère son UUID) ne
        // crée jamais une seconde entrée CallKit pour le même appel.
        let uuid = callId.map(CallLifecyclePolicy.callKitUUID(callId:))
            ?? CallManager.string(dict, "uuid", "callUuid").flatMap(UUID.init(uuidString:))
            ?? UUID()
        // CallKit exige de rapporter l'appel entrant DANS LE MÊME run loop, avant que
        // `completion` ne s'exécute — sinon iOS termine l'app et finit par cesser de
        // livrer les pushes VoIP. Le registre est créé avec `queue: .main` (l.132) et
        // ce delegate est `nonisolated` : on est donc déjà sur le MainActor, on rapporte
        // SYNCHRONEMENT via `assumeIsolated` au lieu d'un `Task` différé (ROB-06).
        let completionBox = UnsafeMainActorBox(value: completion)
        MainActor.assumeIsolated {
            // Aucune session, ou un autre compte que le destinataire : rapporté puis
            // refermé aussitôt, sans le nom de l'appelant (APL-12, SEC-3).
            guard IncomingCallRecipient.shouldRing(
                declaredOwnerScope: declaredOwnerScope,
                currentOwnerScopeId: PushOwnerScope.current,
                sessionIsReadable: UIApplication.shared.isProtectedDataAvailable
            ) else {
                self.reportInvalidIncomingPush(
                    uuid: uuid,
                    handle: CallDiscretionPolicy.fallbackName,
                    hasVideo: hasVideo,
                    reason: .declinedElsewhere,
                    completion: completionBox.value
                )
                return
            }
            // Nom retrouvé sur l'appareil, lu de façon synchrone (§10.5).
            let handle = CallDiscretionPolicy.displayName(
                payloadName: payloadName,
                requiresE2EE: e2eeExpectation.requiresE2EE,
                conversation: self.knownConversation(conversationId)
            )
            guard let callId else {
                self.reportInvalidIncomingPush(uuid: uuid, handle: handle, hasVideo: hasVideo, completion: completionBox.value)
                return
            }
            if e2eeExpectation == .invalid {
                self.reportInvalidIncomingPush(
                    uuid: uuid,
                    handle: handle,
                    hasVideo: hasVideo,
                    completion: completionBox.value
                )
                return
            }
            let requirement: Bool?
            let descriptor: E2EEV2SignedCallDescriptor?
            switch e2eeExpectation {
            case .unresolved:
                requirement = nil
                descriptor = nil
            case .legacy:
                requirement = false
                descriptor = nil
            case .required(let value):
                requirement = true
                descriptor = value
            case .invalid:
                return
            }
            self.reportIncomingCall(
                uuid: uuid,
                callId: callId,
                conversationId: conversationId,
                handle: handle,
                hasVideo: hasVideo,
                requiresE2EE: requirement,
                e2eeDescriptor: descriptor,
                completion: completionBox.value
            )
        }
    }
}
