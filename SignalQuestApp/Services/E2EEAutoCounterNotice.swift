import Foundation

// E2EE-AUTO §7.9 (révision 25), compteurs déclarés. Un compteur réservé puis jamais publié (envoi
// programmé, refus, abandon) manque chez les autres membres, qui lisent « des messages n'ont pas été
// reçus ». L'appareil le dit lui-même, dans une annotation chiffrée et signée `COUNTER_NOTICE`. Règles
// pures, fixées par le vecteur `counter-notice-v1` (référence : `packages/core/e2ee-auto-counter-notice.ts`).

// MARK: Émetteur

/// Compteurs que cet appareil a réservés sans les savoir publiés (point 2).
struct E2EEAutoOpenCounters: Codable, Equatable, Sendable {
    /// Au-delà, les plus petits sont oubliés : leurs trous redeviennent visibles, comme avant.
    static let limit = 4_096
    /// Identités sorties récemment, gardées pour juger un `409` qui les nommerait encore.
    static let settledLimit = 64

    struct Entry: Codable, Equatable, Sendable {
        let counter: Int
        let request: String
        /// L'appareil a pris plusieurs compteurs sous cette identité (programmé recomposé) : un `409`,
        /// qui porte sur l'identité, ne dit pas lequel est publié.
        var shared: Bool?
    }

    /// Dans l'ordre croissant des compteurs.
    private(set) var entries: [Entry] = []
    private(set) var settled: [String] = []

    var counters: [Int] { entries.map(\.counter) }

    mutating func reserve(_ counter: Int, clientRequestId: String) {
        guard !entries.contains(where: { $0.counter == counter }) else { return }
        var shared = settled.contains(clientRequestId)
        for index in entries.indices where entries[index].request == clientRequestId {
            entries[index].shared = true
            shared = true
        }
        entries.append(Entry(counter: counter, request: clientRequestId, shared: shared ? true : nil))
        entries.sort { $0.counter < $1.counter }
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
    }

    /// Preuve de publication portant sur le compteur : réponse acceptée, ou sa propre enveloppe lue dans la liste.
    mutating func publish(_ counters: Set<Int>) {
        let gone = entries.filter { counters.contains($0.counter) }
        guard !gone.isEmpty else { return }
        entries.removeAll { counters.contains($0.counter) }
        settled = Array((settled + gone.map(\.request)).suffix(Self.settledLimit))
    }

    /// `409 E2EE_MESSAGE_CONFLICT` : une enveloppe de cette identité est publiée. Preuve seulement si
    /// l'appareil n'a jamais pris qu'un compteur sous elle ; sinon, la liste tranchera.
    mutating func conflict(clientRequestId: String) {
        let named = entries.filter { $0.request == clientRequestId }
        guard named.count == 1, named[0].shared != true else { return }
        publish([named[0].counter])
    }
}

enum E2EEAutoCounterNotice {
    /// Après un refus définitif de la déclaration elle-même, sauf changement d'époque.
    static let refusalMs: Int64 = 24 * 60 * 60 * 1_000
    /// Trous signalés au plus par appareil : un compteur démesuré ne bloque pas le lecteur.
    static let maxGaps = 1_000

    /// Déclaration de cet appareil qu'il sait publiée : réponse acceptée, ou sa propre enveloppe relue
    /// dans la liste (la réponse a pu se perdre).
    struct Accepted: Codable, Equatable, Sendable {
        /// Son propre compteur.
        let counter: Int
        /// 0 : époque inconnue (acceptée sous une version antérieure de l'enveloppe), donc à rappeler.
        let epochNumber: Int
        /// nil : publiée mais illisible ici, donc à rappeler.
        let counters: [Int]?

        /// La dernière : au plus grand compteur, quel que soit l'ordre où on l'apprend.
        static func last(_ kept: Accepted?, _ notice: Accepted) -> Accepted {
            guard let kept, notice.counter <= kept.counter else { return notice }
            return notice.counter == kept.counter && kept.counters == nil ? notice : kept
        }
    }

    /// Une enveloppe de cet appareil, lue signée dans la liste.
    enum Published: Equatable, Sendable {
        case message
        /// Annotation : la liste qu'elle déclare, ou nil si elle ne s'est pas ouverte.
        case annotation(declared: [Int]?, epochNumber: Int)
    }

    struct Refusal: Codable, Equatable, Sendable {
        let epochNumber: Int
        let atMs: Int64
    }

