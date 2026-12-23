import Foundation

struct SpeedtestMeasurementInterval: Codable, Equatable, Sendable {
    let startMs: Int64
    let endMs: Int64
    let bytes: Int64
}

struct SpeedtestTimedRate: Codable, Equatable, Sendable {
    let elapsedMs: Int64
    let mbps: Double
}

struct SpeedtestPhaseTrace: Codable, Equatable, Sendable {
    let phase: String
    let attemptId: String
    let startOffsetMs: Int64
    let warmupEndOffsetMs: Int64
    let measurementEndOffsetMs: Int64
    let totalEndOffsetMs: Int64
    let measuredBytes: Int64
    let totalTransferredBytes: Int64
    let byteSource: String
    let sampleByteSource: String
    let liveWindowMs: Int64
    let peakWindowMs: Int64
    let samples: [SpeedtestMeasurementInterval]
    var finalMeasurement: SpeedtestFinalMeasurement? = nil
    /// Blocage de l'envoi (#2088), absent sans blocage.
    var stall: SpeedtestStall? = nil
    /// Optional clock boundaries of the sample counter, independent of payload measurement.
    var sampleStartOffsetMs: Int64? = nil
    var sampleEndOffsetMs: Int64? = nil

    var sampleStartMs: Int64 { sampleStartOffsetMs ?? warmupEndOffsetMs }
    var sampleEndMs: Int64 { sampleEndOffsetMs ?? measurementEndOffsetMs }
    var sampleDurationMs: Int64 { sampleEndMs - sampleStartMs }
    var usefulDurationMs: Int64 { measurementEndOffsetMs - warmupEndOffsetMs }
    var recentSeries: [SpeedtestTimedRate] { SpeedtestTraceMath.windows(samples, windowMs: liveWindowMs) }
    var averageSeries: [SpeedtestTimedRate] {
        var bytes: Int64 = 0
        return samples.map { sample in
            bytes += sample.bytes
            return SpeedtestTimedRate(elapsedMs: sample.endMs, mbps: SpeedtestTraceMath.mbps(bytes: Double(bytes), durationMs: sample.endMs - sampleStartMs))
        }
    }
    /// Courbe du détail, découpée comme celle d'Android (`presentTrace`, QA-063) : un trou
    /// de mesure n'est pas relié. Sur une trace iOS (un seul compteur, échantillons contigus
    /// depuis `sampleStartMs`), c'est `recentSeries` en un seul segment.
    var curveSegments: [[SpeedtestTimedRate]] {
        guard sampleStartMs >= 0, sampleEndMs > sampleStartMs else { return [] }
        return SpeedtestTraceMath.segments(samples, startMs: sampleStartMs, endMs: sampleEndMs)
    }
    /// Médiane de débit (QA-063), règle commune avec Android et le site : elle suit le
    /// compteur de la moyenne et du MAX affichés à côté. Un reçu final qui a ses intervalles
    /// l'emporte, sur son axe (0 → durée du reçu) ; sinon, les fenêtres de la courbe.
    /// p50 interpolé sur toutes les fenêtres gardées ; `nil` s'il n'en reste aucune.
    var throughputMedianMbps: Double? {
        let segments: [[SpeedtestTimedRate]]
        if let receipt = finalMeasurement, !receipt.samples.isEmpty {
            segments = SpeedtestTraceMath.segments(receipt.samples, startMs: 0, endMs: receipt.durationMs)
        } else {
            segments = curveSegments
        }
        return SpeedtestTraceMath.percentile(segments.flatMap { $0 }.map(\.mbps), 0.5)
    }
}

struct SpeedtestFinalMeasurement: Codable, Equatable, Sendable {
    let bytes: Int64
    let durationMs: Int64
    let source: String
    let averageMbps: Double
    let maxMbps: Double?
    let peakWindowMs: Int64
    let samples: [SpeedtestMeasurementInterval]
}

struct SpeedtestAbandonedAttempt: Codable, Equatable, Sendable {
    let phase: String
    let attemptId: String
    let startOffsetMs: Int64
    let endOffsetMs: Int64
    let reason: String
    /// Blocage d'un envoi figé, écarté de `phases` (#2088).
    var stall: SpeedtestStall? = nil
}

