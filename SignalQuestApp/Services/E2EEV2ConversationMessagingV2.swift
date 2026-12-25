import Foundation
import os

/// Ce qu'une conversation v2 montre après une relève.
struct E2EEV2MessagesV2: Equatable, Sendable {
    let snapshot: E2EEV2MessageStoreV2.Snapshot
    /// Messages authentiques d'un contenu inconnu de cette app (§5.2), lus
    /// pendant cette relève.
    let unsupported: [String]
    /// Messages manquants par appareil émetteur (§4.3), évalués seulement une
    /// fois la liste rattrapée ; sinon vide.
    let missingByDevice: [String: Int]
    /// L'appareil n'est pas encore destinataire de l'époque courante (§3.2).
    let waitingForEpoch: Bool
    /// Manifestes refusés face au journal (E2EE-AUTO §7.1), les plus anciens d'abord.
    var securityAlerts: [E2EEV2ConversationStateStore.SecurityAlert] = []
    /// Membres dont un appareil a été ajouté (E2EE-AUTO §3.5), les plus anciens d'abord.
    var deviceChanges: [E2EEV2ConversationStateStore.DeviceChange] = []
}

enum E2EEV2RefreshResultV2: Equatable, Sendable {
    case refreshed(E2EEV2MessagesV2)
    case failure(E2EEV2TransportFailure)
}

/// Messagerie v2 d'une conversation (§3, §4, E.2, E.3), au-dessus des briques
/// vérifiées : synchronisation de la chaîne et des époques, relève de la
/// liste, envoi, changements d'appartenance. La rotation décidée par
/// l'appareil (§3.3) y passe avant tout envoi, et aussitôt après un retrait
/// ou un départ.
final class E2EEV2ConversationMessagingV2: @unchecked Sendable {
    static let maxPages = 20
    /// Relecture après une clé restaurée confirmée : au-delà du magasin
    /// (5 000 messages), d'une traite, avant la fin de la fenêtre de 24 heures.
    static let maxRereadPages = 60
    /// Relèves arrêtées sur un même message avant de le dépasser : un appareil
    /// révoqué reste inconnu de l'annuaire, et rien ne doit bloquer la liste.
    static let maxRereads = 3
    /// Tentatives d'un envoi : rotation ou synchronisation, puis envoi.
    static let maxSendRounds = 3
    /// Délai entre deux lectures d'un manifeste qui n'a rien prouvé, ou deux relectures des trous
    /// interrompues (E2EE-AUTO §7.9, point 4).
    static let gapRetryMs: Int64 = 15 * 60 * 1_000
    /// Manifestes d'époques sautées lus au plus par relève.
    static let maxSkippedManifests = 32

    /// Conversation visée par une opération, avec les appareils certifiés lus pour elle.
    private struct Target {
        let conversationId: String
        let isGroup: Bool
        let devices: E2EEV2CertifiedDeviceSet
        let expectedOwnerScopeId: String

        /// Un envoi à la fois par conversation et par compte (§7.9, point 3).
        var lane: String { expectedOwnerScopeId + "|" + conversationId }
    }

    private let transport: E2EEV2APITransport
    private let identityStore: E2EEV2DeviceIdentityStore
    private let stateStore: E2EEV2ConversationStateStore
    private let keyStore: E2EEV2EpochKeyStore
    private let ledgerStore: E2EEV2MessageLedgerStore
    private let messageStore: E2EEV2MessageStoreV2
    private let syncer: E2EEV2ConversationSyncV2
    private let rotator: E2EEV2EpochRotatorV2
    private let sender: E2EEV2MessageSenderV2
    private let receiver: E2EEV2MessageReceiverV2
    private let writer: E2EEV2MembershipWriterV2
    /// Entrées du miroir de notification (§2.6) : retirées avant tout ce qui
    /// peut changer l'état de la conversation, réécrites seulement après une
    /// relève, un envoi ou un changement réussis.
    private let notificationMirror: E2EEV2NotificationMirrorWriter?
    private let expectedSession: LocalAccountSession?
    private let now: @Sendable () -> Date
    /// `Retry-After` d'un envoi : il vaut pour tous ceux de cet appareil (§7.9, point 3).
    private let sendPause = OSAllocatedUnfairLock<Range<Date>?>(initialState: nil)
    /// Dernières lectures qui n'ont rien prouvé, en mémoire.
    private let gapAttempts = OSAllocatedUnfairLock<[String: Int64]>(initialState: [:])

    init(
        api: APIClient,
        identityStore: E2EEV2DeviceIdentityStore = E2EEV2DeviceIdentityStore(),
        keyStore: E2EEV2EpochKeyStore = E2EEV2EpochKeyStore(),
        stateStore: E2EEV2ConversationStateStore = E2EEV2ConversationStateStore(),
        ledgerStore: E2EEV2MessageLedgerStore,
        messageStore: E2EEV2MessageStoreV2,
        notificationMirror: E2EEV2NotificationMirrorWriter? = nil,
        expectedSession: LocalAccountSession? = nil,
        legacySigners: (@Sendable ([String]) async -> E2EEV2CertifiedDeviceSet?)? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.notificationMirror = notificationMirror
        self.identityStore = identityStore
        self.stateStore = stateStore
        self.keyStore = keyStore
        self.ledgerStore = ledgerStore
        self.messageStore = messageStore
        self.expectedSession = expectedSession
        self.now = now
        transport = E2EEV2APITransport(api: api, identityStore: identityStore)
        syncer = E2EEV2ConversationSyncV2(
            api: api, identityStore: identityStore, keyStore: keyStore, stateStore: stateStore,
            expectedSession: expectedSession, legacySigners: legacySigners, now: now
        )
        rotator = E2EEV2EpochRotatorV2(
            api: api, identityStore: identityStore, keyStore: keyStore, stateStore: stateStore,
            expectedSession: expectedSession, now: now
        )
        sender = E2EEV2MessageSenderV2(
            api: api, identityStore: identityStore, keyStore: keyStore, stateStore: stateStore,
            expectedSession: expectedSession, now: now
        )
        receiver = E2EEV2MessageReceiverV2(
            identityStore: identityStore, keyStore: keyStore, stateStore: stateStore, ledgerStore: ledgerStore,
            expectedSession: expectedSession, now: now
        )
        writer = E2EEV2MembershipWriterV2(
            api: api, identityStore: identityStore, stateStore: stateStore, expectedSession: expectedSession, now: now
        )
    }

    // MARK: Relève