    /// Point 3 : la liste à déclarer avant l'enveloppe suivante, ou nil s'il n'y a rien à envoyer.
    static func listToSend(open: [Int], epochNumber: Int, accepted: Accepted?, refusal: Refusal?, nowMs: Int64) -> [Int]? {
        // Une heure gardée dans le futur (horloge reculée) ne bloque pas.
        if let refusal, refusal.epochNumber == epochNumber, nowMs >= refusal.atMs, nowMs - refusal.atMs < refusalMs { return nil }
        let counters = Array(open.sorted().suffix(E2EEV2ContentPayloadV2.maxDeclaredCounters))
        guard let accepted else { return counters.isEmpty ? nil : counters }
        return accepted.counters == counters && accepted.epochNumber == epochNumber ? nil : counters
    }

    /// Refus définitif qui vise la déclaration elle-même (sa forme) : l'enveloppe part quand même. Les
    /// autres (demande en attente, membre parti, appareil révoqué) viseraient aussi l'enveloppe.
    static func refusesNoticeOnly(_ failure: E2EEV2TransportFailure) -> Bool {
        failure.kind == .permanent && [400, 413, 422].contains(failure.statusCode ?? 0)
            && !E2EEAutoSendQueue.retriesAfterReread(failure)
    }

    // MARK: Lecteur

    /// Ce que dit le manifeste signé d'une époque sans clé ici, vérifié comme à l'acceptation.
    enum KeylessManifest: Equatable, Sendable {
        case verified(deviceIsRecipient: Bool, accountWasMember: Bool)
        /// Manquant, refusé, ou pas encore lu : ne conclut rien, le trou reste.
        case inconclusive
    }

    /// Point 4 : le compteur d'une enveloppe signée, dont la clé manque ici, comble-t-il un trou ? Oui
    /// avant l'arrivée de cet appareil, ou s'il est prouvé que ce compte n'était pas membre. Sinon non :
    /// le serveur pourrait cacher une clé, et ses messages, sans aucune alerte.
    static func keylessCounterFills(epochNumber: Int, firstOwnEpoch: Int?, manifest: KeylessManifest) -> Bool {
        guard let firstOwnEpoch, epochNumber >= firstOwnEpoch else { return true }
        return manifest == .verified(deviceIsRecipient: false, accountWasMember: false)
    }

    /// Point 4 : trous à signaler pour un appareil émetteur, les plus petits d'abord, au plafond compté
    /// après la liste. `read` : compteurs déchiffrés, `keyless` : ceux que `keylessCounterFills` admet,
    /// en intervalles triés et disjoints. Un compteur sans clé ne fixe ni le début ni la fin.
    static func gaps(read: [[Int]], keyless: [[Int]], declared: [Int]) -> [Int] {
        let declared = Set(declared)
        var gaps: [Int] = []
        var index = 0
        for (before, after) in zip(read, read.dropFirst()) {
            var counter = before[1] + 1
            while counter < after[0] {
                while index < keyless.count, keyless[index][1] < counter { index += 1 }
                if index < keyless.count, keyless[index][0] <= counter {
                    counter = keyless[index][1] + 1
                    continue
                }
                if !declared.contains(counter) {
                    gaps.append(counter)
                    if gaps.count == maxGaps { return gaps }
                }
                counter += 1
            }
        }
        return gaps
    }
}

// MARK: File d'envoi

/// Point 3, « Un envoi à la fois » : ce qui fait attendre derrière une enveloppe sans réponse, et ce
/// qui laisse passer la suivante.
enum E2EEAutoSendQueue {
    static let maxAttempts = 3

    /// Essais d'une enveloppe gardée, avec elle.
    struct Attempts: Codable, Equatable, Sendable {
        /// Bloquée pour une raison qui ne vise qu'elle.
        var blocked = false
        var serverErrors = 0
        var unanswered = 0
        var unansweredSinceMs: Int64?
        /// Le serveur a répondu à une autre requête de l'appareil entre deux essais sans réponse.
        var serverAnsweredElsewhere = false

        var yields: Bool {
            E2EEAutoSendQueue.yields(
                blocked: blocked, serverErrors: serverErrors, unanswered: unanswered,
                serverAnsweredElsewhere: serverAnsweredElsewhere
            )
        }

        mutating func note(_ verdict: Verdict, nowMs: Int64, lastAnswerMs: Int64) {
            switch verdict {
            case .blocked: blocked = true
            case .waiting: break
            case .serverError: serverErrors += 1
            case .unanswered:
                unanswered += 1
                if let since = unansweredSinceMs {
                    if lastAnswerMs > since { serverAnsweredElsewhere = true }
                } else {
                    unansweredSinceMs = nowMs
                }
            }
        }
    }

