import CryptoKit
import Foundation

/// Erreur lisible d'une action v2 depuis un écran.
struct E2EEV2MessagingError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Recette strictement locale de la messagerie v2, comme celle des appels :
/// Debug, argument explicite, environnement hors production, API en boucle
/// locale. Elle ne change pas les verrous globaux ; en Release, la branche
/// fermée est la seule compilée.
enum E2EEV2MessagingQAGate {
    static func allows(config: AppConfig = .current, qaArgumentEnabled: Bool = AppEnvironment.runsE2EEV2MessagingQA) -> Bool {
        #if DEBUG
        guard qaArgumentEnabled, config.environment != .production,
              let components = URLComponents(url: config.apiBaseURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host?.lowercased(), ["localhost", "127.0.0.1", "::1"].contains(host),
              components.port != nil, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/" else { return false }
        return true
        #else
        return false
        #endif
    }
}

/// Messagerie v2 de la session courante (§3, §4, E.2, E.3) : assemble la
/// façade, le créateur, l'annuaire des appareils certifiés en cache et
/// l'écriture du miroir de notification, et les rebâtit quand le compte ou la
/// session change. Lit les verrous : rien ne s'écrit ni ne se lit en v2 tant
/// qu'ils sont fermés, sauf en essai local explicite.
///
/// Les appareils demandés sont ceux des membres et de tous les auteurs de la
/// chaîne d'appartenance gardée (§3.5) : un ancien membre a pu signer un
/// changement que la synchronisation revérifie. Sur `E2EE_DEVICE_LIST_STALE`,
/// les comptes nommés sont relus, puis l'opération recommence une seule fois.
final class E2EEV2MessagingRuntime: @unchecked Sendable {
    struct Parts {
        let session: LocalAccountSession
        let messaging: E2EEV2ConversationMessagingV2
        let creator: E2EEV2ConversationCreator
        let directory: E2EEV2DeviceDirectoryCache
        let stateStore: E2EEV2ConversationStateStore
        let messageStore: E2EEV2MessageStoreV2
        let reporter: E2EEV2ReportSenderV2
    }

    private let api: APIClient
    private let identityStore: E2EEV2DeviceIdentityStore
    private let keyStore: E2EEV2EpochKeyStore
    private let stateStore: E2EEV2ConversationStateStore
    private let pins: E2EEV2TrustPinStore
    private let messageStoreFactory: () throws -> (E2EEV2MessageStoreV2, E2EEV2MessageLedgerStore)
    private let notificationContext: () -> E2EEV2NotificationContextStore?
    private let directoryFactory: (LocalAccountSession) -> E2EEV2DeviceDirectoryCache?
    /// Essai local (harnais QA) : les verrous fermés ne bloquent pas.
    private let ignoresGates: Bool
    private let lock = NSLock()
    private var parts: Parts?

    init(
        api: APIClient,
        identityStore: E2EEV2DeviceIdentityStore = E2EEV2DeviceIdentityStore(),
        keyStore: E2EEV2EpochKeyStore = E2EEV2EpochKeyStore(),
        stateStore: E2EEV2ConversationStateStore = E2EEV2ConversationStateStore(),
        accountIdentityStore: E2EEV2AccountIdentityStore = E2EEV2AccountIdentityStore(),
        pins: E2EEV2TrustPinStore = E2EEV2TrustPinStore(),
        messageStores: @escaping () throws -> (E2EEV2MessageStoreV2, E2EEV2MessageLedgerStore) = {
            (E2EEV2MessageStoreV2(), try E2EEV2MessageLedgerStore())
        },
        notificationContext: @escaping () -> E2EEV2NotificationContextStore? = { E2EEV2NotificationContextStore.configured() },
        directory: ((LocalAccountSession) -> E2EEV2DeviceDirectoryCache?)? = nil,
        ignoresGates: Bool = false
    ) {
        directoryFactory = directory ?? { [api, identityStore, accountIdentityStore, pins] session in
            E2EEV2DeviceDirectoryCache.live(
                session: session, api: api, identityStore: identityStore,
                accountIdentityStore: accountIdentityStore, pins: pins
            )
        }
        self.api = api
        self.identityStore = identityStore
        self.keyStore = keyStore
        self.stateStore = stateStore
        self.pins = pins
        messageStoreFactory = messageStores
        self.notificationContext = notificationContext
        self.ignoresGates = ignoresGates
    }

    var writesEnabled: Bool { ignoresGates || E2EEV2ServerGate.autoActive }
    var readsEnabled: Bool { ignoresGates || E2EEV2ServerGate.autoActive }

    /// Cet appareil n'a pas encore d'identité d'appareil. Depuis la bascule
    /// (E2EE-AUTO §7.2), l'appareil inscrit au journal suffit : ni clé de
    /// compte ni certificat. Vrai seulement quand on le sait : un trousseau
    /// verrouillé ou illisible n'en dit rien.
    func lacksV2Readiness(_ session: LocalAccountSession) -> Bool {
        do {
            return try identityStore.load(ownerNamespace: session.ownerNamespace) == nil
        } catch {
            return false
        }
    }

    /// « Effacer de cet iPhone » (cmw9quitter0leave0a2deux1, choix d'Alexandre du
    /// 09/11 : sur demande, avec confirmation) : messages déchiffrés, clés
    /// d'époque et entrée du miroir des notifications d'UNE conversation. Sans
    /// les clés, rien de ce que garde le serveur ne se relit ici. `false` si
    /// l'effacement n'a pas abouti.
    func eraseLocalCopy(conversationId: String) -> Bool {
        guard let parts = current() else { return false }
        do {
            try parts.messaging.eraseStoredMessages(
                conversationId: conversationId, expectedOwnerScopeId: parts.session.ownerScopeId
            )
            try keyStore.remove(conversationId: conversationId, ownerNamespace: parts.session.ownerNamespace)
            return true
        } catch {
            return false
        }
    }