    /// Synchronise la conversation, puis lit la liste depuis le curseur gardé.
    /// Le curseur n'avance jamais au-delà d'un message à relire (échec
    /// passager, époque pas encore connue).
    func refresh(
        conversationId: String,
        isGroup: Bool,
        devices: E2EEV2CertifiedDeviceSet,
        expectedOwnerScopeId: String
    ) async -> E2EEV2RefreshResultV2 {
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot(), session.isCurrent,
              session.ownerScopeId == expectedOwnerScopeId else {
            return .failure(localError("invalid-e2ee-refresh-scope"))
        }
        let mirrorGeneration = notificationMirror?.invalidate(conversationId)
        var synced = await syncer.sync(
            conversationId: conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: expectedOwnerScopeId
        )
        if case .failure(let error) = synced { return .failure(error) }
        // Membre absent de l'époque courante alors qu'il en gardait une plus ancienne
        // (09/11 : une rotation d'un autre appareil avait omis tout le compte) : il ne
        // l'attend plus d'un autre, il tourne lui-même depuis l'époque témoin, qui
        // l'inclut avec tous les appareils certifiés (E2EE-AUTO §7), puis relit. En v2
        // comme en auto : la conversation du 28/10 est une v2 (Backend, 09/11).
        if synced == .waitingForEpoch,
           let context = try? membershipContext(conversationId: conversationId, isGroup: isGroup),
           context.head.members.contains(ownUserId(expectedOwnerScopeId)),
           case .rotated = await rotator.rotateIfNeeded(
               conversationId: conversationId, membership: context.head, membershipAt: context.membershipAt,
               devices: devices, expectedOwnerScopeId: expectedOwnerScopeId, messageCount: context.messageCount,
               excludedFromCurrent: true
           ) {
            synced = await syncer.sync(
                conversationId: conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: expectedOwnerScopeId
            )
            if case .failure(let error) = synced { return .failure(error) }
        }
        // Un départ ou un retrait appris ici, pas encore suivi d'une époque :
        // le premier membre restant qui l'apprend la crée (§3.3).
        if let context = try? membershipContext(conversationId: conversationId, isGroup: isGroup),
           let current = try? stateStore.currentEpoch(conversationId: conversationId, ownerNamespace: session.ownerNamespace),
           Set(current.memberIds) != context.head.members, context.head.members.contains(ownUserId(expectedOwnerScopeId)) {
            _ = await rotator.rotateIfNeeded(
                conversationId: conversationId, membership: context.head, membershipAt: context.membershipAt,
                devices: devices, expectedOwnerScopeId: expectedOwnerScopeId, messageCount: context.messageCount
            )
        }
        // Clés restaurées : la conversation se relit depuis le début, curseur
        // remis à zéro AVANT chaque confirmation, puis d'une traite tant que
        // dure la fenêtre de 24 heures de leurs époques (§2.8, §3.4).
        // Remis à zéro aussi après : une relève parallèle a pu avancer entre-temps.
        let store = messageStore
        let rewound = await syncer.confirmRestoredEpochs(
            conversationId: conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: expectedOwnerScopeId
        ) {
            try store.rewindCursor(conversationId: conversationId, ownerScopeId: expectedOwnerScopeId)
        } > 0
        if rewound { try? store.rewindCursor(conversationId: conversationId, ownerScopeId: expectedOwnerScopeId) }
        var unsupported: [String] = []
        var caughtUp = false
        var cursor: Int64
        do {
            cursor = try messageStore.snapshot(
                conversationId: conversationId, ownerScopeId: expectedOwnerScopeId, nowMs: nowMs()
            ).cursor
        } catch {
            return .failure(localError("e2ee-message-store-unavailable"))
        }
        pages: for _ in 0..<(rewound ? Self.maxRereadPages : Self.maxPages) {
            let data: Data
            switch await listPage(
                after: cursor,
                .init(conversationId: conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: expectedOwnerScopeId),
                session: session
            ) {
            case .failure(let error): return .failure(error)
            case .success(let value, _, _): data = value
            }
            guard let page = E2EEV2DeliveredMessageV2.parsePage(data, after: cursor) else {
                return .failure(localError("invalid-e2ee-message-page"))
            }
            let results = receiver.receive(
                page.messages, conversationId: conversationId, isGroup: isGroup, devices: devices,
                expectedOwnerScopeId: expectedOwnerScopeId
            ) { received, equivocal in
                try store.apply(
                    received, equivocal: equivocal, cursor: 0, conversationId: conversationId,
                    ownerScopeId: expectedOwnerScopeId, nowMs: self.nowMs()
                )
            }
            // Jusqu'au premier message à relire, exclu, sauf s'il a déjà arrêté
            // la relève trop souvent. Sous une époque dont l'appareil n'est pas
            // destinataire, un message ne se lira jamais : il est dépassé.
            var stop = false
            /// Place d'avant la première enveloppe passée faute de clé.
            var passedAfter: Int64?
            for (message, result) in zip(page.messages, results) {
                // Seul un émetteur inconnu de l'annuaire (appareil révoqué) peut
                // être dépassé après quelques relèves ; une clé verrouillée, le
                // stockage ou l'état bloquent toujours le curseur : le message se
                // relira (relecture Android du 04/10).
                var reread = false
                var bounded = false
                switch result {
                case .retryLater(let reason):
                    reread = true
                    bounded = reason == "e2ee-sender-not-certified"
                case .needsEpoch:
                    reread = synced != .waitingForEpoch
                    if !reread, passedAfter == nil { passedAfter = cursor }
                case .unsupported(let ref, _): unsupported.append(ref)
                default: break
                }
                if reread {
                    guard bounded, let count = try? messageStore.noteReread(
                        sequence: message.sequence, conversationId: conversationId, ownerScopeId: expectedOwnerScopeId
                    ), count > Self.maxRereads else {
                        stop = true
                        break
                    }
                }
                cursor = message.sequence
            }
            do {
                // Remis dans le groupe avant que la clé tourne : leurs compteurs seront jugés plus tard. Retenu
                // avant le curseur : un arrêt entre les deux les ferait signaler à tort pour toujours.
                if let passedAfter {
                    try ledgerStore.update(conversationId: conversationId, ownerScopeId: expectedOwnerScopeId) {
                        $0.rereadLater(after: passedAfter)
                    }
                }
                try messageStore.advanceCursor(to: cursor, conversationId: conversationId, ownerScopeId: expectedOwnerScopeId)
            } catch {
                return .failure(localError("e2ee-message-store-unavailable"))
            }
            if stop { break pages }
            if !page.hasMore {
                caughtUp = true
                break pages
            }
        }
        do {
            var snapshot = try messageStore.snapshot(
                conversationId: conversationId, ownerScopeId: expectedOwnerScopeId, nowMs: nowMs()
            )
            // Les trous ne se comptent qu'une fois la liste rattrapée (E.3).
            var missing: [String: Int] = [:]
            if caughtUp {
                let gaps = try await missingByDevice(
                    Set(snapshot.messages.map(\.senderDeviceId)), through: cursor, waitsForEpoch: synced == .waitingForEpoch,
                    session: session,
                    .init(conversationId: conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: expectedOwnerScopeId)
                )
                missing = gaps.missing
                // Des messages dont la clé est arrivée depuis se sont peut-être ouverts.
                if gaps.reread {
                    snapshot = try messageStore.snapshot(
                        conversationId: conversationId, ownerScopeId: expectedOwnerScopeId, nowMs: nowMs()
                    )
                }
            }
            updateMirror(conversationId: conversationId, isGroup: isGroup, devices: devices, generation: mirrorGeneration)
            return .refreshed(E2EEV2MessagesV2(
                snapshot: snapshot, unsupported: unsupported, missingByDevice: missing,
                waitingForEpoch: synced == .waitingForEpoch,
                securityAlerts: (try? stateStore.securityAlerts(
                    conversationId: conversationId, ownerNamespace: session.ownerNamespace
                )) ?? [],
                deviceChanges: (try? stateStore.deviceChanges(
                    conversationId: conversationId, ownerNamespace: session.ownerNamespace
                )) ?? []
            ))
        } catch {
            return .failure(localError("e2ee-message-store-unavailable"))
        }
    }

