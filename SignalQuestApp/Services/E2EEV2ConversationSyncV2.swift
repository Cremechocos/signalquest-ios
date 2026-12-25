import CryptoKit
import Foundation
import os

/// Réponses des routes de réception v2 (proposition iOS, E.2).
enum E2EEV2MembershipContractV2 {
    static let pageLimit = 100

    /// `{changes: [{change, signatureB64}], hasMore}`.
    static func parsePage(_ data: Data) -> (changes: [E2EEV2SignedString], hasMore: Bool)? {
        guard let root = E2EEV2EpochContractV2.object(data), Set(root.keys) == ["changes", "hasMore"],
              let items = root["changes"]?.arrayValue, items.count <= pageLimit,
              let hasMore = root["hasMore"]?.boolValue else { return nil }
        let changes = items.compactMap(E2EEV2MembershipChange.signed(from:))
        // Une page vide qui en annonce d'autres bouclerait.
        guard changes.count == items.count, !(hasMore && changes.isEmpty) else { return nil }
        return (changes, hasMore)
    }

    /// `{epochNumber, manifest: {manifest, signatureB64, recipients}}`, entiers en chaînes.
    static func parseManifest(_ data: Data, epochNumber: Int) -> (manifest: E2EEV2SignedString, recipients: [String])? {
        guard let root = E2EEV2EpochContractV2.object(data), Set(root.keys) == ["epochNumber", "manifest"],
              root["epochNumber"]?.stringValue == String(epochNumber) else {
            return nil
        }
        return root["manifest"].flatMap(E2EEV2EpochManifest.signed(from:))
    }
}

enum E2EEV2ConversationSyncResult: Sendable, Equatable {
    case upToDate(epochNumber: Int)
    case received(epochNumber: Int)
    /// Cet appareil n'est pas encore destinataire : il le sera à la prochaine
    /// époque, qu'un autre membre crée (§3.2).
    case waitingForEpoch
    case failure(E2EEV2TransportFailure)
}

/// Réception d'une conversation v2 par un membre (§3.4, §3.5, §12) : chaîne
/// d'appartenance relue et gardée ; genèse vérifiée sur le manifeste de
/// l'époque 1, qui rend la conversation v2 pour toujours ; époque courante
/// vérifiée comme un destinataire, puis gardée.
final class E2EEV2ConversationSyncV2: @unchecked Sendable {
    static let maxPages = 20
    /// Nombre d'époques sautées relues, les plus récentes d'abord retenues : au-delà, les plus
    /// anciennes ne s'ouvrent plus ici. Le web en relit 32 à la découverte et 20 à la reprise.
    static let maxSkippedEpochs = 32

    private let transport: E2EEV2APITransport
    private let identityStore: E2EEV2DeviceIdentityStore
    private let keyStore: E2EEV2EpochKeyStore
    private let stateStore: E2EEV2ConversationStateStore
    private let expectedSession: LocalAccountSession?
    private let now: @Sendable () -> Date
    /// Certificats v2 des comptes nommés (E2EE-AUTO §12, avant l'étape 5) :
    /// lus seulement pour un signataire absent d'un journal vérifié.
    private let legacySigners: (@Sendable ([String]) async -> E2EEV2CertifiedDeviceSet?)?

    init(
        api: APIClient,
        identityStore: E2EEV2DeviceIdentityStore = E2EEV2DeviceIdentityStore(),
        keyStore: E2EEV2EpochKeyStore = E2EEV2EpochKeyStore(),
        stateStore: E2EEV2ConversationStateStore = E2EEV2ConversationStateStore(),
        expectedSession: LocalAccountSession? = nil,
        legacySigners: (@Sendable ([String]) async -> E2EEV2CertifiedDeviceSet?)? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.legacySigners = legacySigners
        self.identityStore = identityStore
        self.keyStore = keyStore
        self.stateStore = stateStore
        self.expectedSession = expectedSession
        self.now = now
        transport = E2EEV2APITransport(api: api, identityStore: identityStore)
    }

    /// Auteurs (compte, appareil) des changements d'appartenance.
    static func actors(_ changes: [E2EEV2SignedString]) -> [(String, String)] {
        changes.compactMap {
            guard let f = E2EEV2Canonical.split($0.canonical, tag: E2EEV2MembershipChange.tag, version: "1", fieldCount: 10)
            else { return nil }
            return (f[6], f[7])
        }
    }