    /// Départ prouvé par la chaîne signée gardée (cf. `storedChainProvesDeparture`).
    func storedChainProvesDeparture(conversationId: String, isGroup: Bool) -> Bool {
        guard let parts = current() else { return false }
        return parts.messaging.storedChainProvesDeparture(
            conversationId: conversationId, isGroup: isGroup, expectedOwnerScopeId: parts.session.ownerScopeId
        )
    }

    /// Les briques de la session courante, rebâties si elle a changé.
    func current() -> Parts? {
        guard let session = LocalAccountScope.sessionSnapshot(), session.isCurrent else { return nil }
        return lock.withLock { () -> Parts? in
            if let parts, parts.session == session { return parts }
            guard let directory = directoryFactory(session), let stores = try? messageStoreFactory() else { return nil }
            let mirror = notificationContext().map {
                E2EEV2NotificationMirrorWriter(keyStore: keyStore, stateStore: stateStore, ledgerStore: stores.1, contextStore: $0)
            }
            let built = Parts(
                session: session,
                messaging: E2EEV2ConversationMessagingV2(
                    api: api, identityStore: identityStore, keyStore: keyStore, stateStore: stateStore,
                    ledgerStore: stores.1, messageStore: stores.0, notificationMirror: mirror, expectedSession: session,
                    legacySigners: { [directory] in await directory.legacySigners(for: $0) }
                ),
                creator: E2EEV2ConversationCreator(
                    api: api, identityStore: identityStore, keyStore: keyStore, stateStore: stateStore, expectedSession: session
                ),
                directory: directory,
                stateStore: stateStore,
                messageStore: stores.0,
                reporter: E2EEV2ReportSenderV2(api: api, identityStore: identityStore, expectedSession: session)
            )
            parts = built
            return built
        }
    }

    /// Client des blobs chiffrés de la session courante (E2EE-AUTO §7.4).
    func blobClient() -> (client: E2EEAutoBlobClient, ownerScopeId: String)? {
        guard readsEnabled, let parts = current() else { return nil }
        let transport = E2EEV2APITransport(api: api, identityStore: identityStore).bound(to: parts.session)
        let work = E2EEAutoMediaCache.workDirectory(ownerScopeId: parts.session.ownerScopeId)
        return (
            E2EEAutoBlobClient(requests: E2EEAutoBlobClient.live(transport: transport, ownerScopeId: parts.session.ownerScopeId), workDirectory: work),
            parts.session.ownerScopeId
        )
    }

    /// Comptes à relire : après une approbation, une révocation, un numéro de
    /// sécurité accepté ; tous si `nil`.
    func invalidateDevices(_ userIds: [String]? = nil) async {
        await current()?.directory.invalidate(userIds)
    }

    /// Membres et auteurs de la chaîne gardée, plus les comptes donnés.
    func accounts(conversationId: String, participantIds: [String], parts: Parts) -> [String] {
        var accounts = Set(participantIds)
        accounts.insert(String(parts.session.ownerScopeId.dropFirst("user:".count)))
        let chain = (try? parts.stateStore.membershipChain(conversationId: conversationId, ownerNamespace: parts.session.ownerNamespace)) ?? []
        for change in chain {
            guard let fields = E2EEV2Canonical.split(change.canonical, tag: E2EEV2MembershipChange.tag, version: "1", fieldCount: 10)
            else { continue }
            for field in [fields[5], fields[6]] where E2EEV2Canonical.isOpaque(field) { accounts.insert(field) }
        }
        return accounts.sorted()
    }

    /// L'opération avec les appareils des comptes, relus une fois si le serveur
    /// répond `E2EE_DEVICE_LIST_STALE`.
    func withDevices<Result>(
        conversationId: String,
        participantIds: [String],
        parts: Parts,
        staleUserIds: (Result) -> [String]?,
        _ operation: (E2EEV2CertifiedDeviceSet) async -> Result
    ) async throws -> Result {
        let accounts = accounts(conversationId: conversationId, participantIds: participantIds, parts: parts)
        let first = await operation(try await parts.directory.devices(for: accounts))
        guard let stale = staleUserIds(first) else { return first }
        await parts.directory.invalidate(stale.isEmpty ? accounts : stale)
        // Relus après l'opération : une synchronisation a pu ajouter des membres
        // ou des auteurs à la chaîne gardée.
        let again = Set(self.accounts(conversationId: conversationId, participantIds: participantIds, parts: parts))
            .union(stale)
        var reread = try await parts.directory.devices(for: again.sorted())
        // La relecture d'un journal en retard est faite : le manifeste qui
        // échoue encore alerte (E2EE-AUTO §7.1, une relecture et une seule).
        reread.logRereadUserIds = Set(stale.isEmpty ? accounts : stale)
        return await operation(reread)
    }

    static func stale(_ failure: E2EEV2TransportFailure) -> [String]? {
        // La bascule a eu lieu sans que version-policy l'ait encore dit
        // (E2EE-AUTO §7.2) : l'interrupteur est retenu allumé, et l'opération
        // refaite une fois, sur des journaux relus, avec `memberLogSeqs`. Le code
        // seul compte : `400` sur un champ d'époque, `409` sur une écriture sous
        // une époque non marquée, qui tourne alors avant le nouvel envoi.
        if failure.code == "E2EE_AUTO_REQUIRED", !E2EEV2ServerGate.autoActive {
            E2EEV2ServerGate.recordAutoActive()
            return []
        }
        return failure.code == "E2EE_DEVICE_LIST_STALE" ? failure.staleUserIds : nil
    }

    // MARK: Opérations

    func refresh(conversationId: String, isGroup: Bool, participantIds: [String]) async -> E2EEV2RefreshResultV2 {
        guard readsEnabled else { return .failure(Self.closed) }
        guard let parts = current() else { return .failure(Self.noSession) }
        do {
            return try await withDevices(conversationId: conversationId, participantIds: participantIds, parts: parts, staleUserIds: {
                if case .failure(let failure) = $0 { return Self.stale(failure) }
                return nil
            }) { devices in
                await parts.messaging.refresh(
                    conversationId: conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: parts.session.ownerScopeId
                )
            }
        } catch {
            return .failure(Self.directoryFailure(error))
        }
    }

