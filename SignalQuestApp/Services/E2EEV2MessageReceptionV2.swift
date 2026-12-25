import CryptoKit
import Foundation

/// Registre des messages v2 reçus dans une conversation (§4.2, §4.3) :
/// identités récentes et leur enveloppe, compteurs vus par appareil, et
/// identités en équivoque, jamais affichées. Seul un message authentique
/// (signature et déchiffrement vérifiés) y entre.
struct E2EEV2MessageLedgerV2: Codable, Equatable, Sendable {
    static let recentLimit = 2_000
    /// Au-delà, les deux plus anciens intervalles d'un appareil fusionnent : le
    /// trou qui les séparait n'est plus signalé, le fichier reste borné.
    static let rangeLimit = 1_000

    struct Entry: Codable, Equatable, Sendable {
        let deviceId: String
        let counter: Int
        /// `frankTag` vérifié : il lie la charge exacte, quelle que soit
        /// l'époque sous laquelle elle a été chiffrée.
        let frankTagB64: String
    }

    enum Outcome: Equatable, Sendable {
        case accepted
        /// La même identité et le même `frankTag`, donc la même charge : déjà
        /// reçue, au besoin rechiffrée sous une autre époque.
        case duplicate
        /// Compteur déjà vu, hors des identités récentes : rien à afficher.
        case replayed
        /// Deux enveloppes signées pour une identité ou un compteur : aucune
        /// n'est affichée (§4.2). Les références à masquer.
        case equivocation([String])
    }

    /// Compteurs vus par appareil, en intervalles `[premier, dernier]` triés et disjoints.
    private(set) var counters: [String: [[Int]]] = [:]
    private(set) var recent: [String: Entry] = [:]
    private(set) var order: [String] = []
    private(set) var equivocal: Set<String> = []
    /// Messages acceptés par époque : au plus 10 000 avant une rotation (§3.3).
    private(set) var acceptedPerEpoch: [String: Int] = [:]
    /// Toutes les identités vues, à vie (§4.2) : les 96 premiers bits de leur
    /// `messageRef`. Au-delà des identités récentes, une identité déjà vue n'est
    /// plus jamais affichée de nouveau.
    private(set) var seenRefs: Set<String> = []
    /// Heure locale où un registre illisible a été repris de zéro : ses
    /// compteurs ne disent plus tout ce qui a été reçu (miroir de notification).
    private(set) var resetAtMs: Int64?
    /// E2EE-AUTO §7.9, point 4. Compteurs d'enveloppes signées dont la clé d'époque n'a jamais été pour
    /// cet appareil : ils comblent un trou, sans jamais compter comme reçus (la clé peut venir plus tard).
    private(set) var keyless: [String: [[Int]]]?
    /// Les mêmes, en attente du manifeste de leur époque : par clé d'époque (`epochKeyId`), puis par appareil.
    private(set) var undecided: [String: [String: [[Int]]]]?
    /// Époques sautées dont le manifeste vérifié a tranché : vrai si ce compte n'en était pas membre.
    private(set) var judgedEpochs: [String: Bool]?
    /// Clés dont il est prouvé qu'elles n'étaient pas pour ce compte. Une preuve ne vaut que pour les
    /// enveloppes de cette clé : le numéro d'époque seul ne la désigne pas.
    private(set) var provenAbsences: Set<String>?
    /// Dernière déclaration de chaque appareil, au plus grand compteur signé.
    private(set) var notices: [String: Notice]?
    /// Liste relue une fois pour ce que les versions d'avant n'ont pas su compter.
    private(set) var gapsReread: Bool?
    /// Séquence déjà relue, tant que cette relecture n'est pas finie.
    private(set) var rereadThrough: Int64?

    struct Notice: Codable, Equatable, Sendable {
        let counter: Int
        let counters: [Int]
    }

    mutating func markReset(atMs: Int64) {
        resetAtMs = atMs
    }

    mutating func markReread(through sequence: Int64, finished: Bool) {
        gapsReread = finished ? true : nil
        rereadThrough = finished ? nil : sequence
    }

    /// Des enveloppes viennent d'être passées sans clé, sous une époque dont on attend encore la suite :
    /// la liste se relira à partir d'ici, une fois cette suite connue, pour savoir si elles comptent.
    mutating func rereadLater(after sequence: Int64) {
        rereadThrough = gapsReread == true ? sequence : min(rereadThrough ?? 0, sequence)
        gapsReread = nil
    }