    /// Les certificats v2 des comptes dont un signataire manque au journal,
    /// lus une fois par relève et joints à l'ensemble.
    private func withLegacySigners(
        _ signers: [(String, String)], devices: E2EEV2CertifiedDeviceSet
    ) async -> E2EEV2CertifiedDeviceSet {
        let users = Set(signers.filter { devices.needsLegacySigner(userId: $0.0, deviceId: $0.1) }.map(\.0))
        guard let legacySigners, !users.isEmpty, let read = await legacySigners(users.sorted()) else { return devices }
        var merged = devices
        for user in users { merged.legacyDevicesByUser[user] = read.devicesByUser[user] ?? [] }
        return merged
    }

    /// `devices` couvre chaque auteur de la chaîne, anciens membres compris : un
    /// changement signé par un appareil inconnu de l'annuaire fait échouer la
    /// relecture, fermée par défaut.
    ///
    /// `reopenKeyOfEpoch` : l'époque courante gardée est celle-ci et son coffre n'en a
    /// plus la clé (epoch-key-missing-v1) ; si le serveur sert encore l'enveloppe de cet
    /// appareil pour elle, elle est rouverte avec les mêmes vérifications que d'habitude
    /// et sa clé gardée à nouveau. Sinon, rien ne change.
    func sync(
        conversationId: String,
        isGroup: Bool,
        devices: E2EEV2CertifiedDeviceSet,
        expectedOwnerScopeId: String,
        reopenKeyOfEpoch: Int? = nil
    ) async -> E2EEV2ConversationSyncResult {
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot(), session.isCurrent,
              session.ownerScopeId == expectedOwnerScopeId, expectedOwnerScopeId.hasPrefix("user:"),
              E2EEV2Canonical.isOpaque(conversationId) else {
            return .failure(localError("invalid-e2ee-sync-scope"))
        }
        let ownerNamespace = session.ownerNamespace
        guard let device = try? identityStore.load(ownerNamespace: ownerNamespace),
              let known = try? stateStore.membershipChain(conversationId: conversationId, ownerNamespace: ownerNamespace)
        else { return .failure(localError("e2ee-sync-state-unavailable")) }
        let bound = transport.bound(to: session)
        let base = "/api/e2ee/v2/conversations/\(conversationId)"
        let signingKey = { (userId: String, deviceId: String) in devices.signingKey(userId: userId, deviceId: deviceId) }

        // 1. La suite de la chaîne d'appartenance.
        var fresh: [E2EEV2SignedString] = []
        pages: for _ in 0..<Self.maxPages {
            switch await bound.getJSON(
                path: "\(base)/membership",
                query: [URLQueryItem(name: "after", value: String(known.count + fresh.count))],
                expectedOwnerScopeId: expectedOwnerScopeId, capabilitySet: .message
            ) {
            case .failure(let error): return .failure(error)
            case .success(let data, _, _):
                guard let page = E2EEV2MembershipContractV2.parsePage(data) else {
                    return .failure(localError("invalid-e2ee-membership-page"))
                }
                fresh += page.changes
                if !page.hasMore { break pages }
            }
        }
        let all = known + fresh
        // Auteurs et cibles des changements nouveaux (toute la chaîne, créateur
        // compris, à la découverte) que l'annuaire n'a pas encore lus, par exemple
        // partis du groupe : nommés pour relecture, comme le serveur le ferait,
        // plutôt qu'un échec de vérification. La chaîne gardée, déjà vérifiée,
        // n'exige pas de relire ses anciens auteurs.
        var unread = Set<String>()
        for change in fresh {
            guard let fields = E2EEV2Canonical.split(change.canonical, tag: E2EEV2MembershipChange.tag, version: "1", fieldCount: 10)
            else { continue }
            for userId in [fields[5], fields[6]] where E2EEV2Canonical.isOpaque(userId)
                && devices.devicesByUser[userId] == nil && devices.refusals[userId] == nil {
                unread.insert(userId)
            }
        }
        if !unread.isEmpty {
            return .failure(E2EEV2TransportFailure(
                kind: .localState, code: "E2EE_DEVICE_LIST_STALE", message: "e2ee-membership-authors-unread",
                details: ["userIds": .array(unread.sorted().map { .string($0) })]
            ))
        }

        // 2. La genèse : vérifiée une fois sur le manifeste de l'époque 1, puis
        //    revérifiée à chaque passage (longueur, condensat, auteur). Rien
        //    n'est écrit avant que toute la chaîne soit relue.
        let genesis: E2EEV2ConversationStateStore.Genesis
        let isNewGenesis: Bool
        // Signataires absents du journal : leurs certificats v2, lus au besoin.
        var signers = devices
        func chainKey(_ userId: String, _ deviceId: String) -> P256.Signing.PublicKey? {
            signers.priorSigningKey(userId: userId, deviceId: deviceId)
        }
        do {
            if let recorded = try stateStore.genesis(conversationId: conversationId, ownerNamespace: ownerNamespace) {
                genesis = recorded
                isNewGenesis = false
                signers = await withLegacySigners(Self.actors(fresh), devices: signers)
            } else {
                let data: Data
                switch await bound.getJSON(
                    path: "\(base)/epochs/1/manifest", expectedOwnerScopeId: expectedOwnerScopeId, capabilitySet: .message
                ) {
                case .failure(let error): return .failure(error)
                case .success(let value, _, _): data = value
                }
                guard let served = E2EEV2MembershipContractV2.parseManifest(data, epochNumber: 1) else {
                    return .failure(localError("invalid-e2ee-genesis-manifest"))
                }
                let fields = served.manifest.canonical.components(separatedBy: "\n")
                guard fields.count == 13 else { return .failure(localError("invalid-e2ee-genesis-manifest")) }
                signers = await withLegacySigners([(fields[4], fields[5])] + Self.actors(all), devices: signers)
                guard let creatorKey = chainKey(fields[4], fields[5]) else {
                    return .failure(localError("invalid-e2ee-genesis-manifest"))
                }
                let manifest = try E2EEV2EpochManifest.verify(
                    served.manifest, recipients: served.recipients, creatorSigningKey: creatorKey
                )
                guard manifest.conversationId == conversationId, manifest.epochNumber == 1,
                      all.count >= manifest.membershipChangeNumber else {
                    return .failure(localError("invalid-e2ee-genesis-manifest"))
                }
                _ = try E2EEV2EpochBinding.verifyGenesis(
                    manifest, recipients: served.recipients, chain: Array(all.prefix(manifest.membershipChangeNumber)),
                    isGroup: isGroup, signingKey: chainKey
                )
                genesis = .init(
                    conversationId: conversationId, creatorUserId: manifest.creatorUserId,
                    creatorDeviceId: manifest.creatorDeviceId,
                    manifestDigest: E2EEV2Canonical.sha256B64URL(Data(served.manifest.canonical.utf8)),
                    membershipChangeNumber: manifest.membershipChangeNumber,
                    membershipDigest: manifest.membershipDigest,
                    recordedAtMs: Int64(now().timeIntervalSince1970 * 1_000)
                )
                isNewGenesis = true
            }
            guard all.count >= genesis.membershipChangeNumber,
                  E2EEV2MembershipChange.digest(of: all[genesis.membershipChangeNumber - 1].canonical) == genesis.membershipDigest
            else { return .failure(localError("invalid-e2ee-membership")) }
            // Toute la chaîne est relue, la suite comprise ; la partie déjà
            // gardée l'a été vérifiée, sans dépendre de l'annuaire du jour.
            let head = try E2EEV2MembershipChain.apply(
                all, conversationId: conversationId, isGroup: isGroup, genesisLength: genesis.membershipChangeNumber,
                verifiedCount: known.count, signingKey: chainKey
            )
            guard head.genesisActor == E2EEV2MembershipChain.Actor(userId: genesis.creatorUserId, deviceId: genesis.creatorDeviceId)
            else { return .failure(localError("invalid-e2ee-membership")) }
            // Chaîne d'abord, genèse ensuite : une genèse n'est jamais gardée
            // sans la chaîne qui la porte.
            try stateStore.appendMembership(fresh, conversationId: conversationId, ownerNamespace: ownerNamespace)
            if isNewGenesis { try stateStore.record(genesis, ownerNamespace: ownerNamespace) }
        } catch {
            return .failure(localError("invalid-e2ee-membership"))
        }
        guard session.isCurrent else { return .failure(localError("e2ee-session-changed")) }

        // 3. L'époque courante, et celles qu'elle a sautées depuis la dernière
        //    relue : leurs messages en vol se lisent encore (§3.4, E.2).
        let served: E2EEV2EpochContractV2.Current
        switch await bound.getJSON(
            path: "\(base)/epochs/current", expectedOwnerScopeId: expectedOwnerScopeId, capabilitySet: .message
        ) {
        case .failure(let error) where error.statusCode == 404 && error.code == "E2EE_EPOCH_ENVELOPE_NOT_FOUND":
            return .waitingForEpoch
        case .failure(let error): return .failure(error)
        case .success(let value, _, _):
            guard let parsed = E2EEV2EpochContractV2.parseCurrent(value, conversationId: conversationId) else {
                return .failure(localError("invalid-e2ee-current-epoch"))
            }
            served = parsed
        }
        // Créateur d'une époque non marquée absent du journal : ses certificats v2 (§12).
        let creator = served.manifest.canonical.components(separatedBy: "\n")
        if !served.accepted.e2eeAuto, creator.count == 13 {
            signers = await withLegacySigners([(creator[4], creator[5])], devices: signers)
        }
        let epochSigners = signers
        let knownEpoch: E2EEV2ConversationStateStore.CurrentEpoch?
        do {
            knownEpoch = try stateStore.currentEpoch(conversationId: conversationId, ownerNamespace: ownerNamespace)
        } catch {
            return .failure(localError("e2ee-sync-state-unavailable"))
        }
        let reopening = reopenKeyOfEpoch != nil && reopenKeyOfEpoch == knownEpoch?.epochNumber
            && served.accepted.epochNumber == knownEpoch?.epochNumber && served.envelope != nil
            && served.accepted.epochId == knownEpoch?.epochId
        if let knownEpoch, !reopening, served.accepted.epochNumber <= knownEpoch.epochNumber {
            // Accusé perdu, du créateur comme d'un destinataire : le serveur sert
            // encore notre enveloppe d'une époque dont la clé est gardée. L'accusé,
            // idempotent, se rejoue à chaque relève jusqu'à `envelope: null` (E.2, v0.4.26).
            if served.envelope != nil, served.accepted.epochNumber == knownEpoch.epochNumber,
               served.accepted.epochId == knownEpoch.epochId, session.isCurrent {
                _ = await bound.postJSON(
                    path: "\(base)/epochs/\(knownEpoch.epochNumber)/ack", body: Data(),
                    expectedOwnerScopeId: expectedOwnerScopeId, capabilitySet: .message
                )
            }
            return .upToDate(epochNumber: knownEpoch.epochNumber)
        }
        let membershipAt = { (number: Int) -> E2EEV2MembershipState? in
            guard number >= genesis.membershipChangeNumber, number <= all.count else { return nil }
            return try? E2EEV2MembershipChain.apply(
                Array(all.prefix(number)), conversationId: conversationId, isGroup: isGroup,
                genesisLength: genesis.membershipChangeNumber, verifiedCount: all.count, signingKey: signingKey
            )
        }
        if reopening, let knownEpoch {
            switch E2EEV2EpochVerifierV2.open(
                served, conversationId: conversationId, ownUserId: String(expectedOwnerScopeId.dropFirst("user:".count)),
                ownDeviceId: device.deviceId, genesis: genesis,
                previousMembershipChangeNumber: knownEpoch.membershipChangeNumber, devices: epochSigners,
                membershipAt: membershipAt,
                firstAutoEpochNumber: E2EEAutoConversationMarkers().guardNumber(
                    local: knownEpoch.firstAutoEpochNumber, conversationId: conversationId, ownerScopeId: expectedOwnerScopeId
                ),
                nowMs: nowMs(),
                unwrap: { [identityStore] in try identityStore.unwrapEpochKey(delivery: $0, ownerNamespace: ownerNamespace) }
            ) {
            case .needsMembershipSync: return .failure(localError("e2ee-membership-behind"))
            case .logBehind(let userIds): return .failure(E2EEV2EpochVerifierV2.logBehindFailure(userIds, devices: devices))
            case .notRecipient, .invalid: return .upToDate(epochNumber: knownEpoch.epochNumber)
            case .opened(var epochKey, let manifest, _, let use):
                defer { epochKey.resetBytes(in: 0..<epochKey.count) }
                // Même engagement que l'époque gardée, et utilisable pour l'envoi : sinon la clé ne revient pas.
                guard use == .send, knownEpoch.keyCommitmentB64 == nil || manifest.keyCommitmentB64 == knownEpoch.keyCommitmentB64 else {
                    return .upToDate(epochNumber: knownEpoch.epochNumber)
                }
                guard (try? keyStore.put(
                    recordInput: .init(
                        conversationId: conversationId, epochId: served.accepted.epochId,
                        epochNumber: served.accepted.epochNumber, keyCommitmentB64: manifest.keyCommitmentB64
                    ),
                    epochKey: epochKey, ownerNamespace: ownerNamespace, expectedSession: session
                )) == true else { return .failure(localError("e2ee-received-epoch-storage-failed")) }
                if session.isCurrent {
                    _ = await bound.postJSON(
                        path: "\(base)/epochs/\(manifest.epochNumber)/ack", body: Data(),
                        expectedOwnerScopeId: expectedOwnerScopeId, capabilitySet: .message
                    )
                }
                return .received(epochNumber: manifest.epochNumber)
            }
        }
        // Époques dont la clé vient d'être gardée : accusées en fin de relève (E.2).
        var kept: [Int] = []
        let open = { (epoch: E2EEV2EpochContractV2.Current) -> E2EEV2ConversationSyncResult? in
            let previous = try? self.stateStore.currentEpoch(conversationId: conversationId, ownerNamespace: ownerNamespace)
            switch E2EEV2EpochVerifierV2.open(
                epoch, conversationId: conversationId, ownUserId: String(expectedOwnerScopeId.dropFirst("user:".count)),
                ownDeviceId: device.deviceId, genesis: genesis,
                previousMembershipChangeNumber: previous?.membershipChangeNumber, devices: epochSigners,
                membershipAt: membershipAt,
                firstAutoEpochNumber: E2EEAutoConversationMarkers().guardNumber(
                    local: previous?.firstAutoEpochNumber, conversationId: conversationId, ownerScopeId: expectedOwnerScopeId
                ),
                nowMs: Int64(self.now().timeIntervalSince1970 * 1_000),
                unwrap: { [identityStore = self.identityStore] in
                    try identityStore.unwrapEpochKey(delivery: $0, ownerNamespace: ownerNamespace)
                }
            ) {
            case .notRecipient:
                return .waitingForEpoch
            case .needsMembershipSync:
                return .failure(self.localError("e2ee-membership-behind"))
            case .invalid:
                return .failure(self.localError("invalid-e2ee-current-epoch"))
            case .logBehind(let userIds):
                return .failure(E2EEV2EpochVerifierV2.logBehindFailure(userIds, devices: devices))
            case .opened(var epochKey, let manifest, let state, let use):
                defer { epochKey.resetBytes(in: 0..<epochKey.count) }
                guard E2EEV2EpochVerifierV2.keep(
                    epochKey: epochKey, accepted: epoch.accepted, conversationId: conversationId,
                    commitment: manifest.keyCommitmentB64, membership: state, recipients: epoch.recipients,
                    createdAtMs: manifest.createdAtMs, acceptedAtMs: Int64(self.now().timeIntervalSince1970 * 1_000),
                    session: session, keyStore: self.keyStore, stateStore: self.stateStore,
                    e2eeAuto: epoch.accepted.e2eeAuto, use: use
                ) else { return .failure(self.localError("e2ee-received-epoch-storage-failed")) }
                kept.append(manifest.epochNumber)
                return nil
            }
        }
        // Époques sautées, dans l'ordre. Celle dont l'appareil n'est pas
        // destinataire ne se lit pas : ses messages non plus. À la découverte
        // d'une conversation (aucune époque connue ici), les époques antérieures
        // dont il est destinataire s'ouvrent aussi : un groupe renouvelé avant la
        // première relève garde ses premiers messages lisibles (§3.4).
        let firstMissing = max(
            knownEpoch.map { $0.epochNumber + 1 } ?? 1, served.accepted.epochNumber - Self.maxSkippedEpochs
        )
        for number in firstMissing..<max(firstMissing, served.accepted.epochNumber) {
            switch await bound.getJSON(
                path: "\(base)/epochs/\(number)", expectedOwnerScopeId: expectedOwnerScopeId, capabilitySet: .message
            ) {
            case .failure(let error) where error.statusCode == 404 && error.code == "E2EE_EPOCH_ENVELOPE_NOT_FOUND":
                continue
            case .failure(let error): return .failure(error)
            case .success(let value, _, _):
                guard let skipped = E2EEV2EpochContractV2.parseCurrent(value, conversationId: conversationId),
                      skipped.accepted.epochNumber == number else {
                    return .failure(localError("invalid-e2ee-current-epoch"))
                }
                if let result = open(skipped), result != .waitingForEpoch { return result }
            }
        }
        guard session.isCurrent else { return .failure(localError("e2ee-session-changed")) }
        let result = open(served) ?? .received(epochNumber: served.accepted.epochNumber)
        // Accusé une fois la clé gardée : le serveur passe l'enveloppe en ligne
        // témoin (§2.6). Sans effet sur le résultat : un accusé perdu se refait.
        for number in kept where session.isCurrent {
            _ = await bound.postJSON(
                path: "\(base)/epochs/\(number)/ack", body: Data(),
                expectedOwnerScopeId: expectedOwnerScopeId, capabilitySet: .message
            )
        }
        return result
    }