    /// `retained` : l'appelant garde ce message (file durable, import) et le renverra sous le même
    /// identifiant. Sinon, un échec est définitif : l'enveloppe ne part jamais plus tard (E2EE-AUTO §7.9).
    func send(
        _ draft: E2EEV2MessageSenderV2.Draft,
        clientRequestId: String,
        conversationId: String,
        isGroup: Bool,
        participantIds: [String],
        retained: Bool = false
    ) async -> E2EEV2MessageSendResultV2 {
        guard writesEnabled else { return .failure(Self.closed) }
        guard let parts = current() else { return .failure(Self.noSession) }
        // Échec annoncé que personne ne renverra, relecture des appareils interrompue comprise.
        func giveUp() {
            if !retained { parts.messaging.abandon(clientRequestId: clientRequestId, conversationId: conversationId) }
        }
        do {
            let result = try await withDevices(conversationId: conversationId, participantIds: participantIds, parts: parts, staleUserIds: { (sent: E2EEV2MessageSendResultV2) in
                if case .failure(let failure) = sent { return Self.stale(failure) }
                return nil
            }) { devices in
                let result = await parts.messaging.send(
                    draft, clientRequestId: clientRequestId, conversationId: conversationId, isGroup: isGroup,
                    devices: devices, expectedOwnerScopeId: parts.session.ownerScopeId, retained: retained
                )
                // Envoi chiffré réussi depuis cet appareil : un moment de la carte « Protège ton
                // compte » (contrat 2FA r3.4, §6). Ni l'import d'historique ni les programmés ne
                // passent par ici.
                if case .sent = result { SecurityPromptCoordinator.arm(ownerScopeId: parts.session.ownerScopeId) }
                return result
            }
            if E2EEV2PendingSendDisposition(result) != .delivered { giveUp() }
            return result
        } catch {
            giveUp()
            return .failure(Self.directoryFailure(error))
        }
    }

    /// Un message gardé que son auteur supprime, ou qui revient dans son brouillon : son enveloppe
    /// signée ne doit plus partir.
    func abandon(clientRequestId: String, conversationId: String) {
        current()?.messaging.abandon(clientRequestId: clientRequestId, conversationId: conversationId)
    }

    /// Un message gardé qui échoue sans cesse laisse-t-il passer les suivants de sa conversation ?
    func letsNextPass(clientRequestId: String, conversationId: String) -> Bool {
        current()?.messaging.letsNextPass(clientRequestId: clientRequestId, conversationId: conversationId) ?? false
    }

    /// Fin d'un import d'historique : les compteurs qu'il a perdus se déclarent une fois (E2EE-AUTO §7.9).
    func declareAfterImport(conversationId: String, isGroup: Bool, participantIds: [String]) async {
        guard writesEnabled, E2EEV2ServerGate.counterNoticeActive, let parts = current() else { return }
        _ = try? await withDevices(conversationId: conversationId, participantIds: participantIds, parts: parts, staleUserIds: { (declared: E2EEV2MessageSendResultV2?) in
            if case .failure(let failure)? = declared { return Self.stale(failure) }
            return nil
        }) { devices in
            await parts.messaging.declareAfterImport(
                conversationId: conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: parts.session.ownerScopeId
            )
        }
    }

    // MARK: Programmés chiffrés (E2EE-AUTO §7.8 F)

    /// Programme `draft` ; avec `existing`, le rechiffre sous l'époque courante
    /// (même `clientRequestId`, `sendAt` facultatif).
    func schedule(
        _ draft: E2EEV2MessageSenderV2.Draft,
        sendAt: Date?,
        existing: E2EEAutoScheduledMessage? = nil,
        conversationId: String,
        isGroup: Bool,
        participantIds: [String]
    ) async -> E2EEV2ScheduleResultV2 {
        guard writesEnabled else { return .failure(Self.closed) }
        guard let parts = current() else { return .failure(Self.noSession) }
        let clientRequestId = existing?.clientRequestId ?? UUID().uuidString
        do {
            return try await withDevices(conversationId: conversationId, participantIds: participantIds, parts: parts, staleUserIds: {
                if case .failure(let failure) = $0 { return Self.stale(failure) }
                return nil
            }) { devices in
                await parts.messaging.schedule(
                    draft, clientRequestId: clientRequestId, sendAt: sendAt, currentSendAt: existing?.sendAt,
                    scheduledId: existing?.scheduledId,
                    conversationId: conversationId, isGroup: isGroup, devices: devices,
                    expectedOwnerScopeId: parts.session.ownerScopeId
                )
            }
        } catch {
            return .failure(Self.directoryFailure(error))
        }
    }

    /// La charge d'un programmé de son compte, lue sous l'époque de son enveloppe.
    func openScheduled(_ scheduled: E2EEAutoScheduledMessage, conversationId: String) async -> E2EEV2ContentPayloadV2? {
        guard readsEnabled, let parts = current() else { return nil }
        let ownUserId = String(parts.session.ownerScopeId.dropFirst("user:".count))
        guard let devices = try? await parts.directory.devices(for: [ownUserId]) else { return nil }
        return parts.messaging.openScheduled(
            scheduled, conversationId: conversationId, devices: devices, expectedOwnerScopeId: parts.session.ownerScopeId
        )
    }

    /// Rechiffre un programmé de son compte (point 3), avec un nouveau texte ou
    /// une nouvelle heure s'ils sont donnés. nil : il ne s'ouvre pas ici.
    func reschedule(
        _ scheduled: E2EEAutoScheduledMessage,
        sendAt: Date?,
        text: String? = nil,
        conversationId: String,
        isGroup: Bool,
        participantIds: [String]
    ) async -> E2EEV2ScheduleResultV2? {
        guard let payload = await openScheduled(scheduled, conversationId: conversationId) else { return nil }
        var body = payload.body
        if let text, case .text = body { body = .text(text) }
        return await schedule(
            .init(body: body, replyToRef: payload.replyToRef, mentions: payload.mentions,
                  ttlSeconds: scheduled.signed.envelope.ttlSeconds),
            sendAt: sendAt, existing: scheduled, conversationId: conversationId, isGroup: isGroup,
            participantIds: participantIds
        )
    }

