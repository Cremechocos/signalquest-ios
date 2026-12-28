import CryptoKit
import Foundation

/// §10.4 : ce qui rattache une preuve de jonction à l'appel en cours.
struct E2EEV2CallJoinContext: Equatable, Sendable {
    let conversationId: String
    let callId: String
    let callNonceB64: String
    /// Heure du descripteur : une jonction ne la précède pas (v0.4.25).
    var createdAtMs: Int64? = nil
}

/// Ce qu'il faut à un appel chiffré pour prouver ses participants : l'appel,
/// l'appareil local qui signe sa preuve, et les clés des appareils certifiés.
struct E2EEV2CallJoinConfiguration: Sendable {
    let context: E2EEV2CallJoinContext
    let userId: String
    let deviceId: String
    /// Signature DER, en forme low-S, de l'appareil local.
    let sign: @Sendable (Data) throws -> Data
    /// Clé de signature d'un appareil certifié d'un membre de la conversation,
    /// doté de la capacité « appels vérifiés » ; nil pour tout autre appareil.
    let deviceSigningKey: @Sendable (_ userId: String, _ deviceId: String) -> P256.Signing.PublicKey?
    var nowMs: @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
}

/// Preuves de jonction d'un appel chiffré (spec §10.4). Chaque participant
/// lie, par une signature de son appareil certifié, l'identité LiveKit sous
/// laquelle il a rejoint. Une preuve invalide met fin à l'appel ; un
/// participant toujours là sans preuve valide au bout de son délai aussi.
final class E2EEV2CallJoinVerifier: @unchecked Sendable {
    /// Délai pour prouver, à partir de chaque arrivée (§10.6, « Personne sans preuve »). Le serveur retire une
    /// liaison morte en 20 à 22 secondes : une simple coupure ne passe pas pour une preuve manquante.
    static let deadline: TimeInterval = 30
    /// Plafond toutes arrivées comprises : partir et revenir ne repousse pas la fin indéfiniment.
    static let ceiling: TimeInterval = 45

    enum Outcome: Equatable {
        /// Première preuve valide de ce participant.
        case proven
        /// La même preuve, ou une preuve du même appareil, renvoyée.
        case confirmed
        /// Bien signée, mais d'avant une coupure : peut-être un simple retard. Ignorée, le délai court toujours (§10.6).
        case stale
        /// L'appel prend fin.
        case rejected
    }

    /// Ce qu'apprend la connexion (`sid`) sous laquelle une identité est vue.
    enum Connection: Equatable {
        case first
        case unchanged
        /// Nouvelle connexion d'une identité déjà connue : elle est à prouver de nouveau.
        case returned
        /// Onzième retour : l'appel prend fin.
        case tooManyReturns
    }

    private struct Device: Equatable {
        let userId: String
        let deviceId: String
    }

    /// Une preuve vérifiée : l'appareil et l'heure de jonction qu'il a signée.
    private struct Verified {
        let device: Device
        let joinedAtMs: Int64
    }

    /// Écart d'horloge toléré entre appareils pour l'heure de jonction (v0.4.25).
    static let joinClockSkewMs: Int64 = 10 * 60 * 1_000

    private let configuration: E2EEV2CallJoinConfiguration
    private let lock = NSLock()
    private var arrivals: [String: Date] = [:]
    private var devices: [String: Device] = [:]
    /// Participants dans la salle (annoncés ou attendus), pour l'attribution D.11.
    private var present: Set<String> = []
    /// Dernière heure de jonction prouvée de chaque identité, gardée après son
    /// départ et après notre propre reprise : un retour signe une heure plus
    /// récente, selon sa propre horloge ; une preuve d'avant est ignorée (D.11).
    private var lastJoinedAtMs: [String: Int64] = [:]
    /// Depuis quand chaque identité est sans preuve : sa première arrivée ou, si elle avait été prouvée, son
    /// premier retour resté sans preuve. Le plafond part de là.
    private var unprovenSince: [String: Date] = [:]
    /// Connexion sous laquelle chaque identité est connue. La preuve s'attache aux deux :
    /// un retour rapide change le `sid` sans départ ni arrivée annoncés (§10.6).
    private var sids: [String: String] = [:]
    private var returns: [String: Int] = [:]
    /// Parties de la salle : les revoir est un retour, même sous le même `sid`. Sans cela, un départ et une
    /// arrivée répétés relanceraient leur délai sans jamais compter dans les dix.
    private var departed: Set<String> = []
    /// Après notre propre reprise, ceux qui sont restés renvoient leur preuve d'origine :
    /// la même heure vaut encore pour eux, une seule fois.
    private var acceptsSameHour: Set<String> = []