    enum Verdict: Equatable, Sendable {
        /// Refus, mise à jour attendue, enveloppe illisible : ne vise que cette enveloppe.
        case blocked
        /// Session, appareil, horloge, époque ou frein du serveur : toucherait aussi la suivante.
        case waiting
        case serverError
        case unanswered
    }

    static func yields(blocked: Bool, serverErrors: Int, unanswered: Int, serverAnsweredElsewhere: Bool) -> Bool {
        blocked || serverErrors >= maxAttempts || (unanswered >= maxAttempts && serverAnsweredElsewhere)
    }

    /// nil : l'enveloppe est remise.
    static func verdict(_ result: E2EEV2MessageSendResultV2) -> Verdict? {
        switch result {
        case .sent, .alreadyAccepted: return nil
        case .needsEpoch, .needsRotation, .compromisedEpoch, .membersNotTrusted: return .waiting
        case .capabilityMissing: return .blocked
        case .failure(let failure) where retriesAfterReread(failure): return .waiting
        case .failure(let failure):
            if let status = failure.statusCode {
                if (500...599).contains(status) { return .serverError }
                return failure.kind == .permanent ? .blocked : .waiting
            }
            switch failure.kind {
            case .retryable: return failure.message == "e2ee-transport-unavailable" ? .unanswered : .waiting
            case .authentication, .activationBlocked: return .waiting
            case .permanent: return .blocked
            // Synchronisation ou clé de l'époque en attente : toute la conversation. Un état local propre à
            // cette enveloppe (expirée, illisible) ne doit jamais bloquer les suivantes.
            case .localState:
                return ["e2ee-membership-behind", E2EEV2MessageSenderV2.epochKeyMissingMessage, "e2ee-session-changed"]
                    .contains(failure.message) ? .waiting : .blocked
            }
        }
    }

    /// Refus que l'app lève elle-même en relisant les journaux, puis en refaisant l'envoi une fois.
    static func retriesAfterReread(_ failure: E2EEV2TransportFailure) -> Bool {
        ["E2EE_DEVICE_LIST_STALE", "E2EE_AUTO_REQUIRED"].contains(failure.code ?? "")
    }
}

/// Dernière réponse du serveur à cet appareil, quelle que soit la requête : elle distingue un gros
/// message sur un réseau lent d'une vraie coupure.
enum E2EEV2ServerPulse {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var answeredAtMs: Int64 = 0

    static var lastAnswerMs: Int64 { lock.withLock { answeredAtMs } }

    static func answered(at date: Date = Date()) {
        lock.withLock { answeredAtMs = Int64(date.timeIntervalSince1970 * 1_000) }
    }
}

/// Un envoi à la fois par conversation et par compte, dans l'ordre d'arrivée : déclaration, réservation
/// du compteur, puis réponse à l'enveloppe. Les envois d'un import d'historique (§8) passent à
/// plusieurs entre eux, jamais en même temps qu'un autre. Seule l'app envoie : ses extensions, non.
actor E2EEAutoSendTurns {
    static let shared = E2EEAutoSendTurns()

    private struct Lane {
        var busy = false
        var imports = 0
        var waiting: [(importing: Bool, turn: CheckedContinuation<Void, Never>)] = []
    }

    private var lanes: [String: Lane] = [:]

    static func run<Value: Sendable>(
        _ key: String, importing: Bool, _ operation: () async -> Value
    ) async -> Value {
        await shared.take(key, importing: importing)
        let value = await operation()
        await shared.release(key, importing: importing)
        return value
    }

    private func take(_ key: String, importing: Bool) async {
        var lane = lanes[key] ?? Lane()
        if lane.waiting.isEmpty, !lane.busy, importing || lane.imports == 0 {
            if importing { lane.imports += 1 } else { lane.busy = true }
            lanes[key] = lane
            return
        }
        await withCheckedContinuation { turn in
            lanes[key, default: Lane()].waiting.append((importing, turn))
        }
    }

    private func release(_ key: String, importing: Bool) {
        guard var lane = lanes[key] else { return }
        if importing { lane.imports -= 1 } else { lane.busy = false }
        while let next = lane.waiting.first, !lane.busy, next.importing || lane.imports == 0 {
            lane.waiting.removeFirst()
            if next.importing { lane.imports += 1 } else { lane.busy = true }
            next.turn.resume()
        }
        lanes[key] = lane.busy || lane.imports > 0 || !lane.waiting.isEmpty ? lane : nil
    }
}