    func change(
        _ change: E2EEV2MembershipWriterV2.Change,
        conversationId: String,
        isGroup: Bool,
        participantIds: [String]
    ) async -> E2EEV2MembershipWriteResultV2 {
        guard writesEnabled else { return .failure(Self.closed) }
        guard let parts = current() else { return .failure(Self.noSession) }
        var accounts = participantIds
        if case .add(let userId) = change { accounts.append(userId) }
        do {
            return try await withDevices(conversationId: conversationId, participantIds: accounts, parts: parts, staleUserIds: {
                if case .failure(let failure) = $0 { return Self.stale(failure) }
                return nil
            }) { devices in
                await parts.messaging.change(
                    change, conversationId: conversationId, isGroup: isGroup, devices: devices,
                    expectedOwnerScopeId: parts.session.ownerScopeId
                )
            }
        } catch {
            return .failure(Self.directoryFailure(error))
        }
    }

    func create(participantIds: [String], isGroup: Bool, title: String?, excludesWeb: Bool) async -> E2EEV2ConversationCreationResult {
        guard writesEnabled else { return .failure(Self.closed) }
        guard let parts = current() else { return .failure(Self.noSession) }
        do {
            return try await withDevices(conversationId: "", participantIds: participantIds, parts: parts, staleUserIds: {
                if case .failure(let failure) = $0 { return Self.stale(failure) }
                return nil
            }) { devices in
                await parts.creator.create(
                    participantIds: participantIds, isGroup: isGroup, title: title, excludesWeb: excludesWeb,
                    devices: devices, expectedOwnerScopeId: parts.session.ownerScopeId
                )
            }
        } catch {
            return .failure(Self.directoryFailure(error))
        }
    }

    /// Rotation demandée par la file durable (§3.3 : appareil ajouté ou
    /// révoqué, exigence publiée par le serveur). Rien à faire pour une
    /// conversation qui n'est pas v2 ici ; sinon la décision de l'appareil,
    /// avec les appareils certifiés des membres de la chaîne gardée.
    /// `required` : le serveur garde une exigence de rotation ouverte (§6), qui
    /// suffit à tourner même quand destinataires, âge et volume n'ont pas changé.
    func rotate(conversationId: String, required: Bool = false) async -> E2EEV2EpochRotationResult {
        guard writesEnabled else { return .failure(Self.closed) }
        guard let parts = current() else { return .failure(Self.noSession) }
        let stored: (isGroup: Bool, members: [String])
        switch parts.messaging.storedMembership(conversationId: conversationId) {
        case .notV2 where E2EEV2ServerGate.autoActive:
            // Appareil neuf (E2EE-AUTO §7) : une conversation v2 jamais relue
            // ici se relit d'abord, avec les membres servis ; sa chaîne vérifiée
            // fait foi ensuite. La route de détail ne sert pas `e2eeV2` (la
            // liste seule le sert) : `e2eeProtocolVersion` 2 suffit.
            guard let conversation = await conversationDetail(conversationId),
                  conversation.e2eeV2 != nil || conversation.e2eeProtocolVersion == 2
            else { return .noAction }
            stored = (conversation.isGroup, conversation.migrationMemberIds)
        case .notV2: return .noAction
        case .unreadable: return .failure(.init(kind: .retryable, message: "e2ee-v2-conversation-state-unreadable"))
        case .v2(let isGroup, let members, _): stored = (isGroup, members)
        }
        // Une rotation demandée suit souvent un appareil ajouté ou révoqué chez
        // un membre : ses appareils sont relus, jamais pris dans le cache.
        await parts.directory.invalidate(accounts(conversationId: conversationId, participantIds: stored.members, parts: parts))
        let result: E2EEV2EpochRotationV2Result
        do {
            result = try await withDevices(conversationId: conversationId, participantIds: stored.members, parts: parts, staleUserIds: {
                if case .failure(let failure) = $0 { return Self.stale(failure) }
                return nil
            }) { devices in
                // Créateur de l'époque courante, non marquée, absent du journal :
                // ses certificats v2 (E2EE-AUTO §12, avant l'étape 5).
                var devices = devices
                let logged = stored.members.filter { devices.logAccounts[$0] != nil }.sorted()
                if !logged.isEmpty, let legacy = await parts.directory.legacySigners(for: logged) {
                    for user in logged { devices.legacyDevicesByUser[user] = legacy.devicesByUser[user] ?? [] }
                }
                return await parts.messaging.rotate(
                    conversationId: conversationId, isGroup: stored.isGroup, devices: devices,
                    expectedOwnerScopeId: parts.session.ownerScopeId, force: required
                )
            }
        } catch {
            return .failure(Self.directoryFailure(error))
        }
        switch result {
        case .upToDate: return .noAction
        case .rotated: return .rotated(followUpRequired: false)
        // Encore une époque adoptée au dernier tour : la décision reste à refaire.
        case .adopted: return .rotated(followUpRequired: true)
        case .needsMembershipSync: return .failure(.init(kind: .retryable, message: "e2ee-v2-membership-sync-pending"))
        // Un numéro de sécurité à accepter : jamais d'époque qui exclut en silence (§2.4).
        case .membersNotTrusted: return .failure(.init(kind: .localState, message: "e2ee-v2-members-not-trusted"))
        case .failure(let failure): return .failure(failure)
        }
    }

    /// Partage en direct refusé sur son époque (E2EE-AUTO §7.6) : une époque
    /// périmée se relit, une époque non marquée tourne après la bascule. Vrai
    /// quand la position courante peut repartir une fois, rechiffrée.
    func refreshLiveShareEpoch(conversationId: String, after failure: E2EEV2TransportFailure) async -> Bool {
        switch failure.code {
        case "E2EE_EPOCH_STALE":
            return await callMembers(conversationId: conversationId, synchronizing: true) != nil
        case "E2EE_AUTO_REQUIRED":
            _ = Self.stale(failure)
            if case .failure = await rotate(conversationId: conversationId) { return false }
            return true
        case "E2EE_EPOCH_ENVELOPE_NOT_FOUND":
            // L'appareil relit l'époque ; s'il n'en est pas destinataire, il attend la suivante, sans renvoi.
            _ = await callMembers(conversationId: conversationId, synchronizing: true)
            return false
        default:
            return false
        }
    }

