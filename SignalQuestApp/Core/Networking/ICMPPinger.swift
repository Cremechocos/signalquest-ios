import Darwin
import Foundation
import os

/// Écho ICMP — la mesure de latence de référence.
///
/// Le speedtest chronométrait jusqu'ici un `connect` TCP, et son chronomètre partait
/// AVANT `NWConnection.start()` : chaque échantillon englobait la résolution DNS,
/// l'évaluation de chemin et la création d'une file d'attente. D'où un ping
/// systématiquement au-dessus de ce que rapporte `ping` en ligne de commande.
///
/// iOS autorise l'ICMP **sans entitlement** via une socket `SOCK_DGRAM` (et non
/// `SOCK_RAW`, qui exige les privilèges root) : c'est le mécanisme de l'exemple
/// `SimplePing` d'Apple. Ici le chronomètre n'entoure que `send` → `recv`.
///
/// ## Deux pièges du mode `SOCK_DGRAM`
///
/// 1. **L'identifiant ne nous appartient pas.** En `SOCK_DGRAM`, le noyau réécrit le
///    champ identifiant de l'écho avec le sien pour démultiplexer les réponses entre
///    processus. Apparier les réponses sur l'identifiant qu'on a écrit ne marche donc
///    pas : on apparie sur le **numéro de séquence** et sur une signature placée dans
///    la charge utile.
/// 2. **L'en-tête IP est parfois présent.** Selon la pile, `recvfrom` rend le datagramme
///    avec ou sans en-tête IPv4. On le détecte (version 4 dans le quartet de poids fort)
///    et on le saute le cas échéant. En IPv6, l'en-tête n'est jamais livré.
struct ICMPPinger: Sendable {

    enum Failure: Error, Equatable {
        /// La socket ICMP n'a pas pu être ouverte — réseau restreint, sandbox, ou pile
        /// sans ICMP. C'est le signal qui déclenche le repli TCP.
        case socketUnavailable
        case hostUnresolved
        case timedOut
    }

    /// Un aller-retour réussi.
    struct Sample: Sendable {
        let rttMs: Double
        let sequence: UInt16
    }

    let host: String
    /// Délai maximal d'attente d'une réponse, par échantillon.
    let timeout: TimeInterval

    init(host: String, timeout: TimeInterval = 2) {
        self.host = host
        self.timeout = timeout
    }

    // MARK: Série

    /// Envoie `count` échos espacés de `intervalMs` et renvoie les allers-retours
    /// réussis. Les pertes ne lèvent pas d'erreur : sur un lien mobile, perdre un
    /// paquet est une information, pas une panne.
    ///
    /// Lève `socketUnavailable` ou `hostUnresolved` — les deux seuls cas où le repli
    /// TCP doit prendre la main, parce qu'aucun échantillon ne sera jamais produit.
    /// - Parameter onSample: appelé à CHAQUE écho reçu, avec la série complète
    ///   accumulée jusque-là.
    ///
    ///   Sans ce rapport, l'appelant n'obtient rien avant la fin de la série : à
    ///   9 échantillons espacés de 350 ms, l'écran restait vide plus de 3 secondes
    ///   puis affichait tout d'un coup. La série est passée ENTIÈRE plutôt qu'un
    ///   échantillon seul, pour que l'appelant n'ait aucun état mutable à gérer —
    ///   et parce que la valeur affichée (minimum, gigue) se calcule sur la série,
    ///   pas sur le dernier écho.
    /// `giveUpAfterLeadingLosses` : abandonne la série quand les N premiers échos
    /// sont tous perdus. Un hôte qui filtre l'ICMP (les POP iPerf Bouygues) faisait
    /// sinon payer la série entière en délais d'attente — près de 12 s avant le repli.
    func ping(
        count: Int,
        intervalMs: Double,
        giveUpAfterLeadingLosses: Int? = nil,
        onSample: (@Sendable ([Sample]) -> Void)? = nil
    ) async throws -> [Sample] {
        try await pingSeries(
            count: count, intervalMs: intervalMs, deadline: .infinity,
            giveUpAfterLeadingLosses: giveUpAfterLeadingLosses, onSample: onSample
        ).samples
    }