    // MARK: Trous (§4.3, E2EE-AUTO §7.9)

    /// Messages manquants par appareil émetteur. Avant de les signaler : les manifestes des époques
    /// sautées disent ce qui n'était pas pour ce compte, et la liste se relit une fois pour ce que les
    /// versions d'avant n'avaient pas su compter.
    private func missingByDevice(
        _ senders: Set<String>, through cursor: Int64, waitsForEpoch: Bool, session: LocalAccountSession, _ target: Target
    ) async throws -> (missing: [String: Int], reread: Bool) {
        let ownDeviceId = (try? identityStore.load(ownerNamespace: session.ownerNamespace))?.deviceId
        func count() throws -> (missing: [String: Int], undecided: [Int], unread: Bool, owed: Bool) {
            try ledgerStore.update(conversationId: target.conversationId, ownerScopeId: target.expectedOwnerScopeId) { ledger in
                let missing = Dictionary(uniqueKeysWithValues: senders.compactMap { device in
                    let count = ledger.missingCount(deviceId: device)
                    return count > 0 ? (device, count) : nil
                })
                return (missing, ledger.undecidedEpochs, ledger.gapsReread != true, ledger.rereadThrough != nil)
            }
        }
        var gaps = try count()
        // Ses propres trous ne s'affichent pas ici : ils ne valent aucune lecture de plus.
        var isReported: Bool { gaps.missing.keys.contains { $0 != ownDeviceId } }
        var reread = false
        // Une relecture due se fait même sans trou : un appareil dont rien n'a encore été lu n'en laisse
        // pas. Sans la clé attendue, elle n'apprendrait rien de plus : elle attend avec elle.
        if gaps.owed || (gaps.unread && isReported), !waitsForEpoch, mayRetryGap("list|" + target.lane),
           await rereadForGaps(through: cursor, target) {
            // Une liste très longue se relit en plusieurs relèves, sans délai entre elles.
            gapAttempts.withLock { $0["list|" + target.lane] = nil }
            gaps = try count()
            reread = true
        }
        guard isReported else { return (gaps.missing, reread) }
        var judged = false
        var tried = 0
        for number in gaps.undecided.reversed() where tried < Self.maxSkippedManifests && mayRetryGap("\(number)|" + target.lane) {
            tried += 1
            guard let epoch = await syncer.skippedEpoch(
                number, conversationId: target.conversationId, isGroup: target.isGroup, devices: target.devices,
                expectedOwnerScopeId: target.expectedOwnerScopeId
            ) else { continue }
            try ledgerStore.update(conversationId: target.conversationId, ownerScopeId: target.expectedOwnerScopeId) {
                $0.judge(epochNumber: number, keyCommitmentB64: epoch.keyCommitmentB64, fills: !epoch.concernsThisDevice)
            }
            judged = true
        }
        return (judged ? try count().missing : gaps.missing, reread)
    }

    /// Relit la liste du début au curseur sans le déplacer : déclarations rangées comme inconnues et
    /// enveloppes sans clé, dépassées par une version d'avant. La place atteinte est gardée. Faux si une
    /// page n'a pas pu être lue : la suite attend.
    private func rereadForGaps(through cursor: Int64, _ target: Target) async -> Bool {
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot(), session.isCurrent,
              let start = try? ledgerStore.read(conversationId: target.conversationId, ownerScopeId: target.expectedOwnerScopeId)
        else { return false }
        var after = start.rereadThrough ?? 0
        var finished = after >= cursor, failed = false
        for _ in 0..<Self.maxPages where !finished {
            guard case .success(let data, _, _) = await listPage(after: after, target, session: session),
                  let page = E2EEV2DeliveredMessageV2.parsePage(data, after: after) else {
                failed = true
                break
            }
            let store = messageStore
            let results = receiver.receive(
                page.messages, conversationId: target.conversationId, isGroup: target.isGroup, devices: target.devices,
                expectedOwnerScopeId: target.expectedOwnerScopeId
            ) { received, equivocal in
                guard !received.isEmpty || !equivocal.isEmpty else { return }
                try store.apply(
                    received, equivocal: equivocal, cursor: 0, conversationId: target.conversationId,
                    ownerScopeId: target.expectedOwnerScopeId, nowMs: self.nowMs()
                )
            }
            // Coffre verrouillé ou stockage indisponible : rien n'a été lu. Un appareil inconnu de
            // l'annuaire, lui, ne s'ouvrira pas mieux plus tard.
            failed = results.contains {
                switch $0 {
                case .retryLater(let reason): return reason != "e2ee-sender-not-certified"
                case .needsEpoch: return true
                default: return false
                }
            }
            if failed { break }
            after = page.messages.last?.sequence ?? cursor
            finished = after >= cursor || !page.hasMore
        }
        let saved = (try? ledgerStore.update(conversationId: target.conversationId, ownerScopeId: target.expectedOwnerScopeId) {
            $0.markReread(through: after, finished: finished)
        }) != nil
        return saved && !failed
    }

    private func mayRetryGap(_ key: String) -> Bool {
        let nowMs = nowMs()
        return gapAttempts.withLock { attempts in
            if let last = attempts[key], nowMs >= last, nowMs - last < Self.gapRetryMs { return false }
            attempts[key] = nowMs
            return true
        }
    }

    private func listPage(
        after cursor: Int64, _ target: Target, session: LocalAccountSession
    ) async -> E2EEV2TransportResult<Data> {
        await transport.bound(to: session).getJSON(
            path: "/api/e2ee/v2/conversations/\(target.conversationId)/messages",
            query: [
                URLQueryItem(name: "after", value: String(cursor)),
                URLQueryItem(name: "limit", value: String(E2EEV2DeliveredMessageV2.pageLimit)),
            ],
            expectedOwnerScopeId: target.expectedOwnerScopeId, capabilitySet: .message
        )
    }

    /// Ce que le magasin local garde déjà, sans réseau ni synchronisation :
    /// l'écran l'affiche dès l'ouverture, avant la relève (retour du 09/11).
    func storedMessages(conversationId: String, expectedOwnerScopeId: String) -> E2EEV2MessagesV2? {
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot(), session.isCurrent,
              session.ownerScopeId == expectedOwnerScopeId,
              let snapshot = try? messageStore.snapshot(
                  conversationId: conversationId, ownerScopeId: expectedOwnerScopeId, nowMs: nowMs()
              ), !snapshot.messages.isEmpty else { return nil }
        return E2EEV2MessagesV2(
            snapshot: snapshot, unsupported: [], missingByDevice: [:], waitingForEpoch: false,
            securityAlerts: (try? stateStore.securityAlerts(
                conversationId: conversationId, ownerNamespace: session.ownerNamespace
            )) ?? [],
            deviceChanges: (try? stateStore.deviceChanges(
                conversationId: conversationId, ownerNamespace: session.ownerNamespace
            )) ?? []
        )
    }