    // MARK: Pour les appels

    /// Membres d'une conversation v2 gardée et leurs appareils certifiés, pour
    /// un appel (§10) : ceux de la chaîne vérifiée, jamais la liste du
    /// serveur. Le verrou d'appels est lu par l'appelant. `synchronizing` :
    /// la conversation est relue d'abord (époque ou membres plus récents).
    struct CallMembers: Sendable {
        let devices: E2EEV2CertifiedDeviceSet
        let members: Set<String>
        /// Navigateurs écartés de l'appel : conversation qui les exclut, ou
        /// époque courante marquée (§7.3, révision 15).
        let excludesWeb: Bool
        let ownUserId: String
        let ownerNamespace: String
    }

    /// Sous une époque marquée, aucun appareil web n'appelle ni ne participe,
    /// quel que soit `excludesWeb` (E2EE-AUTO §7.3, révision 15).
    static func callExcludesWeb(stored: Bool, currentEpoch: E2EEV2ConversationStateStore.CurrentEpoch?) -> Bool {
        stored || currentEpoch?.e2eeAuto == true
    }

    func callMembers(conversationId: String, synchronizing: Bool) async -> CallMembers? {
        guard let parts = current() else { return nil }
        let stored = parts.messaging.storedMembership(conversationId: conversationId)
        let isGroup: Bool, members: [String]
        switch stored {
        case .v2(let group, let ids, _):
            (isGroup, members) = (group, ids)
        case .notV2 where synchronizing:
            // Appel d'une conversation v2 jamais ouverte ici : ses membres v1
            // servent à lire leurs appareils, puis la chaîne vérifiée fait foi.
            guard let conversation = await conversationDetail(conversationId) else { return nil }
            (isGroup, members) = (conversation.isGroup, conversation.migrationMemberIds)
        case .notV2, .unreadable:
            return nil
        }
        let devices: E2EEV2CertifiedDeviceSet
        do {
            if synchronizing {
                await parts.directory.invalidate(accounts(conversationId: conversationId, participantIds: members, parts: parts))
                _ = try await withDevices(conversationId: conversationId, participantIds: members, parts: parts, staleUserIds: {
                    if case .failure(let failure) = $0 { return Self.stale(failure) }
                    return nil
                }) { devices in
                    await parts.messaging.refresh(
                        conversationId: conversationId, isGroup: isGroup, devices: devices,
                        expectedOwnerScopeId: parts.session.ownerScopeId
                    )
                }
            }
            // Relus après une synchronisation : les membres ont pu changer.
            guard case .v2(_, let current, let excludesWeb) = parts.messaging.storedMembership(conversationId: conversationId)
            else { return nil }
            devices = try await parts.directory.devices(for: accounts(conversationId: conversationId, participantIds: current, parts: parts))
            let epoch = try? parts.stateStore.currentEpoch(conversationId: conversationId, ownerNamespace: parts.session.ownerNamespace)
            return CallMembers(
                devices: devices, members: Set(current), excludesWeb: Self.callExcludesWeb(stored: excludesWeb, currentEpoch: epoch ?? nil),
                ownUserId: String(parts.session.ownerScopeId.dropFirst("user:".count)),
                ownerNamespace: parts.session.ownerNamespace
            )
        } catch {
            return nil
        }
    }

    private func conversationDetail(_ conversationId: String) async -> MessageConversation? {
        // Identifiant venu d'une notification : jamais hors du format opaque dans un chemin.
        guard E2EEV2Canonical.isOpaque(conversationId) else { return nil }
        struct Response: Decodable { let conversation: MessageConversation }
        let session = LocalAccountScope.sessionSnapshot()
        let conversation = try? await api.request(
            APIEndpoint(path: "/api/messages/conversations/\(conversationId)"), as: Response.self
        ).conversation
        if let conversation, let session, session.isCurrent {
            E2EEAutoConversationMarkers().record([conversation], ownerScopeId: session.ownerScopeId)
        }
        return conversation
    }

    // MARK: Pour l'écran

    enum ThreadResult: Sendable {
        case thread(E2EEV2ThreadPresentation)
        case failure(E2EEV2TransportFailure)
    }