    struct Series: Sendable {
        var samples: [Sample] = []
        /// Échos terminés, réponse ou délai individuel écoulé. Une interruption
        /// par la fin de la phase ne constitue pas une perte de paquet.
        var attemptStarts: [TimeInterval] = []
        var attempts: Int { attemptStarts.count }
    }

    /// Échéance absolue en secondes de systemUptime, résolution et pauses comprises.
    func pingSeries(
        count: Int,
        intervalMs: Double,
        deadline: TimeInterval,
        resolvedHost: ResolvedHost? = nil,
        paceFromStart: Bool = false,
        onAttempt: (@Sendable (Series) -> Void)? = nil,
        giveUpAfterLeadingLosses: Int? = nil,
        onSample: (@Sendable ([Sample]) -> Void)? = nil
    ) async throws -> Series {
        var series = Series()
        let limit = UInt16(clamping: count)
        guard limit > 0, !Task.isCancelled, Self.now < deadline else { return series }
        let resolved: ResolvedHost
        if let resolvedHost { resolved = resolvedHost }
        else { resolved = try await Self.resolve(host: host, deadline: deadline) }
        guard !Task.isCancelled, Self.now < deadline else { return series }
        let handle = try ICMPSocketHandle(family: resolved.family)
        defer { handle.close() }

        let cancelled = OSAllocatedUnfairLock(initialState: false)
        for sequence in 0..<limit {
            guard !Task.isCancelled, Self.now < deadline else { break }
            let started = Self.now
            let sample = try await withTaskCancellationHandler {
                try await Self.onProbeQueue {
                    handle.roundTrip(
                        to: resolved, sequence: sequence, timeout: timeout,
                        deadline: deadline, cancelled: cancelled
                    )
                }
            } onCancel: {
                cancelled.withLock { $0 = true }
            }
            guard !Task.isCancelled, Self.now < deadline else { break }
            // Une erreur de socket avant le délai ne prouve pas une perte.
            guard sample != nil || Self.now - started >= timeout else { break }
            series.attemptStarts.append(started)
            if let sample {
                series.samples.append(sample)
                onSample?(series.samples)
            }
            onAttempt?(series)
            if sample == nil && icmpShouldGiveUp(samplesSoFar: series.samples.count, attempts: series.attempts, giveUpAfterLeadingLosses: giveUpAfterLeadingLosses) {
                break
            }
            if sequence + 1 < limit {
                // À vide, espacer les départs. Une réponse lente ne déclenche
                // ni pause supplémentaire ni rafale pour rattraper le retard.
                let elapsed = paceFromStart ? Self.now - started : 0
                let pause = max(0, intervalMs / 1_000 - elapsed)
                guard pause > 0 else { continue }
                guard !Task.isCancelled, Self.now + pause < deadline else { break }
                try? await Task.sleep(for: .seconds(pause), tolerance: .milliseconds(1))
            }
        }
        return series
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// getaddrinfo peut rester bloqué dans le résolveur système. À l'échéance
    /// ou à l'annulation, arrêter de l'attendre sans ouvrir de socket ensuite.
    static func resolve(
        host: String, family: Int32 = AF_UNSPEC, deadline: TimeInterval
    ) async throws -> ResolvedHost {
        try Task.checkCancellation()
        let remaining = deadline - now
        guard remaining > 0 else { throw Failure.timedOut }
        let results = AsyncStream<Result<ResolvedHost, Error>> { continuation in
            probeQueue.async {
                continuation.yield(Result { try resolve(host: host, family: family) })
                continuation.finish()
            }
            if remaining.isFinite {
                probeQueue.asyncAfter(deadline: .now() + remaining) { continuation.finish() }
            }
        }
        for await result in results { return try result.get() }
        try Task.checkCancellation()
        throw Failure.timedOut
    }

    /// Les appels bloquants (résolution, `recvfrom`) tournent sur leur propre file
    /// et non sur le pool coopératif de Swift, qu'ils priveraient de threads.
    private static let probeQueue = DispatchQueue(label: "fr.signalquest.icmp-probe", qos: .utility, attributes: .concurrent)

    private static func onProbeQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            probeQueue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    // MARK: Résolution

    struct ResolvedHost: @unchecked Sendable {
        let family: Int32
        let storage: sockaddr_storage
        let length: socklen_t

        /// Adresse en clair (« 51.210.0.1 », « 2001:db8::1 »), à passer à la sonde TCP
        /// de repli : lui donner un NOM la ferait résoudre à chaque échantillon, dans
        /// la fenêtre chronométrée.
        var addressText: String? {
            var storage = self.storage
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = withUnsafePointer(to: &storage) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                    getnameinfo(
                        address, length,
                        &buffer, socklen_t(buffer.count),
                        nil, 0,
                        NI_NUMERICHOST
                    )
                }
            }
            guard status == 0 else { return nil }
            return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }

    /// Résout l'hôte UNE fois pour toute la série. C'est ce qui sort le DNS de la
    /// mesure : la sonde TCP repassait un nom d'hôte à chaque échantillon, donc chaque
    /// échantillon pouvait payer une résolution.
    static func resolve(host: String, family: Int32 = AF_UNSPEC) throws -> ResolvedHost {
        var hints = addrinfo()
        hints.ai_family = family
        hints.ai_socktype = SOCK_DGRAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else {
            throw Failure.hostUnresolved
        }
        defer { freeaddrinfo(result) }

        // Préférer IPv4 quand les deux existent : les POP publics du catalogue
        // répondent tous en v4, et l'ICMPv6 est plus souvent filtré.
        var candidate: UnsafeMutablePointer<addrinfo>? = first
        var chosen: UnsafeMutablePointer<addrinfo>?
        while let node = candidate {
            if node.pointee.ai_family == AF_INET { chosen = node; break }
            if chosen == nil, node.pointee.ai_family == AF_INET6 { chosen = node }
            candidate = node.pointee.ai_next
        }
        guard let selected = chosen else { throw Failure.hostUnresolved }

        var storage = sockaddr_storage()
        memcpy(&storage, selected.pointee.ai_addr, Int(selected.pointee.ai_addrlen))
        return ResolvedHost(
            family: selected.pointee.ai_family,
            storage: storage,
            length: selected.pointee.ai_addrlen
        )
    }
}

// MARK: - Socket

/// Enveloppe d'une socket ICMP. Les appels sont bloquants et volontairement synchrones :
/// `recvfrom` avec `SO_RCVTIMEO` borne l'attente, et l'ensemble tourne hors du fil
/// principal (voir l'appelant).
private struct ICMPSocketHandle {
    let descriptor: Int32
    let family: Int32

    init(family: Int32) throws {
        let proto = family == AF_INET6 ? IPPROTO_ICMPV6 : IPPROTO_ICMP
        let fd = socket(family, SOCK_DGRAM, proto)
        guard fd >= 0 else { throw ICMPPinger.Failure.socketUnavailable }
        self.descriptor = fd
        self.family = family
    }

    func close() { Darwin.close(descriptor) }