    // MARK: Envoi

    /// Envoie un texte, une édition ou une suppression. Une rotation ou une
    /// synchronisation nécessaire passe d'abord, puis l'envoi reprend. Un envoi à la
    /// fois par conversation (E2EE-AUTO §7.9, point 3) : les enveloppes restées sans
    /// réponse repartent d'abord, puis la déclaration des compteurs, s'il en faut une.
    ///
    /// `retained` : l'appelant garde ce message et le renverra sous le même
    /// identifiant. Sinon, l'échec lui est annoncé et l'enveloppe est abandonnée :
    /// elle ne part jamais plus tard, à son insu.
    func send(
        _ draft: E2EEV2MessageSenderV2.Draft,
        clientRequestId: String,
        conversationId: String,
        isGroup: Bool,
        devices: E2EEV2CertifiedDeviceSet,
        expectedOwnerScopeId: String,
        retained: Bool = false
    ) async -> E2EEV2MessageSendResultV2 {
        let target = Target(
            conversationId: conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: expectedOwnerScopeId
        )
        // Un import garde ses cinq envois en vol, sans déclaration entre eux (§8).
        var importing = false
        if case .historyImport = draft.body { importing = true }
        return await E2EEAutoSendTurns.run(target.lane, importing: importing) {
            if let refusal = trustRefusal(target) ?? pausedSend() { return refusal }
            if !importing, let waiting = await clearTheWay(for: clientRequestId, target) { return waiting }
            let result = await deliver(draft, clientRequestId: clientRequestId, target)
            _ = conclude(result, of: clientRequestId, target, awaitedBy: retained ? .caller : .nobody)
            return result
        }
    }

    /// L'appelant abandonne un message qu'il gardait : son enveloppe ne repartira pas. Son compteur
    /// reste ouvert, et la déclaration suivante le dira.
    func abandon(clientRequestId: String, conversationId: String) {
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot() else { return }
        try? stateStore.dropUnresolvedSend(
            conversationId: conversationId, clientRequestId: clientRequestId, ownerNamespace: session.ownerNamespace
        )
    }

    /// L'enveloppe gardée sous cet identifiant ne retient plus la file (trois erreurs du serveur, par exemple).
    func letsNextPass(clientRequestId: String, conversationId: String) -> Bool {
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot(),
              let envelope = try? stateStore.pendingSend(
                  conversationId: conversationId, clientRequestId: clientRequestId, ownerNamespace: session.ownerNamespace
              ) else { return false }
        return envelope.attempts?.yields == true
    }

    /// Fin d'un import d'historique (§7.9, point 3) : une seule déclaration, si la liste a changé.
    func declareAfterImport(
        conversationId: String, isGroup: Bool, devices: E2EEV2CertifiedDeviceSet, expectedOwnerScopeId: String
    ) async -> E2EEV2MessageSendResultV2? {
        guard E2EEV2ServerGate.counterNoticeActive else { return nil }
        let target = Target(
            conversationId: conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: expectedOwnerScopeId
        )
        return await E2EEAutoSendTurns.run(target.lane, importing: false) {
            if let refusal = trustRefusal(target) ?? pausedSend() { return refusal }
            return await clearTheWay(for: nil, target)
        }
    }

    /// Avant tout, pour ne rien retirer du miroir : un membre dont l'identité
    /// n'est pas crue suspend l'envoi, il n'est jamais exclu en silence (§2.4).
    private func trustRefusal(_ target: Target) -> E2EEV2MessageSendResultV2? {
        guard let context = try? membershipContext(conversationId: target.conversationId, isGroup: target.isGroup) else { return nil }
        let untrusted = target.devices.untrustedMembers(context.head.members)
        guard untrusted.isEmpty else { return .membersNotTrusted(untrusted) }
        let unread = target.devices.unread(context.head.members)
        return unread.isEmpty ? nil : .failure(E2EEV2DeviceListReread.failure(unread))
    }

    /// Le serveur a demandé d'attendre : aucun envoi, donc aucun compteur, avant l'heure dite.
    private func pausedSend() -> E2EEV2MessageSendResultV2? {
        let now = now()
        guard let pause = sendPause.withLock({ $0 }), pause.contains(now) else { return nil }
        return .failure(.init(
            kind: .retryable, statusCode: 429, message: "e2ee-send-paused",
            retryAfterSeconds: Int(pause.upperBound.timeIntervalSince(now).rounded(.up))
        ))
    }

    private func noteRetryAfter(_ failure: E2EEV2TransportFailure) {
        guard failure.kind == .retryable, let seconds = failure.retryAfterSeconds, seconds > 0 else { return }
        let from = now()
        sendPause.withLock { $0 = from..<from.addingTimeInterval(TimeInterval(min(seconds, 86_400))) }
    }

    /// Libère la voie avant une enveloppe neuve (§7.9, point 3) ; `clientRequestId` nil : pour un
    /// programmé, ou à la fin d'un import. Rend ce qui fait attendre, sans compteur réservé, ou nil.
    private func clearTheWay(for clientRequestId: String?, _ target: Target) async -> E2EEV2MessageSendResultV2? {
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot(),
              let device = try? identityStore.load(ownerNamespace: session.ownerNamespace) else { return nil }
        let (conversationId, ownerNamespace) = (target.conversationId, session.ownerNamespace)
        func record() -> E2EEV2ConversationStateStore.SendCounter? {
            try? stateStore.sendCounter(conversationId: conversationId, deviceId: device.deviceId, ownerNamespace: ownerNamespace)
        }
        guard let before = record() else { return nil }
        var own: E2EEV2ConversationStateStore.PendingSend?
        if let clientRequestId {
            // Déjà remis : rien ne part.
            if (try? stateStore.sentReceipt(
                conversationId: conversationId, clientRequestId: clientRequestId, ownerNamespace: ownerNamespace
            )) != nil { return nil }
            own = try? stateStore.pendingSend(
                conversationId: conversationId, clientRequestId: clientRequestId, ownerNamespace: ownerNamespace
            )
        }
        // 1. Les enveloppes restées sans réponse, telles quelles, dans l'ordre : le rejeu dit si elles
        //    sont publiées.
        let open = Set(before.open?.counters ?? [])
        let stalled = open.isEmpty ? [] : ((try? stateStore.pendingSends(
            conversationId: conversationId, ownerNamespace: ownerNamespace
        )) ?? []).filter {
            $0.deviceId == device.deviceId && open.contains($0.counter) && $0.clientRequestId != clientRequestId
                && $0.counter < own?.counter ?? .max && $0.attempts?.yields != true
        }
        var declaredNow = false
        for envelope in stalled {
            let result = await deliver(nil, clientRequestId: envelope.clientRequestId, target)
            guard conclude(result, of: envelope.clientRequestId, target, awaitedBy: .queue) else { return result }
            guard envelope.declared != nil else { continue }
            if Self.refusesConversation(result) { return result }
            switch E2EEAutoSendQueue.verdict(result) {
            case nil: declaredNow = true
            // Elle vient de céder après trois essais : une autre retiendrait encore l'enveloppe. Son
            // compteur, resté ouvert, se déclarera avant la suivante.
            case .serverError?, .unanswered?: return nil
            case .blocked?, .waiting?: break
            }
        }
        // 2. Une enveloppe déjà préparée garde son compteur : rien à déclarer avant elle.
        guard own == nil, E2EEV2ServerGate.counterNoticeActive, let after = record(),
              let current = try? stateStore.currentEpoch(conversationId: conversationId, ownerNamespace: ownerNamespace),
              current.e2eeAuto == true,
              let list = E2EEAutoCounterNotice.listToSend(
                  open: after.open?.counters ?? [], epochNumber: current.epochNumber, accepted: after.notice,
                  refusal: after.noticeRefusal, nowMs: nowMs()
              ) else { return nil }
        // Une déclaration par enveloppe ; acceptée après une attente, elle n'est refaite que si un
        // compteur s'est ouvert depuis.
        if declaredNow, let accepted = after.notice?.counters, Set(list).isSubset(of: accepted) { return nil }
        let noticeId = UUID().uuidString
        let result = await deliver(
            .init(body: .counterNotice(list), replyToRef: nil, mentions: [], ttlSeconds: 0), clientRequestId: noticeId, target
        )
        guard conclude(result, of: noticeId, target, awaitedBy: .queue) else { return result }
        return Self.refusesConversation(result) ? result : nil
    }