    init(configuration: E2EEV2CallJoinConfiguration) {
        self.configuration = configuration
    }

    /// Preuve de l'appareil local, envoyée à la jonction puis à chaque
    /// nouvel arrivant, toujours avec la même heure de jonction. Le serveur doit
    /// avoir émis le jeton sous l'identité `<userId>.<deviceId>` de cet appareil.
    func localProof(livekitIdentity: String, joinedAtMs: Int64) throws -> Data {
        let context = configuration.context
        let proof = E2EEV2CallJoinProof(
            conversationId: context.conversationId,
            callId: context.callId,
            callNonceB64: context.callNonceB64,
            livekitIdentity: livekitIdentity,
            userId: configuration.userId,
            deviceId: configuration.deviceId,
            joinedAtMs: joinedAtMs
        )
        // Relue avant d'être signée : jamais de preuve que les autres refuseraient.
        guard (try? E2EEV2CallJoinProof.parse(proof.canonical)) == proof else {
            throw E2EEV2CallFormatError.invalidField
        }
        let signature = try configuration.sign(Data(proof.canonical.utf8))
        return E2EEV2CallJoinProof.message(E2EEV2SignedString(
            canonical: proof.canonical,
            signatureB64: signature.base64EncodedString()
        ))
    }

    /// Un participant distant est là : son délai commence.
    func expect(_ identity: String, at now: Date) {
        lock.lock()
        defer { lock.unlock() }
        present.insert(identity)
        guard devices[identity] == nil, arrivals[identity] == nil else { return }
        startDeadline(identity, at: now)
    }

    /// À appeler sous le verrou.
    private func startDeadline(_ identity: String, at now: Date) {
        arrivals[identity] = now
        // Absente au plafond, elle n'était plus attendue : son retour est une nouvelle arrivée.
        if let since = unprovenSince[identity], now.timeIntervalSince(since) < Self.ceiling { return }
        unprovenSince[identity] = now
    }

    /// À chaque événement et à chaque piste d'un participant : un `sid` nouveau le remet à « non prouvé »,
    /// que le SDK ait annoncé son départ ou non.
    func connection(_ identity: String, sid: String, at now: Date) -> Connection {
        lock.lock()
        defer { lock.unlock() }
        present.insert(identity)
        guard let known = sids[identity] else {
            sids[identity] = sid
            return .first
        }
        guard known != sid || departed.contains(identity) else { return .unchanged }
        departed.remove(identity)
        sids[identity] = sid
        devices[identity] = nil
        acceptsSameHour.remove(identity)
        startDeadline(identity, at: now)
        let count = (returns[identity] ?? 0) + 1
        returns[identity] = count
        return count > E2EEV2CallRejoinBudget.maximum ? .tooManyReturns : .returned
    }

    /// Cet appareil quitte la salle et rejoint le même appel (§10.6) : plus personne n'est prouvé, et il ne
    /// garde que la dernière heure de jonction de chacun, leurs retours, et depuis quand chacun est sans preuve.
    func startRejoin() {
        lock.lock()
        defer { lock.unlock() }
        arrivals.removeAll()
        devices.removeAll()
        present.removeAll()
        sids.removeAll()
        departed.removeAll()
        acceptsSameHour = Set(lastJoinedAtMs.keys)
    }