    /// Relève la conversation, puis la présente : messages sous la forme
    /// commune, avis à poser dans le fil (identité changée, messages manquants…).
    func thread(
        conversationId: String, isGroup: Bool, participants: [ConversationParticipant], limit: Int? = nil,
        legacy: [MessageItem] = [], legacyReadings: [String: String] = [:]
    ) async -> ThreadResult {
        guard readsEnabled else { return .failure(Self.closed) }
        guard let parts = current() else { return .failure(Self.noSession) }
        let participantIds = participants.map(\.userId)
        var used = E2EEV2CertifiedDeviceSet(devicesByUser: [:], refusals: [:])
        let refreshed: E2EEV2RefreshResultV2
        do {
            refreshed = try await withDevices(conversationId: conversationId, participantIds: participantIds, parts: parts, staleUserIds: {
                if case .failure(let failure) = $0 { return Self.stale(failure) }
                return nil
            }) { devices in
                used = devices
                return await parts.messaging.refresh(
                    conversationId: conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: parts.session.ownerScopeId
                )
            }
        } catch {
            return .failure(Self.directoryFailure(error))
        }
        switch refreshed {
        case .failure(let failure):
            return .failure(failure)
        case .refreshed(let result):
            let members = Dictionary(participants.map { ($0.userId, $0.user) }, uniquingKeysWith: { first, _ in first })
            let owners = Dictionary(
                used.devicesByUser.flatMap { user, devices in devices.map { ($0.deviceId, user) } },
                uniquingKeysWith: { first, _ in first }
            )
            var presentation = E2EEV2ThreadPresenter.present(
                result, conversationId: conversationId, members: members, deviceOwners: owners,
                refusals: used.refusals.filter { participantIds.contains($0.key) },
                ownUserId: LocalAccountScope.currentUserId,
                ownDeviceId: (try? identityStore.load(ownerNamespace: parts.session.ownerNamespace))?.deviceId,
                limit: limit, legacy: legacy, legacyReadings: legacyReadings,
                isGroup: isGroup,
                groupAdmins: { parts.messaging.storedGroupAdmins(conversationId: conversationId, epochNumber: $0) }
            )
            // Même règle que l'envoi (§12), sans l'exclusion des navigateurs :
            // dans le doute, le bouton reste masqué.
            let probe = E2EEV2MessageSenderV2.Draft(
                body: .reaction(targetRef: String(repeating: "A", count: 43), emoji: "❤️", action: .add),
                replyToRef: nil, mentions: [], ttlSeconds: 0
            )
            presentation.reactionsAvailable = writesEnabled && E2EEV2CapabilitiesPublicationStore.announcesReactions
                && E2EEV2MessageSenderV2.missingCapabilities(
                    probe, devices: used, members: Set(participantIds), excludesWeb: false,
                    nowMs: Int64(Date().timeIntervalSince1970 * 1_000)
                ).isEmpty
            return .thread(presentation)
        }
    }

    /// Présentation tirée du seul magasin local, pour l'ouverture : aucun
    /// réseau, réactions masquées jusqu'à la relève, qui la remplace ensuite.
    func storedThread(
        conversationId: String, isGroup: Bool, participants: [ConversationParticipant], limit: Int? = nil
    ) -> E2EEV2ThreadPresentation? {
        guard readsEnabled, let parts = current(),
              let stored = parts.messaging.storedMessages(
                  conversationId: conversationId, expectedOwnerScopeId: parts.session.ownerScopeId
              ) else { return nil }
        let members = Dictionary(participants.map { ($0.userId, $0.user) }, uniquingKeysWith: { first, _ in first })
        return E2EEV2ThreadPresenter.present(
            stored, conversationId: conversationId, members: members, deviceOwners: [:],
            ownUserId: LocalAccountScope.currentUserId, limit: limit, isGroup: isGroup,
            groupAdmins: { parts.messaging.storedGroupAdmins(conversationId: conversationId, epochNumber: $0) }
        )
    }

    /// Où en est une conversation chiffrée après une tentative de migration.
    enum MigrationOutcome: Equatable, Sendable {
        case v2
        case v1
        /// Ces membres n'ont pas encore activé le chiffrement v2 : la
        /// conversation le dit, au lieu d'attendre sans rien montrer.
        case membersNotActivated([String])
    }

    /// Ce qui demande la genèse d'une conversation.
    enum GenesisTrigger: Equatable, Sendable {
        /// Ouverture ou tournée au lancement.
        case opening(holdsV1Key: Bool)
        /// Premier envoi refusé par `409 E2EE_AUTO_REQUIRED` (§7.2).
        case firstSend
    }

    /// Après la bascule, la genèse auto à l'ouverture revient au détenteur de la
    /// clé v1 d'une conversation chiffrée v1, qui en importe ensuite l'historique ;
    /// sans elle, la genèse attend le premier envoi (E2EE-AUTO §8, révision 16).
    /// Avant la bascule, la règle §14.2 ne change pas.
    static func allowsGenesis(_ conversation: MessageConversation, trigger: GenesisTrigger, autoActive: Bool) -> Bool {
        guard autoActive else { return true }
        switch trigger {
        case .firstSend: return true
        case .opening(let holdsV1Key): return conversation.e2eeEnabled == true && holdsV1Key
        }
    }