    /// Déclaration refusée pour la conversation ou l'appareil : l'enveloppe échouerait de même, aucun
    /// compteur de plus. Refusée pour elle-même, l'enveloppe part quand même.
    private static func refusesConversation(_ result: E2EEV2MessageSendResultV2) -> Bool {
        guard case .failure(let failure) = result, failure.kind == .permanent else { return false }
        return !E2EEAutoCounterNotice.refusesNoticeOnly(failure)
    }

    /// Qui renverra une enveloppe restée sans succès.
    private enum Awaiter { case caller, queue, nobody }

    /// Range l'issue d'un essai avec son enveloppe gardée. Vrai si la suivante peut passer. Une enveloppe
    /// que personne ne renverra (ou une déclaration qui cède) est oubliée : son compteur reste ouvert,
    /// donc déclaré. Celle que son auteur voit « Non envoyé » n'est plus renvoyée que par lui.
    private func conclude(
        _ result: E2EEV2MessageSendResultV2, of clientRequestId: String, _ target: Target, awaitedBy awaiter: Awaiter
    ) -> Bool {
        if case .failure(let failure) = result { noteRetryAfter(failure) }
        guard let verdict = E2EEAutoSendQueue.verdict(result) else { return true }
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot(),
              var envelope = try? stateStore.pendingSend(
                  conversationId: target.conversationId, clientRequestId: clientRequestId, ownerNamespace: session.ownerNamespace
              ) else { return verdict == .blocked }
        var attempts = envelope.attempts ?? .init()
        attempts.note(verdict, nowMs: nowMs(), lastAnswerMs: E2EEV2ServerPulse.lastAnswerMs)
        // Journaux périmés : l'envoi est refait aussitôt, sous le même identifiant.
        var retried = false
        if case .failure(let failure) = result { retried = E2EEAutoSendQueue.retriesAfterReread(failure) }
        if awaiter == .caller, !retried, E2EEV2PendingSendDisposition(result) != .transient { attempts.blocked = true }
        if (awaiter == .nobody && !retried) || (envelope.declared != nil && attempts.yields) {
            abandon(clientRequestId: clientRequestId, conversationId: target.conversationId)
        } else if attempts != envelope.attempts {
            envelope.attempts = attempts
            try? stateStore.savePendingSend(envelope, ownerNamespace: session.ownerNamespace)
        }
        return attempts.yields
    }

    /// Une enveloppe, avec les rotations et synchronisations qu'il lui faut. Sans `draft`, seulement
    /// celle déjà gardée sous cet identifiant.
    private func deliver(
        _ draft: E2EEV2MessageSenderV2.Draft?, clientRequestId: String, _ target: Target
    ) async -> E2EEV2MessageSendResultV2 {
        let (conversationId, isGroup) = (target.conversationId, target.isGroup)
        let (devices, expectedOwnerScopeId) = (target.devices, target.expectedOwnerScopeId)
        let mirrorGeneration = notificationMirror?.invalidate(conversationId)
        var last = E2EEV2MessageSendResultV2.needsEpoch
        // epoch-key-missing-v1 : une seule relecture, une seule rotation par appel, jamais de boucle.
        var triedMissingKey = false
        for _ in 0..<Self.maxSendRounds {
            guard let context = try? membershipContext(conversationId: conversationId, isGroup: isGroup) else {
                return .failure(localError("e2ee-send-state-unavailable"))
            }
            last = await sender.send(
                draft, conversationId: conversationId, clientRequestId: clientRequestId, membership: context.head,
                devices: devices, expectedOwnerScopeId: expectedOwnerScopeId, messageCount: context.messageCount
            )
            switch last {
            case .needsRotation, .compromisedEpoch:
                switch await rotator.rotateIfNeeded(
                    conversationId: conversationId, membership: context.head, membershipAt: context.membershipAt,
                    devices: devices, expectedOwnerScopeId: expectedOwnerScopeId, messageCount: context.messageCount,
                    force: last == .compromisedEpoch
                ) {
                case .failure(let error): return .failure(error)
                case .membersNotTrusted(let untrusted): return .membersNotTrusted(untrusted)
                case .needsMembershipSync:
                    if case .failure(let error) = await syncer.sync(
                        conversationId: conversationId, isGroup: isGroup, devices: devices,
                        expectedOwnerScopeId: expectedOwnerScopeId
                    ) { return .failure(error) }
                case .upToDate, .rotated, .adopted:
                    continue
                }
            case .needsEpoch:
                if case .failure(let error) = await syncer.sync(
                    conversationId: conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: expectedOwnerScopeId
                ) { return .failure(error) }
            case .failure(let error) where E2EEV2MessageSenderV2.isEpochKeyMissing(error):
                guard !triedMissingKey else { return last }
                triedMissingKey = true
                if let outcome = await recoverMissingEpochKey(
                    conversationId: conversationId, isGroup: isGroup, devices: devices,
                    expectedOwnerScopeId: expectedOwnerScopeId
                ) { return outcome }
            case .sent, .alreadyAccepted:
                updateMirror(conversationId: conversationId, isGroup: isGroup, devices: devices, generation: mirrorGeneration)
                return last
            default:
                return last
            }
        }
        return last
    }

    /// Tourner seulement si le serveur sert encore l'époque dont la clé manque (epochNumberUnchanged).
    static func mayForceRotation(after reread: E2EEV2ConversationSyncResult, missingEpoch: Int) -> Bool {
        reread == .upToDate(epochNumber: missingEpoch)
    }