    /// Heure de jonction d'une nouvelle preuve : strictement plus grande que la précédente, même si l'horloge a reculé.
    static func nextJoinedAtMs(after previous: Int64, now: Int64) -> Int64 { max(now, previous + 1) }

    /// Un participant est dans la salle, sans que son délai commence : de quoi
    /// lui attribuer une preuve dont le SDK n'a pas résolu l'émetteur.
    func announce(_ identity: String) {
        lock.lock()
        defer { lock.unlock() }
        present.insert(identity)
    }

    /// Preuve dont le SDK n'a pas résolu l'émetteur : le SDK Swift lit
    /// l'émetteur d'un paquet chiffré dans le paquet intérieur, que d'autres
    /// SDK ne remplissent pas (D.11). Elle est attribuée à l'identité qu'elle
    /// nomme, seulement si ce participant est dans la salle, puis vérifiée en
    /// entier, sous le même verrou. La signature atteste que l'appareil nommé
    /// a écrit cette preuve pour cet appel, pas que ce paquet vient de sa
    /// connexion : un rejeu ne prouve que son véritable auteur. `nil` : rien
    /// n'est conclu, le paquet est ignoré.
    func receiveUnattributed(_ message: Data) -> (identity: String, outcome: Outcome)? {
        guard let signed = try? E2EEV2CallJoinProof.readMessage(message),
              let identity = (try? E2EEV2CallJoinProof.parse(signed.canonical))?.livekitIdentity else { return nil }
        let verified = verifiedDevice(signed, from: identity)
        lock.lock()
        defer { lock.unlock() }
        guard present.contains(identity) || arrivals[identity] != nil || devices[identity] != nil else { return nil }
        guard let verified else { return (identity, .rejected) }
        return (identity, record(verified, for: identity))
    }

    func remove(_ identity: String) {
        lock.lock()
        defer { lock.unlock() }
        arrivals[identity] = nil
        devices[identity] = nil
        present.remove(identity)
        departed.insert(identity)
    }

    /// Une personne absente et jamais prouvée est-elle attendue ? Le cadenas reste ouvert, même en groupe (§10.6).
    var awaitsAbsentUnproven: Bool {
        lock.lock()
        defer { lock.unlock() }
        return unprovenSince.keys.contains { !present.contains($0) }
    }

    /// Cette personne n'est plus attendue : raccrochée d'après le serveur, ou absente au bout de son temps.
    func stopAwaiting(_ userId: String) {
        lock.lock()
        defer { lock.unlock() }
        for identity in unprovenSince.keys where identity.hasPrefix(userId + ".") && !present.contains(identity) {
            unprovenSince[identity] = nil
        }
    }

    /// Vérifie un message du sujet `sq.e2ee.join`, déjà déchiffré par le SDK.
    /// `senderIdentity` est l'identité LiveKit de l'émetteur du paquet.
    func receive(_ message: Data, from senderIdentity: String) -> Outcome {
        guard let signed = try? E2EEV2CallJoinProof.readMessage(message),
              let verified = verifiedDevice(signed, from: senderIdentity) else { return .rejected }
        lock.lock()
        defer { lock.unlock() }
        return record(verified, for: senderIdentity)
    }

    /// L'appareil certifié qui a signé cette preuve pour cet appel, sous cette identité.
    private func verifiedDevice(_ signed: E2EEV2SignedString, from senderIdentity: String) -> Verified? {
        let context = configuration.context
        guard let proof = try? E2EEV2CallJoinProof.parse(signed.canonical),
              proof.conversationId == context.conversationId,
              proof.callId == context.callId,
              proof.callNonceB64 == context.callNonceB64,
              proof.livekitIdentity == senderIdentity,
              // L'appareil local ne rejoint qu'une fois, sous sa propre identité.
              proof.deviceId != configuration.deviceId,
              let signingKey = configuration.deviceSigningKey(proof.userId, proof.deviceId),
              signed.verify(with: signingKey),
              // Heure de jonction plausible : pas avant le descripteur, pas dans
              // le futur, à l'écart d'horloge près (v0.4.25).
              proof.joinedAtMs >= (context.createdAtMs ?? 0) - Self.joinClockSkewMs,
              proof.joinedAtMs <= configuration.nowMs() + Self.joinClockSkewMs else {
            return nil
        }
        return Verified(device: Device(userId: proof.userId, deviceId: proof.deviceId), joinedAtMs: proof.joinedAtMs)
    }