    /// Migration d'une conversation chiffrée v1, à son ouverture ou au
    /// lancement (§14.2), selon la règle commune : tous les membres certifiés
    /// et lisant le v2. Après la bascule, genèse auto d'une conversation v1 ou
    /// en clair, sans attendre les membres (E2EE-AUTO §8), selon `allowsGenesis`.
    func migrateIfReady(_ conversation: MessageConversation, trigger: GenesisTrigger) async -> MigrationOutcome {
        guard writesEnabled, conversation.e2eeEnabled == true || E2EEV2ServerGate.autoActive else { return .v1 }
        guard let parts = current(), !lacksV2Readiness(parts.session) else { return .v1 }
        let namespace = parts.session.ownerNamespace
        let isV2 = try? parts.stateStore.isV2(conversationId: conversation.id, ownerNamespace: namespace)
        if isV2 == true { return .v2 }
        let participantIds = conversation.migrationMemberIds
        // Règle commune iOS et Android : une conversation peut déjà être v2,
        // créée par un autre membre. Elle est d'abord découverte (chaîne et
        // époque vérifiées puis gardées) ; la genèse n'est tentée que si le
        // serveur répond qu'elle est encore v1.
        guard isV2 == false else { Self.traceV2("migration", "state_unreadable"); return .v1 }
        func discover() async -> E2EEV2RefreshResultV2? {
            do {
                return try await withDevices(
                    conversationId: conversation.id, participantIds: participantIds, parts: parts,
                    staleUserIds: { (result: E2EEV2RefreshResultV2) -> [String]? in
                        if case .failure(let failure) = result { return Self.stale(failure) }
                        return nil
                    }, { devices in
                        await parts.messaging.refresh(
                            conversationId: conversation.id, isGroup: conversation.isGroup, devices: devices,
                            expectedOwnerScopeId: parts.session.ownerScopeId
                        )
                    }
                )
            } catch {
                Self.traceV2("migration", "discovery_directory", Self.directoryFailure(error))
                return nil
            }
        }
        switch await discover() {
        case nil:
            return .v1
        case .refreshed?:
            return (try? parts.stateStore.isV2(conversationId: conversation.id, ownerNamespace: namespace)) == true ? .v2 : .v1
        case .failure(let failure)? where failure.code == "E2EE_CONVERSATION_NOT_V2":
            // Genèse remise à plus tard : l'ordinaire, pas un échec (IOS-003).
            guard Self.allowsGenesis(conversation, trigger: trigger, autoActive: E2EEV2ServerGate.autoActive) else {
                return .v1
            }
        case .failure(let failure)?:
            // Rien de sûr sur son état : jamais de genèse sur un doute.
            Self.traceV2("migration", "discovery", failure)
            return .v1
        }
        var decision: E2EEV2ConversationMigration.Decision?
        let result: E2EEV2ConversationCreationResult?
        do {
            result = try await withDevices(
                conversationId: conversation.id, participantIds: participantIds, parts: parts,
                staleUserIds: { (result: E2EEV2ConversationCreationResult?) -> [String]? in
                    if case .failure(let failure)? = result { return Self.stale(failure) }
                    return nil
                }, { devices -> E2EEV2ConversationCreationResult? in
                    let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
                    decision = E2EEV2ConversationMigration.decide(conversation, isV2: isV2, devices: devices, nowMs: nowMs)
                    guard decision == .migrate else { return nil }
                    return await parts.creator.migrate(conversation, devices: devices, expectedOwnerScopeId: parts.session.ownerScopeId)
                }
            )
        } catch {
            Self.traceV2("migration", "genesis_directory", Self.directoryFailure(error))
            return .v1
        }
        switch result {
        case .created?:
            // Succès : rien vers Crashlytics (IOS-003).
            return .v2
        case .failure(let failure)? where failure.code == "E2EE_CONVERSATION_ALREADY_V2" && E2EEV2ServerGate.autoActive:
            // Perdant d'une genèse auto (§8) : la conversation se relit, et
            // l'époque gagnante est adoptée si elle passe le §7.1.
            Self.traceV2("migration", "genesis", failure)
            if case .refreshed? = await discover(),
               (try? parts.stateStore.isV2(conversationId: conversation.id, ownerNamespace: namespace)) == true {
                return .v2
            }
            return .v1
        case .failure(let failure)?:
            Self.traceV2("migration", "genesis", failure)
            return .v1
        case nil:
            // Attente ordinaire (membre pas encore prêt) : rien n'est signalé,
            // la tentative revient à chaque lancement et chaque ouverture.
            if case .membersNotActivated(let ids)? = decision { return .membersNotActivated(ids) }
            return .v1
        }
    }

    /// Raison d'une conversation restée en v1, sans identifiant ni texte du
    /// serveur : le code et le statut servis, ou la clé d'un échec local.
    static func traceV2(_ operation: String, _ step: String, _ failure: E2EEV2TransportFailure? = nil) {
        var info = ["step": step]
        if let failure {
            info["kind"] = String(describing: failure.kind)
            if let code = failure.code { info["code"] = code }
            if let status = failure.statusCode { info["status"] = String(status) }
            if failure.kind == .localState { info["local"] = failure.message }
        }
        SQDiagnostics.recordReport(operation, area: .e2eeV2, info: info)
    }

    /// Dernier message affichable gardé ici, pour l'aperçu de la liste : son
    /// enveloppe (comparée à `e2eeV2.lastMessage` du serveur) et son texte en
    /// clair, ou la nature d'un message sans texte. Un import n'est jamais un
    /// dernier message.
    func latestPreview(conversationId: String) -> (envelopeId: String, text: String)? {
        guard readsEnabled, let parts = current(),
              let preview = try? parts.messageStore.latestPreview(
                  conversationId: conversationId, ownerScopeId: parts.session.ownerScopeId,
                  nowMs: Int64(Date().timeIntervalSince1970 * 1_000), make: Self.preview(of:)
              ) else { return nil }
        return preview
    }

    /// Choix de l'aperçu parmi les messages affichables, dans l'ordre du serveur.
    static func preview(of messages: [E2EEV2MessageStoreV2.Stored]) -> (envelopeId: String, text: String)? {
        guard let last = messages.last(where: { $0.kind != E2EEV2MessageStoreV2.importKind }) else { return nil }
        if last.deleted { return (last.envelopeId, String(localized: "Message supprimé")) }
        // Un partage v1 (« SQ speedtest 1 »…) a son aperçu, jamais l'en-tête brut.
        if let raw = last.text, let shared = ShareTextV1.preview(raw) { return (last.envelopeId, shared) }
        if let text = last.text?.split(whereSeparator: \.isNewline).joined(separator: " "), !text.isEmpty {
            return (last.envelopeId, text)
        }
        switch last.kind {
        case "POLL": return (last.envelopeId, String(localized: "Sondage"))
        case "MEDIA", "AUDIO", "CARD": return (last.envelopeId, String(localized: "📎 Pièce jointe"))
        default: return nil
        }
    }

    /// Signalement en deux parties (§11, D.10) de messages gardés par cet
    /// appareil : jamais la clé de la conversation.
    func report(refs: [String], reason: ReportReason, conversationId: String) async throws {
        guard writesEnabled else { throw E2EEV2MessagingError(String(localized: "Le signalement chiffré n’est pas encore disponible.")) }
        guard let parts = current() else { throw E2EEV2MessagingError(String(localized: "Reconnecte-toi puis réessaie.")) }
        try await E2EEV2MessageReport.send(
            refs: refs, reason: reason, conversationId: conversationId, ownerScopeId: parts.session.ownerScopeId,
            store: parts.messageStore, sender: parts.reporter
        )
    }

    // MARK: Successeur (D.4, v0.4.30)

    enum SuccessorNeed: Equatable {
        /// Rien à faire avant de partir.
        case none
        /// Seul admin d'un groupe qui garde d'autres membres : un successeur
        /// d'abord, parmi ces membres, du plus ancien au plus récent.
        case mustName(candidates: [String])
        /// Groupe sans admin : membres et rôles ne changent plus.
        case frozen
    }