    /// Clé locale de l'époque courante ABSENTE alors que l'époque est saine
    /// (epoch-key-missing-v1). Relit d'abord l'époque et l'enveloppe de cet appareil ; si
    /// elle s'ouvre, l'époque est gardée. Sinon une seule rotation forcée, au plus une par
    /// conversation et par appareil toutes les 10 minutes, échec compris. `nil` : l'envoi
    /// reprend, avec le même `clientRequestId`. Coffre verrouillé ou illisible : erreur, jamais
    /// de rotation.
    private func recoverMissingEpochKey(
        conversationId: String,
        isGroup: Bool,
        devices: E2EEV2CertifiedDeviceSet,
        expectedOwnerScopeId: String
    ) async -> E2EEV2MessageSendResultV2? {
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot(), session.isCurrent,
              session.ownerScopeId == expectedOwnerScopeId else {
            return .failure(localError("e2ee-send-state-unavailable"))
        }
        let ownerNamespace = session.ownerNamespace
        let missing: Int
        do {
            guard let epoch = try stateStore.currentEpoch(conversationId: conversationId, ownerNamespace: ownerNamespace) else {
                return .failure(localError("e2ee-send-state-unavailable"))
            }
            missing = epoch.epochNumber
        } catch {
            return .failure(localError("e2ee-send-state-unavailable"))
        }
        // 1. Relire l'époque courante du serveur. Une époque plus récente est gardée par la relève.
        let reread = await syncer.sync(
            conversationId: conversationId, isGroup: isGroup, devices: devices,
            expectedOwnerScopeId: expectedOwnerScopeId, reopenKeyOfEpoch: missing
        )
        if case .failure(let error) = reread { return .failure(error) }
        // 2. L'époque a changé, ou la clé est revenue : on garde l'époque, sans tourner.
        do {
            guard let current = try stateStore.currentEpoch(conversationId: conversationId, ownerNamespace: ownerNamespace),
                  current.epochNumber == missing else { return nil }
            guard try keyStore.isEpochKeyAbsent(
                conversationId: conversationId, epochNumber: missing, ownerNamespace: ownerNamespace
            ) else { return nil }
            // Le serveur en est à une autre époque, que cet appareil ne peut pas ouvrir : tourner sur
            // l'ancienne serait refusé et userait l'essai. L'envoi attend la prochaine relève.
            guard Self.mayForceRotation(after: reread, missingEpoch: missing) else {
                return .failure(localError(E2EEV2MessageSenderV2.epochKeyMissingMessage))
            }
            // 3. Au plus une rotation forcée toutes les 10 minutes ; l'heure est gardée avant l'essai.
            let attemptMs = nowMs()
            guard E2EEV2ConversationStateStore.mayRotateForMissingKey(
                lastAtMs: try stateStore.lastMissingKeyRotationMs(conversationId: conversationId, ownerNamespace: ownerNamespace),
                nowMs: attemptMs
            ) else { return .failure(localError(E2EEV2MessageSenderV2.epochKeyMissingMessage)) }
            try stateStore.recordMissingKeyRotation(
                atMs: attemptMs, conversationId: conversationId, ownerNamespace: ownerNamespace
            )
        } catch {
            return .failure(localError("e2ee-send-state-unavailable"))
        }
        // 4. Une rotation forcée par le chemin habituel, avec tous ses refus. Une chaîne en retard
        //    se resynchronise puis la même tentative reprend : rien n'a encore été créé.
        for _ in 0..<2 {
            guard let context = try? membershipContext(conversationId: conversationId, isGroup: isGroup) else {
                return .failure(localError("e2ee-send-state-unavailable"))
            }
            switch await rotator.rotateIfNeeded(
                conversationId: conversationId, membership: context.head, membershipAt: context.membershipAt,
                devices: devices, expectedOwnerScopeId: expectedOwnerScopeId, messageCount: context.messageCount,
                force: true
            ) {
            case .failure(let error): return .failure(error)
            case .membersNotTrusted(let untrusted): return .membersNotTrusted(untrusted)
            case .upToDate, .rotated, .adopted: return nil
            case .needsMembershipSync:
                if case .failure(let error) = await syncer.sync(
                    conversationId: conversationId, isGroup: isGroup, devices: devices,
                    expectedOwnerScopeId: expectedOwnerScopeId
                ) { return .failure(error) }
            }
        }
        return .failure(localError(E2EEV2MessageSenderV2.epochKeyMissingMessage))
    }

    // MARK: Programmés chiffrés (E2EE-AUTO §7.8 F)

    /// Programme ou rechiffre un message ; une rotation ou une synchronisation
    /// nécessaire passe d'abord, comme pour un envoi, et à son tour dans la file.
    func schedule(
        _ draft: E2EEV2MessageSenderV2.Draft,
        clientRequestId: String,
        sendAt: Date?,
        currentSendAt: Date? = nil,
        scheduledId: String?,
        conversationId: String,
        isGroup: Bool,
        devices: E2EEV2CertifiedDeviceSet,
        expectedOwnerScopeId: String
    ) async -> E2EEV2ScheduleResultV2 {
        let target = Target(
            conversationId: conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: expectedOwnerScopeId
        )
        return await E2EEAutoSendTurns.run(target.lane, importing: false) {
            var waiting = trustRefusal(target) ?? pausedSend()
            if waiting == nil { waiting = await clearTheWay(for: nil, target) }
            if let waiting { return Self.scheduleResult(waiting) }
            let result = await deposit(
                draft, clientRequestId: clientRequestId, sendAt: sendAt, currentSendAt: currentSendAt, scheduledId: scheduledId, target
            )
            if case .failure(let failure) = result { noteRetryAfter(failure) }
            return result
        }
    }

    private static func scheduleResult(_ waiting: E2EEV2MessageSendResultV2) -> E2EEV2ScheduleResultV2 {
        switch waiting {
        case .membersNotTrusted(let users): return .membersNotTrusted(users)
        case .needsRotation: return .needsRotation
        case .compromisedEpoch: return .compromisedEpoch
        case .failure(let failure): return .failure(failure)
        case .needsEpoch, .sent, .alreadyAccepted, .capabilityMissing: return .needsEpoch
        }
    }

    private func deposit(
        _ draft: E2EEV2MessageSenderV2.Draft, clientRequestId: String, sendAt: Date?, currentSendAt: Date?,
        scheduledId: String?, _ target: Target
    ) async -> E2EEV2ScheduleResultV2 {
        let (conversationId, isGroup) = (target.conversationId, target.isGroup)
        let (devices, expectedOwnerScopeId) = (target.devices, target.expectedOwnerScopeId)
        var last = E2EEV2ScheduleResultV2.needsEpoch
        for _ in 0..<Self.maxSendRounds {
            guard let context = try? membershipContext(conversationId: conversationId, isGroup: isGroup) else {
                return .failure(localError("e2ee-send-state-unavailable"))
            }
            last = await sender.schedule(
                draft, conversationId: conversationId, clientRequestId: clientRequestId, sendAt: sendAt,
                currentSendAt: currentSendAt, scheduledId: scheduledId, membership: context.head, devices: devices,
                expectedOwnerScopeId: expectedOwnerScopeId, messageCount: context.messageCount
            )
            switch last {
            case .needsRotation, .compromisedEpoch:
                switch await rotator.rotateIfNeeded(
                    conversationId: conversationId, membership: context.head, membershipAt: context.membershipAt,
                    devices: devices, expectedOwnerScopeId: expectedOwnerScopeId, messageCount: context.messageCount,
                    force: last == .compromisedEpoch
                ) {
                case .failure(let error): return .failure(error)
                case .membersNotTrusted(let untrusted): return .membersNotTrusted(untrusted)
                case .needsMembershipSync:
                    if case .failure(let error) = await syncer.sync(
                        conversationId: conversationId, isGroup: isGroup, devices: devices,
                        expectedOwnerScopeId: expectedOwnerScopeId
                    ) { return .failure(error) }
                case .upToDate, .rotated, .adopted:
                    continue
                }
            case .needsEpoch:
                if case .failure(let error) = await syncer.sync(
                    conversationId: conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: expectedOwnerScopeId
                ) { return .failure(error) }
            default:
                return last
            }
        }
        return last
    }