    /// Registre neuf : tout y sera lu par cette version. Une relecture due veut dire que non.
    var isBlank: Bool { counters.isEmpty && seenRefs.isEmpty && resetAtMs == nil && rereadThrough == nil }

    static func refPrefix(_ messageRef: String) -> String { String(messageRef.prefix(16)) }

    /// Intervalles bien formés, triés et disjoints ; identités récentes cohérentes.
    var isConsistent: Bool {
        let extra = Array((keyless ?? [:]).values) + (undecided ?? [:]).values.flatMap { Array($0.values) }
        return (Array(counters.values) + extra).allSatisfy { ranges in
            ranges.allSatisfy { $0.count == 2 && 1 <= $0[0] && $0[0] <= $0[1] && $0[1] <= E2EEV2Canonical.maxSequenceNumber }
                && zip(ranges, ranges.dropFirst()).allSatisfy { $0.0[1] + 1 < $0.1[0] }
        } && order.count == recent.count && Set(order) == Set(recent.keys)
    }

    mutating func record(messageRef: String, deviceId: String, counter: Int, frankTagB64: String, epochNumber: Int) -> Outcome {
        if equivocal.contains(messageRef) { return .equivocation([messageRef]) }
        if let known = recent[messageRef] {
            guard known.frankTagB64 == frankTagB64, known.deviceId == deviceId, known.counter == counter else {
                equivocal.insert(messageRef)
                return .equivocation([messageRef])
            }
            return .duplicate
        }
        if seenRefs.contains(Self.refPrefix(messageRef)) { return .replayed }
        if seen(deviceId: deviceId, counter: counter) {
            guard let other = order.first(where: { recent[$0]?.deviceId == deviceId && recent[$0]?.counter == counter })
            else { return .replayed }
            equivocal.formUnion([messageRef, other])
            return .equivocation([other, messageRef])
        }
        insert(deviceId: deviceId, counter: counter)
        recent[messageRef] = Entry(deviceId: deviceId, counter: counter, frankTagB64: frankTagB64)
        order.append(messageRef)
        seenRefs.insert(Self.refPrefix(messageRef))
        acceptedPerEpoch[String(epochNumber), default: 0] += 1
        if order.count > Self.recentLimit {
            let evicted = order.removeFirst()
            recent[evicted] = nil
        }
        return .accepted
    }

    /// Compteurs manquants entre le premier et le dernier vus de l'appareil
    /// (§4.3) : « des messages de X n'ont pas été reçus ». Avant le premier
    /// compteur vu, ce n'est pas un trou : l'appareil a pu rejoindre plus tard.
    /// Ceux que l'émetteur déclare, ou qui n'étaient pas pour cet appareil, n'en sont pas (§7.9).
    func missingCount(deviceId: String) -> Int {
        E2EEAutoCounterNotice.gaps(
            read: counters[deviceId] ?? [], keyless: keyless?[deviceId] ?? [], declared: notices?[deviceId]?.counters ?? []
        ).count
    }

    /// Déclaration authentique : elle remplace la précédente si son compteur est plus grand, quel que
    /// soit l'ordre du serveur.
    mutating func retain(_ declared: [Int], deviceId: String, counter: Int) {
        guard counter > notices?[deviceId]?.counter ?? 0 else { return }
        notices = (notices ?? [:]).merging([deviceId: Notice(counter: counter, counters: declared)]) { $1 }
    }

    /// Enveloppe signée d'une époque que cet appareil n'a pas acceptée.
    mutating func recordKeyless(deviceId: String, counter: Int, epochNumber: Int, keyCommitmentB64: String, firstOwnEpoch: Int) {
        let key = Self.epochKeyId(epochNumber, keyCommitmentB64)
        if epochNumber < firstOwnEpoch || provenAbsences?.contains(key) == true {
            fill([[counter, counter]], deviceId: deviceId)
        } else if judgedEpochs?[String(epochNumber)] == nil {
            guard undecided?[key] != nil || (undecided ?? [:]).count < Self.undecidedKeyLimit else { return }
            var devices = undecided?[key] ?? [:]
            devices[deviceId] = Self.bounded(Self.merged((devices[deviceId] ?? []) + [[counter, counter]]))
            undecided = (undecided ?? [:]).merging([key: devices]) { $1 }
        }
    }

    /// Au-delà, les enveloppes d'autres clés ne sont pas retenues : leurs trous restent signalés.
    static let undecidedKeyLimit = 256