    /// Un aller-retour. `nil` = perdu ou expiré ; ce n'est pas une erreur.
    func roundTrip(
        to target: ICMPPinger.ResolvedHost,
        sequence: UInt16,
        timeout: TimeInterval,
        deadline: TimeInterval,
        cancelled: OSAllocatedUnfairLock<Bool>
    ) -> ICMPPinger.Sample? {
        guard !cancelled.withLock({ $0 }), ProcessInfo.processInfo.systemUptime < deadline else { return nil }
        let packet = ICMPPacket.echoRequest(family: family, sequence: sequence)
        var storage = target.storage
        let sent: Int = withUnsafePointer(to: &storage) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                packet.withUnsafeBytes { buffer in
                    sendto(descriptor, buffer.baseAddress, buffer.count, MSG_DONTWAIT, address, target.length)
                }
            }
        }
        guard sent > 0 else { return nil }

        // Le chronomètre démarre ICI, une fois le paquet parti : tout ce qui précède
        // (résolution, ouverture de socket) est hors mesure.
        let start = DispatchTime.now()
        let end = min(deadline, ProcessInfo.processInfo.systemUptime + timeout)

        var buffer = [UInt8](repeating: 0, count: 1_024)
        // Une réponse d'un autre écho (autre séquence, ou trafic ICMP concurrent) ne
        // doit pas être comptée : on relit jusqu'à trouver LA nôtre ou expirer.
        while !cancelled.withLock({ $0 }) {
            // Relire régulièrement le drapeau d'annulation sans fermer le descripteur
            // depuis une autre file pendant un recvfrom.
            let remaining = min(0.05, end - ProcessInfo.processInfo.systemUptime)
            guard remaining > 0 else { return nil }
            var tv = timeval(tv_sec: 0, tv_usec: max(1, Int32(remaining * 1_000_000)))
            guard setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size)) == 0 else { return nil }
            var sender = sockaddr_storage()
            var senderLength = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let received = buffer.withUnsafeMutableBytes { raw in
                withUnsafeMutablePointer(to: &sender) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                        recvfrom(descriptor, raw.baseAddress, raw.count, 0, address, &senderLength)
                    }
                }
            }
            if received < 0, errno == EAGAIN || errno == EINTR { continue }
            guard received > 0, ProcessInfo.processInfo.systemUptime < end else { return nil }
            let elapsedNs = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
            let payload = Data(buffer[0..<received])
            if ICMPPacket.isEchoReply(payload, family: family, sequence: sequence),
               ICMPPacket.isSameHost(sender, target.storage, family: family) {
                return ICMPPinger.Sample(rttMs: Double(elapsedNs) / 1_000_000, sequence: sequence)
            }
        }
        return nil
    }
}

// MARK: - Trames

/// Construction et lecture des trames ICMP. Volontairement séparé de la socket : c'est
/// la partie qu'on peut tester sans réseau, et c'est là que se logent les erreurs
/// silencieuses (somme de contrôle fausse, appariement trop laxiste).
enum ICMPPacket {

    static let echoRequestV4: UInt8 = 8
    static let echoReplyV4: UInt8 = 0
    static let echoRequestV6: UInt8 = 128
    static let echoReplyV6: UInt8 = 129

    /// Signature placée dans la charge utile. En `SOCK_DGRAM` le noyau réécrit
    /// l'identifiant, donc c'est elle — avec le numéro de séquence — qui distingue nos
    /// réponses de tout autre trafic ICMP de l'appareil.
    static let signature: [UInt8] = Array("SQPING".utf8)

    /// Écho complet, prêt à être envoyé.
    ///
    /// En IPv6 la somme de contrôle est calculée par le noyau (elle couvre un
    /// pseudo-en-tête que l'espace utilisateur ne connaît pas) : on laisse le champ à
    /// zéro. En IPv4 on la calcule nous-mêmes.
    static func echoRequest(family: Int32, sequence: UInt16, identifier: UInt16 = 0) -> Data {
        let isV6 = family == AF_INET6
        var packet = [UInt8]()
        packet.append(isV6 ? echoRequestV6 : echoRequestV4)   // type
        packet.append(0)                                       // code
        packet.append(contentsOf: [0, 0])                      // somme de contrôle
        packet.append(UInt8(identifier >> 8))
        packet.append(UInt8(identifier & 0xFF))
        packet.append(UInt8(sequence >> 8))
        packet.append(UInt8(sequence & 0xFF))
        packet.append(contentsOf: signature)

        if !isV6 {
            let sum = checksum(packet)
            packet[2] = UInt8(sum >> 8)
            packet[3] = UInt8(sum & 0xFF)
        }
        return Data(packet)
    }