    func openScheduled(
        _ scheduled: E2EEAutoScheduledMessage,
        conversationId: String,
        devices: E2EEV2CertifiedDeviceSet,
        expectedOwnerScopeId: String
    ) -> E2EEV2ContentPayloadV2? {
        sender.openScheduled(scheduled, conversationId: conversationId, devices: devices, expectedOwnerScopeId: expectedOwnerScopeId)
    }

    // MARK: Membres

    /// Un changement d'appartenance, puis aussitôt l'époque suivante après un
    /// retrait ou un changement du réglage des navigateurs (§3.3) : un membre
    /// retiré ne lit plus rien de neuf. Après un départ, ce sont les membres
    /// restants qui la créent, à leur prochaine relève.
    func change(
        _ change: E2EEV2MembershipWriterV2.Change,
        conversationId: String,
        isGroup: Bool,
        devices: E2EEV2CertifiedDeviceSet,
        expectedOwnerScopeId: String
    ) async -> E2EEV2MembershipWriteResultV2 {
        // Un compte sans identité v2 (`E2EE_IDENTITY_NOT_FOUND`) ne lirait rien
        // du groupe et en suspendrait les envois (§2.4) : il n'y entre pas tant
        // qu'il n'a pas mis à jour SignalQuest.
        // Même règle pour un compte dont aucun appareil ne lit le texte v2 : les
        // envois du groupe s'arrêteraient en `capabilityMissing` (§12).
        if case .add(let userId) = change, devices.refusals[userId] == .notFound
            || !Self.readsTextV2(devices.devicesByUser[userId] ?? [], userId: userId) {
            return .failure(.init(kind: .permanent, message: "e2ee-v2-capability-missing"))
        }
        let mirrorGeneration = notificationMirror?.invalidate(conversationId)
        var result = await writer.submit(change, conversationId: conversationId, isGroup: isGroup, expectedOwnerScopeId: expectedOwnerScopeId)
        if result == .needsSync {
            if case .failure(let error) = await syncer.sync(
                conversationId: conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: expectedOwnerScopeId
            ) { return .failure(error) }
            result = await writer.submit(change, conversationId: conversationId, isGroup: isGroup, expectedOwnerScopeId: expectedOwnerScopeId)
        }
        guard case .applied = result else { return result }
        switch change {
        case .remove, .excludeBrowsers:
            if let context = try? membershipContext(conversationId: conversationId, isGroup: isGroup) {
                _ = await rotator.rotateIfNeeded(
                    conversationId: conversationId, membership: context.head, membershipAt: context.membershipAt,
                    devices: devices, expectedOwnerScopeId: expectedOwnerScopeId, messageCount: context.messageCount
                )
            }
        case .add, .leave, .promote, .demote:
            break
        }
        // Conversation quittée : son entrée et ce que l'extension en a montré partent.
        updateMirror(conversationId: conversationId, isGroup: isGroup, devices: devices, generation: mirrorGeneration)
        return result
    }

    // MARK: Rotation demandée

    enum StoredMembership: Equatable {
        case v2(isGroup: Bool, members: [String], excludesWeb: Bool = false)
        /// Aucune genèse gardée : la conversation n'est pas v2 sur cet appareil.
        case notV2
        /// Coffre ou disque illisible : jamais pris pour « pas v2 ».
        case unreadable
    }

    /// Genre et membres d'une conversation v2 gardée, d'après sa chaîne
    /// vérifiée : la genèse d'un groupe a des administrateurs, celle d'une
    /// conversation à deux n'en a aucun (D.4), si bien qu'une seule lecture
    /// réussit.
    func storedMembership(conversationId: String) -> StoredMembership {
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot() else { return .unreadable }
        do {
            guard try stateStore.genesis(conversationId: conversationId, ownerNamespace: session.ownerNamespace) != nil
            else { return .notV2 }
        } catch {
            return .unreadable
        }
        for isGroup in [true, false] {
            if let context = try? membershipContext(conversationId: conversationId, isGroup: isGroup) {
                return .v2(isGroup: isGroup, members: context.head.members.sorted(), excludesWeb: context.head.excludesWeb)
            }
        }
        return .unreadable
    }

    /// Rôles d'un groupe v2 gardé, d'après sa chaîne vérifiée : administrateurs
    /// et membres dans l'ordre d'arrivée (successeur, D.4). `nil` hors groupe v2.
    func storedGroupRoles(conversationId: String) -> (admins: Set<String>, arrivalOrder: [String])? {
        guard case .v2(true, _, _) = storedMembership(conversationId: conversationId),
              let context = try? membershipContext(conversationId: conversationId, isGroup: true) else { return nil }
        return (context.head.admins, context.head.arrivalOrder.filter { context.head.members.contains($0) })
    }

    /// Administrateurs d'un groupe v2 à une époque (E2EE-AUTO §7.7, clôture d'un sondage) :
    /// la chaîne rejouée jusqu'au changement lié à cette époque. `nil` quand la chaîne
    /// ou l'époque locale n'y sont pas encore : la clôture reste alors indécidable.
    func storedGroupAdmins(conversationId: String, epochNumber: Int) -> Set<String>? {
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot(),
              let context = try? membershipContext(conversationId: conversationId, isGroup: true) else { return nil }
        let number: Int?
        if let current = try? stateStore.currentEpoch(conversationId: conversationId, ownerNamespace: session.ownerNamespace),
           current.epochNumber == epochNumber {
            number = current.membershipChangeNumber
        } else {
            number = (try? stateStore.acceptedEpochs(conversationId: conversationId, ownerNamespace: session.ownerNamespace))?
                .first { $0.epochNumber == epochNumber }?.membershipChangeNumber
        }
        return number.flatMap(context.membershipAt)?.admins
    }