    var undecidedEpochs: [Int] {
        Set((undecided ?? [:]).keys.compactMap { $0.split(separator: "|").first.flatMap { Int($0) } }).sorted()
    }

    /// Le manifeste vérifié d'une époque sautée a tranché. Les compteurs de sa clé comblent les trous, ou
    /// non ; ceux d'une autre clé sous le même numéro restent des trous.
    mutating func judge(epochNumber: Int, keyCommitmentB64: String, fills: Bool) {
        judgedEpochs = (judgedEpochs ?? [:]).merging([String(epochNumber): fills]) { $1 }
        let key = Self.epochKeyId(epochNumber, keyCommitmentB64)
        let waiting = undecided?[key] ?? [:]
        undecided = undecided?.filter { !$0.key.hasPrefix("\(epochNumber)|") }
        if undecided?.isEmpty == true { undecided = nil }
        guard fills else { return }
        provenAbsences = (provenAbsences ?? []).union([key])
        for (deviceId, ranges) in waiting { fill(ranges, deviceId: deviceId) }
    }

    private static func epochKeyId(_ epochNumber: Int, _ keyCommitmentB64: String) -> String { "\(epochNumber)|\(keyCommitmentB64)" }

    private mutating func fill(_ ranges: [[Int]], deviceId: String) {
        let all = Self.bounded(Self.merged((keyless?[deviceId] ?? []) + ranges))
        keyless = (keyless ?? [:]).merging([deviceId: all]) { $1 }
    }

    /// Les plus anciens intervalles tombent, et leurs trous reviennent : jamais l'inverse.
    private static func bounded(_ ranges: [[Int]]) -> [[Int]] { Array(ranges.suffix(rangeLimit)) }

    func acceptedCount(epochNumber: Int) -> Int {
        acceptedPerEpoch[String(epochNumber)] ?? 0
    }

    /// Plus haut compteur vu d'un appareil : celui de cet appareil ne doit
    /// jamais redescendre en dessous (sauvegarde restaurée, E.3).
    func highestCounter(deviceId: String) -> Int? {
        counters[deviceId]?.last?[1]
    }

    private func seen(deviceId: String, counter: Int) -> Bool {
        (counters[deviceId] ?? []).contains { $0[0] <= counter && counter <= $0[1] }
    }

    private mutating func insert(deviceId: String, counter: Int) {
        var merged = Self.merged((counters[deviceId] ?? []) + [[counter, counter]])
        if merged.count > Self.rangeLimit {
            merged[1][0] = merged[0][0]
            merged.removeFirst()
        }
        counters[deviceId] = merged
    }

    private static func merged(_ ranges: [[Int]]) -> [[Int]] {
        var merged: [[Int]] = []
        for range in ranges.sorted(by: { $0[0] < $1[0] }) {
            if let last = merged.last, range[0] <= last[1] + 1 {
                merged[merged.count - 1][1] = max(last[1], range[1])
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}

/// Registres gardés en fichiers protégés, un par conversation et par compte,
/// exclus des sauvegardes et effacés avec le compte.
final class E2EEV2MessageLedgerStore: @unchecked Sendable {
    private let fileManager: FileManager
    private let baseDirectory: URL
    private static let lock = NSLock()

    init(fileManager: FileManager = .default, baseDirectory: URL? = nil) throws {
        self.fileManager = fileManager
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else if let applicationSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            self.baseDirectory = applicationSupport
                .appendingPathComponent("SignalQuestPrivate", isDirectory: true)
                .appendingPathComponent("e2ee-v2-ledger", isDirectory: true)
        } else {
            throw E2EEV2ConversationStateStore.Failure.invalidRecord
        }
    }

    /// Lit, modifie et réécrit le registre sous verrou.
    func update<T>(
        conversationId: String,
        ownerScopeId: String,
        _ body: (inout E2EEV2MessageLedgerV2) throws -> T
    ) throws -> T {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let directory = baseDirectory.appendingPathComponent(Self.digest(ownerScopeId), isDirectory: true)
        let file = directory.appendingPathComponent(Self.digest(conversationId) + ".json")
        var ledger = E2EEV2MessageLedgerV2()
        var unreadable = false
        // Illisible ou incohérent : repart de zéro plutôt que de bloquer la
        // conversation, en le notant. Le magasin des messages garde les siens
        // et ses équivoques.
        if fileManager.fileExists(atPath: file.path) {
            if let decoded = try? JSONDecoder().decode(E2EEV2MessageLedgerV2.self, from: Data(contentsOf: file)),
               decoded.isConsistent {
                ledger = decoded
            } else {
                unreadable = true
            }
        }
        let before = ledger
        if unreadable { ledger.markReset(atMs: Int64(Date().timeIntervalSince1970 * 1_000)) }
        let result = try body(&ledger)
        guard ledger != before else { return result }
        if !fileManager.fileExists(atPath: directory.path) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutable = baseDirectory
            try? mutable.setResourceValues(values)
            try fileManager.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: directory.path
            )
        }
        try JSONEncoder().encode(ledger).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return result
    }