    /// À appeler sous le verrou.
    private func record(_ verified: Verified, for senderIdentity: String) -> Outcome {
        let device = verified.device
        if let known = devices[senderIdentity] {
            // L'identité porte l'appareil : elle n'en change jamais.
            return known == device ? .confirmed : .rejected
        }
        if let previous = lastJoinedAtMs[senderIdentity] {
            // Preuve arrivée avant l'annonce de sa nouvelle connexion : enregistrer son heure rendrait ses
            // renvois « déjà vus », et l'appel finirait au bout du délai (D.11).
            guard present.contains(senderIdentity) else { return .stale }
            // Un retour n'est prouvé que par une jonction plus récente ; après notre propre reprise, la même heure suffit.
            guard acceptsSameHour.contains(senderIdentity) ? verified.joinedAtMs >= previous : verified.joinedAtMs > previous else {
                return .stale
            }
        }
        acceptsSameHour.remove(senderIdentity)
        lastJoinedAtMs[senderIdentity] = verified.joinedAtMs
        devices[senderIdentity] = device
        arrivals[senderIdentity] = nil
        unprovenSince[senderIdentity] = nil
        return .proven
    }

    /// Quelqu'un est-il entré dans la salle depuis que nous y sommes ?
    var hasSeenSomeone: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !sids.isEmpty
    }

    /// Utilisateurs vus avant notre reprise, prouvés ou non, et pas encore revus dans la salle.
    func missingUserIds() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(Set(lastJoinedAtMs.keys).union(unprovenSince.keys).filter { !present.contains($0) }
            .compactMap { $0.split(separator: ".").first.map(String.init) })
    }

    func isProven(_ identity: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return devices[identity] != nil
    }

    /// Utilisateur que la preuve de jonction de cette identité a prouvé.
    func provenUserId(_ identity: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return devices[identity]?.userId
    }

    /// Quelqu'un de présent n'est-il pas encore prouvé ?
    var awaitsProof: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !arrivals.isEmpty
    }

    /// Qui attendre quand cette identité quitte la salle, prouvée ou non.
    func awaitedUserId(_ identity: String) -> String? {
        provenUserId(identity) ?? identity.split(separator: ".").first.map(String.init)
    }

    /// Temps d'attente d'une personne partie : jamais au-delà du plafond de qui n'a rien prouvé.
    func patience(for userId: String, at now: Date) -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        let since = unprovenSince.filter { $0.key.hasPrefix(userId + ".") }.values.min()
        return since.map { max(0, Self.ceiling - now.timeIntervalSince($0)) } ?? .infinity
    }

    /// Participants présents, sans preuve valide au bout de leur délai ou du plafond.
    func overdue(at now: Date) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return arrivals
            .filter { identity, arrival in
                now.timeIntervalSince(arrival) >= Self.deadline
                    || now.timeIntervalSince(unprovenSince[identity] ?? arrival) >= Self.ceiling
            }
            .map(\.key)
            .sorted()
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        arrivals.removeAll()
        devices.removeAll()
        present.removeAll()
        lastJoinedAtMs.removeAll()
        unprovenSince.removeAll()
        sids.removeAll()
        returns.removeAll()
        departed.removeAll()
        acceptsSameHour.removeAll()
    }
}