    /// Somme de contrôle Internet (RFC 1071) : complément à un de la somme en
    /// complément à un des mots de 16 bits.
    static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var index = 0
        while index + 1 < bytes.count {
            sum += UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1])
            index += 2
        }
        if index < bytes.count {
            // Longueur impaire : le dernier octet est complété à droite par un zéro.
            sum += UInt32(bytes[index]) << 8
        }
        while sum >> 16 != 0 {
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        return UInt16(truncatingIfNeeded: ~sum)
    }

    /// Vrai si le datagramme est la réponse à NOTRE écho de ce numéro de séquence.
    ///
    /// Trois vérifications, et les trois comptent : le type (une réponse, pas notre
    /// propre écho renvoyé en boucle), la séquence (pas la réponse d'un échantillon
    /// précédent arrivée en retard — la compter fausserait le RTT à la baisse) et la
    /// signature (pas le ping d'un autre processus).
    static func isEchoReply(_ data: Data, family: Int32, sequence: UInt16) -> Bool {
        let body = strippingIPv4Header(data, family: family)
        guard body.count >= 8 + signature.count else { return false }
        let bytes = [UInt8](body)

        let expectedType = family == AF_INET6 ? echoReplyV6 : echoReplyV4
        guard bytes[0] == expectedType, bytes[1] == 0 else { return false }

        let replySequence = UInt16(bytes[6]) << 8 | UInt16(bytes[7])
        guard replySequence == sequence else { return false }

        return Array(bytes[8..<(8 + signature.count)]) == signature
    }

    /// L'écho vient-il de l'hôte visé ? En `SOCK_DGRAM`, Darwin livre à chaque socket
    /// ICMP les réponses des autres : deux séries lancées en parallèle (les candidats
    /// Auto) partagent signature et séquences, et la série d'un hôte qui filtre l'ICMP
    /// comptait l'écho d'un autre — à 0,0 ms.
    static func isSameHost(_ sender: sockaddr_storage, _ target: sockaddr_storage, family: Int32) -> Bool {
        var sender = sender, target = target
        if family == AF_INET6 {
            let a = withUnsafeBytes(of: &sender) { $0.load(as: sockaddr_in6.self).sin6_addr }
            let b = withUnsafeBytes(of: &target) { $0.load(as: sockaddr_in6.self).sin6_addr }
            return withUnsafeBytes(of: a) { x in withUnsafeBytes(of: b) { y in x.elementsEqual(y) } }
        }
        let a = withUnsafeBytes(of: &sender) { $0.load(as: sockaddr_in.self).sin_addr.s_addr }
        let b = withUnsafeBytes(of: &target) { $0.load(as: sockaddr_in.self).sin_addr.s_addr }
        return a == b
    }

    /// Retire l'en-tête IPv4 si la pile l'a livré. En `SOCK_DGRAM` le comportement
    /// varie ; en IPv6 l'en-tête n'est jamais présent.
    static func strippingIPv4Header(_ data: Data, family: Int32) -> Data {
        guard family != AF_INET6, let first = data.first else { return data }
        guard first >> 4 == 4 else { return data }
        let headerLength = Int(first & 0x0F) * 4
        guard headerLength >= 20, data.count > headerLength else { return data }
        return data.subdata(in: headerLength..<data.count)
    }
}

/// Vrai quand aucun écho n'est revenu après `giveUpAfterLeadingLosses` tentatives.
/// Un seul écho reçu suffit à garder la série : l'hôte répond, la perte est ponctuelle.
func icmpShouldGiveUp(samplesSoFar: Int, attempts: Int, giveUpAfterLeadingLosses: Int?) -> Bool {
    guard let limit = giveUpAfterLeadingLosses, limit > 0 else { return false }
    return samplesSoFar == 0 && attempts >= limit
}