    /// Le registre tel qu'il est, sans le réécrire : vide s'il n'existe pas,
    /// une erreur s'il ne se lit pas (le miroir de notification ne s'écrit
    /// pas sans lui).
    func read(conversationId: String, ownerScopeId: String) throws -> E2EEV2MessageLedgerV2 {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let file = baseDirectory.appendingPathComponent(Self.digest(ownerScopeId), isDirectory: true)
            .appendingPathComponent(Self.digest(conversationId) + ".json")
        guard fileManager.fileExists(atPath: file.path) else { return E2EEV2MessageLedgerV2() }
        let decoded = try JSONDecoder().decode(E2EEV2MessageLedgerV2.self, from: Data(contentsOf: file))
        guard decoded.isConsistent else { throw E2EEV2ConversationStateStore.Failure.invalidRecord }
        return decoded
    }

    func purge(ownerScopeId: String) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let directory = baseDirectory.appendingPathComponent(Self.digest(ownerScopeId), isDirectory: true)
        if fileManager.fileExists(atPath: directory.path) { try fileManager.removeItem(at: directory) }
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Un message v2 reçu, vérifié et ouvert. `fk` et la charge exacte restent
/// avec lui : le signalement en a besoin (§11).
struct E2EEV2ReceivedMessageV2: Equatable, Sendable {
    let envelopeId: String
    let sequence: Int64
    let messageRef: String
    let senderUserId: String
    let senderDeviceId: String
    let clientRequestId: String
    let epochNumber: Int
    let frankTagB64: String
    let serverTagB64: String
    let serverTimeMs: Int64
    let keyId: String
    let payload: E2EEV2ContentPayloadV2
    let payloadBytes: Data
    let fk: Data
    /// Heure d'effacement d'un message éphémère, ou nil.
    let expiresAtMs: Int64?
    /// E2EE-AUTO §8 : lecture d'un import, ou d'un message servi comme tel.
    var historyImport: E2EEAutoHistoryImport.Record? = nil
}

enum E2EEV2MessageReceptionV2: Equatable, Sendable {
    case received(E2EEV2ReceivedMessageV2)
    case duplicate
    case replayed
    case equivocation([String])
    /// Message éphémère dont l'heure d'effacement, d'après l'horloge signée de
    /// son émetteur, est passée : rien à afficher, son compteur est compté.
    case expired
    /// Message authentique d'une version ou d'un `kind` inconnus : « Contenu
    /// non pris en charge » (§5.2). Son compteur est compté.
    case unsupported(messageRef: String, senderUserId: String)
    /// Compteurs déclarés par leur émetteur (E2EE-AUTO §7.9) : le registre les retient, rien ne s'affiche.
    case counterNotice
    /// Époque que l'appareil ne connaît pas encore : synchroniser la conversation.
    case needsEpoch
    /// Échec passager (annuaire en retard, coffre verrouillé, stockage, session
    /// changée) : le curseur ne dépasse pas ce message, qui se relira.
    case retryLater(String)
    case rejected(String)
}

/// Réception des messages v2 d'une conversation (§3.4, §4, D.7), dans cet
/// ordre : appareil certifié, signature, époque connue et dans sa fenêtre,
/// membre de l'époque et de l'état le plus récent, puis déchiffrement,
/// franking, charge, compteur et registre.
final class E2EEV2MessageReceiverV2: @unchecked Sendable {
    /// Fenêtre des messages en vol, sous une époque remplacée ou d'un membre
    /// parti (§3.4).
    static let replacedEpochWindowMs: Int64 = 24 * 60 * 60 * 1_000

    private let identityStore: E2EEV2DeviceIdentityStore
    private let keyStore: E2EEV2EpochKeyStore
    private let stateStore: E2EEV2ConversationStateStore
    private let ledgerStore: E2EEV2MessageLedgerStore
    private let expectedSession: LocalAccountSession?
    private let now: @Sendable () -> Date