    /// Clés d'époque restaurées depuis la sauvegarde (§2.8) : chacune n'est
    /// confirmée que par le manifeste signé de son époque, vérifié comme à la
    /// synchro (créateur certifié, liaison à la chaîne gardée, ce compte parmi
    /// les destinataires) ; un autre engagement l'efface. L'époque confirmée
    /// est acceptée maintenant, comme à la découverte (§3.4), puis
    /// `beforeConfirming` passe (la relecture due) avant que la clé serve :
    /// un arrêt entre les deux refait le tout. Sans manifeste vérifiable, la
    /// clé reste provisoire et n'est redemandée qu'après un délai, ou une
    /// nouvelle restauration ou époque. Rend le nombre de clés confirmées.
    func confirmRestoredEpochs(
        conversationId: String,
        isGroup: Bool,
        devices: E2EEV2CertifiedDeviceSet,
        expectedOwnerScopeId: String,
        beforeConfirming: () throws -> Void = {}
    ) async -> Int {
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot(), session.isCurrent,
              session.ownerScopeId == expectedOwnerScopeId, expectedOwnerScopeId.hasPrefix("user:"),
              E2EEV2Canonical.isOpaque(conversationId) else { return 0 }
        let ownerNamespace = session.ownerNamespace
        let ownUserId = String(expectedOwnerScopeId.dropFirst("user:".count))
        let current = try? stateStore.currentEpoch(conversationId: conversationId, ownerNamespace: ownerNamespace)
        let attempt = RestoredAttempt(
            generation: E2EEV2EpochKeyStore.restoredGeneration, currentEpoch: current?.epochNumber, atMs: nowMs()
        )
        let attemptKey = ownerNamespace + "|" + conversationId
        if let last = restoredAttempts.withLock({ $0[attemptKey] }), last.generation == attempt.generation,
           last.currentEpoch == attempt.currentEpoch, !last.pending || attempt.atMs - last.atMs < Self.restoredRetryMs {
            return 0
        }
        var confirmed = 0
        // Une tentative n'est retenue que sur un coffre lisible : verrouillé,
        // la relève suivante retente.
        defer {
            let left = try? keyStore.restoredEpochNumbers(conversationId: conversationId, ownerNamespace: ownerNamespace)
            restoredAttempts.withLock { $0[attemptKey] = left.map { attempt.with(pending: !$0.isEmpty) } }
        }
        guard let restored = try? keyStore.restoredEpochNumbers(conversationId: conversationId, ownerNamespace: ownerNamespace),
              !restored.isEmpty, let current,
              let genesis = try? stateStore.genesis(conversationId: conversationId, ownerNamespace: ownerNamespace),
              let chain = try? stateStore.membershipChain(conversationId: conversationId, ownerNamespace: ownerNamespace)
        else { return 0 }
        let bound = transport.bound(to: session)
        for number in restored where number < current.epochNumber {
            guard session.isCurrent,
                  let accepted = try? stateStore.acceptedEpochs(conversationId: conversationId, ownerNamespace: ownerNamespace)
            else { break }
            // Plus ancienne que toute la liste pleine : elle n'y tiendrait pas.
            if accepted.count >= E2EEV2ConversationStateStore.acceptedEpochLimit,
               number < accepted.first?.epochNumber ?? 0 { continue }
            guard let (manifest, state, recipients) = await pastManifest(
                number, conversationId: conversationId, isGroup: isGroup, devices: devices, genesis: genesis, chain: chain,
                accepted: accepted, current: current, bound: bound, expectedOwnerScopeId: expectedOwnerScopeId
            ), recipients.contains(where: { $0.userId == ownUserId }) else { continue }
            guard session.isCurrent else { break }
            do {
                let held = try keyStore.loadEpoch(
                    conversationId: conversationId, epochNumber: number, ownerNamespace: ownerNamespace, includeRestored: true
                )
                // Engagement identique : époque acceptée, relecture due, puis
                // clé confirmée, dans cet ordre. Sinon, la clé est effacée.
                if held?.keyCommitmentB64 == manifest.keyCommitmentB64 {
                    try stateStore.acceptPastEpoch(
                        .init(
                            epochNumber: number, membershipChangeNumber: state.changeNumber,
                            memberIds: state.members.sorted(), acceptedAtMs: nowMs()
                        ),
                        conversationId: conversationId, ownerNamespace: ownerNamespace
                    )
                    try beforeConfirming()
                }
                if try keyStore.settleRestored(
                    conversationId: conversationId, epochNumber: number, keyCommitmentB64: manifest.keyCommitmentB64,
                    ownerNamespace: ownerNamespace, expectedSession: session
                ) { confirmed += 1 }
            } catch {
                continue
            }
        }
        return confirmed
    }