    func successorNeed(conversationId: String) -> SuccessorNeed {
        guard writesEnabled, let parts = current(),
              let roles = parts.messaging.storedGroupRoles(conversationId: conversationId) else { return .none }
        let ownUserId = String(parts.session.ownerScopeId.dropFirst("user:".count))
        return Self.successorNeed(admins: roles.admins, arrivalOrder: roles.arrivalOrder, ownUserId: ownUserId)
    }

    static func successorNeed(admins: Set<String>, arrivalOrder: [String], ownUserId: String) -> SuccessorNeed {
        if admins.isEmpty { return arrivalOrder.isEmpty ? .none : .frozen }
        let others = arrivalOrder.filter { $0 != ownUserId }
        guard admins == [ownUserId], !others.isEmpty else { return .none }
        return .mustName(candidates: others)
    }

    /// Administrateurs d'un groupe v2 d'après la chaîne, jamais d'après le
    /// rôle servi (qui peut dire `owner` sans signature). `nil` hors groupe v2.
    func groupAdmins(conversationId: String) -> Set<String>? {
        guard writesEnabled, let parts = current() else { return nil }
        return parts.messaging.storedGroupRoles(conversationId: conversationId)?.admins
    }

    /// Administrateurs d'un groupe v2 à l'époque d'un message (§7.7) ; `nil` si indécidable.
    func groupAdmins(conversationId: String, epochNumber: Int) -> Set<String>? {
        guard let parts = current() else { return nil }
        return parts.messaging.storedGroupAdmins(conversationId: conversationId, epochNumber: epochNumber)
    }

    /// Départ d'un groupe v2 : le successeur est nommé d'abord, par son propre
    /// changement signé. Si le départ échoue ensuite, le successeur reste admin.
    func leave(_ conversation: MessageConversation, naming successor: String?) async throws {
        if let successor { try await apply(.promote(userId: successor), to: conversation) }
        try await apply(.leave, to: conversation)
        // `.applied` peut viser un changement gardé d'avant (accusé perdu) et non
        // ce départ : on n'efface que si la chaîne gardée montre le départ.
        guard let parts = current(), parts.messaging.storedChainHeadExcludesMe(
            conversationId: conversation.id, isGroup: conversation.isGroup, expectedOwnerScopeId: parts.session.ownerScopeId
        ) else { return }
        await forgetLeftConversation(conversation.id)
    }

    /// Départ accepté : la chaîne signée le prouve, la copie de cet iPhone
    /// s'efface aussitôt (messages déchiffrés, clés d'époque, miroir des
    /// notifications, brouillon, envois en attente). Le fil quitté sort de la
    /// liste et le serveur ne le rend plus (403) : l'effacement à la réouverture
    /// ne venait donc jamais (essai sur la pile QA, choix d'Alexandre du 09/11).
    /// Au mieux : un échec ne remet pas le départ en cause.
    func forgetLeftConversation(_ conversationId: String, drafts: MessageDraftStore = .shared) async {
        guard let scope = current()?.session.ownerScopeId else { return }
        _ = eraseLocalCopy(conversationId: conversationId)
        try? await drafts.save("", conversationId: conversationId, ownerScopeId: scope)
        for send in await drafts.pendingV2Sends(ownerScopeId: scope, conversationId: conversationId) {
            await drafts.removeV2Send(clientRequestId: send.clientRequestId, ownerScopeId: scope)
        }
    }

    /// Avant une suppression de compte : dans chaque groupe v2 dont ce compte
    /// est le seul admin, le membre le plus ancien est nommé admin (D.4). Au
    /// mieux : un échec laisse ce groupe sans admin, jamais la suppression bloquée.
    func promoteSuccessorsBeforeDeletion(_ conversations: [MessageConversation]) async -> (promoted: Int, failed: Int) {
        var promoted = 0, failed = 0
        for conversation in conversations where conversation.isGroup {
            guard case .mustName(let candidates) = successorNeed(conversationId: conversation.id),
                  let oldest = candidates.first else { continue }
            do {
                try await apply(.promote(userId: oldest), to: conversation)
                promoted += 1
            } catch {
                failed += 1
            }
        }
        return (promoted, failed)
    }

    /// Un changement d'appartenance depuis l'écran : lève une erreur lisible
    /// si le changement n'est pas appliqué.
    func apply(_ membership: E2EEV2MembershipWriterV2.Change, to conversation: MessageConversation) async throws {
        let result = await change(
            membership, conversationId: conversation.id, isGroup: conversation.isGroup,
            participantIds: conversation.participants.map(\.userId)
        )
        switch result {
        case .applied: return
        case .notAllowed:
            throw E2EEV2MessagingError(String(localized: "Seul un administrateur peut faire ce changement."))
        case .needsSync:
            throw E2EEV2MessagingError(String(localized: "La conversation a changé entre-temps. Réessaie."))
        case .failure(let failure) where failure.code == "E2EE_LAST_ADMIN_MUST_PROMOTE":
            throw E2EEV2MessagingError(String(localized: "Nomme un autre admin avant de quitter le groupe."))
        case .failure(let failure) where failure.message == "e2ee-v2-capability-missing"
            || failure.code == "E2EE_UPDATE_REQUIRED":
            throw E2EEV2MessagingError(String(localized: "Ce membre doit mettre à jour SignalQuest pour rejoindre ce groupe chiffré."))
        case .failure(let failure):
            throw E2EEV2MessagingError(failure.kind == .retryable
                ? EncryptedConversationSurfaces.retryableFailureText(failure)
                : String(localized: "Ce changement n’a pas pu être fait dans la conversation chiffrée."))
        }
    }

    // MARK: Erreurs

    private static let closed = E2EEV2TransportFailure(kind: .activationBlocked, message: "e2ee-v2-runtime-gate-closed")
    private static let noSession = E2EEV2TransportFailure(kind: .authentication, message: "e2ee-v2-session-unavailable")

    private static func directoryFailure(_ error: Error) -> E2EEV2TransportFailure {
        if let failure = error as? E2EEV2TransportFailure { return failure }
        return .init(kind: .retryable, message: "e2ee-v2-device-directory-unavailable")
    }
}