    init(
        identityStore: E2EEV2DeviceIdentityStore = E2EEV2DeviceIdentityStore(),
        keyStore: E2EEV2EpochKeyStore = E2EEV2EpochKeyStore(),
        stateStore: E2EEV2ConversationStateStore = E2EEV2ConversationStateStore(),
        ledgerStore: E2EEV2MessageLedgerStore,
        expectedSession: LocalAccountSession? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.identityStore = identityStore
        self.keyStore = keyStore
        self.stateStore = stateStore
        self.ledgerStore = ledgerStore
        self.expectedSession = expectedSession
        self.now = now
    }

    /// Une page de messages, dans l'ordre du serveur ; le registre est relu et
    /// réécrit une fois par page. `persist` garde les messages reçus et les
    /// identités en équivoque avant l'écriture du registre : s'il échoue, rien
    /// n'est retenu et la page se relira.
    func receive(
        _ messages: [E2EEV2DeliveredMessageV2],
        conversationId: String,
        isGroup: Bool,
        devices: E2EEV2CertifiedDeviceSet,
        expectedOwnerScopeId: String,
        persist: (_ received: [E2EEV2ReceivedMessageV2], _ equivocal: [String]) throws -> Void = { _, _ in }
    ) -> [E2EEV2MessageReceptionV2] {
        guard let session = expectedSession ?? LocalAccountScope.sessionSnapshot(), session.isCurrent,
              session.ownerScopeId == expectedOwnerScopeId, expectedOwnerScopeId.hasPrefix("user:"),
              E2EEV2Canonical.isOpaque(conversationId) else {
            return messages.map { _ in .rejected("invalid-e2ee-receive-scope") }
        }
        let ownerNamespace = session.ownerNamespace
        let context: Context
        do {
            guard let genesis = try stateStore.genesis(conversationId: conversationId, ownerNamespace: ownerNamespace),
                  let current = try stateStore.currentEpoch(conversationId: conversationId, ownerNamespace: ownerNamespace) else {
                return messages.map { _ in .needsEpoch }
            }
            let chain = try stateStore.membershipChain(conversationId: conversationId, ownerNamespace: ownerNamespace)
            // Chaîne gardée, déjà vérifiée : sa tête donne les membres actuels.
            let head = try E2EEV2MembershipChain.apply(
                chain, conversationId: conversationId, isGroup: isGroup, genesisLength: genesis.membershipChangeNumber,
                verifiedCount: chain.count
            ) { _, _ in nil }
            context = Context(
                conversationId: conversationId, current: current,
                accepted: try stateStore.acceptedEpochs(conversationId: conversationId, ownerNamespace: ownerNamespace),
                latestMembers: head.members,
                departures: try stateStore.departures(conversationId: conversationId, ownerNamespace: ownerNamespace),
                ownDeviceId: (try? identityStore.load(ownerNamespace: ownerNamespace))?.deviceId,
                devices: devices, ownerNamespace: ownerNamespace, nowMs: Int64(now().timeIntervalSince1970 * 1_000)
            )
        } catch {
            return messages.map { _ in .retryLater("e2ee-receive-state-unavailable") }
        }
        // Ses propres enveloppes, lues signées dans la liste : la preuve qu'elles sont publiées (§7.9, point 2).
        var published: [Int: E2EEAutoCounterNotice.Published] = [:]
        let opened = messages.map { open($0, context, published: &published) }
        let ownDeviceId = context.ownDeviceId
        if let ownDeviceId {
            try? stateStore.publishSendCounters(
                published, conversationId: conversationId, deviceId: ownDeviceId, ownerNamespace: ownerNamespace
            )
            // Une déclaration publiée n'a plus d'essai à attendre, et personne d'autre ne la rangerait.
            for message in messages where message.senderDeviceId == ownDeviceId {
                guard case .annotation(.some, _)? = published[Int(message.signed.envelope.counter)] else { continue }
                try? stateStore.clearPendingSend(
                    conversationId: conversationId, clientRequestId: message.signed.envelope.clientRequestId, ownerNamespace: ownerNamespace
                )
            }
        }
        do {
            let (results, ownHighest) = try ledgerStore.update(
                conversationId: conversationId, ownerScopeId: expectedOwnerScopeId
            ) { ledger -> ([E2EEV2MessageReceptionV2], Int?) in
                if ledger.isBlank { ledger.markReread(through: 0, finished: true) }
                let results = opened.map { result -> E2EEV2MessageReceptionV2 in
                    let entry: Counted
                    switch result {
                    case .done(let reception): return reception
                    case .keyless(let deviceId, let counter, let epochNumber, let keyCommitmentB64):
                        ledger.recordKeyless(
                            deviceId: deviceId, counter: counter, epochNumber: epochNumber, keyCommitmentB64: keyCommitmentB64,
                            firstOwnEpoch: context.firstOwnEpoch
                        )
                        return .rejected("e2ee-epoch-unknown")
                    case .counted(let counted): entry = counted
                    }
                    let recorded = ledger.record(
                        messageRef: entry.messageRef, deviceId: entry.deviceId, counter: entry.counter,
                        frankTagB64: entry.frankTagB64, epochNumber: entry.epochNumber
                    )
                    // Déjà vue compte aussi : une version d'avant l'avait lue sans la comprendre.
                    if let declared = entry.declared, [.accepted, .duplicate, .replayed].contains(recorded) {
                        ledger.retain(declared, deviceId: entry.deviceId, counter: entry.counter)
                    }
                    switch recorded {
                    case .accepted:
                        if case .received(let message) = entry.outcome, let expiresAtMs = message.expiresAtMs,
                           expiresAtMs <= context.nowMs {
                            return .expired
                        }
                        return entry.outcome
                    case .duplicate: return .duplicate
                    case .replayed: return .replayed
                    case .equivocation(let refs): return .equivocation(refs)
                    }
                }
                // Rien n'est retenu pour un compte qui n'est plus le courant.
                guard session.isCurrent else { throw E2EEV2ConversationStateStore.Failure.otherAccount }
                try persist(
                    results.compactMap { if case .received(let message) = $0 { return message } else { return nil } },
                    results.flatMap { if case .equivocation(let refs) = $0 { return refs } else { return [] } }
                )
                return (results, ownDeviceId.flatMap { ledger.highestCounter(deviceId: $0) })
            }
            // Le compteur de cet appareil ne redescend jamais sous ce que la liste montre.
            if let ownDeviceId, let ownHighest {
                try? stateStore.raiseSendCounter(
                    conversationId: conversationId, deviceId: ownDeviceId, atLeast: ownHighest, ownerNamespace: ownerNamespace
                )
            }
            return results
        } catch {
            return messages.map { _ in .retryLater("e2ee-ledger-unavailable") }
        }
    }