    private typealias PastManifest = (
        manifest: E2EEV2EpochManifest, state: E2EEV2MembershipState, recipients: [E2EEV2EpochManifest.Recipient]
    )

    /// Manifeste signé d'une époque passée, vérifié comme à la synchro : créateur certifié, genèse,
    /// liaison à la chaîne gardée, entre les états des époques voisines déjà acceptées. nil : manquant,
    /// refusé, ou lecture en panne.
    private func pastManifest(
        _ number: Int, conversationId: String, isGroup: Bool, devices: E2EEV2CertifiedDeviceSet,
        genesis: E2EEV2ConversationStateStore.Genesis, chain: [E2EEV2SignedString],
        accepted: [E2EEV2ConversationStateStore.AcceptedEpoch], current: E2EEV2ConversationStateStore.CurrentEpoch,
        bound: E2EEV2APITransport, expectedOwnerScopeId: String
    ) async -> PastManifest? {
        guard case .success(let data, _, _) = await bound.getJSON(
            path: "/api/e2ee/v2/conversations/\(conversationId)/epochs/\(number)/manifest",
            expectedOwnerScopeId: expectedOwnerScopeId, capabilitySet: .message
        ), let served = E2EEV2MembershipContractV2.parseManifest(data, epochNumber: number) else { return nil }
        let fields = served.manifest.canonical.components(separatedBy: "\n")
        // Les époques voisines déjà acceptées encadrent son état d'appartenance.
        let previous = accepted.last(where: { $0.epochNumber < number })?.membershipChangeNumber
        let next = accepted.first(where: { $0.epochNumber > number })?.membershipChangeNumber
            ?? current.membershipChangeNumber
        // Créateur actif, ou révoqué après l'heure signée du manifeste (règle du 15/12).
        guard fields.count == 13, E2EEV2Canonical.isDecimal(fields[12]), let createdAtMs = Int64(fields[12]),
              let creatorKey = devices.signer(userId: fields[4], deviceId: fields[5], signedAtMs: createdAtMs)?.signingKey,
              let manifest = try? E2EEV2EpochManifest.verify(
                  served.manifest, recipients: served.recipients, creatorSigningKey: creatorKey
              ),
              manifest.conversationId == conversationId, manifest.epochNumber == number,
              number != 1 || E2EEV2Canonical.sha256B64URL(Data(served.manifest.canonical.utf8)) == genesis.manifestDigest,
              manifest.membershipChangeNumber >= genesis.membershipChangeNumber,
              manifest.membershipChangeNumber <= min(next, chain.count),
              let state = try? E2EEV2MembershipChain.apply(
                  Array(chain.prefix(manifest.membershipChangeNumber)), conversationId: conversationId, isGroup: isGroup,
                  genesisLength: genesis.membershipChangeNumber, verifiedCount: manifest.membershipChangeNumber,
                  signingKey: { _, _ in nil }
              ),
              (try? E2EEV2EpochBinding.check(
                  manifest, recipients: served.recipients, state: state,
                  genesisLength: genesis.membershipChangeNumber, previousMembershipChangeNumber: previous
              )) != nil else { return nil }
        return (manifest, state, served.recipients.compactMap(E2EEV2EpochManifest.Recipient.parse))
    }