/// Blocage d'une phase d'envoi (contrat #2088, schéma strict : ces quatre champs et aucun autre).
/// Un flux est bloqué quand il passe au moins 1 s d'affilée, dans la fenêtre de mesure, sans
/// remettre aucun bloc à TCP, alors que des données attendent dans son tampon d'envoi à chaque
/// relevé. `availableSendBuffer` compte ces octets en attente, pas la place libre : mesuré le 20/12
/// en boucle locale, un serveur suspendu laisse le tampon à 4 Mio pendant tout le blocage. Un
/// tampon plein seul est l'état normal d'un flux saturé ; un tampon vide sans remise veut dire
/// que l'app n'écrit plus.
struct SpeedtestStall: Codable, Equatable, Sendable {
    let streams: Int
    let stalledStreams: Int
    /// Vrai si aucun flux n'a perdu sa viabilité du premier blocage à la fin de la mesure.
    let pathStayedViable: Bool
    /// Dernière progression du premier flux bloqué, en décalage de trace.
    let firstStallOffsetMs: Int64
}

/// Détection des blocages, sans réseau : le runner lui passe les remises de blocs à TCP, les
/// changements de viabilité et, à chaque relevé de la mesure, le tampon d'envoi libre de chaque flux.
struct SpeedtestStallDetector: Sendable {
    static let minimumStallSeconds: Double = 1
    let streams: Int
    private var lastProgress: [Double]
    private var pendingSince: [Double?]
    private var viable: [Bool]
    private var stalled = Set<Int>()
    private var firstStall: Double?
    private var lostViability = false

    /// `start` : début de la fenêtre de mesure. Un flux figé depuis la chauffe compte à partir de là.
    init(streams: Int, start: Double) {
        self.streams = max(0, streams)
        lastProgress = Array(repeating: start, count: self.streams)
        pendingSince = Array(repeating: nil, count: self.streams)
        viable = Array(repeating: true, count: self.streams)
    }

    mutating func progress(stream: Int, at time: Double) {
        guard lastProgress.indices.contains(stream) else { return }
        lastProgress[stream] = max(lastProgress[stream], time)
    }

    mutating func viability(stream: Int, _ isViable: Bool) {
        guard viable.indices.contains(stream) else { return }
        viable[stream] = isViable
        if !isViable, firstStall != nil { lostViability = true }
    }

    /// Un relevé : `availableSendBuffers[i]` = octets en attente dans le tampon d'envoi du flux,
    /// nil quand la pile ne le donne pas (pas de blocage alors).
    mutating func sample(at time: Double, availableSendBuffers: [Int?]) {
        for stream in 0..<streams {
            let buffer = stream < availableSendBuffers.count ? availableSendBuffers[stream] : nil
            guard let buffer, buffer > 0 else { pendingSince[stream] = nil; continue }
            let pending = pendingSince[stream] ?? time
            pendingSince[stream] = pending
            // Les deux conditions tiennent ensemble depuis le plus tardif des deux instants :
            // données en attente à chaque relevé depuis `pending`, aucune remise depuis `lastProgress`.
            guard time - max(pending, lastProgress[stream]) >= Self.minimumStallSeconds else { continue }
            stalled.insert(stream)
            firstStall = min(firstStall ?? lastProgress[stream], lastProgress[stream])
        }
        if firstStall != nil, viable.contains(false) { lostViability = true }
    }

    func summary(offset: (Double) -> Int64) -> SpeedtestStall? {
        guard let firstStall, !stalled.isEmpty else { return nil }
        return SpeedtestStall(streams: streams, stalledStreams: stalled.count,
                              pathStayedViable: !lostViability, firstStallOffsetMs: offset(firstStall))
    }
}

struct SpeedtestRunTransferredBytes: Codable, Equatable, Sendable {
    var download: Int64 = 0
    var upload: Int64 = 0
}

/// Numéro de méthodologie, commun à iOS et Android : un même numéro garantit la
/// même mesure sur les deux apps, et le serveur s'y fie pour comparer les tests.
/// v6 : latence minimale, P90 et trace de mesure. v7 (20/10) : la v6, avec la
/// gigue en moyenne des écarts successifs, au repos comme sous charge.
/// ⚠️ Une build qui envoie la v7 ne part pas en TestFlight tant que le serveur
/// la compare encore à « === 6 ».
enum SpeedtestMethodology {
    static let current = 7
}

struct SpeedtestMeasurementTrace: Codable, Equatable, Sendable {
    let runId: String
    let phases: [SpeedtestPhaseTrace]
    let abandonedAttempts: [SpeedtestAbandonedAttempt]
    var schemaVersion: Int = 1
    var methodologyVersion: Int = SpeedtestMethodology.current
    var runTransferredBytes: SpeedtestRunTransferredBytes? = nil
}

enum SpeedtestTraceMath {
    static func mbps(bytes: Double, durationMs: Int64) -> Double {
        guard bytes.isFinite, bytes >= 0, durationMs > 0 else { return 0 }
        return bytes * 8 / Double(durationMs) / 1000
    }