    private struct Context {
        let conversationId: String
        let current: E2EEV2ConversationStateStore.CurrentEpoch
        let accepted: [E2EEV2ConversationStateStore.AcceptedEpoch]
        let latestMembers: Set<String>
        let departures: [String: Int64]
        let ownDeviceId: String?
        let devices: E2EEV2CertifiedDeviceSet
        let ownerNamespace: String
        let nowMs: Int64

        var firstOwnEpoch: Int { E2EEV2ConversationStateStore.firstOwnEpoch(current: current, accepted: accepted) }
    }

    /// Un message authentique, qui entre au registre avec son issue.
    private struct Counted {
        let messageRef: String
        let deviceId: String
        let counter: Int
        let frankTagB64: String
        let epochNumber: Int
        let outcome: E2EEV2MessageReceptionV2
        /// Compteurs que porte une déclaration (§7.9).
        var declared: [Int]? = nil
    }

    private enum Opened {
        case counted(Counted)
        /// Signature valide, mais époque jamais acceptée ici : seul le compteur en est retenu (§7.9, point 4).
        case keyless(deviceId: String, counter: Int, epochNumber: Int, keyCommitmentB64: String)
        case done(E2EEV2MessageReceptionV2)
    }

    private func open(
        _ message: E2EEV2DeliveredMessageV2, _ context: Context, published: inout [Int: E2EEAutoCounterNotice.Published]
    ) -> Opened {
        let envelope = message.signed.envelope
        let epochNumber = envelope.epochNumber
        let current = context.current
        // 1. Appareil certifié de l'utilisateur annoncé (§3.4), actif ou révoqué
        //    après l'heure du serveur de ce message ; un annuaire en retard se relit.
        guard let sender = context.devices.signer(
            userId: message.senderUserId, deviceId: message.senderDeviceId, signedAtMs: message.serverTimeMs
        ), let senderKey = sender.signingKey else {
            return .done(.retryLater("e2ee-sender-not-certified"))
        }
        // 2. Signature, avant tout accès à une clé : un message non signé
        //    n'oblige à rien, pas même à une synchronisation.
        let signatureContext = message.signed.context(
            conversationId: context.conversationId, senderDeviceId: message.senderDeviceId
        )
        do {
            try E2EEV2MessageCryptoV2.verifySignature(
                context: signatureContext, envelope: envelope, signatureDerB64: message.signed.senderSignatureB64,
                senderSigningKey: senderKey
            )
        } catch {
            return .done(.rejected("invalid-e2ee-message-signature"))
        }
        let isOwn = message.senderDeviceId == context.ownDeviceId
        if isOwn {
            published[Int(envelope.counter)] = envelope.delivery == .annotation
                ? .annotation(declared: nil, epochNumber: epochNumber) : .message
        }
        // 3. Époque connue : la courante, ou une remplacée depuis moins de 24 heures.
        guard epochNumber <= current.epochNumber else { return .done(.needsEpoch) }
        let members: [String]
        if epochNumber == current.epochNumber {
            members = current.memberIds
        } else {
            guard let epoch = context.accepted.first(where: { $0.epochNumber == epochNumber }) else {
                return .keyless(
                    deviceId: message.senderDeviceId, counter: Int(envelope.counter), epochNumber: epochNumber,
                    keyCommitmentB64: envelope.keyCommitmentB64
                )
            }
            let followedAtMs = context.accepted.filter { $0.epochNumber > epochNumber }.map(\.acceptedAtMs).min()
                ?? current.acceptedAtMs
            // Une époque confirmée après sa suivante (clé restaurée, §2.8)
            // compte depuis sa propre acceptation, comme à la découverte.
            let replacedAtMs = max(followedAtMs, epoch.acceptedAtMs)
            guard context.nowMs - replacedAtMs <= Self.replacedEpochWindowMs else {
                return .done(.rejected("e2ee-epoch-replaced"))
            }
            members = epoch.memberIds
        }
        // 4. Membre de l'époque ; et, s'il est parti depuis, en vol depuis moins
        //    de 24 heures après que cet appareil l'a appris (§3.4, §5.3).
        guard members.contains(message.senderUserId) else { return .done(.rejected("e2ee-sender-not-member")) }
        if !context.latestMembers.contains(message.senderUserId) {
            guard let departedAtMs = context.departures[message.senderUserId],
                  context.nowMs - departedAtMs <= Self.replacedEpochWindowMs else {
                return .done(.rejected("e2ee-sender-departed"))
            }
        }
        // 5. Clé de l'époque : absente, c'est définitif ; coffre verrouillé, passager.
        var epoch: E2EEV2StoredEpochKey
        do {
            guard let stored = try keyStore.loadEpoch(
                conversationId: context.conversationId, epochNumber: epochNumber, ownerNamespace: context.ownerNamespace,
                includeRestored: false
            ) else { return .done(.rejected("e2ee-epoch-key-unavailable")) }
            epoch = stored
        } catch {
            return .done(.retryLater("e2ee-epoch-key-locked"))
        }
        defer { epoch.epochKey.resetBytes(in: 0..<epoch.epochKey.count) }
        // 6. Déchiffrement, bourrage, fk et frankTag : la charge exacte, authentique.
        let opened: (fk: Data, payloadBytes: Data)
        do {
            opened = try E2EEV2MessageCryptoV2.openFranked(envelope: envelope, epochKey: epoch.epochKey, context: signatureContext)
        } catch {
            return .done(.rejected("invalid-e2ee-message"))
        }
        let messageRef = E2EEV2MessageRef.make(
            conversationId: context.conversationId, senderDeviceId: message.senderDeviceId,
            clientRequestId: envelope.clientRequestId
        )
        func counted(_ outcome: E2EEV2MessageReceptionV2) -> Opened {
            .counted(Counted(
                messageRef: messageRef, deviceId: message.senderDeviceId, counter: Int(envelope.counter),
                frankTagB64: envelope.frankTagB64, epochNumber: epochNumber, outcome: outcome
            ))
        }
        // Refusé après déchiffrement (E2EE-AUTO §7.9, point 4) : le fil n'en dit rien, donc son compteur
        // ne comble pas le trou et l'avis « n'ont pas été reçus » le dit. Sauf une déclaration, muette par
        // nature, et les envois de cet appareil, dont le compteur ne doit jamais resservir.
        func refused() -> Opened {
            let rejection = E2EEV2MessageReceptionV2.rejected("invalid-e2ee-payload")
            return isOwn || E2EEV2ContentPayloadV2.isCounterNotice(opened.payloadBytes) ? counted(rejection) : .done(rejection)
        }
        // 7. Charge : un contenu inconnu mais authentique compte, sans être interprété.
        let payload: E2EEV2ContentPayloadV2
        do {
            payload = try E2EEV2ContentPayloadV2.parse(opened.payloadBytes)
        } catch {
            return E2EEV2ContentPayloadV2.isUnsupported(opened.payloadBytes)
                ? counted(.unsupported(messageRef: messageRef, senderUserId: message.senderUserId))
                : refused()
        }
        // La sienne : une réaction ou un vote ne déclare rien, une déclaration dit sa liste.
        if isOwn {
            if case .counterNotice(let declared) = payload.body {
                published[Int(envelope.counter)] = .annotation(declared: declared, epochNumber: epochNumber)
            } else {
                published[Int(envelope.counter)] = .message
            }
        }
        // Compteur de la charge égal à celui de l'AAD ; jalon A : aucun blob,
        // sauf ceux d'un import, contrôlés avec lui (E2EE-AUTO §8).
        // Révision 17 : règle (a), les blobs du contenu égaux à ceux de l'enveloppe (§7.4).
        let blobsMatch: Bool
        switch payload.body {
        case .historyImport: blobsMatch = true
        case .r17(let body):
            blobsMatch = E2EEAutoBlobTransport.contentMatch(
                kind: body.kind, manifestBlobIds: body.blobIds, encryptedBlobIds: envelope.encryptedBlobIds
            ) == .ok
        default: blobsMatch = envelope.encryptedBlobIds.isEmpty
        }
        guard payload.counter == envelope.counter, blobsMatch else { return refused() }
        // D.16 : `delivery` convient au `kind`, `notifyUserId` seulement pour un ADD.
        guard (try? E2EEV2MessageCryptoV2.checkDelivery(context: signatureContext, payload: payload)) != nil else { return refused() }
        if case .counterNotice(let declared) = payload.body {
            return .counted(Counted(
                messageRef: messageRef, deviceId: message.senderDeviceId, counter: Int(envelope.counter),
                frankTagB64: envelope.frankTagB64, epochNumber: epochNumber, outcome: .counterNotice, declared: declared
            ))
        }
        let ttlMs = Int64(envelope.ttlSeconds) * 1_000
        let historyImport = E2EEAutoHistoryImport.record(
            payload: payload, conversationId: context.conversationId,
            importedFromMessageId: message.importedFromMessageId, encryptedBlobIds: envelope.encryptedBlobIds,
            importerPlatform: sender.platform
        )
        return counted(.received(E2EEV2ReceivedMessageV2(
            envelopeId: message.envelopeId, sequence: message.sequence, messageRef: messageRef,
            senderUserId: message.senderUserId, senderDeviceId: message.senderDeviceId,
            clientRequestId: envelope.clientRequestId, epochNumber: epochNumber, frankTagB64: envelope.frankTagB64,
            serverTagB64: message.serverTagB64, serverTimeMs: message.serverTimeMs, keyId: message.keyId,
            payload: payload, payloadBytes: opened.payloadBytes, fk: opened.fk,
            // Horloge signée de l'émetteur seule : le serveur ne peut ni
            // prolonger ni effacer en silence un message éphémère. Un import
            // éphémère s'efface aussi à l'échéance de sa source (§8).
            expiresAtMs: E2EEAutoHistoryImporter.expiresAtMs(
                signedMs: ttlMs > 0 ? payload.sentAtMs + ttlMs : nil, source: historyImport?.source
            ),
            historyImport: historyImport
        )))
    }
}

/// §5.3 : une édition ou une suppression ne vaut que venant de l'auteur du
/// message visé, par utilisateur (n'importe lequel de ses appareils). Une
/// cible inconnue n'autorise rien.
enum E2EEV2MessageAuthorization {
    static func allows(_ message: E2EEV2ReceivedMessageV2, targetAuthorUserId: String?) -> Bool {
        switch message.payload.body {
        // Une réaction vient de n'importe quel membre (D.16).
        // Un vote ou une clôture vient de tout membre : le décompte dit ce qui compte (§7.7).
        case .text, .reaction, .historyImport, .r17, .counterNotice: return true
        case .edit, .delete: return targetAuthorUserId == message.senderUserId
        }
    }
}