    /// E2EE-AUTO §7.9, point 4 : une époque sautée, dont le serveur ne sert aucune clé à cet appareil,
    /// était-elle pour lui ? `concernsThisDevice` faux : il est prouvé que ce compte n'était pas membre et
    /// que l'appareil n'en est pas destinataire, pour la clé de ce manifeste seulement. Vrai : elle l'était,
    /// et son absence reste signalée. nil : rien n'est prouvé (manifeste manquant, refusé, journal en retard
    /// ou panne), à retenter.
    func skippedEpoch(
        _ number: Int,
        conversationId: String,
        isGroup: Bool,
        devices: E2EEV2CertifiedDeviceSet,
        expectedOwnerScopeId: String
    ) async -> (concernsThisDevice: Bool, keyCommitmentB64: String)? {
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot(), session.isCurrent,
              session.ownerScopeId == expectedOwnerScopeId, expectedOwnerScopeId.hasPrefix("user:"),
              E2EEV2Canonical.isOpaque(conversationId) else { return nil }
        let ownerNamespace = session.ownerNamespace
        let ownUserId = String(expectedOwnerScopeId.dropFirst("user:".count))
        guard let device = try? identityStore.load(ownerNamespace: ownerNamespace),
              let current = try? stateStore.currentEpoch(conversationId: conversationId, ownerNamespace: ownerNamespace),
              number < current.epochNumber,
              let genesis = try? stateStore.genesis(conversationId: conversationId, ownerNamespace: ownerNamespace),
              let chain = try? stateStore.membershipChain(conversationId: conversationId, ownerNamespace: ownerNamespace),
              let accepted = try? stateStore.acceptedEpochs(conversationId: conversationId, ownerNamespace: ownerNamespace),
              let (manifest, state, recipients) = await pastManifest(
                  number, conversationId: conversationId, isGroup: isGroup, devices: devices, genesis: genesis, chain: chain,
                  accepted: accepted, current: current, bound: transport.bound(to: session),
                  expectedOwnerScopeId: expectedOwnerScopeId
              ) else { return nil }
        // Époque marquée : ses destinataires face aux journaux des membres (§7.1).
        let firstAuto = E2EEAutoConversationMarkers().guardNumber(
            local: current.firstAutoEpochNumber, conversationId: conversationId, ownerScopeId: expectedOwnerScopeId
        )
        if let firstAuto, number >= firstAuto {
            guard E2EEAutoEpoch.checkManifest(
                createdAtMs: manifest.createdAtMs, excludesWeb: manifest.excludesWeb, memberUserIds: Array(state.members),
                recipients: recipients, accounts: devices.logAccounts,
                correctedNowMs: nowMs() + (devices.logClockOffsetMs ?? 0),
                ownManifest: manifest.creatorUserId == ownUserId && manifest.creatorDeviceId == device.deviceId, refreshed: false
            ) == .adoptable else { return nil }
        }
        return (
            state.members.contains(ownUserId) || recipients.contains { $0.deviceId == device.deviceId }, manifest.keyCommitmentB64
        )
    }

    /// Dernière confirmation tentée par conversation, en mémoire.
    private struct RestoredAttempt {
        let generation: Int
        let currentEpoch: Int?
        let atMs: Int64
        var pending = true

        func with(pending: Bool) -> RestoredAttempt {
            var copy = self
            copy.pending = pending
            return copy
        }
    }

    /// Une clé encore invérifiable n'est redemandée qu'après ce délai.
    static let restoredRetryMs: Int64 = 15 * 60 * 1_000
    private let restoredAttempts = OSAllocatedUnfairLock<[String: RestoredAttempt]>(initialState: [:])

    private func nowMs() -> Int64 { Int64(now().timeIntervalSince1970 * 1_000) }

    private func localError(_ message: String) -> E2EEV2TransportFailure {
        .init(kind: .localState, message: message)
    }
}