/// Reprise d'un appel chiffré après une coupure (§10.6), pour qui perd la connexion : le temps et les essais qui
/// restent. `ContinuousClock` compte aussi la veille : une app réveillée trop tard met fin à l'appel sans essayer.
struct E2EEV2CallRejoinBudget {
    /// Reconnexion rapide du SDK, comprise dans le total.
    static let quickReconnect: Duration = .seconds(10)
    static let total: Duration = .seconds(30)
    /// Salle rejointe où personne n'entre : la reprise est finie.
    static let emptyRoom: Duration = .seconds(10)
    /// Un seul essai à la fois, route comprise : deux essais s'éjecteraient sous la même identité.
    static let attempt: Duration = .seconds(8)
    /// Reprises par appel et par identité, comptées des deux côtés : la clé de trame ne change pas.
    static let maximum = 10
    private static let pauses: [Duration] = [.zero, .seconds(1), .seconds(2), .seconds(4), .seconds(8)]

    private(set) var lostAt: ContinuousClock.Instant?
    /// Salles où le serveur nous a mis : un essai qui n'y arrive pas ne compte pas.
    private(set) var rejoined = 0
    private var attempts = 0
    /// Salle neuve rejointe, première preuve pas encore acceptée : la reprise n'est pas finie.
    private var awaitsProof = false

    /// Premier signe de coupure ; les suivants ne relancent pas le chronomètre.
    mutating func lost(at now: ContinuousClock.Instant) {
        guard lostAt == nil else { return }
        lostAt = now
        attempts = 0
    }

    /// Reconnexion rapide réussie. Avant la première preuve d'une salle neuve, l'ancien chronomètre continue.
    mutating func restored() {
        if !awaitsProof { lostAt = nil }
    }

    mutating func joinedAgain() {
        rejoined += 1
        attempts = 0
        awaitsProof = true
    }

    /// Entré dans la salle, mais la liaison n'a pas abouti : essai raté, que les autres comptent comme un retour.
    mutating func enteredInVain() { rejoined += 1 }

    /// Première preuve acceptée dans la salle neuve, ou personne au bout de 10 secondes : la reprise est finie,
    /// une coupure suivante a son propre chronomètre.
    mutating func finished() {
        guard awaitsProof else { return }
        awaitsProof = false
        lostAt = nil
    }

    /// Le réseau revient : le prochain essai part tout de suite.
    mutating func networkReturned() { attempts = 0 }

    func remaining(at now: ContinuousClock.Instant) -> Duration {
        guard let lostAt else { return Self.total }
        return max(.zero, Self.total - lostAt.duration(to: now))
    }

    /// Attente avant le prochain essai ; `nil` : l'appel prend fin. Jamais avant 30 secondes : le retour du réseau
    /// interrompt l'attente.
    mutating func nextPause(at now: ContinuousClock.Instant) -> Duration? {
        let left = remaining(at: now)
        guard left > .zero, rejoined < Self.maximum else { return nil }
        let pause = Self.pauses[min(attempts, Self.pauses.count - 1)]
        attempts += 1
        return min(pause, left)
    }

    func attemptLimit(at now: ContinuousClock.Instant) -> Duration { min(Self.attempt, remaining(at: now)) }
}

/// Départ d'une personne prouvée (§10.6), pour qui reste : raccrochage ou coupure ? Le serveur tranche.
enum E2EEV2CallDeparture {
    static let patience: Duration = .seconds(35)
    /// Lectures de l'état de l'appel, comptées depuis le départ.
    static let readings: [Duration] = [.seconds(2), .seconds(10)]
    /// Seul dans un groupe où le téléphone de quelqu'un sonne encore : relecture, une minute au plus.
    static let ringingPause: Duration = .seconds(5)
    static let ringingReadings = 12

    enum Verdict: Equatable { case callEnded, left, waiting }

    static func verdict(of userId: String, in state: CallLiveState) -> Verdict {
        guard ["ACTIVE", "RINGING"].contains(state.status.uppercased()) else { return .callEnded }
        let person = state.participants.first { $0.userId == userId }
        return person?.status.lowercased() == "joined" ? .waiting : .left
    }

    static func someoneRings(in state: CallLiveState) -> Bool {
        state.participants.contains { $0.status.lowercased() == "ringing" }
    }
}