    static func windows(_ samples: [SpeedtestMeasurementInterval], windowMs: Int64) -> [SpeedtestTimedRate] {
        let clean = samples.filter { $0.bytes >= 0 && $0.endMs > $0.startMs }
        guard let first = clean.map(\.startMs).min() else { return [] }
        let integral = SpeedtestIntervalIntegral(clean)
        return Set(clean.map(\.endMs)).sorted().compactMap { end in
            let start = end - max(1000, windowMs)
            guard start >= first else { return nil }
            return SpeedtestTimedRate(elapsedMs: end, mbps: mbps(bytes: integral.bytes(start: start, end: end), durationMs: end - start))
        }
    }

    /// Découpe commune avec Android (`measuredSegments`, QA-063) : échantillons valides compris
    /// dans [startMs, endMs], triés par début ; un échantillon qui commence avant la fin du
    /// précédent gardé est écarté ; un trou (début ≠ fin du précédent) ouvre un segment, et
    /// aucune fenêtre de 1 s ne le traverse ; un segment de moins de deux fenêtres est écarté.
    static func segments(_ samples: [SpeedtestMeasurementInterval], startMs: Int64, endMs: Int64) -> [[SpeedtestTimedRate]] {
        let ordered = samples.enumerated()
            .filter { $0.element.startMs >= startMs && $0.element.endMs <= endMs
                && $0.element.endMs > $0.element.startMs && $0.element.bytes >= 0 }
            .sorted { ($0.element.startMs, $0.offset) < ($1.element.startMs, $1.offset) }
            .map(\.element)
        var groups: [[SpeedtestMeasurementInterval]] = []
        var previousEnd: Int64?
        for sample in ordered {
            if let end = previousEnd, sample.startMs < end { continue }
            if sample.startMs != previousEnd { groups.append([]) }
            groups[groups.count - 1].append(sample)
            previousEnd = sample.endMs
        }
        return groups.map { windows($0, windowMs: 1000) }.filter { $0.count >= 2 }
    }

    static func percentile(_ values: [Double], _ percentage: Double) -> Double? {
        let values = values.filter { $0.isFinite && $0 >= 0 }.sorted()
        guard !values.isEmpty else { return nil }
        let position = Double(values.count - 1) * min(1, max(0, percentage))
        let lower = Int(position.rounded(.down)), upper = Int(position.rounded(.up))
        return values[lower] + (values[upper] - values[lower]) * (position - Double(lower))
    }
}

private struct SpeedtestIntervalIntegral {
    let times: [Int64]
    let areas: [Double]
    let rates: [Double]

    init(_ samples: [SpeedtestMeasurementInterval]) {
        var deltas: [Int64: Double] = [:]
        for sample in samples {
            let rate = Double(sample.bytes) / Double(sample.endMs - sample.startMs)
            deltas[sample.startMs, default: 0] += rate
            deltas[sample.endMs, default: 0] -= rate
        }
        times = deltas.keys.sorted()
        var areas: [Double] = [], rates: [Double] = [], rate = 0.0, area = 0.0
        for (index, time) in times.enumerated() {
            if index > 0 { area += rate * Double(time - times[index - 1]) }
            rate = max(0, rate + (deltas[time] ?? 0))
            areas.append(area); rates.append(rate)
        }
        self.areas = areas; self.rates = rates
    }

    private func area(at time: Int64) -> Double {
        var lower = 0, upper = times.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if times[middle] <= time { lower = middle + 1 } else { upper = middle }
        }
        let index = lower - 1
        guard index >= 0 else { return 0 }
        return areas[index] + rates[index] * Double(time - times[index])
    }
    func bytes(start: Int64, end: Int64) -> Double { max(0, area(at: end) - area(at: start)).rounded() }
}


/// Scoped to one async run, including transport retries; never shared across runs.
enum SpeedtestTraceScope {
    @TaskLocal static var current: SpeedtestTraceRecorder?
}

final class SpeedtestTraceRecorder: @unchecked Sendable {
    let runId = UUID()
    let startedAt = Date()
    let origin = ProcessInfo.processInfo.systemUptime
    let ownerScopeId = LocalAccountScope.currentOwnerScopeId
    private let lock = NSLock()
    private var phases: [SpeedtestPhaseTrace] = []
    private var abandoned: [SpeedtestAbandonedAttempt] = []
    private var traffic = SpeedtestRunTransferredBytes()
    private var trafficObserved = false

    func recordTraffic(phase: String, bytes: Int) {
        guard bytes > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        trafficObserved = true
        if phase == "download" { traffic.download += Int64(bytes) } else { traffic.upload += Int64(bytes) }
    }