    /// Rotation hors envoi (§3.3) : appareil ajouté ou révoqué, exigence
    /// publiée par le serveur. Synchronise, puis décide comme avant un envoi ;
    /// une époque adoptée ou une chaîne en retard refont la décision.
    func rotate(
        conversationId: String,
        isGroup: Bool,
        devices: E2EEV2CertifiedDeviceSet,
        expectedOwnerScopeId: String,
        force: Bool = false
    ) async -> E2EEV2EpochRotationV2Result {
        let mirrorGeneration = notificationMirror?.invalidate(conversationId)
        if case .failure(let error) = await syncer.sync(
            conversationId: conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: expectedOwnerScopeId
        ) { return .failure(error) }
        var result = E2EEV2EpochRotationV2Result.upToDate
        // `force` ne vaut qu'une fois : après une époque adoptée (un autre appareil
        // a tourné avant nous), l'exigence est close et on ne tourne pas deux fois.
        var forced = force
        rounds: for _ in 0..<Self.maxSendRounds {
            guard let context = try? membershipContext(conversationId: conversationId, isGroup: isGroup) else {
                return .failure(localError("e2ee-rotation-state-unavailable"))
            }
            // Conversation quittée : plus rien à créer d'ici.
            guard context.head.members.contains(ownUserId(expectedOwnerScopeId)) else { result = .upToDate; break }
            result = await rotator.rotateIfNeeded(
                conversationId: conversationId, membership: context.head, membershipAt: context.membershipAt,
                devices: devices, expectedOwnerScopeId: expectedOwnerScopeId, messageCount: context.messageCount,
                force: forced
            )
            switch result {
            case .adopted: forced = false; continue
            case .needsMembershipSync:
                if case .failure(let error) = await syncer.sync(
                    conversationId: conversationId, isGroup: isGroup, devices: devices, expectedOwnerScopeId: expectedOwnerScopeId
                ) { return .failure(error) }
            case .upToDate, .rotated, .membersNotTrusted, .failure:
                break rounds
            }
        }
        updateMirror(conversationId: conversationId, isGroup: isGroup, devices: devices, generation: mirrorGeneration)
        return result
    }

    // MARK: Aides

    private struct MembershipContext {
        let head: E2EEV2MembershipState
        let membershipAt: (Int) -> E2EEV2MembershipState?
        let messageCount: Int
    }

    /// Tête de la chaîne gardée, déjà vérifiée, et messages acceptés sous
    /// l'époque courante (§3.3).
    private static func readsTextV2(_ devices: [E2EEV2CertifiedDevice], userId: String) -> Bool {
        guard let common = E2EEV2CertifiedDeviceSet(devicesByUser: [userId: devices], refusals: [:])
            .capabilityIntersection(nowMs: Int64(Date().timeIntervalSince1970 * 1_000), excludesWeb: false)
        else { return false }
        return common.envelopeVersions.contains("2") && common.payloadVersions.contains("2") && common.kinds.contains("TEXT")
    }

    private func membershipContext(conversationId: String, isGroup: Bool) throws -> MembershipContext {
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot(),
              let genesis = try stateStore.genesis(conversationId: conversationId, ownerNamespace: session.ownerNamespace)
        else { throw E2EEV2ConversationStateStore.Failure.invalidRecord }
        let chain = try stateStore.membershipChain(conversationId: conversationId, ownerNamespace: session.ownerNamespace)
        let replay = { (changes: [E2EEV2SignedString]) throws -> E2EEV2MembershipState in
            try E2EEV2MembershipChain.apply(
                changes, conversationId: conversationId, isGroup: isGroup, genesisLength: genesis.membershipChangeNumber,
                verifiedCount: chain.count
            ) { _, _ in nil }
        }
        let current = try stateStore.currentEpoch(conversationId: conversationId, ownerNamespace: session.ownerNamespace)
        let count = try current.map { epoch in
            try ledgerStore.update(conversationId: conversationId, ownerScopeId: session.ownerScopeId) {
                $0.acceptedCount(epochNumber: epoch.epochNumber)
            }
        } ?? 0
        return MembershipContext(
            head: try replay(chain),
            membershipAt: { number in
                guard number >= genesis.membershipChangeNumber, number <= chain.count else { return nil }
                return try? replay(Array(chain.prefix(number)))
            },
            messageCount: count
        )
    }

    /// Réécrit l'entrée du miroir après une opération réussie, tant que ce
    /// compte est courant et membre, et qu'aucune opération n'a commencé
    /// depuis ; sinon elle reste retirée, ou part avec ce que l'extension a
    /// montré si la conversation est quittée.
    private func updateMirror(conversationId: String, isGroup: Bool, devices: E2EEV2CertifiedDeviceSet, generation: UInt64?) {
        guard let notificationMirror, let generation else { return }
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot(), session.isCurrent,
              let context = try? membershipContext(conversationId: conversationId, isGroup: isGroup) else {
            notificationMirror.remove(conversationId)
            return
        }
        guard context.head.members.contains(ownUserId(session.ownerScopeId)) else {
            notificationMirror.forget(conversationId)
            return
        }
        notificationMirror.update(
            conversationId: conversationId, devices: devices, latestMemberIds: context.head.members, session: session,
            generation: generation
        )
    }

    /// Preuve SIGNÉE, gardée sur l'appareil, que ce compte n'est plus membre : il
    /// l'était à la genèse et la chaîne vérifiée se termine sans lui (LEAVE signé
    /// ou REMOVE par un admin). Une réponse 404 seule n'est que la parole du
    /// serveur : sans cette preuve, rien ne s'efface tout seul (choix d'Alexandre
    /// du 09/11, cmw9cache0local0jamais0ef1).
    func storedChainProvesDeparture(conversationId: String, isGroup: Bool, expectedOwnerScopeId: String) -> Bool {
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot(), session.isCurrent,
              session.ownerScopeId == expectedOwnerScopeId,
              let genesis = try? stateStore.genesis(conversationId: conversationId, ownerNamespace: session.ownerNamespace),
              let context = try? membershipContext(conversationId: conversationId, isGroup: isGroup),
              let atGenesis = context.membershipAt(genesis.membershipChangeNumber)
        else { return false }
        let me = ownUserId(session.ownerScopeId)
        return atGenesis.members.contains(me) && !context.head.members.contains(me)
    }

    /// La tête de la chaîne signée gardée n'a plus ce compte parmi les membres.
    /// `false` si la chaîne est illisible : dans le doute, rien ne s'efface.
    func storedChainHeadExcludesMe(conversationId: String, isGroup: Bool, expectedOwnerScopeId: String) -> Bool {
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot(), session.isCurrent,
              session.ownerScopeId == expectedOwnerScopeId,
              let context = try? membershipContext(conversationId: conversationId, isGroup: isGroup)
        else { return false }
        return !context.head.members.contains(ownUserId(session.ownerScopeId))
    }

    /// Efface de cet appareil les messages déchiffrés gardés d'une conversation
    /// et ce que l'extension de notification en a montré. Irréversible.
    func eraseStoredMessages(conversationId: String, expectedOwnerScopeId: String) throws {
        try messageStore.remove(conversationId: conversationId, ownerScopeId: expectedOwnerScopeId)
        notificationMirror?.forget(conversationId)
    }

    private func ownUserId(_ ownerScopeId: String) -> String {
        String(ownerScopeId.dropFirst("user:".count))
    }

    private func nowMs() -> Int64 {
        Int64(now().timeIntervalSince1970 * 1_000)
    }

    private func localError(_ message: String) -> E2EEV2TransportFailure {
        .init(kind: .localState, message: message)
    }
}