    func offset(_ time: Double) -> Int64 { max(0, Int64(((time - origin) * 1000).rounded())) }
    func abandon(phase: String, id: String, start: Double, reason: String, stall: SpeedtestStall? = nil) {
        lock.lock(); defer { lock.unlock() }
        guard abandoned.count < 64 else { return }
        abandoned.append(.init(phase: phase, attemptId: id, startOffsetMs: offset(start),
                               endOffsetMs: offset(ProcessInfo.processInfo.systemUptime), reason: reason, stall: stall))
    }
    /// Phase retenue pour ce sens, pour la remettre si un second essai la remplace (SPD-1).
    func retainedPhase(_ phase: String) -> SpeedtestPhaseTrace? {
        lock.lock(); defer { lock.unlock() }
        return phases.first { $0.phase == phase }
    }

    /// Remet une phase gardée plus tôt. Son identité ne doit pas figurer deux fois : la mention
    /// « remplacée » écrite à son départ est retirée, et celle qui l'a remplacée devient abandonnée.
    func restore(_ value: SpeedtestPhaseTrace) {
        lock.lock(); defer { lock.unlock() }
        abandoned.removeAll { $0.attemptId == value.attemptId }
        if let current = phases.first(where: { $0.phase == value.phase }), current.attemptId != value.attemptId,
           abandoned.count < 64 {
            abandoned.append(.init(phase: current.phase, attemptId: current.attemptId, startOffsetMs: current.startOffsetMs,
                                   endOffsetMs: current.totalEndOffsetMs, reason: "REPLACED"))
        }
        phases.removeAll { $0.phase == value.phase }
        phases.append(value)
    }

    /// `sampleSource` : provenance des octets des intervalles, quand elle diffère de celle du
    /// sens (envoi HTTPS confirmé par le serveur) ; sinon celle du sens.
    func retain(phase: String, id: String, start: Double, baseline: Double, end: Double,
                measuredBytes: Int, totalBytes: Int, source: String, sampleSource: String? = nil,
                samples: [SpeedtestMeasurementInterval],
                finalMeasurement: SpeedtestFinalMeasurement? = nil, stall: SpeedtestStall? = nil) {
        let lower = offset(baseline), upper = offset(end)
        guard upper > lower else { return }
        let intervals = samples.map { SpeedtestMeasurementInterval(startMs: lower + $0.startMs, endMs: lower + $0.endMs, bytes: $0.bytes) }
        // Quantization uses one useful duration, so sample endpoints and phase bounds agree.
        let duration = samples.last?.endMs ?? upper - lower
        let value = SpeedtestPhaseTrace(phase: phase, attemptId: id, startOffsetMs: offset(start),
            warmupEndOffsetMs: lower, measurementEndOffsetMs: lower + duration,
            totalEndOffsetMs: max(lower + duration, offset(ProcessInfo.processInfo.systemUptime)),
            measuredBytes: Int64(measuredBytes), totalTransferredBytes: Int64(totalBytes),
            byteSource: source, sampleByteSource: sampleSource ?? (phase == "download" ? "client-received" : "client-written"),
            liveWindowMs: 1000, peakWindowMs: max(1000, Int64(Double(duration) * 0.3)), samples: intervals, finalMeasurement: finalMeasurement,
            stall: stall)
        lock.lock(); defer { lock.unlock() }
        if let old = phases.first(where: { $0.phase == phase }), abandoned.count < 64 {
            abandoned.append(.init(phase: phase, attemptId: old.attemptId, startOffsetMs: old.startOffsetMs,
                                   endOffsetMs: old.totalEndOffsetMs, reason: "REPLACED"))
        }
        phases.removeAll { $0.phase == phase }; phases.append(value)
    }
    func snapshot(retainingUpload: Bool = true) -> SpeedtestMeasurementTrace? {
        lock.lock(); defer { lock.unlock() }
        let retained = phases.filter { retainingUpload || $0.phase != "upload" }
        guard !retained.isEmpty else { return nil }
        var dropped = abandoned
        if !retainingUpload, let upload = phases.first(where: { $0.phase == "upload" }), dropped.count < 64 {
            dropped.append(.init(phase: "upload", attemptId: upload.attemptId, startOffsetMs: upload.startOffsetMs,
                                 endOffsetMs: upload.totalEndOffsetMs, reason: "INSUFFICIENT_DATA", stall: upload.stall))
        }
        var trace = SpeedtestMeasurementTrace(runId: runId.uuidString, phases: retained, abandonedAttempts: dropped)
        trace.runTransferredBytes = trafficObserved ? traffic : nil
        return trace
    }
}
