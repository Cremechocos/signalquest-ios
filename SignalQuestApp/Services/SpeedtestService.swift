import Foundation
import CoreLocation
import Network
import os
import UIKit
import WidgetKit
import Security
import SwiftData

// MARK: - Service protocol

protocol SpeedtestServicing: Sendable {
    func run(pathStatus: NetworkPathStatus, location: Coordinates?, settings: SpeedtestRunSettings) async throws -> SpeedtestRunResult
    func run(pathStatus: NetworkPathStatus, location: Coordinates?, settings: SpeedtestRunSettings, progress: SpeedtestProgressHandler?) async throws -> SpeedtestRunResult
    /// Un test est en cours, lancé d'où que ce soit (CAR-05).
    var isRunning: Bool { get }
    func save(_ result: SpeedtestRunResult) async throws
    func save(_ result: SpeedtestRunResult, streams: Int) async throws
    func save(_ result: SpeedtestRunResult, streams: Int, publishToMap: Bool) async throws
    func save(_ result: SpeedtestRunResult, streams: Int, publishToMap: Bool, shareExactLocation: Bool) async throws
    func details(id: String) async throws -> SpeedtestDetail
    func guestDeletionReceipts() -> [GuestSpeedtestDeletionReceipt]
    func deleteGuestSpeedtest(_ receipt: GuestSpeedtestDeletionReceipt) async throws
    /// Identifiant serveur d'un test de l'historique, `nil` s'il n'a jamais été
    /// envoyé (hors ligne) ou s'il précède la mémorisation de cet id.
    func serverId(forClientId clientId: UUID) async -> String?
    /// Publie a posteriori un test déjà envoyé sur la carte publique.
    /// Réservé aux comptes : la route exige une authentification.
    func publishOnMap(clientId: UUID, shareExactLocation: Bool) async throws
}

struct GuestSpeedtestDeletionReceipt: Codable, Equatable, Identifiable, Sendable {
    /// Identifiant serveur du speedtest, requis par la route DELETE.
    let id: String
    let clientSubmissionId: String
    let deleteToken: String
    let createdAt: Date
}

private enum GuestSpeedtestReceiptError: LocalizedError {
    case tokenGenerationFailed

    var errorDescription: String? {
        String(localized: "Impossible de créer le reçu de suppression local. Le speedtest invité n’a pas été envoyé. Réessaie.")
    }
}

private struct SpeedtestRetryDeferredError: LocalizedError {
    var errorDescription: String? {
        String(localized: "Envoi reporté par le serveur. La mesure reste enregistrée et sera renvoyée plus tard.")
    }
}

/// Les reçus invités sont sensibles : ils donnent le droit de supprimer une mesure.
/// Ils vivent donc dans un service Keychain dédié, et non dans UserDefaults.
final class GuestSpeedtestReceiptStore: @unchecked Sendable {
    private let store: TokenStore
    private let lock = NSLock()
    private let key = "guest-speedtest-deletion-receipts-v1"

    init(store: TokenStore = KeychainStore(service: "fr.signalquest.ios.guest-speedtests")) {
        self.store = store
    }

    func all() -> [GuestSpeedtestDeletionReceipt] {
        lock.withLock { readUnlocked() }
    }

    func upsert(_ receipt: GuestSpeedtestDeletionReceipt) {
        lock.withLock {
            var values = readUnlocked().filter { $0.id != receipt.id }
            values.append(receipt)
            writeUnlocked(values.sorted { $0.createdAt > $1.createdAt })
        }
    }

    func remove(id: String) {
        lock.withLock {
            writeUnlocked(readUnlocked().filter { $0.id != id })
        }
    }

    private func readUnlocked() -> [GuestSpeedtestDeletionReceipt] {
        guard let raw = try? store.string(for: key),
              let data = raw.data(using: .utf8),
              let values = try? JSONDecoder.signalQuest.decode([GuestSpeedtestDeletionReceipt].self, from: data) else {
            return []
        }
        return values
    }

    private func writeUnlocked(_ values: [GuestSpeedtestDeletionReceipt]) {
        guard !values.isEmpty else {
            try? store.remove(key)
            return
        }
        guard let data = try? JSONEncoder.signalQuest.encode(values),
              let raw = String(data: data, encoding: .utf8) else { return }
        try? store.set(raw, for: key, accessibility: .whenUnlocked)
    }
}

/// Réponse à vide, dans son ordre d'arrivée. La gigue et le minimum portent
/// sur la série jusqu'à cette réponse incluse. Aucune persistance.
struct SpeedtestPingSample: Sendable, Equatable {
    let pingMs: Double
    let jitterMs: Double?
    let minimumMs: Double
    var sentAt: TimeInterval? = nil
}

/// Live progress emitted by the engine during a run. The UI uses this to drive
/// the speedometer gauge before the final result lands.
struct SpeedtestLiveProgress: Sendable {
    let phase: SpeedtestPhase
    let currentMbps: Double
    /// Fraction of the current phase (0…1) — useful for a future progress arc.
    let fraction: Double
    let downloadLiveMbps: Double?
    let downloadAverageMbps: Double?
    let uploadLiveMbps: Double?
    let uploadAverageMbps: Double?
    /// Minimum provisoire historique. Le dernier aller-retour individuel est dans pingSamples.last.
    let pingLiveMs: Double?
    let pingFinalMs: Double?
    let jitterMs: Double?
    let pingProtocol: String?
    let pingSampleCount: Int
    let pingSampleTarget: Int
    /// Série de la seule phase de latence à vide, hors connexions des flux et sondes sous charge.
    let pingSamples: [SpeedtestPingSample]
    /// Départs des sondes restées sans réponse après leur délai complet.
    let pingTimeouts: [TimeInterval]
    let serverName: String?
    /// Message contextuel affichable (ex. serveur manuel injoignable → fallback).
    let notice: String?
    let stage: String?
    let usefulElapsedSeconds: Double?
    /// Durée prévue pour ce sens, hors préparation et chauffe. Pour l’affichage uniquement.
    let usefulDurationSeconds: Double?
    let totalElapsedSeconds: Double?

    init(
        phase: SpeedtestPhase,
        currentMbps: Double = 0,
        fraction: Double = 0,
        downloadLiveMbps: Double? = nil,
        downloadAverageMbps: Double? = nil,
        uploadLiveMbps: Double? = nil,
        uploadAverageMbps: Double? = nil,
        pingLiveMs: Double? = nil,
        pingFinalMs: Double? = nil,
        jitterMs: Double? = nil,
        pingProtocol: String? = nil,
        pingSampleCount: Int = 0,
        pingSampleTarget: Int = 0,
        pingSamples: [SpeedtestPingSample] = [],
        pingTimeouts: [TimeInterval] = [],
        serverName: String? = nil,
        notice: String? = nil,
        stage: String? = nil,
        usefulElapsedSeconds: Double? = nil,
        usefulDurationSeconds: Double? = nil,
        totalElapsedSeconds: Double? = nil
    ) {
        self.phase = phase
        self.currentMbps = currentMbps
        self.fraction = fraction
        self.downloadLiveMbps = downloadLiveMbps
        self.downloadAverageMbps = downloadAverageMbps
        self.uploadLiveMbps = uploadLiveMbps
        self.uploadAverageMbps = uploadAverageMbps
        self.pingLiveMs = pingLiveMs
        self.pingFinalMs = pingFinalMs
        self.jitterMs = jitterMs
        self.pingProtocol = pingProtocol
        self.pingSampleCount = pingSampleCount
        self.pingSampleTarget = pingSampleTarget
        self.pingSamples = pingSamples
        self.pingTimeouts = pingTimeouts
        self.serverName = serverName
        self.notice = notice
        self.stage = stage
        self.usefulElapsedSeconds = usefulElapsedSeconds
        self.usefulDurationSeconds = usefulDurationSeconds
        self.totalElapsedSeconds = totalElapsedSeconds ?? SpeedtestTraceScope.current.map { speedtestMonotonicSeconds() - $0.origin }
    }

    /// L’horloge utile peut avancer sans rappel d’écriture ni réception.
    /// Les débits restent absents tant que le compteur utile n’a pas progressé.
    static func measurement(phase: SpeedtestPhase, serverName: String, elapsed: Double,
                            duration: Double, bytes: Int, liveMbps: Double) -> Self {
        let hasBytes = bytes > 0 && elapsed > 0
        let live = hasBytes ? liveMbps : nil
        let average = hasBytes ? (Double(bytes) * 8 / 1_000_000) / max(0.1, elapsed) : nil
        return Self(
            phase: phase, currentMbps: live ?? 0, fraction: min(1, elapsed / duration),
            downloadLiveMbps: phase == .download ? live : nil,
            downloadAverageMbps: phase == .download ? average : nil,
            uploadLiveMbps: phase == .upload ? live : nil,
            uploadAverageMbps: phase == .upload ? average : nil,
            serverName: serverName, stage: "measurement",
            // La fin d'envoi (confirmations attendues) dépasse la durée choisie : le chrono, lui, s'y arrête.
            usefulElapsedSeconds: min(elapsed, duration), usefulDurationSeconds: duration
        )
    }

    static func idleICMP(_ series: ICMPPinger.Series, serverName: String) -> Self {
        let measured = speedtestIcmpMeasuredSamples(series.samples)
        let replied = Set(measured.map { Int($0.sequence) })
        let starts = series.attemptStarts
        let misses = starts.indices.dropFirst().filter { !replied.contains($0) }
        return idlePing(
            values: measured.map(\.rttMs), protocolName: "ICMP", target: SpeedtestIdlePingWindow.target,
            attempts: series.attempts - SpeedtestIdlePingWindow.warmup,
            sentAt: measured.map { starts[Int($0.sequence)] },
            timeouts: misses.map { starts[$0] }, serverName: serverName
        )
    }

    /// ICMP et TCP transmettent tous deux les réponses valides hors chauffe.
    /// Chaque rappel contient la série complète, même
    /// si SwiftUI regroupe plusieurs rappels ou qu'une tentative a expiré.
    static func idlePing(
        values: [Double], protocolName: String, target: Int, attempts: Int? = nil,
        sentAt: [TimeInterval] = [], timeouts: [TimeInterval] = [], serverName: String
    ) -> Self {
        let samples = values.indices.map { index in
            let prefix = Array(values[...index])
            return SpeedtestPingSample(
                pingMs: values[index],
                jitterMs: SpeedMetricCalculator.jitter(prefix),
                minimumMs: prefix.min() ?? values[index],
                sentAt: sentAt.indices.contains(index) ? sentAt[index] : nil
            )
        }
        return Self(
            phase: .ping,
            fraction: target > 0 ? min(1, Double(attempts ?? samples.count) / Double(target)) : 0,
            pingLiveMs: samples.last?.minimumMs,
            // En iPerf monoflux, le seul RTT est définitif. Il n'y a pas de gigue.
            pingFinalMs: samples.count >= 2 || target == 1 ? samples.last?.minimumMs : nil,
            jitterMs: samples.last?.jitterMs,
            pingProtocol: protocolName,
            pingSampleCount: samples.count,
            pingSampleTarget: target,
            pingSamples: samples,
            pingTimeouts: timeouts,
            serverName: serverName
        )
    }
}

typealias SpeedtestProgressHandler = @Sendable (SpeedtestLiveProgress) -> Void

protocol SpeedtestTCPProbing: Sendable {
    func connectLatencyMs(host: String, port: UInt16, timeoutSeconds: TimeInterval) async throws -> Double
}

struct NetworkSpeedtestTCPProbe: SpeedtestTCPProbing {
    /// File PARTAGÉE. Une file par sonde faisait payer à chaque échantillon la
    /// création d'une queue et l'ordonnancement d'un fil — du bruit pur ajouté à une
    /// mesure de latence.
    private static let probeQueue = DispatchQueue(label: "fr.signalquest.speedtest.tcp")

    /// ⚠️ `host` doit être une ADRESSE IP déjà résolue, pas un nom.
    /// `NWEndpoint.Host(name)` déclenche une résolution DNS à l'intérieur de la fenêtre
    /// chronométrée : c'est l'une des causes du ping surévalué. Les appelants résolvent
    /// une fois par série (`ICMPPinger.resolve`) et passent l'adresse.
    func connectLatencyMs(host: String, port: UInt16, timeoutSeconds: TimeInterval) async throws -> Double {
        final class ResumeGate: @unchecked Sendable {
            private let lock = NSLock()
            private var didResume = false

            func run(_ action: () -> Void) {
                lock.lock()
                guard !didResume else {
                    lock.unlock()
                    return
                }
                didResume = true
                lock.unlock()
                action()
            }
        }

        try Task.checkCancellation()
        guard let endpoint = NWEndpoint.Port(rawValue: port) else { throw IPerf3Error.invalidPort }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: endpoint, using: .tcp)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let gate = ResumeGate()
                let queue = Self.probeQueue
                // Le chronomètre démarre au plus près de `start()`. Il englobait auparavant
                // la construction de `NWConnection` ET la création d'une `DispatchQueue`
                // neuve à chaque sonde — quelques millisecondes ajoutées à CHAQUE
                // échantillon, sur une grandeur qui en vaut vingt.
                let start = speedtestMonotonicSeconds()
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        let elapsed = (speedtestMonotonicSeconds() - start) * 1_000
                        gate.run {
                            connection.cancel()
                            continuation.resume(returning: elapsed)
                        }
                    case .failed(let error):
                        gate.run {
                            connection.cancel()
                            continuation.resume(throwing: error)
                        }
                    case .cancelled:
                        gate.run { continuation.resume(throwing: CancellationError()) }
                    case .waiting(let error):
                        if isImmediateConnectRefusal(error) {
                            // Le temps du refus est gardé : seule la sonde sous charge
                            // iPerf3 s'en sert (`SpeedtestTCPRefusal`), les autres
                            // appelants y voient un échec comme avant.
                            let elapsed = (speedtestMonotonicSeconds() - start) * 1_000
                            gate.run {
                                connection.cancel()
                                continuation.resume(throwing: SpeedtestTCPRefusal(elapsedMs: elapsed))
                            }
                        }
                    default:
                        break
                    }
                }
                queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                    gate.run {
                        connection.cancel()
                        continuation.resume(throwing: SpeedtestEngineError.pingFailed)
                    }
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            connection.cancel()
        }
    }
}

// MARK: - Engine constants (mirrors Android SpeedTestEngine.kt)

/// Fréquence propre à la latence à vide, indépendante du classement Auto
/// et des mesures sous charge. La première tentative chauffe le chemin.
enum SpeedtestIdlePingWindow {
    static let duration: TimeInterval = 3
    static let interval: TimeInterval = 0.160
    static let target = Int(duration / interval)
    static let warmup = 1
    static let attempts = target + warmup
}

enum SpeedtestEngineConfig {
    /// Window length used to compute Mbps samples post-grace. Android uses
    /// 1000 ms and reads the same value for the public p90/p95/peak stats.
    static let publicPeakWindowMs: Double = 1_000
    /// Part de la durée utile couverte par la fenêtre du débit crête (30 %).
    ///
    /// Même définition que nPerf : « le débit crête correspond à la moyenne de la
    /// meilleure fenêtre sur 30 % de la durée du test ». Ne sert QU'AU pic —
    /// p90/p95 et la série du graphe restent en fenêtres d'1 s, changer leur
    /// largeur modifierait silencieusement d'autres champs publiés.
    static let peakWindowRatio: Double = 0.30
    /// Hard cap on parallel streams (download reverse).
    static let hardMaxStreams: Int = 16
    /// Upload : aligné sur le descendant et sur Android, qui monte à 16 depuis
    /// toujours — l'écart rendait les débits montants des deux apps incomparables.
    static let hardMaxUploadStreams: Int = 16
    /// Palier INTERMÉDIAIRE, et non un simple second essai.
    ///
    /// 16 flux × 12 blocs en vol provoquent des RST sur certains POP publics
    /// (Scaleway, Bouygues) et sur la montée cellulaire : c'est ce qui avait fait
    /// plafonner iOS à 8. Le repli doit donc repasser par 8 — valeur éprouvée en
    /// production — avant de descendre à 4. Sans ce palier, un POP qui refuse 16 flux
    /// tomberait droit à 4 et SOUS-mesurerait, soit l'inverse de l'effet recherché.
    static let uploadFallbackStreams: Int = 8
    /// Dernier essai UL quand même 8 flux échouent.
    static let uploadRetryStreams: Int = 4

    static func uploadStreamLadder(requested: Int) -> [Int] {
        speedtestUploadStreamLadder(
            requested: requested,
            hardMax: hardMaxUploadStreams,
            fallback: uploadFallbackStreams,
            last: uploadRetryStreams
        )
    }
    /// Montée en débit des moteurs HTTPS, écartée de la mesure comme la chauffe iPerf3 (SPD-5). Android
    /// retire 2 s, et 4 s dès 200 Mb/s : ici 2 s dans tous les cas, choix d'Alexandre du 23/12.
    static let httpWarmupSeconds: Double = 2
    /// Envoi HTTPS : un POST dure ~1,5 s au débit mesuré du flux (SPD-2), jamais moins de 8 Kio.
    static let uploadPostTargetSeconds: Double = 1.5
    static let uploadProbeBytes = 16_384
    static let uploadPostMinBytes = 8_192
    /// Temps gardé avant l'échéance pour la réponse du serveur : un POST qui ne tiendrait pas n'est pas lancé.
    static let uploadPostTailSeconds: Double = 0.25
    /// Aucun POST ne part après l'échéance, mais ceux en cours ont ce délai pour être confirmés : les
    /// couper net retirait environ 15 % du débit réel.
    static let uploadGraceSeconds: Double = 2
    /// La fenêtre s'arrête à la dernière confirmation, si elle précède la fermeture d'au plus cet écart.
    static let uploadForgivenMs: Double = 1_750
    /// Pas de la courbe d'un envoi HTTPS, celui des relevés de réception.
    static let uploadSampleMs: Double = 150
    /// Petite pause entre DL et UL pour laisser le démon iPerf libérer le port.
    static let interPhaseDelayMs: Double = 300
    /// OVH proof : 5201–5210. Bouygues : 9200–9240. Scaleway online.net : 5200–5209.
    static let iperf3PortMin: UInt16 = 5_201
    static let iperf3PortMax: UInt16 = 5_210
    static let bytelIperfPortMin: UInt16 = 9_200
    static let bytelIperfPortMax: UInt16 = 9_240
    static let onlineNetIperfPortMin: UInt16 = 5_200
    static let onlineNetIperfPortMax: UInt16 = 5_209
    /// POP iPerf3 publics FR/EU (vérifiés juil. 2026). Serveurs mono-slot →
    /// enregistrer la plage complète pour laisser le fallback de port éviter les
    /// collisions « BUSY ». Moji expose 41 ports (anti-collision), les autres 4-10.
    static let mojiIperfPortMin: UInt16 = 5_200
    static let mojiIperfPortMax: UInt16 = 5_240
    static let clouviderIperfPortMin: UInt16 = 5_200
    static let clouviderIperfPortMax: UInt16 = 5_209
    static let leasewebIperfPortMin: UInt16 = 5_201
    static let leasewebIperfPortMax: UInt16 = 5_210
    static let init7IperfPortMin: UInt16 = 5_201
    static let init7IperfPortMax: UInt16 = 5_204
    /// Warm-up jeté par le protocole iPerf3 (`--omit`) : borne HAUTE de la durée
    /// de rampe écartée. Doit couvrir slow-start TCP + BBR STARTUP + remplissage
    /// du buffer, qui dure 2-3 s sur une ligne fibre/5G rapide (≈800 Mbps+) — un
    /// omit de 1 s laissait la rampe plomber la moyenne cumulée des tests courts
    /// (sous-estimation du débit). `--omit` N'AMPUTE PAS la fenêtre mesurée (les
    /// deadlines valent omit + durationSeconds) : on écarte plus de rampe sans
    /// raccourcir la mesure. La valeur effective est calquée sur la durée (2-3 s).
    static let iperf3OmitSeconds: Int = 3
    /// Block size for iPerf3 data streams (matches stock iperf3 TCP default).
    static let iperf3BlockSize: Int = 131_072
    static let pingMinimumValidSamples: Int = 3
    static let pingIntervalMs: Double = 300
    static let pingTimeoutSeconds: TimeInterval = 1.2
    /// Échos ICMP perdus d'affilée, dès le début, avant de conclure que l'hôte filtre
    /// l'ICMP : l'écho d'échauffement plus un. Deux délais de 600 ms, puis 0 s
    /// pendant 15 min grâce à `IPerfEndpointCache`.
    static let icmpGiveUpAfterLeadingLosses: Int = 2
    /// POPs iPerf3 essayés par run avant le repli Cloudflare (Auto : les candidats
    /// suivants ; manuel : le choix, puis son repli Auto).
    static let iperfMaxServerAttempts: Int = 3
    /// Fenêtre fine de la SÉRIE GRAPHE (courbe de partage) : ~4 points/s pour
    /// une courbe détaillée du test entier — les stats publiques (moyenne,
    /// p90/p95, max) restent en fenêtres `publicPeakWindowMs` (1 s).
    static let graphWindowMs: Double = 250
}

struct SpeedtestHTTPStreams: Equatable, Sendable {
    let download: Int
    let upload: Int
    /// Le même pool sert les deux sens et les requêtes de latence.
    var connectionLimit: Int { max(download, upload) + 2 }
}

extension SpeedtestRunSettings {
    var resolvedDownloadStreams: Int {
        let cap = SpeedtestEngineConfig.hardMaxStreams
        return streams > 0 ? min(streams, cap) : cap
    }

    private var resolvedUploadStreams: Int {
        guard let uploadStreams else { return resolvedDownloadStreams }
        let cap = SpeedtestEngineConfig.hardMaxUploadStreams
        return uploadStreams > 0 ? min(uploadStreams, cap) : cap
    }

    var iperfUploadAttempts: [Int] {
        // Un choix manuel de 16 est distinct d’Auto démarrant à 16.
        if let uploadStreams, uploadStreams > 0 { return [resolvedUploadStreams] }
        return SpeedtestEngineConfig.uploadStreamLadder(requested: resolvedUploadStreams)
    }

    var cloudflareStreams: SpeedtestHTTPStreams {
        .init(download: min(resolvedDownloadStreams, CloudflareSpeedtestConfig.maxStreams),
              upload: min(resolvedUploadStreams, CloudflareSpeedtestConfig.maxUploadStreams))
    }

    var libreSpeedStreams: SpeedtestHTTPStreams {
        .init(download: min(resolvedDownloadStreams, LibreSpeedConfig.maxStreams),
              upload: min(resolvedUploadStreams, LibreSpeedConfig.maxUploadStreams))
    }
}

extension SpeedtestServicing {
    var isRunning: Bool { false }
}

/// Un seul test de débit à la fois, quelle que soit son origine (onglet
/// Tester, rafale, Drive Test, CarPlay, Siri) : deux mesures simultanées se
/// partagent la bande passante et se faussent l'une l'autre (CAR-05, MES-18).
enum SpeedtestBusyError: LocalizedError, Equatable {
    case alreadyRunning

    var errorDescription: String? {
        String(localized: "Un test de débit est déjà en cours. Attends sa fin avant d’en lancer un autre.")
    }
}

/// Verrou « un seul test à la fois », isolé pour être testé.
final class SpeedtestRunGate: @unchecked Sendable {
    private let busy = OSAllocatedUnfairLock(initialState: false)

    var isBusy: Bool { busy.withLock { $0 } }

    /// `false` si un test est déjà en cours.
    func tryAcquire() -> Bool {
        busy.withLock { value -> Bool in
            guard !value else { return false }
            value = true
            return true
        }
    }

    func release() {
        busy.withLock { $0 = false }
    }
}

private enum SpeedtestEngineError: LocalizedError, SpeedtestFailureClassifiable {
    case pingFailed
    case noServerReachable
    /// Réception sous 100 Ko : interne, jamais montré. Déclenche l'unique autre essai (SPD-1).
    case slowDownload
    /// Le serveur limite les tests (429) ; `retryAfter` vient de son en-tête `Retry-After`, sans durée inventée.
    case rateLimited(retryAfter: Int?)

    /// SPEEDTEST-FAIL-1 : « occupés ou injoignables » est une indisponibilité du serveur.
    var failureCode: String {
        switch self {
        case .pingFailed: return "PING_UNREACHABLE"
        case .noServerReachable, .rateLimited: return "TEMPORARILY_UNAVAILABLE"
        case .slowDownload: return "CONNECTION_UNSTABLE"
        }
    }

    var errorDescription: String? {
        switch self {
        case .pingFailed:
            return String(localized: "Impossible de mesurer une latence réseau fiable.")
        case .noServerReachable:
            return String(localized: "Les serveurs speedtest sont occupés ou injoignables depuis ce réseau. Réessaie dans un instant.")
        case .slowDownload:
            return String(localized: "Le réseau est très lent : presque rien n’a pu être reçu. Réessaie dans un instant.")
        case .rateLimited(let retryAfter):
            return speedtestRateLimitedMessage(retryAfter: retryAfter)
        }
    }
}

/// Avec `Retry-After` : l'attente réelle ; sans : aucune durée. Dans les deux cas, un autre serveur est proposé.
func speedtestRateLimitedMessage(retryAfter: Int?) -> String {
    guard let retryAfter, retryAfter > 0 else {
        return String(localized: "Ce serveur limite les tests pour le moment. Choisis un autre serveur, ou réessaie plus tard.")
    }
    return String(localized: "Ce serveur limite les tests pour le moment. Réessaie dans \(APIError.waitText(seconds: retryAfter)), ou choisis un autre serveur.")
}

/// Mémorise localement une indisponibilité temporaire de l'edge Cloudflare.
///
/// Une rafale ne doit pas réessayer un edge qui vient de répondre 429 ou de
/// s'arrêter sans octet : elle privilégie alors un POP iPerf3 pendant une courte
/// fenêtre. L'état reste volontairement en mémoire (ni préférence, ni donnée
/// métier) et disparaît au redémarrage de l'application.
final class CloudflareAutoFallbackPolicy: @unchecked Sendable {
    static let defaultCooldown: TimeInterval = 90

    private let lock = NSLock()
    private let cooldown: TimeInterval
    private let now: () -> Date
    private var unavailableUntil: Date?

    init(
        cooldown: TimeInterval = CloudflareAutoFallbackPolicy.defaultCooldown,
        now: @escaping () -> Date = Date.init
    ) {
        self.cooldown = max(0, cooldown)
        self.now = now
    }

    func recordTemporaryFailure() {
        lock.lock()
        unavailableUntil = now().addingTimeInterval(cooldown)
        lock.unlock()
    }

    func shouldAvoidCloudflare() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let unavailableUntil else { return false }
        guard now() < unavailableUntil else {
            self.unavailableUntil = nil
            return false
        }
        return true
    }
}

/// Erreur typée uniquement le temps de sortir du moteur Cloudflare. Elle évite
/// de confondre une indisponibilité du fournisseur avec un échec du réseau de
/// l'utilisateur et permet au mode Auto de changer de serveur une seule fois.
private struct CloudflareSpeedtestFailure: LocalizedError, CloudflareEngineFailure {
    let message: String
    /// Cause d'origine (hors ligne, TLS…), pour le code d'échec SPEEDTEST-FAIL-1.
    var underlying: Error? = nil

    var errorDescription: String? { message }
}

// MARK: - Service implementation

/// IOS-063 : la génération radio PENDANT la mesure. Lue avant le test, téléphone au repos,
/// elle pouvait dire « 5G NSA » quand le lien servait en 4G, ou l'inverse (test du 24/11).
/// CoreTelephony est relu au fil de la progression du téléchargement et de l'envoi, au plus
/// deux fois par seconde ; l'étiquette prend la génération la plus vue pendant le téléchargement.
final class SpeedtestRadioTechnologyLog: @unchecked Sendable {
    private struct State {
        var lastPhase: SpeedtestPhase = .idle
        var lastSampleAt: TimeInterval = -.infinity
        var download: [CellularRadioTechnology] = []
        var lastDownloadSample: Date?
        var seen: Set<CellularRadioTechnology> = []
    }

    static let minimumInterval: TimeInterval = 0.5
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let read: @Sendable () -> CellularRadioTechnology?
    private let now: @Sendable () -> TimeInterval

    init(read: @escaping @Sendable () -> CellularRadioTechnology?,
         now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.read = read
        self.now = now
    }

    /// Une lecture au changement d'étape, puis au plus une par `minimumInterval`.
    func observe(_ phase: SpeedtestPhase) {
        guard phase == .download || phase == .upload else { return }
        let instant = now()
        let due = state.withLock { s -> Bool in
            guard s.lastPhase != phase || instant - s.lastSampleAt >= Self.minimumInterval else { return false }
            s.lastPhase = phase
            s.lastSampleAt = instant
            return true
        }
        guard due, let technology = read() else { return }
        state.withLock { s in
            s.seen.insert(technology)
            if phase == .download {
                s.download.append(technology)
                s.lastDownloadSample = Date()
            }
        }
    }

    /// La plus vue pendant le téléchargement ; à égalité, la plus récente.
    var downloadTechnology: CellularRadioTechnology? {
        state.withLock { s in
            var counts: [CellularRadioTechnology: Int] = [:]
            var best: CellularRadioTechnology?
            for technology in s.download {
                counts[technology, default: 0] += 1
                if let current = best, counts[current, default: 0] > counts[technology, default: 0] { continue }
                best = technology
            }
            return best
        }
    }

    /// nil sans aucune lecture ; vrai dès que deux générations ont été vues.
    var changed: Bool? {
        state.withLock { s in s.seen.isEmpty ? nil : s.seen.count > 1 }
    }

    /// Étiquette, preuve radio et changement décrivent le lien pendant la mesure ; hors
    /// cellulaire, ou sans lecture, le résultat reste tel quel.
    func applied(to result: SpeedtestRunResult) -> SpeedtestRunResult {
        guard result.connectionType == .cellular else { return result }
        var updated = result
        if let technology = downloadTechnology, technology != result.cellularTechnology {
            updated.cellularTechnology = technology
            updated.radioEvidence = SpeedtestRadioEvidence.technologySnapshot(
                technology: technology,
                observedAt: state.withLock { $0.lastDownloadSample } ?? Date(),
                location: result.coordinate
            )
        }
        if let changed { updated.networkChangedDuringTest = changed }
        return updated
    }
}

/// Même budget pour tous les POP et tous les ports d'un sens. Seul le
/// classement et l'établissement du contrôle le consomment, jamais la mesure.
struct IPerfSetupBudget {
    private(set) var seconds: TimeInterval = 6
    private(set) var attempts = 6

    var available: Bool { attempts > 0 && seconds >= 0.05 }

    mutating func beginAttempt() throws -> TimeInterval {
        try Task.checkCancellation()
        guard available else { throw IPerf3Error.timeout }
        attempts -= 1
        return min(1.5, seconds)
    }

    mutating func charge(_ elapsed: TimeInterval) {
        seconds = max(0, seconds - max(0, elapsed))
    }
}

/// Une seule sonde par transfert utile. La fermeture de la fenêtre précède
/// l'échange de résultats. Un dernier tick tardif ne peut pas la relancer.
final class SpeedtestLoadedWindow: Sendable {
    private struct State: Sendable {
        var task: Task<[Double], Never>?
        var ended = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func startIfNeeded(bytes: Int, collect: @escaping @Sendable () async -> [Double]) {
        guard bytes > 0, !Task.isCancelled else { return }
        state.withLock {
            guard $0.task == nil, !$0.ended else { return }
            $0.task = Task(priority: .utility) { await collect() }
        }
    }

    func cancel() {
        let task = state.withLock { $0.ended = true; return $0.task }
        task?.cancel()
    }

    func finish() async -> [Double] {
        cancel()
        let task = state.withLock { $0.task }
        return await task?.value ?? []
    }
}

extension Coordinates {
    /// Plafond de `coordinates.accuracy` accepté par le serveur (en mètres).
    static let maxReportableAccuracy: Double = 10_000

    /// Même position, sans précision quand elle est hors plafond (position
    /// approximative) ou invalide : le serveur ignore une précision absente.
    var withReportableAccuracy: Coordinates {
        guard let accuracy, !(accuracy.isFinite && accuracy >= 0 && accuracy <= Self.maxReportableAccuracy) else { return self }
        return Coordinates(latitude: latitude, longitude: longitude, accuracy: nil, observedAt: observedAt)
    }
}

final class SpeedtestService: SpeedtestServicing, @unchecked Sendable {
    /// Libellé du réseau gardé pour le widget : jamais le nom du Wi-Fi.
    static func widgetNetworkLabel(for result: SpeedtestRunResult) -> String {
        if result.connectionType == .wifi { return String(localized: "Wi-Fi") }
        return result.displayOperatorName ?? String(localized: "Réseau")
    }

    /// Verrou du test en cours (CAR-05).
    private let runGate = SpeedtestRunGate()
    @TaskLocal private static var radioLog: SpeedtestRadioTechnologyLog?
    var isRunning: Bool { runGate.isBusy }
    private let api: APIClient
    private let markets: MarketRegistryServicing
    private let networkOperator: NetworkOperatorServicing
    /// Dernière clé d'opérateur résolue par IP hors VPN : un test raté la reprend sans
    /// nouvel appel réseau (SPEEDTEST-FAIL-1, « opérateur s'il est déjà connu »).
    private let lastResolvedOperatorKey = OSAllocatedUnfairLock<(key: String, at: Date)?>(initialState: nil)
    /// Dernier marché établi AVEC une position (jamais par la SIM ni la langue) : sans position, un test
    /// de l'heure qui suit s'en sert pour viser des serveurs de ce pays, sans appel réseau (SPD-8).
    private let lastKnownMarket = OSAllocatedUnfairLock<(code: String, at: Date)?>(initialState: nil)
    static let knownMarketLifetime: TimeInterval = 6 * 3_600
    private let historyCache: DiskCache
    private let pendingCache: DiskCache
    private let legacyHistoryCache = DiskCache(folderName: "SignalQuestSpeedtestHistory")
    private let pendingStore: SpeedtestPendingStoring
    private let rescueStore: SpeedtestPendingStoring
    private let guestReceiptStore: GuestSpeedtestReceiptStore
    private let tcpProbe: SpeedtestTCPProbing
    private let cloudflareFallbackPolicy: CloudflareAutoFallbackPolicy
    private let invalidatePublicMap: @Sendable () async -> Void
    private let vpnIsActive: @Sendable () -> Bool
    /// Génération radio du moment (IOS-063), relue pendant la mesure.
    private let radioTechnology: @Sendable () -> CellularRadioTechnology?
    static let pendingSaveKey = "pending-speedtest-saves"
    static let rescueSaveKey = "pending-speedtest-rescue"
    /// Dossier de la file d'attente durable (partagé entre l'init durable et la migration).
    /// `internal` (pas `private`) : référencé dans une valeur par défaut d'initialiseur.
    static let pendingFolderName = "SignalQuestSpeedtestPending"

    init(
        api: APIClient,
        markets: MarketRegistryServicing? = nil,
        networkOperator: NetworkOperatorServicing? = nil,
        historyCache: DiskCache = DiskCache(folderName: "SignalQuestSpeedtestHistory",
            baseDirectory: .applicationSupportDirectory, evicts: false,
            fileProtection: .completeUntilFirstUserAuthentication),
        // File des sauvegardes EN ATTENTE d'envoi : DURABLE (Application Support, non
        // purgeable par iOS) et protégée — au contraire de l'historique (cache jetable).
        // Un speedtest non encore envoyé (backend HS, hors-ligne) ne doit jamais être perdu.
        pendingCache: DiskCache = DiskCache(
            folderName: SpeedtestService.pendingFolderName,
            baseDirectory: .applicationSupportDirectory,
            evicts: false,
            fileProtection: .completeUntilFirstUserAuthentication
        ),
        guestReceiptStore: GuestSpeedtestReceiptStore = GuestSpeedtestReceiptStore(),
        tcpProbe: SpeedtestTCPProbing = NetworkSpeedtestTCPProbe(),
        cloudflareFallbackPolicy: CloudflareAutoFallbackPolicy = CloudflareAutoFallbackPolicy(),
        pendingStore: SpeedtestPendingStoring? = nil,
        rescueStore: SpeedtestPendingStoring? = nil,
        invalidatePublicMap: @escaping @Sendable () async -> Void = {},
        vpnIsActive: @escaping @Sendable () -> Bool = { VPNDetector.isActive() },
        radioTechnology: @escaping @Sendable () -> CellularRadioTechnology? = { CoreTelephonyRadioReader.shared.current() }
    ) {
        // Migration unique : les sauvegardes en attente vivaient dans Caches (purgeable).
        // On les remonte vers Application Support avant toute lecture, pour ne pas perdre
        // un test non envoyé lors de la mise à jour de l'app.
        SpeedtestService.migratePendingSavesFromCachesIfNeeded()
        self.api = api
        self.markets = markets ?? MarketRegistryService(api: api)
        self.networkOperator = networkOperator ?? NetworkOperatorService(api: api)
        self.historyCache = historyCache
        self.pendingCache = pendingCache
        // iOS 17+ : vraie base SwiftData ; iOS 16 : repli sur la file durable (DiskCache).
        // La `pendingCache` durable sert de source de migration (17+) ou de backing (16).
        self.pendingStore = pendingStore ?? SpeedtestPendingStoreFactory.make(durableCache: pendingCache, key: Self.pendingSaveKey)
        // Un fichier principal endommagé reste intact ; les nouvelles mesures
        // utilisent cette file JSON durable séparée, y compris sur iOS 17+.
        self.rescueStore = rescueStore ?? DiskCacheSpeedtestPendingStore(cache: pendingCache, key: Self.rescueSaveKey)
        self.guestReceiptStore = guestReceiptStore
        self.tcpProbe = tcpProbe
        self.cloudflareFallbackPolicy = cloudflareFallbackPolicy
        self.invalidatePublicMap = invalidatePublicMap
        self.vpnIsActive = vpnIsActive
        self.radioTechnology = radioTechnology
    }

    /// Migration unique Caches → Application Support pour la file d'attente durable.
    /// Idempotente : après le déplacement la source n'existe plus (no-op ensuite).
    private static func migratePendingSavesFromCachesIfNeeded(fileManager: FileManager = .default) {
        guard let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let oldFolder = caches.appendingPathComponent(pendingFolderName, isDirectory: true)
        let newFolder = appSupport.appendingPathComponent(pendingFolderName, isDirectory: true)
        guard fileManager.fileExists(atPath: oldFolder.path),
              let files = try? fileManager.contentsOfDirectory(at: oldFolder, includingPropertiesForKeys: nil) else { return }
        try? fileManager.createDirectory(at: newFolder, withIntermediateDirectories: true)
        for file in files where file.pathExtension == "json" {
            let dest = newFolder.appendingPathComponent(file.lastPathComponent)
            // Ne pas écraser une file déjà présente/plus récente en Application Support.
            if !fileManager.fileExists(atPath: dest.path) {
                try? fileManager.moveItem(at: file, to: dest)
            }
        }
    }

    func run(pathStatus: NetworkPathStatus, location: Coordinates?, settings: SpeedtestRunSettings) async throws -> SpeedtestRunResult {
        try await run(pathStatus: pathStatus, location: location, settings: settings, progress: nil)
    }

    func run(
        pathStatus: NetworkPathStatus,
        location: Coordinates?,
        settings: SpeedtestRunSettings,
        progress: SpeedtestProgressHandler?
    ) async throws -> SpeedtestRunResult {
        // Position approximative : la précision hors plafond du serveur n'est pas
        // envoyée, sinon le test entier serait refusé à l'enregistrement.
        let location = location?.withReportableAccuracy
        #if DEBUG && targetEnvironment(simulator)
        if AppEnvironment.runsOfflineSpeedtestQA { try await SpeedtestOfflineQA.replay(progress) }
        #endif
        guard runGate.tryAcquire() else { throw SpeedtestBusyError.alreadyRunning }
        defer { runGate.release() }
        let recorder = SpeedtestTraceRecorder()
        let attempts = IPerfAttemptLog()
        // Le lot part une fois le test fini, réussi ou non.
        defer {
            IPerfAttemptReporter.send(
                attempts.attempts,
                networkType: IPerfAttemptReporter.networkType(pathStatus.connection, viaVpn: vpnIsActive())
            )
        }
        // SPEEDTEST-FAIL-1 : l'étape atteinte suit la progression, que l'écran l'écoute ou non.
        let probe = SpeedtestFailureProbe()
        // IOS-063 : la génération suivie pendant le téléchargement et l'envoi.
        let radio = SpeedtestRadioTechnologyLog(read: radioTechnology)
        let tracked: SpeedtestProgressHandler = { update in
            if update.phase != .ping || update.stage != "preparation" { probe.reach(update.phase) }
            if pathStatus.connection == .cellular { radio.observe(update.phase) }
            progress?(update)
        }
        SpeedtestFailureReporter.noteRunStarted()
        do {
            let result = try await SpeedtestFailureProbe.$current.withValue(probe) {
                try await IPerfAttemptScope.$current.withValue(attempts) {
                    try await SpeedtestTraceScope.$current.withValue(recorder) {
                        try await Self.$radioLog.withValue(radio) {
                            try await Self.$slowMemo.withValue(SlowDownloadMemo()) {
                                try await runScoped(pathStatus: pathStatus, location: location, settings: settings, progress: tracked)
                            }
                        }
                    }
                }
            }
            _ = SpeedtestFailureReporter.noteRunEnded()
            recordUploadFailure(probe: probe, uploadMeasured: result.uploadMbps != nil, pathStatus: pathStatus)
            return result
        } catch {
            let stop = SpeedtestFailureReporter.noteRunEnded()
            recordFailure(error, cancelled: Task.isCancelled, stop: stop, probe: probe, pathStatus: pathStatus)
            throw error
        }
    }

    /// Une ligne anonyme par test raté (SPEEDTEST-FAIL-1), mise en file : l'envoi vient plus tard.
    /// L'opérateur n'est que celui déjà résolu par IP dans ce lancement, sans nouvel appel.
    private func recordFailure(_ error: Error, cancelled: Bool, stop: SpeedtestFailure.Stop?,
                               probe: SpeedtestFailureProbe, pathStatus: NetworkPathStatus) {
        guard SpeedtestFailureReporter.isLiveEnvironment,
              let code = SpeedtestFailure.code(for: error, cancelled: cancelled, stop: stop) else { return }
        let reached = probe.snapshot
        queueFailureLine(code: code, phase: reached.phase, engine: reached.engine, pathStatus: pathStatus)
    }

    /// Envoi figé, coupé ou refusé : le test aboutit sans envoi, et une seule ligne le compte,
    /// quel que soit le nombre d'essais.
    private func recordUploadFailure(probe: SpeedtestFailureProbe, uploadMeasured: Bool, pathStatus: NetworkPathStatus) {
        guard SpeedtestFailureReporter.isLiveEnvironment,
              let failed = probe.uploadLine(uploadMeasured: uploadMeasured) else { return }
        queueFailureLine(code: failed.code, phase: .upload, engine: failed.engine, pathStatus: pathStatus)
    }

    private func queueFailureLine(code: String, phase: SpeedtestFailure.Phase, engine: String?,
                                  pathStatus: NetworkPathStatus) {
        let viaVpn = vpnIsActive()
        let known = lastResolvedOperatorKey.withLock { value -> String? in
            guard let value, Date().timeIntervalSince(value.at) < 30 * 60 else { return nil }
            return value.key
        }
        let line = SpeedtestFailure.Line(
            code: code,
            phase: phase,
            engine: engine,
            technology: SpeedtestFailure.technology(pathStatus, viaVpn: viaVpn),
            operatorKey: SpeedtestFailure.operatorKey(known, status: pathStatus, viaVpn: viaVpn),
            quarterStart: SpeedtestFailure.quarterStart(Date())
        )
        Task { await SpeedtestFailureReporter.shared.record(line) }
    }

    private func runScoped(pathStatus: NetworkPathStatus, location: Coordinates?, settings: SpeedtestRunSettings,
                           progress: SpeedtestProgressHandler?) async throws -> SpeedtestRunResult {
        do {
            return try await runEngines(pathStatus: pathStatus, location: location, settings: settings, progress: progress)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Un premier résultat très lent déjà mesuré vaut mieux qu'un échec de l'autre essai (SPD-1).
            if Task.isCancelled { throw CancellationError() }
            guard let first = Self.slowMemo?.first else { throw error }
            return try await publishSlowFirst(first, startedAt: SpeedtestTraceScope.current?.startedAt ?? Date(),
                                              pathStatus: pathStatus, location: location, progress: progress)
        }
    }

    private func runEngines(pathStatus: NetworkPathStatus, location: Coordinates?, settings: SpeedtestRunSettings,
                            progress: SpeedtestProgressHandler?) async throws -> SpeedtestRunResult {
        var plan = IPerfRunPlan(servers: activeIPerfServers)
        let forceIPerfForCloudflareFallback =
            settings.downloadTarget.migrated == .hybridAuto &&
            cloudflareFallbackPolicy.shouldAvoidCloudflare()
        do {
            return try await runAttempt(
                pathStatus: pathStatus,
                location: location,
                settings: settings,
                progress: progress,
                forceIPerfForCloudflareFallback: forceIPerfForCloudflareFallback,
                plan: &plan
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as CloudflareSpeedtestFailure {
            try Task.checkCancellation()
            // Un réseau très lent n'est pas une panne de l'edge : il ne le fait pas éviter (SPD-1).
            var isSlow = false
            if case .slowDownload? = error.underlying as? SpeedtestEngineError { isSlow = true }
            let canRelaunch = settings.downloadTarget.migrated == .hybridAuto && !forceIPerfForCloudflareFallback
            if let memo = Self.slowMemo, let first = memo.first,
               !speedtestSlowRelaunches(isSlow: isSlow, canRelaunch: canRelaunch, secondTryStarted: memo.secondTryStarted) {
                // L'autre essai a échoué, ou il n'y en a pas : la valeur mesurée vaut mieux que rien.
                return try await publishSlowFirst(first, startedAt: SpeedtestTraceScope.current?.startedAt ?? Date(),
                                                  pathStatus: pathStatus, location: location, progress: progress)
            }
            if !isSlow { cloudflareFallbackPolicy.recordTemporaryFailure() }
            // Le mode Auto est le seul que l'on réoriente sans demander : un
            // serveur Cloudflare choisi explicitement reste un choix explicite.
            guard canRelaunch else {
                throw error
            }
            if isSlow { Self.slowMemo?.markSecondTry() }
            sqDebugLog("SQ_CLOUDFLARE indisponible — relance Auto via iPerf3")
            return try await runAttempt(
                pathStatus: pathStatus,
                location: location,
                settings: settings,
                progress: progress,
                forceIPerfForCloudflareFallback: true,
                plan: &plan
            )
        }
    }

    /// Un run complet. Le wrapper public peut l'appeler une seconde fois après
    /// une erreur Cloudflare, mais jamais plus : pas de boucle de repli.
    private func runAttempt(
        pathStatus: NetworkPathStatus,
        location: Coordinates?,
        settings: SpeedtestRunSettings,
        progress: SpeedtestProgressHandler?,
        forceIPerfForCloudflareFallback: Bool,
        plan: inout IPerfRunPlan
    ) async throws -> SpeedtestRunResult {
        try Task.checkCancellation()
        let startedAt = SpeedtestTraceScope.current?.startedAt ?? Date()
        // Vide la mémoire des sondages de ports si le réseau n'est plus le même :
        // un serveur injoignable en 4G peut répondre en WiFi, et inversement.
        await IPerfEndpointCache.shared.invalidateIfNetworkChanged(
            "\(pathStatus.connection.rawValue)|\(pathStatus.operatorName ?? "?")|\(pathStatus.operatorMcc ?? 0)|\(pathStatus.operatorMnc ?? 0)|\(vpnIsActive())"
        )
        let durationSeconds = max(5, min(settings.durationSeconds, 30))
        // Omit adaptatif 2-3 s (jamais plus que `iperf3OmitSeconds`, jamais moins
        // de 2 s) : écarte la rampe TCP/BBR sans raccourcir la fenêtre mesurée.
        let omitSeconds = min(SpeedtestEngineConfig.iperf3OmitSeconds, max(2, durationSeconds / 4))
        let parallelStreams = settings.resolvedDownloadStreams

        // 1. Résoudre la cible : mesure de plusieurs candidats en Auto, choix exact
        // en manuel, puis repli explicite si la cible demandée est indisponible.
        progress?(SpeedtestLiveProgress(phase: .ping, stage: "preparation"))
        try Task.checkCancellation()

        // Cible « Cloudflare » : moteur HTTPS anycast directement (pas d'iPerf3).
        if settings.downloadTarget == .cloudflare {
            return try await runCloudflareTest(
                pathStatus: pathStatus,
                location: location,
                durationSeconds: durationSeconds,
                streams: settings.cloudflareStreams,
                startedAt: startedAt,
                progress: progress,
                notice: nil
            )
        }

        // Cible « LibreSpeed » : moteur HTTPS (garbage.php/empty.php) sur le POP
        // LibreSpeed le plus proche — HTTPS pur (ATS OK), licence LGPL propre,
        // aucune contrainte Ookla. Serveurs data-driven (`libreSpeedServers`).
        if settings.downloadTarget == .libreSpeed {
            do {
                return try await runLibreSpeedTest(
                    pathStatus: pathStatus,
                    location: location,
                    durationSeconds: durationSeconds,
                    streams: settings.libreSpeedStreams,
                    startedAt: startedAt,
                    preferredHost: settings.libreSpeedHost,
                    progress: progress
                )
            } catch is CancellationError {
                throw CancellationError()   // annulation utilisateur : propager
            } catch {
                // Serveur LibreSpeed injoignable / TLS refusé par l'ATS / occupé →
                // repli Cloudflare (HTTPS, résultat garanti), comme le chemin iPerf3.
                // NE PAS gater sur `Task.checkCancellation()` : un échec (même long)
                // ne doit pas empêcher le repli de produire un résultat.
                //
                // MAIS il faut distinguer « le serveur a échoué » de « l'utilisateur a
                // arrêté, ce qui a fait échouer le serveur ». Une annulation ferme les
                // sockets et remonte des erreurs qui ne sont PAS des `CancellationError`
                // (le `catch` ci-dessus ne les attrape donc pas) : sans cette garde, un
                // appui sur « Arrêter » relançait un run Cloudflare complet.
                if Task.isCancelled { throw CancellationError() }
                if Self.slowMemo?.first != nil { Self.slowMemo?.markSecondTry() }
                sqDebugLog("SQ_LIBRESPEED repli Cloudflare : \(error.localizedDescription)")
                return try await runCloudflareTest(
                    pathStatus: pathStatus,
                    location: location,
                    durationSeconds: durationSeconds,
                    streams: settings.cloudflareStreams,
                    startedAt: startedAt,
                    progress: progress,
                    notice: String(localized: "Serveur LibreSpeed injoignable — test via Cloudflare"),
                    fallbackReason: "librespeed_failed"
                )
            }
        }

        // Snapshot immuable pour tout le run : un refresh API qui termine pendant
        // le ping ne peut changer ni l'hôte mesuré ni l'id ensuite publié.
        let runCatalogSnapshot = plan.servers
        let migratedTarget = settings.downloadTarget.migrated
        let isAutomatic = migratedTarget == .hybridAuto
        let manualRequestedServerId: String? = {
            guard !isAutomatic else { return nil }
            if migratedTarget == .iperfCatalog {
                let value = settings.iperfServerId?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return value?.isEmpty == false ? value : nil
            }
            return migratedTarget.rawValue
        }()

        let requested = isAutomatic ? nil : selectableIPerfServer(
            for: migratedTarget, location: location, catalogId: settings.iperfServerId, servers: runCatalogSnapshot
        )
        let resolvedCandidate: ResolvedIPerfCandidate
        if let requested, plan.tried.isEmpty {
            // Une indisponibilité passée en Auto n'annule jamais un choix explicite.
            let endpoint = await resolveIPerfEndpoint(for: requested) ?? IPerfEndpoint(port: requested.portPreferred)
            resolvedCandidate = .init(server: requested, endpoint: endpoint, latencyMs: nil)
        } else {
            if plan.ranked == nil, plan.budget.available {
                let start = speedtestMonotonicSeconds()
                let compareEdge = isAutomatic && !forceIPerfForCloudflareFallback && plan.tried.isEmpty
                async let edge = cloudflareCandidateLatency(enabled: compareEdge)
                let anchor = await rankingAnchor(for: location)
                let candidates = await resolveAutoIPerfCandidates(
                    location: anchor.location, servers: runCatalogSnapshot, excludingHostnames: plan.tried
                )
                let cloudflareMs = await edge
                try Task.checkCancellation()
                plan.budget.charge(speedtestMonotonicSeconds() - start)
                plan.ranked = candidates
                if let candidate = candidates.first, let cloudflareMs,
                   speedtestEdgeBeatsCandidate(edgeMs: cloudflareMs, candidateMs: candidate.latencyMs,
                                               countryKnown: anchor.marketKnown) {
                    return try await runCloudflareTest(
                        pathStatus: pathStatus, location: location, durationSeconds: durationSeconds,
                        streams: settings.cloudflareStreams, startedAt: startedAt, progress: progress,
                        notice: nil, fallbackReason: "auto_latency", requestedServerId: candidate.server.id
                    )
                }
            }
            try Task.checkCancellation()
            guard plan.budget.available, plan.tried.count < SpeedtestEngineConfig.iperfMaxServerAttempts,
                  let candidate = plan.ranked?.first(where: { !plan.tried.contains($0.server.hostname) }) else {
                if forceIPerfForCloudflareFallback { throw SpeedtestEngineError.noServerReachable }
                return try await runCloudflareTest(
                    pathStatus: pathStatus, location: location, durationSeconds: durationSeconds,
                    streams: settings.cloudflareStreams, startedAt: startedAt, progress: progress,
                    notice: String(localized: "Serveurs iPerf3 injoignables — test via Cloudflare"),
                    fallbackReason: plan.tried.isEmpty ? "no_iperf_pop" : "dl_incomplete",
                    requestedServerId: manualRequestedServerId ?? plan.firstServerId
                )
            }
            resolvedCandidate = candidate
        }
        try Task.checkCancellation()
        let iperfServer = resolvedCandidate.server
        let endpoint = resolvedCandidate.endpoint
        var port = endpoint.port
        let serverName = iperfServer.name
        let requestedServerIdForResult = !isAutomatic && requested?.id != iperfServer.id
            ? manualRequestedServerId : plan.firstServerId
        // L'autre essai d'un réseau très lent passe aussi par ici, mais Cloudflare avait répondu (SPD-1).
        let cloudflareWasDown = forceIPerfForCloudflareFallback && Self.slowMemo?.first == nil
        let notice: String?
        if cloudflareWasDown {
            notice = String(localized: "Cloudflare temporairement indisponible — test via \(serverName)")
        } else if !isAutomatic && requested?.id != iperfServer.id {
            let requestedLabel = requested?.name ?? String(localized: "Serveur sélectionné")
            notice = String(localized: "\(requestedLabel) indisponible — test sur \(serverName)")
        } else if !plan.tried.isEmpty {
            notice = String(localized: "Changement de serveur — test sur \(serverName)")
        } else {
            notice = nil
        }
        if plan.firstServerId == nil { plan.firstServerId = iperfServer.id }
        plan.tried.insert(iperfServer.hostname)

        // CREATE_STREAMS confirme la disponibilité iPerf et l'acceptation des
        // paramètres de la vraie session DL. Le même contrôle reste ouvert
        // pendant la courte série ICMP. Une seule série par adresse, même si
        // un deuxième port doit reprendre le transfert après cette étape.
        let latency = OSAllocatedUnfairLock(initialState: (address: String?.none, idle: PingOutcome?.none))
        let streamConnectRtts = SpeedtestLatencyBox()
        let pacedTCP = plan.pacedTCP
        let onReady: @Sendable (String) async throws -> IPerfStreamPacing? = { address in
            try Task.checkCancellation()
            guard latency.withLock({ $0.address == nil }) else { return nil }
            let started = speedtestMonotonicSeconds()
            progress?(SpeedtestLiveProgress(
                phase: .ping,
                pingSampleTarget: SpeedtestIdlePingWindow.target,
                serverName: serverName, notice: notice, stage: notice == nil ? nil : "serverChange"
            ))
            try Task.checkCancellation()
            let idle = await Self.measureIPerfIdlePings(host: address, serverName: serverName, progress: progress)
            try Task.checkCancellation()
            latency.withLock { $0 = (address, idle) }
            guard let idle else {
                // Sans ICMP, les ouvertures de flux sont la mesure à vide.
                // Ne passer à la jauge qu'au premier débit réel.
                progress?(.idlePing(values: [], protocolName: "TCP", target: parallelStreams, serverName: serverName))
                guard !pacedTCP.testAndSet() else { return nil }
                return IPerfStreamPacing(streams: parallelStreams, elapsed: speedtestMonotonicSeconds() - started)
            }
            progress?(SpeedtestLiveProgress(
                phase: .download, pingFinalMs: idle.values.min(), jitterMs: SpeedMetricCalculator.jitter(idle.values),
                pingProtocol: idle.protocolName, serverName: serverName, stage: "preparation", usefulElapsedSeconds: 0
            ))
            return nil
        }
        let onStreamConnect: @Sendable (Double, TimeInterval) -> Void = { rtt, start in
            guard latency.withLock({ $0.idle == nil }) else { return }
            // Un point par flux accepté, dans l'ordre des connexions en série.
            // La même série fournit les statistiques du résultat.
            let (values, starts) = streamConnectRtts.append(rtt, sentAt: start)
            let reply = SpeedtestLiveProgress.idlePing(
                values: values, protocolName: "TCP", target: parallelStreams, sentAt: starts, serverName: serverName
            )
            progress?(reply)
            if values.count == parallelStreams {
                // Figer la série et son temps à la dernière réponse, même si
                // le serveur tarde à donner le signal TEST_RUNNING.
                progress?(SpeedtestLiveProgress(
                    phase: .download, pingFinalMs: reply.pingFinalMs, jitterMs: reply.jitterMs,
                    pingProtocol: "TCP", serverName: serverName, stage: "preparation", usefulElapsedSeconds: 0
                ))
            }
        }

        let dlSamplesBox = SpeedtestSamplesBox()
        let dlLiveSampler = SpeedtestPhaseLiveSampler(showsWarmupRate: true)
        let dlState = ProgressState()
        let usefulDuration = Double(durationSeconds)
        // Boîte GRAPHE : timeline complète (grâce [0, omit] + utile décalé de
        // l'omit) en fenêtres fines — la courbe de partage montre le test en
        // totalité, montée en charge comprise. Les stats restent sur l'utile.
        let dlGraphBox = SpeedtestSamplesBox()
        let dlGraphWarmupState = ProgressState()
        let omitMs = Double(omitSeconds) * 1_000

        let dlActivePort = SpeedtestPortBox(port)
        let dlLoaded = SpeedtestLoadedWindow()
        defer { dlLoaded.cancel() }

        let dlResult: IPerf3Result
        let dlPort: UInt16
        do {
            (dlResult, dlPort) = try await runIPerf3WithPortFallback(
            serverId: iperfServer.id,
            hostname: iperfServer.hostname,
            preferredPort: port,
            portMin: iperfServer.portMin,
            portMax: iperfServer.portMax,
            streams: parallelStreams,
            durationSeconds: durationSeconds,
            omitSeconds: omitSeconds,
            isDownload: true,
            knownOpenPorts: endpoint.openPorts,
            budget: &plan.budget,
            pinnedHost: { latency.withLock { $0.address } },
            onReady: onReady,
            onMeasurementEnd: { dlLoaded.cancel() },
            onStreamConnect: onStreamConnect,
            onProgress: { @Sendable bytes, elapsed in
                let elapsedMs = elapsed * 1000.0
                let needleMbps = dlLiveSampler.observeUseful(totalBytes: bytes, elapsedMs: elapsedMs)
                if let interval = dlState.interval(bytes: bytes, time: elapsedMs) {
                    dlSamplesBox.append(start: interval.start, end: interval.end, bytes: interval.bytes)
                    dlGraphBox.append(start: omitMs + interval.start, end: omitMs + interval.end, bytes: interval.bytes)
                }
                guard !Task.isCancelled else { return }
                dlLoaded.startIfNeeded(bytes: bytes) { [self] in
                    let target = latency.withLock { $0 }
                    return await loadedPings(server: iperfServer, host: target.address ?? iperfServer.hostname,
                                             activePort: dlActivePort.value, icmp: target.idle != nil,
                                             deadline: speedtestMonotonicSeconds() + usefulDuration - elapsed)
                }
                progress?(.measurement(phase: .download, serverName: serverName, elapsed: elapsed,
                                       duration: usefulDuration, bytes: bytes, liveMbps: needleMbps))
            },
            onWarmup: { @Sendable rawBytes, wallSeconds in
                let wallMs = wallSeconds * 1000.0
                // Rampe réelle enregistrée pour la courbe (segment de grâce).
                if let interval = dlGraphWarmupState.interval(bytes: rawBytes, time: wallMs) {
                    dlGraphBox.append(start: interval.start, end: interval.end, bytes: interval.bytes)
                }
                guard rawBytes > 0, !Task.isCancelled else { return }
                let needleMbps = dlLiveSampler.observeWarmup(totalBytes: rawBytes, elapsedMs: wallMs)
                progress?(SpeedtestLiveProgress(
                    phase: .download,
                    currentMbps: needleMbps,
                    fraction: 0,
                    downloadLiveMbps: needleMbps,
                    serverName: serverName,
                    stage: "warmup", usefulElapsedSeconds: 0
                ))
            },
            onPortAttempt: { @Sendable activePort, attempt in
                dlActivePort.value = activePort
                streamConnectRtts.reset()
                dlSamplesBox.reset(); dlGraphBox.reset(); dlState.reset(); dlGraphWarmupState.reset()
                dlLiveSampler.reset()
                if attempt > 0, latency.withLock({ $0.address != nil }) {
                    progress?(SpeedtestLiveProgress(phase: .download, serverName: serverName,
                                                    stage: "portChange", usefulElapsedSeconds: 0))
                }
            },
            acceptsSlow: true
            )
            try Task.checkCancellation()
        } catch {
            dlLoaded.cancel()
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            // L'autre essai d'un réseau très lent a échoué : la première valeur mesurée est publiée (SPD-1).
            if let memo = Self.slowMemo, let first = memo.first, memo.secondTryStarted {
                return try await publishSlowFirst(first, startedAt: startedAt, pathStatus: pathStatus,
                                                  location: location, progress: progress)
            }
            // L'exclusion vaut pour ce run. Un refus, un BUSY ou quelques ports
            // échantillonnés ne condamnent jamais tout le POP pendant 15 min.
            await IPerfEndpointCache.shared.invalidate(iperfServer.hostname)
            return try await runAttempt(
                pathStatus: pathStatus, location: location, settings: settings, progress: progress,
                forceIPerfForCloudflareFallback: forceIPerfForCloudflareFallback, plan: &plan
            )
        }
        port = dlPort
        await IPerfEndpointCache.shared.store(IPerfEndpoint(port: dlPort), for: iperfServer)
        let target = latency.withLock { $0 }
        let host = target.address ?? iperfServer.hostname
        let pingOutcome = target.idle ?? PingOutcome(values: streamConnectRtts.values, protocolName: "TCP")
        let idleStats = IdleLatencySummary(pingOutcome.values)
        let downloadPings = await dlLoaded.finish()
        let pingDlMs = downloadPings.isEmpty ? nil : SpeedMetricCalculator.average(downloadPings)
        let jitterDlMs = SpeedMetricCalculator.jitter(downloadPings)

        // Les samples live sont déjà post-omit (progress ne pousse que la phase utile).
        let dlStats = dlSamplesBox.publicStats(
            windowMs: SpeedtestEngineConfig.publicPeakWindowMs,
            graceMs: 0,
            endMs: max(dlResult.measuredDuration, 0.001) * 1_000
        )
        let dlAverageMbps = dlResult.averageMbps
        let dlPeakMbps = dlSamplesBox.nperfPeakMbps(
            usefulDurationMs: max(dlResult.measuredDuration, 0.001) * 1_000,
            flooredAt: dlAverageMbps
        )

        // Série GRAPHE du test entier : fenêtres fines de grâce [0, omit] puis
        // utiles — la frontière (nombre de fenêtres de grâce) part au renderer.
        let dlGraceSeries = dlGraphBox.publicStats(
            windowMs: SpeedtestEngineConfig.graphWindowMs,
            graceMs: 0,
            endMs: omitMs
        ).seriesMbps
        let dlUsefulSeries = dlGraphBox.publicStats(
            windowMs: SpeedtestEngineConfig.graphWindowMs,
            graceMs: omitMs,
            endMs: omitMs + max(dlResult.measuredDuration, 0.001) * 1_000
        ).seriesMbps
        let dlGraphSeries = dlGraceSeries + dlUsefulSeries

        // 4. Upload — best-effort. Après un reverse DL, le démon iPerf3 public
        // a souvent besoin d'un court délai + d'un **autre port** de la plage
        // (un process par port). Les RST immédiats sur le même port étaient
        // avalés sans retry → UL systématiquement vide.
        // Contexte de résultat (géocodage inverse, SSID, opérateur) résolu EN
        // PARALLÈLE de l'upload — jusqu'à ~2-3 s de gagnés avant `.finished`.
        let contextTask = resultContextTask(pathStatus: pathStatus, location: location)
        defer { contextTask.cancel() }

        let ulSamplesBox = SpeedtestSamplesBox()
        let ulLiveSampler = SpeedtestPhaseLiveSampler(showsWarmupRate: false, smoothBatchedWrites: true)
        let ulState = ProgressState()
        let ulGraphBox = SpeedtestSamplesBox()
        let ulGraphWarmupState = ProgressState()

        var ulAverageMbps: Double?
        var ulPeakMbps: Double?
        var ulStats = SpeedtestSamplesBox.PublicStats(p90: nil, p95: nil, peak: 0, windowCount: 0, seriesMbps: [])
        var ulGraphSeries: [Double] = []
        var ulGraceCount = 0
        var uploadSource = "client-written"
        var pingUlMs: Double?
        var jitterUlMs: Double?
        var uploadFailure: SpeedtestUploadFailure?

        // Port UL : de préférence le dernier port qui a mesuré (≠ port DL, occupé
        // côté démon, et refusé 5-6 s après un test terminé chez OVH).
        let ulPreferredPort = endpoint.openPorts.first(where: { $0 != port })
            ?? iperfSiblingPort(
                preferred: port,
                min: iperfServer.portMin,
                max: iperfServer.portMax
            )
        let ulStreamAttempts = settings.iperfUploadAttempts
        var successfulUploadStreams: Int?
        var ulBudget = IPerfSetupBudget()
        let ulActivePort = SpeedtestPortBox(ulPreferredPort)
        var uploadPings: [Double] = []

        // Assemblage partagé (commun aux moteurs iPerf3 et Cloudflare), aussi pour un premier résultat
        // très lent gardé avant l'envoi.
        func assemble() -> EngineMeasurements {
            var measurements = EngineMeasurements(
                serverName: serverName,
                // L'id de catalogue, pas une chaîne dérivée de l'hôte : c'est lui qui
                // part en base et il doit être comparable à celui d'Android. La forme
                // « iperf3_<host>:<port> » publiée jusqu'ici rendait tout regroupement
                // par POP impossible, et écrasait `downloadServerCode` — censé porter le
                // code POP (RBX, PAR-BBR) — avec un numéro de port. L'hôte et le port
                // ont désormais leurs propres champs.
                downloadServerId: iperfServer.id,
                downloadServerCode: iperfServer.code,
                downloadServerHost: iperfServer.hostname,
                downloadServerPort: Int(dlPort),
                engine: "iperf3",
                engineFallbackReason: cloudflareWasDown
                    ? "cloudflare_temporarily_unavailable"
                    : nil,
                requestedServerId: cloudflareWasDown
                    ? SpeedtestDownloadTarget.cloudflare.rawValue
                    : requestedServerIdForResult,
                pingProtocol: pingOutcome.protocolName,
                pingMs: idleStats.averageMs,
                pingMedianMs: idleStats.medianMs,
                pingMinMs: idleStats.minMs,
                pingMaxMs: idleStats.maxMs,
                jitterMs: idleStats.jitterMs,
                downloadAverageMbps: dlAverageMbps,
                downloadMaxMbps: dlPeakMbps,
                downloadP90Mbps: dlStats.p90,
                downloadP95Mbps: dlStats.p95,
                downloadSeriesMbps: dlGraphSeries.isEmpty ? dlStats.seriesMbps : dlGraphSeries,
                uploadAverageMbps: ulAverageMbps,
                uploadMaxMbps: ulPeakMbps,
                uploadP90Mbps: ulStats.p90,
                uploadP95Mbps: ulStats.p95,
                uploadSeriesMbps: ulGraphSeries.isEmpty
                    ? (ulStats.seriesMbps.isEmpty ? nil : ulStats.seriesMbps)
                    : ulGraphSeries,
                downloadGraceWindowCount: dlGraphSeries.isEmpty ? 0 : dlGraceSeries.count,
                uploadGraceWindowCount: ulGraphSeries.isEmpty ? 0 : ulGraceCount,
                uploadMeasurementSource: uploadSource,
                pingDlMs: pingDlMs,
                jitterDlMs: jitterDlMs,
                pingUlMs: pingUlMs,
                jitterUlMs: jitterUlMs,
                pingServerHost: iperfServer.hostname,
                pingServerPort: pingOutcome.protocolName == "TCP" ? Int(dlPort) : nil,
                uploadServerHost: ulAverageMbps == nil ? nil : iperfServer.hostname,
                uploadServerPort: ulAverageMbps == nil ? nil : Int(port)
            )
            measurements.pingLoss = pingOutcome.loss
            measurements.streamCount = parallelStreams
            measurements.uploadStreamCount = successfulUploadStreams
            measurements.uploadFailure = uploadFailure
            return measurements
        }

        // Sous 100 Ko reçus : un autre essai, puis la meilleure valeur réellement mesurée (SPD-1).
        if dlResult.measuredBytes <= SpeedtestSlowFloor.bytes {
            switch slowDownloadVerdict(rateMbps: dlAverageMbps, assemble: assemble) {
            case .retry:
                Self.slowMemo?.markSecondTry()
                return try await runAttempt(
                    pathStatus: pathStatus, location: location, settings: settings, progress: progress,
                    forceIPerfForCloudflareFallback: forceIPerfForCloudflareFallback, plan: &plan
                )
            case .publishFirst(let first):
                return try await publishSlowFirst(first, startedAt: startedAt, pathStatus: pathStatus,
                                                  location: location, context: contextTask, progress: progress)
            case .proceed:
                break
            }
        }

        progress?(SpeedtestLiveProgress(phase: .upload, downloadAverageMbps: dlAverageMbps,
                                        serverName: serverName, stage: "preparation", usefulElapsedSeconds: 0))

        // Pause courte : laisse le serveur fermer proprement la session reverse.
        try await Task.sleep(nanoseconds: UInt64(SpeedtestEngineConfig.interPhaseDelayMs * 1_000_000))

        do {
            var lastULError: Error?
            var didUpload = false
            for (attemptIndex, ulStreams) in ulStreamAttempts.enumerated() {
                // 1er essai : port voisin ; 2e essai : port du DL (souvent libre).
                try Task.checkCancellation()
                guard ulBudget.available else { break }
                let preferred = attemptIndex == 0 ? ulPreferredPort : port
                let ulLoaded = SpeedtestLoadedWindow()
                defer { ulLoaded.cancel() }
                do {
                    let (ulResult, ulPort) = try await runIPerf3WithPortFallback(
                        serverId: iperfServer.id,
                        hostname: host,
                        preferredPort: preferred,
                        portMin: iperfServer.portMin,
                        portMax: iperfServer.portMax,
                        streams: max(1, ulStreams),
                        durationSeconds: durationSeconds,
                        omitSeconds: omitSeconds,
                        isDownload: false,
                        knownOpenPorts: [port] + endpoint.openPorts,
                        budget: &ulBudget,
                        onMeasurementEnd: { ulLoaded.cancel() },
                        onProgress: { @Sendable bytes, elapsed in
                            let elapsedMs = elapsed * 1000.0
                            let needleMbps = ulLiveSampler.observeUseful(totalBytes: bytes, elapsedMs: elapsedMs)
                            if let interval = ulState.interval(bytes: bytes, time: elapsedMs) {
                                ulSamplesBox.append(start: interval.start, end: interval.end, bytes: interval.bytes)
                                ulGraphBox.append(start: omitMs + interval.start, end: omitMs + interval.end, bytes: interval.bytes)
                            }
                            guard !Task.isCancelled else { return }
                            ulLoaded.startIfNeeded(bytes: bytes) { [self] in
                                await loadedPings(server: iperfServer, host: host, activePort: ulActivePort.value,
                                                  icmp: target.idle != nil,
                                                  deadline: speedtestMonotonicSeconds() + usefulDuration - elapsed)
                            }
                            progress?(.measurement(phase: .upload, serverName: serverName, elapsed: elapsed,
                                                   duration: usefulDuration, bytes: bytes, liveMbps: needleMbps))
                        },
                        onWarmup: { @Sendable rawBytes, wallSeconds in
                            let wallMs = wallSeconds * 1000.0
                            if let interval = ulGraphWarmupState.interval(bytes: rawBytes, time: wallMs) {
                                ulGraphBox.append(start: interval.start, end: interval.end, bytes: interval.bytes)
                            }
                            guard rawBytes > 0, !Task.isCancelled else { return }
                            let needleMbps = ulLiveSampler.observeWarmup(totalBytes: rawBytes, elapsedMs: wallMs)
                            progress?(SpeedtestLiveProgress(
                                phase: .upload,
                                currentMbps: needleMbps,
                                fraction: 0,
                                uploadLiveMbps: needleMbps,
                                serverName: serverName,
                                stage: "warmup", usefulElapsedSeconds: 0
                            ))
                        },
                        onPortAttempt: { @Sendable activePort, attempt in
                            let changed = ulActivePort.value != activePort
                            ulActivePort.value = activePort
                            ulSamplesBox.reset(); ulGraphBox.reset(); ulState.reset(); ulGraphWarmupState.reset()
                            ulLiveSampler.reset()
                            if attempt > 0 || attemptIndex > 0 {
                                progress?(SpeedtestLiveProgress(phase: .upload, downloadAverageMbps: dlAverageMbps,
                                    serverName: serverName, stage: changed ? "portChange" : "reconnecting",
                                    usefulElapsedSeconds: 0))
                            }
                        }
                    )
                    port = ulPort
                    ulAverageMbps = ulResult.averageMbps
                    uploadSource = ulResult.serverBytesUsed ? "server-received" : "client-written"
                    didUpload = true
                    successfulUploadStreams = ulStreams
                    // Le serveur peut mesurer les octets drainés après la chauffe
                    // sans nouveau rappel d'écriture client. Seule sa moyenne existe.
                    guard ulResult.clientBytes > 0 else { break }
                    ulStats = ulSamplesBox.publicStats(
                        windowMs: SpeedtestEngineConfig.publicPeakWindowMs,
                        graceMs: 0,
                        endMs: max(ulResult.clientDuration, 0.001) * 1_000
                    )
                    let ulGraceSeries = ulGraphBox.publicStats(
                        windowMs: SpeedtestEngineConfig.graphWindowMs,
                        graceMs: 0,
                        endMs: omitMs
                    ).seriesMbps
                    let ulUsefulSeries = ulGraphBox.publicStats(
                        windowMs: SpeedtestEngineConfig.graphWindowMs,
                        graceMs: omitMs,
                        endMs: omitMs + max(ulResult.clientDuration, 0.001) * 1_000
                    ).seriesMbps
                    ulGraphSeries = ulGraceSeries + ulUsefulSeries
                    ulGraceCount = ulGraceSeries.count
                    ulPeakMbps = ulSamplesBox.nperfPeakMbps(
                        usefulDurationMs: max(ulResult.clientDuration, 0.001) * 1_000,
                        flooredAt: SpeedMetricCalculator.mbps(bytes: ulResult.clientBytes, seconds: ulResult.clientDuration)
                    )
                    uploadPings = await ulLoaded.finish()
                    break
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    lastULError = error
                    sqDebugLog("[SpeedtestService] Upload attempt \(attemptIndex + 1) failed (streams=\(ulStreams) portPref=\(preferred)): \(error)")
                    // Court backoff avant le second essai (RST / busy).
                    if attemptIndex + 1 < ulStreamAttempts.count && ulBudget.available {
                        try await Task.sleep(nanoseconds: 350_000_000)
                    }
                }
            }
            if !didUpload, let lastULError {
                sqDebugLog("[SpeedtestService] Upload failed (best-effort, DL only): \(lastULError)")
                if case .incomplete? = lastULError as? IPerf3Error { uploadFailure = .tooLittleData } else { uploadFailure = .interrupted }
            }
            if !didUpload {
                if uploadFailure == nil { uploadFailure = .interrupted }
                SpeedtestFailureProbe.current?.uploadFailed(
                    code: SpeedtestFailure.uploadCode(for: lastULError, budgetSpent: !ulBudget.available), engine: "iperf3")
            }
            // Envoi figé : au moins 90 % des fenêtres d'une seconde sans aucun octet remis à TCP,
            // donc un P90 nul. Ce n'est pas un débit de 0 mais un envoi raté : il part vide et une
            // ligne UPLOAD_UNVERIFIED le signale. Même règle que le serveur (#2086, servi le 20/12),
            // qui stocke ce P90 comme débit d'envoi. Pas de second essai : le temps est déjà passé.
            if ulAverageMbps != nil, iperf3UploadStalled(p90Mbps: ulStats.p90) {
                ulAverageMbps = nil
                ulPeakMbps = nil
                ulStats = SpeedtestSamplesBox.PublicStats(p90: nil, p95: nil, peak: 0, windowCount: 0, seriesMbps: [])
                ulGraphSeries = []
                ulGraceCount = 0
                uploadPings = []
                successfulUploadStreams = nil
                uploadFailure = .stalled
                sqDebugLog("[SpeedtestService] Upload stalled (P90 = 0, DL only, UPLOAD_UNVERIFIED)")
                SpeedtestFailureProbe.current?.uploadFailed(code: "UPLOAD_UNVERIFIED", engine: "iperf3")
            }
        } catch is CancellationError {
            throw CancellationError()
        }

        try Task.checkCancellation()
        if !uploadPings.isEmpty {
            pingUlMs = SpeedMetricCalculator.average(uploadPings)
            jitterUlMs = SpeedMetricCalculator.jitter(uploadPings)
        }

        return try await finalizeRun(
            assemble(),
            startedAt: startedAt,
            pathStatus: pathStatus,
            location: location,
            context: contextTask,
            progress: progress
        )
    }

    /// SPD-1 : premier résultat de réception sous 100 Ko, gardé le temps d'un autre essai (autre serveur
    /// ou autre moteur). Un serveur cassé ne doit pas passer pour un réseau lent : la valeur n'est publiée
    /// que si l'autre essai ne fait pas mieux, ou ne mesure rien.
    private final class SlowDownloadMemo: @unchecked Sendable {
        struct First {
            let measurements: EngineMeasurements
            let rateMbps: Double
            let trace: SpeedtestPhaseTrace?
        }
        private let lock = NSLock()
        private var stored: First?
        private var secondTry = false

        var first: First? { lock.lock(); defer { lock.unlock() }; return stored }
        var secondTryStarted: Bool { lock.lock(); defer { lock.unlock() }; return secondTry }
        func record(_ value: First) { lock.lock(); stored = value; lock.unlock() }
        func markSecondTry() { lock.lock(); secondTry = true; lock.unlock() }
    }

    @TaskLocal private static var slowMemo: SlowDownloadMemo?

    private enum SlowVerdict {
        /// Premier résultat sous le seuil : garder sa valeur, tenter un autre serveur ou moteur.
        case retry
        /// Le premier résultat vaut mieux que celui-ci : c'est lui qu'on publie.
        case publishFirst(SlowDownloadMemo.First)
        /// Ce résultat est le meilleur mesuré : le test continue avec lui.
        case proceed
    }

    private func slowDownloadVerdict(rateMbps: Double, assemble: () -> EngineMeasurements) -> SlowVerdict {
        guard let memo = Self.slowMemo else { return .proceed }
        if let first = memo.first { return rateMbps >= first.rateMbps ? .proceed : .publishFirst(first) }
        memo.record(.init(measurements: assemble(), rateMbps: rateMbps,
                          trace: SpeedtestTraceScope.current?.retainedPhase("download")))
        return .retry
    }

    /// Publie le premier résultat très lent, sans envoi : le réseau n'a pas permis d'en mesurer un.
    private func publishSlowFirst(
        _ first: SlowDownloadMemo.First, startedAt: Date, pathStatus: NetworkPathStatus, location: Coordinates?,
        context: Task<RunContextInfo, Never>? = nil, progress: SpeedtestProgressHandler?
    ) async throws -> SpeedtestRunResult {
        if let trace = first.trace { SpeedtestTraceScope.current?.restore(trace) }
        var measurements = first.measurements
        measurements.uploadFailure = .tooLittleData
        return try await finalizeRun(measurements, startedAt: startedAt, pathStatus: pathStatus,
                                     location: location, context: context, progress: progress)
    }

    private struct IPerfRunPlan {
        let servers: [IPerfPublicServer]
        var budget = IPerfSetupBudget()
        var ranked: [ResolvedIPerfCandidate]?
        // Une seule série TCP cadencée par test, y compris si le port ou le POP change.
        let pacedTCP = ConcurrencyGate()
        var tried = Set<String>()
        var firstServerId: String?
    }

    /// Repère pour classer les serveurs Auto (SPD-8). Avec une position, c'est elle. Sans position, le
    /// dernier marché établi avec une position, tant qu'il est récent : un pays étranger donne son
    /// centre, la France garde la liste française par défaut. `marketKnown` dit si le pays est connu.
    private func rankingAnchor(for location: Coordinates?) async -> (location: Coordinates?, marketKnown: Bool) {
        if let location { return (location, true) }
        guard let known = lastKnownMarket.withLock({ $0 }),
              Date().timeIntervalSince(known.at) < Self.knownMarketLifetime,
              let entry = await markets.market(forCode: known.code) else { return (nil, false) }
        return (speedtestMarketCentre(countryCode: entry.countryCode, mapCenter: entry.defaultMapCenter), true)
    }

    private func cloudflareCandidateLatency(enabled: Bool) async -> Double? {
        guard enabled, !Task.isCancelled else { return nil }
        return try? await tcpProbe.connectLatencyMs(host: CloudflareSpeedtestConfig.host, port: 443,
                                                   timeoutSeconds: SpeedtestEngineConfig.pingTimeoutSeconds)
    }

    private func loadedPings(server: IPerfPublicServer, host: String, activePort: UInt16?,
                             icmp: Bool, deadline: TimeInterval) async -> [Double] {
        if icmp {
            return await Self.collectIPerfLoadedIcmpPings(host: host, deadline: deadline)
        }
        guard let port = iperfLoadedProbePort(active: activePort, min: server.portMin, max: server.portMax) else { return [] }
        return await Self.collectIPerfLoadedTcpPings(host: host, deadline: deadline, tcpProbe: tcpProbe, port: { port })
    }

    private struct ResolvedIPerfCandidate: Sendable {
        let server: IPerfPublicServer
        let endpoint: IPerfEndpoint
        let latencyMs: Double?
    }

    private struct ReachableIPerfObservation: Sendable {
        let candidate: IPerfLatencyCandidate
        let endpoint: IPerfEndpoint
    }

    /// Classe quatre POPs au plus, sans aucune connexion à leurs démons iPerf3 : la
    /// distance d'abord, l'ICMP là où il répond (`rankIPerfAutoCandidates`).
    private func resolveAutoIPerfCandidates(
        location: Coordinates?,
        servers: [IPerfPublicServer],
        excludingHostnames: Set<String> = []
    ) async -> [ResolvedIPerfCandidate] {
        let shortlist = iperfAutoCandidateShortlist(
            from: location,
            servers: servers,
            limit: 4,
            excludingHostnames: excludingHostnames
        )
        guard !shortlist.isEmpty, !Task.isCancelled else { return [] }

        let reachable = await withTaskGroup(of: ReachableIPerfObservation?.self) { group in
            for (index, server) in shortlist.enumerated() {
                group.addTask {
                    guard let endpoint = await resolveIPerfEndpoint(for: server) else {
                        return nil
                    }
                    let latency = await SpeedtestService.autoCandidateIcmpLatencyMs(host: server.hostname, ipVersion: server.ipVersion)
                    return ReachableIPerfObservation(
                        candidate: IPerfLatencyCandidate(
                            server: server,
                            latencyMs: latency,
                            sourceOrder: index
                        ),
                        endpoint: endpoint
                    )
                }
            }
            var values: [ReachableIPerfObservation] = []
            values.reserveCapacity(shortlist.count)
            for await observation in group {
                if let observation { values.append(observation) }
            }
            return values
        }

        var endpointByServer: [String: IPerfEndpoint] = [:]
        for observation in reachable {
            endpointByServer[observation.candidate.server.id] = observation.endpoint
        }
        return rankIPerfAutoCandidates(reachable.map(\.candidate)).compactMap { candidate in
            guard let endpoint = endpointByServer[candidate.server.id] else { return nil }
            return ResolvedIPerfCandidate(server: candidate.server, endpoint: endpoint, latencyMs: candidate.latencyMs)
        }
    }

    /// Sorties communes des moteurs de mesure (iPerf3 / Cloudflare),
    /// consommées par `finalizeRun` pour l'assemblage du résultat.
    private struct EngineMeasurements: Sendable {
        let serverName: String
        let downloadServerId: String
        let downloadServerCode: String
        /// Hôte et port RÉELLEMENT mesurés. `downloadServerId` étant un alias de
        /// catalogue, sans eux il est impossible de savoir a posteriori quel POP —
        /// et sur quel port, le port-walk le faisant varier — a produit la mesure.
        let downloadServerHost: String?
        let downloadServerPort: Int?
        /// Moteur ayant RÉELLEMENT produit la mesure, et pourquoi il diffère de la
        /// cible demandée le cas échéant. Sans eux, un run iPerf3 et un run replié
        /// sur Cloudflare arrivent indiscernables en base : impossible de mesurer
        /// le taux de bascule, donc de vérifier qu'on l'a fait baisser.
        let engine: String
        let engineFallbackReason: String?
        let requestedServerId: String?
        let pingProtocol: String
        /// Absente quand aucune sonde n'a répondu (Cloudflare seulement).
        let pingMs: Double?
        let pingMedianMs: Double?
        let pingMinMs: Double?
        let pingMaxMs: Double?
        let jitterMs: Double?
        let downloadAverageMbps: Double
        let downloadMaxMbps: Double
        let downloadP90Mbps: Double?
        let downloadP95Mbps: Double?
        let downloadSeriesMbps: [Double]
        let uploadAverageMbps: Double?
        let uploadMaxMbps: Double?
        let uploadP90Mbps: Double?
        let uploadP95Mbps: Double?
        let uploadSeriesMbps: [Double]?
        let downloadGraceWindowCount: Int
        let uploadGraceWindowCount: Int
        let uploadMeasurementSource: String
        let pingDlMs: Double?
        let jitterDlMs: Double?
        let pingUlMs: Double?
        let jitterUlMs: Double?
        var pingServerHost: String? = nil
        var pingServerPort: Int? = nil
        var uploadServerHost: String? = nil
        var uploadServerPort: Int? = nil
        /// Perte de la série de pings au repos (IOS-037) ; `nil` quand la latence vient des
        /// connexions du download, où aucun écho n'est envoyé ni perdu.
        var pingLoss: SpeedtestPingLoss? = nil
        /// Connexions parallèles RÉELLEMENT ouvertes pour le download (iPerf3 en ouvre au moins
        /// 4, Cloudflare et LibreSpeed au moins 2), et non le réglage demandé.
        var streamCount: Int? = nil
        var uploadStreamCount: Int? = nil
        /// Pourquoi l'envoi est absent alors que la réception est mesurée (SPD-10).
        var uploadFailure: SpeedtestUploadFailure? = nil
    }

    /// Contexte de résultat (lieu, SSID, opérateur) — résolu en tâche
    /// parallèle pendant la phase d'upload pour ne pas retarder `.finished`.
    private struct RunContextInfo: Sendable {
        let place: ResolvedPlace
        let wifiSSID: String?
        let operatorContext: CellularOperatorContext
        let accessProviderName: String?
    }

    private func resultContextTask(pathStatus: NetworkPathStatus, location: Coordinates?) -> Task<RunContextInfo, Never> {
        Task {
            async let place = self.reverseGeocodedPlace(for: location)
            async let ssid = self.currentWiFiSSID(for: pathStatus)
            async let operatorContext = self.resolveCellularOperatorContext(pathStatus: pathStatus, location: location)
            async let accessProvider = self.accessProviderName(for: pathStatus)
            return await RunContextInfo(place: place, wifiSSID: ssid, operatorContext: operatorContext,
                                        accessProviderName: accessProvider)
        }
    }

    /// Assemblage + persistance + émission `.finished` — indépendant du moteur.
    /// `context` : tâche lancée pendant l'upload (géocodage/SSID/opérateur en
    /// parallèle du transfert) ; sinon résolution concurrente ici.
    private func finalizeRun(
        _ m: EngineMeasurements,
        startedAt: Date,
        pathStatus: NetworkPathStatus,
        location: Coordinates?,
        context: Task<RunContextInfo, Never>? = nil,
        progress: SpeedtestProgressHandler?
    ) async throws -> SpeedtestRunResult {
        try Task.checkCancellation()
        let duration = SpeedtestTraceScope.current.map { speedtestMonotonicSeconds() - $0.origin } ?? Date().timeIntervalSince(startedAt)
        progress?(SpeedtestLiveProgress(phase: .saving, downloadAverageMbps: m.downloadAverageMbps,
            uploadAverageMbps: m.uploadAverageMbps, serverName: m.serverName, stage: "finalizing"))
        let task = context ?? resultContextTask(pathStatus: pathStatus, location: location)
        let info = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        try Task.checkCancellation()
        let resolvedPlace = info.place
        let wifiSSID = info.wifiSSID
        let operatorContext = info.operatorContext
        // Latences reprises par « Jeu et appels » d'un test d'expérience lancé sur le même réseau.
        if let idleMs = m.pingMs, idleMs > 0, let path = ExperienceRecentLatency.path(
            connection: pathStatus.connection, ssid: wifiSSID, carrierOperatorKey: operatorContext.operatorKey
        ) {
            ExperienceRecentLatency.record(.init(
                measuredAt: Date(), path: path, idleMs: idleMs, loadedDownMs: m.pingDlMs, loadedUpMs: m.pingUlMs
            ))
        }
        let trace = SpeedtestTraceScope.current?.snapshot(retainingUpload: m.uploadAverageMbps != nil)

        var result = SpeedtestRunResult(
            id: SpeedtestTraceScope.current?.runId ?? UUID(),
            label: "iOS speedtest",
            downloadMbps: m.downloadAverageMbps,
            downloadAverageMbps: m.downloadAverageMbps,
            downloadMaxMbps: m.downloadMaxMbps,
            downloadP90Mbps: m.downloadP90Mbps,
            downloadP95Mbps: m.downloadP95Mbps,
            uploadMbps: m.uploadAverageMbps,
            uploadAverageMbps: m.uploadAverageMbps,
            uploadMaxMbps: m.uploadMaxMbps,
            uploadP90Mbps: m.uploadP90Mbps,
            uploadP95Mbps: m.uploadP95Mbps,
            pingMs: m.pingMs,
            pingMedianMs: m.pingMedianMs,
            pingMinMs: m.pingMinMs,
            pingMaxMs: m.pingMaxMs,
            jitterMs: m.jitterMs,
            pingDlMs: m.pingDlMs,
            jitterDlMs: m.jitterDlMs,
            pingUlMs: m.pingUlMs,
            jitterUlMs: m.jitterUlMs,
            pingProtocol: m.pingProtocol,
            durationSeconds: duration,
            connectionType: pathStatus.connection,
            cellularTechnology: pathStatus.cellularTechnology,
            networkOperatorName: operatorContext.mobileOperator,
            networkOperatorMcc: operatorContext.mcc,
            networkOperatorMnc: operatorContext.mnc,
            observedPlmn: nil,
            simPlmn: operatorContext.simPlmn,
            isRoaming: nil,
            networkIdentitySource: nil,
            radioEvidence: SpeedtestRadioEvidence.technologySnapshot(
                technology: pathStatus.cellularTechnology,
                observedAt: startedAt,
                location: location
            ),
            marketCode: operatorContext.marketCode,
            operatorKey: operatorContext.operatorKey,
            carrierName: pathStatus.operatorName,
            mvnoKey: nil,
            mvnoName: nil,
            wifiSSID: wifiSSID,
            city: resolvedPlace.city,
            address: resolvedPlace.address,
            coordinate: location,
            serverName: m.serverName,
            downloadServerName: m.serverName,
            downloadServerId: m.downloadServerId,
            downloadServerCode: m.downloadServerCode,
            downloadServerHost: m.downloadServerHost,
            downloadServerPort: m.downloadServerPort,
            engine: m.engine,
            engineFallbackReason: m.engineFallbackReason,
            requestedServerId: m.requestedServerId,
            createdAt: startedAt,
            downloadSeriesMbps: trace?.phases.first(where: { $0.phase == "download" })?.recentSeries.map(\.mbps) ?? m.downloadSeriesMbps,
            uploadSeriesMbps: trace?.phases.first(where: { $0.phase == "upload" && !$0.samples.isEmpty })?.recentSeries.map(\.mbps) ?? m.uploadSeriesMbps,
            downloadGraceWindowCount: trace == nil && m.downloadGraceWindowCount > 0 ? m.downloadGraceWindowCount : nil,
            uploadGraceWindowCount: trace == nil && m.uploadGraceWindowCount > 0 ? m.uploadGraceWindowCount : nil,
            uploadMeasurementSource: m.uploadAverageMbps == nil ? nil : m.uploadMeasurementSource,
            deviceModel: AppleDeviceDescriptor.currentShareModelName,
            osVersion: AppleDeviceDescriptor.currentOSVersionLabel,
            measurementTrace: trace,
            methodologyVersion: SpeedtestMethodology.current,
            ownerScopeId: SpeedtestTraceScope.current?.ownerScopeId,
            pingServerHost: m.pingServerHost,
            pingServerPort: m.pingServerPort,
            uploadServerHost: m.uploadServerHost,
            uploadServerPort: m.uploadServerPort,
            servedBrand: operatorContext.brandWithoutNetwork
        )
        result.accessProviderName = info.accessProviderName
        result.packetLossPct = m.pingLoss?.percent
        result.pingSampleCount = m.pingLoss?.samples
        result.streamCount = m.streamCount
        result.uploadStreamCount = m.uploadStreamCount
        result.uploadFailureReason = m.uploadAverageMbps == nil ? m.uploadFailure?.rawValue : nil

        if let log = Self.radioLog { result = log.applied(to: result) }
        try Task.checkCancellation()
        do {
            try await appendHistory(result)
        } catch {
            sqDebugLog("SQ_IPERF history save failed: \(error.localizedDescription)")
        }

        progress?(SpeedtestLiveProgress(
            phase: .finished,
            currentMbps: result.downloadAverageMbps,
            fraction: 1,
            downloadAverageMbps: result.downloadAverageMbps,
            uploadAverageMbps: result.uploadAverageMbps,
            pingFinalMs: result.primaryPingMs,
            jitterMs: result.jitterMs,
            pingProtocol: result.pingProtocol,
            serverName: m.serverName
        ))

        return result
    }

    // MARK: - Moteur Cloudflare (mesures)

    private enum HTTPTransferDirection: Sendable { case download, upload }

    struct HTTPTransferOutcome: Sendable {
        /// Un 429 a été reçu pendant le transfert ; `retryAfter` en secondes si le serveur l'a donné.
        var rateLimit: SpeedtestRateLimitHit? = nil
        /// Octets et durée de la fenêtre UTILE, chauffe exclue.
        let bytes: Int
        let duration: Double
        let samples: SpeedtestSamplesBox
        let loadedPings: [Double]
        /// Tout le transfert (chauffe comprise), pour la courbe de partage ; `warmupMs` en marque la frontière.
        var graph: SpeedtestSamplesBox? = nil
        var warmupMs: Double = 0
        /// Quelque chose a été mesuré sur une durée utile d'au moins 1 s.
        var isMeasured: Bool { bytes > 0 && duration >= 1 }
        /// Mesuré, mais sous le seuil de 100 Ko : réseau très lent, ou serveur cassé (SPD-1).
        var isSlow: Bool { isMeasured && bytes <= SpeedtestSlowFloor.bytes }
        var isUsable: Bool { bytes > SpeedtestSlowFloor.bytes && duration >= 1 }
        var loadedPingMs: Double? { isUsable && !loadedPings.isEmpty ? SpeedMetricCalculator.average(loadedPings) : nil }
        var loadedJitterMs: Double? { isUsable ? SpeedMetricCalculator.jitter(loadedPings) : nil }

        var averageMbps: Double {
            guard bytes > 0, duration > 0 else { return 0 }
            let mbps = (Double(bytes) * 8.0 / 1_000_000.0) / duration
            return mbps.isFinite && mbps >= 0 ? mbps : 0
        }

        /// Courbe fine : fenêtres de chauffe, puis fenêtres utiles (SPD-5, même découpage qu'iPerf3).
        func graphSeries(windowMs: Double) -> (warmup: [Double], useful: [Double]) {
            guard let graph else { return ([], samples.publicStats(windowMs: windowMs, graceMs: 0, endMs: duration * 1_000).seriesMbps) }
            let warmup = graph.publicStats(windowMs: windowMs, graceMs: 0, endMs: warmupMs).seriesMbps
            let useful = graph.publicStats(windowMs: windowMs, graceMs: warmupMs, endMs: warmupMs + duration * 1_000).seriesMbps
            return (warmup, useful)
        }
    }

    /// Test complet via l'edge anycast Cloudflare — ping TCP, download
    /// `__down`, upload `__up` et pings chargés sur le MÊME edge. HTTPS pur
    /// (ATS OK), utilisé comme cible manuelle, choix Auto hors zone iPerf3,
    /// et filet de secours quand les serveurs iPerf3 sont injoignables.
    private func runCloudflareTest(
        pathStatus: NetworkPathStatus,
        location: Coordinates?,
        durationSeconds: Int,
        streams: SpeedtestHTTPStreams,
        startedAt: Date,
        progress: SpeedtestProgressHandler?,
        notice: String?,
        fallbackReason: String? = nil,
        requestedServerId: String? = nil
    ) async throws -> SpeedtestRunResult {
        try Task.checkCancellation()
        if notice != nil {
            progress?(SpeedtestLiveProgress(phase: .ping, serverName: "Cloudflare", notice: notice, stage: "serverChange"))
            try Task.checkCancellation()
        }
        SpeedtestFailureProbe.current?.use(engine: "cloudflare")
        do {
            return try await runCloudflareTestAttempt(
                pathStatus: pathStatus,
                location: location,
                durationSeconds: durationSeconds,
                streams: streams,
                startedAt: startedAt,
                progress: progress,
                notice: notice,
                fallbackReason: fallbackReason,
                requestedServerId: requestedServerId
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CloudflareSpeedtestFailure(message: error.localizedDescription, underlying: error)
        }
    }

    private func runCloudflareTestAttempt(
        pathStatus: NetworkPathStatus,
        location: Coordinates?,
        durationSeconds: Int,
        streams: SpeedtestHTTPStreams,
        startedAt: Date,
        progress: SpeedtestProgressHandler?,
        notice: String?,
        /// Code stable de la raison du repli — le `notice` est destiné à l'écran,
        /// celui-ci aux agrégats. Voir l'enum côté serveur (`speedtestSchema`).
        fallbackReason: String? = nil,
        /// Cible demandée AVANT bascule : `downloadServerId` porte celle obtenue.
        requestedServerId: String? = nil
    ) async throws -> SpeedtestRunResult {
        let dlStreams = streams.download
        let ulStreams = streams.upload
        let session = makeMeasurementSession(
            maxConnectionsPerHost: streams.connectionLimit,
            requestTimeout: Double(durationSeconds) + 15
        )
        defer { session.finishTasksAndInvalidate() }

        let colo = await fetchCloudflareColo(session: session)
        try Task.checkCancellation()
        let serverName = cloudflareServerName(colo: colo)

        progress?(SpeedtestLiveProgress(
            phase: .ping,
            fraction: 0,
            pingSampleTarget: SpeedtestIdlePingWindow.target,
            serverName: serverName,
            notice: notice
        ))

        // 1. Ping TCP facultatif sur :443. Un réseau qui
        // bloque ces sondes garde son débit, sans latence (jamais 0 ms) ni
        // latence sous charge, comme Android.
        let cloudflarePings = await measureCloudflarePings(serverName: serverName, progress: progress)
        try Task.checkCancellation()
        let idleLatency = IdleLatencySummary(cloudflarePings.values)
        let pingValue = idleLatency.averageMs
        let pingMedianValue = idleLatency.medianMs
        let pingMinValue = idleLatency.minMs
        let pingMaxValue = idleLatency.maxMs
        let jitterValue = idleLatency.jitterMs
        let measuresLoadedLatency = idleLatency.averageMs != nil

        // 2. Download.
        progress?(SpeedtestLiveProgress(
            phase: .download, pingFinalMs: pingMinValue, jitterMs: jitterValue,
            pingProtocol: pingMinValue == nil ? nil : "TCP", serverName: serverName,
            stage: "preparation", usefulElapsedSeconds: 0
        ))
        let usefulDuration = Double(durationSeconds)
        let dlLiveSampler = SpeedtestPhaseLiveSampler(showsWarmupRate: true)
        let dlOutcome = await measureHTTPTransfer(
            direction: .download,
            session: session,
            streams: dlStreams,
            duration: usefulDuration,
            measuresLoadedLatency: measuresLoadedLatency,
            onWarmup: Self.warmupReporter(phase: .download, sampler: dlLiveSampler, serverName: serverName, progress: progress),
            onProgress: { @Sendable bytes, elapsed in
                let needleMbps = dlLiveSampler.observeUseful(totalBytes: bytes, elapsedMs: elapsed * 1000.0)
                progress?(.measurement(phase: .download, serverName: serverName, elapsed: elapsed,
                                       duration: usefulDuration, bytes: bytes, liveMbps: needleMbps))
            }
        )
        let dlSamplesBox = dlOutcome.samples
        try Task.checkCancellation()
        guard dlOutcome.isMeasured else {
            if let hit = dlOutcome.rateLimit { throw SpeedtestEngineError.rateLimited(retryAfter: hit.retryAfter) }
            sqDebugLog("SQ_CLOUDFLARE DL insuffisant : \(dlOutcome.bytes) octets en \(String(format: "%.1f", dlOutcome.duration))s (edge \(colo ?? "?"))")
            throw SpeedtestEngineError.noServerReachable
        }
        let dlStats = dlSamplesBox.publicStats(
            windowMs: SpeedtestEngineConfig.publicPeakWindowMs,
            graceMs: 0,
            endMs: max(dlOutcome.duration, 0.001) * 1_000
        )
        // Série fine du test entier : fenêtres de chauffe, puis utiles (frontière portée par le nombre de fenêtres de grâce).
        let dlGraph = dlOutcome.graphSeries(windowMs: SpeedtestEngineConfig.graphWindowMs)
        let dlGraphSeries = dlGraph.warmup + dlGraph.useful
        let dlAverageMbps = dlOutcome.averageMbps
        let dlPeakMbps = dlSamplesBox.nperfPeakMbps(
            usefulDurationMs: max(dlOutcome.duration, 0.001) * 1_000,
            flooredAt: dlAverageMbps
        )

        // Contexte (géocodage/SSID/opérateur) en parallèle de l'upload.
        let contextTask = resultContextTask(pathStatus: pathStatus, location: location)
        defer { contextTask.cancel() }
        var ulAverageMbps: Double?
        var ulPeakMbps: Double?
        var ulStats = SpeedtestSamplesBox.PublicStats(p90: nil, p95: nil, peak: 0, windowCount: 0, seriesMbps: [])
        var ulGraphSeries: [Double] = []
        var ulGraceCount = 0
        var ulOutcome: HTTPTransferOutcome?
        var uploadFailure: SpeedtestUploadFailure?

        func assemble() -> EngineMeasurements {
            var measurements = EngineMeasurements(
                serverName: serverName,
                downloadServerId: "cloudflare_\(colo ?? "edge")",
                downloadServerCode: colo ?? "edge",
                downloadServerHost: CloudflareSpeedtestConfig.host,
                downloadServerPort: Int(CloudflareSpeedtestConfig.httpsPort),
                engine: "cloudflare",
                engineFallbackReason: fallbackReason,
                requestedServerId: requestedServerId,
                pingProtocol: "TCP",
                pingMs: pingValue,
                pingMedianMs: pingMedianValue,
                pingMinMs: pingMinValue,
                pingMaxMs: pingMaxValue,
                jitterMs: jitterValue,
                downloadAverageMbps: dlAverageMbps,
                downloadMaxMbps: dlPeakMbps,
                downloadP90Mbps: dlStats.p90,
                downloadP95Mbps: dlStats.p95,
                downloadSeriesMbps: dlGraphSeries.isEmpty ? dlStats.seriesMbps : dlGraphSeries,
                uploadAverageMbps: ulAverageMbps,
                uploadMaxMbps: ulPeakMbps,
                uploadP90Mbps: ulStats.p90,
                uploadP95Mbps: ulStats.p95,
                uploadSeriesMbps: ulGraphSeries.isEmpty
                    ? (ulStats.seriesMbps.isEmpty ? nil : ulStats.seriesMbps)
                    : ulGraphSeries,
                downloadGraceWindowCount: dlGraphSeries.isEmpty ? 0 : dlGraph.warmup.count,
                uploadGraceWindowCount: ulGraphSeries.isEmpty ? 0 : ulGraceCount,
                uploadMeasurementSource: "server-received",
                pingDlMs: dlOutcome.loadedPingMs,
                jitterDlMs: dlOutcome.loadedJitterMs,
                pingUlMs: ulOutcome?.loadedPingMs,
                jitterUlMs: ulOutcome?.loadedJitterMs,
                pingServerHost: CloudflareSpeedtestConfig.host,
                pingServerPort: Int(CloudflareSpeedtestConfig.httpsPort),
                uploadServerHost: ulAverageMbps == nil ? nil : CloudflareSpeedtestConfig.host,
                uploadServerPort: ulAverageMbps == nil ? nil : Int(CloudflareSpeedtestConfig.httpsPort)
            )
            measurements.pingLoss = cloudflarePings.loss
            measurements.streamCount = dlStreams
            measurements.uploadStreamCount = ulAverageMbps == nil ? nil : ulStreams
            measurements.uploadFailure = uploadFailure
            return measurements
        }

        // Sous 100 Ko reçus : un autre essai, puis la meilleure valeur réellement mesurée (SPD-1).
        if dlOutcome.isSlow {
            switch slowDownloadVerdict(rateMbps: dlAverageMbps, assemble: assemble) {
            case .retry:
                throw SpeedtestEngineError.slowDownload
            case .publishFirst(let first):
                return try await publishSlowFirst(first, startedAt: startedAt, pathStatus: pathStatus,
                                                  location: location, context: contextTask, progress: progress)
            case .proceed:
                break
            }
        }

        // 3. Upload — best effort, le DL seul reste un résultat valide.
        progress?(SpeedtestLiveProgress(
            phase: .upload, downloadAverageMbps: dlAverageMbps, serverName: serverName,
            stage: "preparation", usefulElapsedSeconds: 0
        ))
        let ulLiveSampler = SpeedtestPhaseLiveSampler(showsWarmupRate: false, smoothBatchedWrites: true, countsTraffic: false)
        let ul = await measureHTTPTransfer(
            direction: .upload,
            session: session,
            streams: ulStreams,
            duration: usefulDuration,
            measuresLoadedLatency: measuresLoadedLatency,
            onWarmup: Self.warmupReporter(phase: .upload, sampler: ulLiveSampler, serverName: serverName, progress: progress),
            onProgress: { @Sendable bytes, elapsed in
                let needleMbps = ulLiveSampler.observeUseful(totalBytes: bytes, elapsedMs: elapsed * 1000.0)
                progress?(.measurement(phase: .upload, serverName: serverName, elapsed: elapsed,
                                       duration: usefulDuration, bytes: bytes, liveMbps: needleMbps))
            }
        )
        ulOutcome = ul
        try Task.checkCancellation()
        if ul.isUsable {
            ulStats = ul.samples.publicStats(
                windowMs: SpeedtestEngineConfig.publicPeakWindowMs,
                graceMs: 0,
                endMs: max(ul.duration, 0.001) * 1_000
            )
            // Envoi figé : au moins 90 % des fenêtres sans octet confirmé. Absent, comme sur le serveur.
            if iperf3UploadStalled(p90Mbps: ulStats.p90) {
                ulStats = SpeedtestSamplesBox.PublicStats(p90: nil, p95: nil, peak: 0, windowCount: 0, seriesMbps: [])
                uploadFailure = .stalled
                ulOutcome = nil
                SpeedtestFailureProbe.current?.uploadFailed(code: "UPLOAD_UNVERIFIED", engine: "cloudflare")
            } else {
                let ulGraph = ul.graphSeries(windowMs: SpeedtestEngineConfig.graphWindowMs)
                ulGraphSeries = ulGraph.warmup + ulGraph.useful
                ulGraceCount = ulGraph.warmup.count
                ulAverageMbps = ul.averageMbps
                ulPeakMbps = ul.samples.nperfPeakMbps(
                    usefulDurationMs: max(ul.duration, 0.001) * 1_000,
                    flooredAt: ulAverageMbps ?? 0
                )
            }
        } else {
            uploadFailure = ul.bytes > 0 ? .tooLittleData : .interrupted
            ulOutcome = nil
            SpeedtestFailureProbe.current?.uploadFailed(code: "CONNECTION_UNSTABLE", engine: "cloudflare")
        }

        return try await finalizeRun(
            assemble(),
            startedAt: startedAt,
            pathStatus: pathStatus,
            location: location,
            context: contextTask,
            progress: progress
        )
    }

    /// Colo (code IATA) de l'edge joint — best effort, nil si trace KO.
    private func fetchCloudflareColo(session: URLSession) async -> String? {
        var request = URLRequest(url: CloudflareSpeedtestConfig.traceURL)
        request.timeoutInterval = 5
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return cloudflareParseColo(fromTrace: text)
    }

    /// Ping Cloudflare : **connexion TCP pure** sur l'edge (:443), exactement
    /// l'instrument du chemin iPerf3 → chiffres comparables entre serveurs.
    ///
    /// Un aller-retour HTTPS `__down?bytes=0` mesurerait aussi l'exécution du
    /// Worker et la surcouche URLSession : 44–222 ms observés là où le RTT
    /// réseau réel est de 17 ms (RTT confirmé par le header `server-timing:
    /// cfL4` de l'edge et par ICMP). Le handshake TCP, lui, colle au RTT.
    private func measureCloudflarePings(
        serverName: String,
        progress: SpeedtestProgressHandler?
    ) async -> PingAttemptResult {
        // Adresse résolue avant le premier échantillon : la sonde mesure la connexion, pas le DNS.
        await measureTcpPings(
            host: await Self.probeAddress(for: CloudflareSpeedtestConfig.host),
            port: CloudflareSpeedtestConfig.httpsPort,
            serverName: serverName,
            progress: progress,
            minimumValidSamples: IdleLatencySummary.minimumValidSamples
        )
    }


    /// Rappel de chauffe des moteurs HTTPS : l'aiguille suit la réception, l'envoi reste muet (comme iPerf3).
    private static func warmupReporter(
        phase: SpeedtestPhase, sampler: SpeedtestPhaseLiveSampler, serverName: String,
        progress: SpeedtestProgressHandler?
    ) -> @Sendable (Int, Double) -> Void {
        { rawBytes, wallSeconds in
            guard rawBytes > 0, !Task.isCancelled else { return }
            let needleMbps = sampler.observeWarmup(totalBytes: rawBytes, elapsedMs: wallSeconds * 1000.0)
            progress?(SpeedtestLiveProgress(
                phase: phase, currentMbps: needleMbps, fraction: 0,
                downloadLiveMbps: phase == .download ? needleMbps : nil,
                uploadLiveMbps: phase == .upload ? needleMbps : nil,
                serverName: serverName, stage: "warmup", usefulElapsedSeconds: 0
            ))
        }
    }

    /// Adresse numérique d'un hôte, résolue AVANT tout chronomètre : la sonde TCP mesure une
    /// connexion, pas un DNS (SPD-6). Sans résolution, le nom est gardé : la sonde échouera ou
    /// mesurera comme avant, jamais plus bas que la réalité.
    static func probeAddress(for host: String, timeout: TimeInterval = 2) async -> String {
        let resolved = try? await ICMPPinger.resolve(host: host, deadline: speedtestMonotonicSeconds() + timeout)
        return resolved?.addressText ?? host
    }

    /// Même échéance, validation HTTP et calcul des intervalles pour les deux moteurs.
    ///
    /// Les `warmup` premières secondes (montée en débit) ne comptent ni dans la moyenne, ni dans le pic,
    /// ni dans les centiles, et les sondes de latence sous charge démarrent après (SPD-5, comme Android
    /// et comme la chauffe iPerf3). La durée utile reste `duration` : le transfert dure `warmup + duration`.
    /// Un envoi ne compte que les octets des POST que le serveur a confirmés (SPD-2).
    private func measureHTTPTransfer(
        server: LibreSpeedServer? = nil,
        direction: HTTPTransferDirection,
        session: URLSession,
        streams: Int,
        duration: Double,
        warmup: Double = SpeedtestEngineConfig.httpWarmupSeconds,
        measuresLoadedLatency: Bool = true,
        onWarmup: @escaping @Sendable (_ rawBytes: Int, _ wallSeconds: Double) -> Void = { _, _ in },
        onProgress: @escaping @Sendable (_ bytes: Int, _ elapsedSeconds: Double) -> Void
    ) async -> HTTPTransferOutcome {
        let recorder = SpeedtestTraceScope.current
        let host = server?.hostname ?? CloudflareSpeedtestConfig.host
        let probeHost = measuresLoadedLatency ? await Self.probeAddress(for: host) : host
        let counter = SafeCounter(onDelta: { bytes in
            // Les POST refusés et les requêtes de validation consomment aussi
            // le forfait Drive Test, même si le bilan utile les écarte.
            if direction == .upload { SpeedtestDataMeter.shared.add(bytes) }
            recorder?.recordTraffic(phase: direction == .download ? "download" : "upload", bytes: bytes)
        })
        let start = counter.timedSnapshot().timestamp
        let traceSamples = SpeedtestSamplesBox()
        let graphSamples = SpeedtestSamplesBox()
        let traceState = ProgressState()
        let warmupState = ProgressState()
        let attemptId = UUID().uuidString
        // Marge : la fenêtre utile part au premier tick après la chauffe, pas à la milliseconde exacte.
        let deadline = start + warmup + duration + 0.1
        // Un envoi en cours à l'échéance a encore le temps d'être confirmé ; la réception s'arrête net.
        let grace = direction == .upload ? SpeedtestEngineConfig.uploadGraceSeconds : 0
        let hardDeadline = deadline + grace
        let downURL = server?.downloadURL(ckSizeMiB: LibreSpeedConfig.downloadCkSizeMiB)
            ?? CloudflareSpeedtestConfig.downURL(bytes: CloudflareSpeedtestConfig.downloadBytesPerRequest)
        let upURL = server?.uploadURL ?? CloudflareSpeedtestConfig.upURL
        let bodySize = server == nil ? CloudflareSpeedtestConfig.uploadBytesPerRequest : LibreSpeedConfig.uploadBytesPerRequest
        let uploadBody = direction == .upload ? Data(count: bodySize) : Data()
        let upload = direction == .upload ? SpeedtestHTTPUpload() : nil
        let loadedWindow = SpeedtestLoadedWindow()
        defer { loadedWindow.cancel() }
        let probe = tcpProbe

        let ticker = Task {
            let warmupEnd = start + warmup
            var baseline: SafeCounter.TimedSnapshot?
            var end = hardDeadline
            while !Task.isCancelled {
                if let delay = iperf3NextTickDelay(now: speedtestMonotonicSeconds(), deadline: baseline == nil ? warmupEnd : end) {
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
                guard !Task.isCancelled else { break }
                guard let origin = baseline else {
                    // Chauffe : l'aiguille et le graphe la suivent, la mesure l'ignore.
                    let reached = speedtestMonotonicSeconds() >= warmupEnd
                    let snapshot = reached ? counter.markMeasurementStart() : counter.timedSnapshot()
                    let wall = snapshot.timestamp - start
                    if upload == nil, let interval = warmupState.interval(bytes: snapshot.bytes, time: wall * 1000) {
                        graphSamples.append(start: interval.start, end: interval.end, bytes: interval.bytes)
                    }
                    if reached {
                        upload?.beginMeasurement(atMs: wall * 1000)
                        baseline = snapshot
                        end = snapshot.timestamp + duration + grace
                    }
                    onWarmup(snapshot.bytes, wall)
                    // Signale la frontière sans ajouter d'intervalle ni d'octet.
                    if reached { onProgress(0, 0) }
                    continue
                }
                let finished = speedtestMonotonicSeconds() >= end
                let current = finished ? counter.close() : counter.timedSnapshot()
                let elapsed = current.timestamp - origin.timestamp
                if upload == nil, let interval = traceState.interval(bytes: current.bytes - origin.bytes, time: elapsed * 1000) {
                    traceSamples.append(start: interval.start, end: interval.end, bytes: interval.bytes)
                    let offset = (origin.timestamp - start) * 1000
                    graphSamples.append(start: offset + interval.start, end: offset + interval.end, bytes: interval.bytes)
                }
                let bytes = upload?.liveBytes() ?? (current.bytes - origin.bytes)
                if finished { break }
                guard bytes > 0 else { continue }
                if measuresLoadedLatency {
                    let probesEnd = end - grace
                    loadedWindow.startIfNeeded(bytes: bytes) {
                        await SpeedtestService.collectIPerfLoadedPings(
                            host: probeHost, port: 443, deadline: probesEnd, tcpProbe: probe
                        )
                    }
                }
                onProgress(bytes, elapsed)
            }
        }
        defer { ticker.cancel() }

        // Une rafale d'échecs (endpoint refusé, réseau coupé) doit laisser une
        // trace : sans ça, un transfert vide se lit comme « serveurs occupés »
        // sans aucun indice de la vraie cause.
        let didLogFailure = AtomicBool(false)
        let rateLimitBox = SpeedtestRateLimitBox()

        await withTaskGroup(of: Void.self) { group in
            for stream in 0..<max(1, streams) {
                group.addTask { [counter, uploadBody, didLogFailure, rateLimitBox] in
                    var validated = false
                    var rate: Double?
                    while speedtestMonotonicSeconds() < deadline, !Task.isCancelled {
                        do {
                            switch direction {
                            case .download:
                                var request = URLRequest(url: downURL)
                                request.timeoutInterval = warmup + duration + 10
                                let delegate = SpeedtestDownloadDelegate(deadline: deadline, onBytes: { counter.add($0) })
                                let task = session.dataTask(with: request)
                                task.delegate = delegate
                                try await delegate.run(task: task)
                            case .upload:
                                var request = URLRequest(url: upURL)
                                request.httpMethod = "POST"
                                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                                request.timeoutInterval = warmup + duration + 10
                                guard let upload else { return }
                                // Premier POST court pour obtenir un 2xx même sur une liaison lente, puis des
                                // corps qui durent ~1,5 s au débit mesuré du flux : des POST se terminent aussi
                                // sur une liaison lente, et le dernier tient avant l'échéance.
                                guard let size = speedtestUploadBodySize(
                                    rateBytesPerSecond: rate, remainingSeconds: deadline - speedtestMonotonicSeconds(),
                                    ceiling: bodySize
                                ) else { return }
                                let delegate = SpeedtestUploadDelegate(deadline: hardDeadline) { bytes in
                                    counter.add(bytes)
                                    upload.sent(bytes, stream: stream)
                                }
                                let task = session.uploadTask(with: request, from: uploadBody.prefix(size))
                                task.delegate = delegate
                                let posted = speedtestMonotonicSeconds()
                                let result = try await delegate.run(task: task)
                                let confirmed = speedtestMonotonicSeconds()
                                guard upload.complete(stream: stream, status: result.httpStatusCode, isProbe: !validated,
                                                      bytes: size, startMs: (posted - start) * 1000,
                                                      endMs: (confirmed - start) * 1000) else { return }
                                rate = speedtestUploadRate(previous: rate, bytes: size, seconds: confirmed - posted)
                                validated = true
                            }
                        } catch {
                            if let limited = error as? SpeedtestRateLimitedError { rateLimitBox.record(retryAfter: limited.retryAfter) }
                            upload?.complete(stream: stream, status: nil)
                            validated = false
                            rate = nil
                            if Task.isCancelled || speedtestMonotonicSeconds() >= deadline { break }
                            if !didLogFailure.value {
                                didLogFailure.value = true
                                sqDebugLog("SQ_HTTPS \(direction == .download ? "DL" : "UL") requête échouée : \(error.localizedDescription)")
                            }
                            // Requête ratée : court répit puis nouvel essai
                            // dans la fenêtre restante.
                            try? await Task.sleep(nanoseconds: 250_000_000)
                        }
                    }
                }
            }
        }
        ticker.cancel()
        await ticker.value
        let final = counter.close()
        let loadedPings = await loadedWindow.finish()
        guard let baseline = counter.measurementStart else {
            // La chauffe n'a pas fini (arrêt, réseau coupé) : rien d'utile à compter.
            return HTTPTransferOutcome(rateLimit: rateLimitBox.hit, bytes: 0, duration: max(0.001, final.timestamp - start),
                                       samples: SpeedtestSamplesBox(), loadedPings: loadedPings)
        }
        let baselineMs = (baseline.timestamp - start) * 1000
        let elapsed = max(0.001, final.timestamp - baseline.timestamp)
        let samples: SpeedtestSamplesBox
        if let upload {
            let closeMs = (final.timestamp - start) * 1000
            // La fenêtre va jusqu'à la dernière confirmation : octets et durée décrivent le même envoi.
            let endMs = upload.measurementEnd(closeMs: closeMs, forgiveMs: SpeedtestEngineConfig.uploadForgivenMs)
            samples = upload.usefulSamples(endMs: endMs)
            graphSamples.reset()
            for sample in upload.samples(endMs: endMs).snapshotIntervals() {
                graphSamples.append(start: Double(sample.startMs), end: Double(sample.endMs), bytes: Int(sample.bytes))
            }
        } else {
            if let interval = traceState.interval(bytes: final.bytes - baseline.bytes, time: elapsed * 1000) {
                traceSamples.append(start: interval.start, end: interval.end, bytes: interval.bytes)
                graphSamples.append(start: baselineMs + interval.start, end: baselineMs + interval.end, bytes: interval.bytes)
            }
            samples = traceSamples
        }
        let intervals = samples.snapshotIntervals()
        // Octets et durée viennent des mêmes intervalles que la trace : le serveur recalcule la
        // moyenne à partir d'eux et refuse (422) un écart.
        let bytes = intervals.reduce(0) { $0 + Int($1.bytes) }
        let usefulSeconds = intervals.last.map { Double($0.endMs) / 1000 } ?? elapsed
        recorder?.retain(phase: direction == .download ? "download" : "upload", id: attemptId,
            start: start, baseline: baseline.timestamp, end: baseline.timestamp + usefulSeconds,
            measuredBytes: bytes, totalBytes: max(counter.trafficValue, bytes),
            source: direction == .download ? "client-received" : "server-received",
            sampleSource: direction == .download ? "client-received" : "server-received",
            samples: intervals)
        if bytes > 0, !Task.isCancelled { onProgress(bytes, usefulSeconds) }
        return HTTPTransferOutcome(rateLimit: rateLimitBox.hit, bytes: bytes, duration: usefulSeconds, samples: samples, loadedPings: loadedPings,
                                   graph: graphSamples, warmupMs: baselineMs)
    }

    // MARK: - Moteur LibreSpeed (HTTPS, POP le plus proche)

    /// Test complet via un backend LibreSpeed HTTPS (`garbage.php`/`empty.php`)
    /// sur le POP le plus proche : ping (handshake TCP :443), download, upload,
    /// pings chargés sur le même hôte. Même mécanique URLSession que Cloudflare.
    private func runLibreSpeedTest(
        pathStatus: NetworkPathStatus,
        location: Coordinates?,
        durationSeconds: Int,
        streams: SpeedtestHTTPStreams,
        startedAt: Date,
        preferredHost: String? = nil,
        progress: SpeedtestProgressHandler?
    ) async throws -> SpeedtestRunResult {
        SpeedtestFailureProbe.current?.use(engine: "librespeed")
        // Serveur choisi manuellement (par hostname) sinon le plus proche.
        let server = (preferredHost.flatMap { host in libreSpeedServers.first { $0.hostname == host } })
            ?? nearestLibreSpeedServer(to: location)
        let serverName = server.name
        let dlStreams = streams.download
        let ulStreams = streams.upload
        let session = makeMeasurementSession(
            maxConnectionsPerHost: streams.connectionLimit,
            requestTimeout: Double(durationSeconds) + 15
        )
        defer { session.finishTasksAndInvalidate() }

        // 0. Pré-vol HTTPS (~6 s max) : le handshake TCP du ping ne teste PAS le
        // TLS ; or certains serveurs LibreSpeed passent `curl` mais échouent le TLS
        // de l'ATS iOS (« TLS error »), ou ont un backend mort. On le détecte vite
        // ici — un `garbage.php?ckSize=1` réel doit renvoyer des octets — pour
        // basculer promptement sur le repli Cloudflare (plutôt que 14 s à vide).
        do {
            var preflight = URLRequest(url: server.downloadURL(ckSizeMiB: 1))
            preflight.timeoutInterval = 6
            let (data, response) = try await session.data(for: preflight)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode), !data.isEmpty else {
                throw SpeedtestEngineError.noServerReachable
            }
        } catch {
            try Task.checkCancellation()
            sqDebugLog("SQ_LIBRESPEED pré-vol échoué (\(server.hostname)) : \(error.localizedDescription)")
            throw SpeedtestEngineError.noServerReachable
        }

        progress?(SpeedtestLiveProgress(
            phase: .ping, fraction: 0,
            pingSampleTarget: SpeedtestIdlePingWindow.target,
            serverName: serverName
        ))

        // 1. Ping = handshake TCP pur sur :443 (comparable au ping iPerf3/Cloudflare).
        let librePingHost = await Self.probeAddress(for: server.hostname)
        let pingResult = await measureTcpPings(
            host: librePingHost, port: LibreSpeedConfig.httpsPort,
            serverName: serverName, progress: progress,
            minimumValidSamples: IdleLatencySummary.minimumValidSamples
        )
        try Task.checkCancellation()
        guard !pingResult.values.isEmpty else { throw SpeedtestEngineError.pingFailed }
        let pingValues = pingResult.values
        let idleLatency = IdleLatencySummary(pingValues)
        let pingMinValue = idleLatency.minMs
        let pingValue = idleLatency.averageMs
        let pingMedianValue = idleLatency.medianMs
        let jitterValue = idleLatency.jitterMs

        // 2. Download.
        progress?(SpeedtestLiveProgress(
            phase: .download, pingFinalMs: pingMinValue, jitterMs: jitterValue,
            pingProtocol: pingMinValue == nil ? nil : "TCP", serverName: serverName,
            stage: "preparation", usefulElapsedSeconds: 0
        ))
        let usefulDuration = Double(durationSeconds)
        let dlLiveSampler = SpeedtestPhaseLiveSampler(showsWarmupRate: true)
        let dlOutcome = await measureHTTPTransfer(
            server: server, direction: .download, session: session,
            streams: dlStreams, duration: usefulDuration,
            onWarmup: Self.warmupReporter(phase: .download, sampler: dlLiveSampler, serverName: serverName, progress: progress),
            onProgress: { @Sendable bytes, elapsed in
                let needleMbps = dlLiveSampler.observeUseful(totalBytes: bytes, elapsedMs: elapsed * 1000.0)
                progress?(.measurement(phase: .download, serverName: serverName, elapsed: elapsed,
                                       duration: usefulDuration, bytes: bytes, liveMbps: needleMbps))
            }
        )
        let dlSamplesBox = dlOutcome.samples
        try Task.checkCancellation()
        guard dlOutcome.isMeasured else {
            sqDebugLog("SQ_LIBRESPEED DL insuffisant : \(dlOutcome.bytes) octets en \(String(format: "%.1f", dlOutcome.duration))s (\(server.hostname))")
            throw SpeedtestEngineError.noServerReachable
        }
        let dlStats = dlSamplesBox.publicStats(
            windowMs: SpeedtestEngineConfig.publicPeakWindowMs, graceMs: 0,
            endMs: max(dlOutcome.duration, 0.001) * 1_000
        )
        let dlGraph = dlOutcome.graphSeries(windowMs: SpeedtestEngineConfig.graphWindowMs)
        let dlGraphSeries = dlGraph.warmup + dlGraph.useful
        let dlAverageMbps = dlOutcome.averageMbps
        let dlPeakMbps = dlSamplesBox.nperfPeakMbps(
            usefulDurationMs: max(dlOutcome.duration, 0.001) * 1_000,
            flooredAt: dlAverageMbps
        )

        let contextTask = resultContextTask(pathStatus: pathStatus, location: location)
        defer { contextTask.cancel() }
        var ulAverageMbps: Double?
        var ulPeakMbps: Double?
        var ulStats = SpeedtestSamplesBox.PublicStats(p90: nil, p95: nil, peak: 0, windowCount: 0, seriesMbps: [])
        var ulGraphSeries: [Double] = []
        var ulGraceCount = 0
        var ulOutcome: HTTPTransferOutcome?
        var uploadFailure: SpeedtestUploadFailure?

        func assemble() -> EngineMeasurements {
            var measurements = EngineMeasurements(
                serverName: serverName,
                downloadServerId: "librespeed_\(server.countryCode.lowercased())",
                downloadServerCode: server.hostname,
                downloadServerHost: server.hostname,
                downloadServerPort: Int(LibreSpeedConfig.httpsPort),
                engine: "librespeed",
                engineFallbackReason: nil,
                requestedServerId: nil,
                pingProtocol: "TCP",
                pingMs: pingValue,
                pingMedianMs: pingMedianValue,
                pingMinMs: pingMinValue,
                pingMaxMs: idleLatency.maxMs,
                jitterMs: jitterValue,
                downloadAverageMbps: dlAverageMbps,
                downloadMaxMbps: dlPeakMbps,
                downloadP90Mbps: dlStats.p90,
                downloadP95Mbps: dlStats.p95,
                downloadSeriesMbps: dlGraphSeries.isEmpty ? dlStats.seriesMbps : dlGraphSeries,
                uploadAverageMbps: ulAverageMbps,
                uploadMaxMbps: ulPeakMbps,
                uploadP90Mbps: ulStats.p90,
                uploadP95Mbps: ulStats.p95,
                uploadSeriesMbps: ulGraphSeries.isEmpty
                    ? (ulStats.seriesMbps.isEmpty ? nil : ulStats.seriesMbps)
                    : ulGraphSeries,
                downloadGraceWindowCount: dlGraphSeries.isEmpty ? 0 : dlGraph.warmup.count,
                uploadGraceWindowCount: ulGraphSeries.isEmpty ? 0 : ulGraceCount,
                uploadMeasurementSource: "server-received",
                pingDlMs: dlOutcome.loadedPingMs,
                jitterDlMs: dlOutcome.loadedJitterMs,
                pingUlMs: ulOutcome?.loadedPingMs,
                jitterUlMs: ulOutcome?.loadedJitterMs,
                pingServerHost: server.hostname,
                pingServerPort: Int(LibreSpeedConfig.httpsPort),
                uploadServerHost: ulAverageMbps == nil ? nil : server.hostname,
                uploadServerPort: ulAverageMbps == nil ? nil : Int(LibreSpeedConfig.httpsPort)
            )
            measurements.pingLoss = pingResult.loss
            measurements.streamCount = dlStreams
            measurements.uploadStreamCount = ulAverageMbps == nil ? nil : ulStreams
            measurements.uploadFailure = uploadFailure
            return measurements
        }

        // Sous 100 Ko reçus : un autre essai, puis la meilleure valeur réellement mesurée (SPD-1).
        if dlOutcome.isSlow {
            switch slowDownloadVerdict(rateMbps: dlAverageMbps, assemble: assemble) {
            case .retry:
                throw SpeedtestEngineError.slowDownload
            case .publishFirst(let first):
                return try await publishSlowFirst(first, startedAt: startedAt, pathStatus: pathStatus,
                                                  location: location, context: contextTask, progress: progress)
            case .proceed:
                break
            }
        }

        // 3. Upload — best effort.
        progress?(SpeedtestLiveProgress(
            phase: .upload, downloadAverageMbps: dlAverageMbps, serverName: serverName,
            stage: "preparation", usefulElapsedSeconds: 0
        ))
        let ulLiveSampler = SpeedtestPhaseLiveSampler(showsWarmupRate: false, smoothBatchedWrites: true, countsTraffic: false)
        let ul = await measureHTTPTransfer(
            server: server, direction: .upload, session: session,
            streams: ulStreams, duration: usefulDuration,
            onWarmup: Self.warmupReporter(phase: .upload, sampler: ulLiveSampler, serverName: serverName, progress: progress),
            onProgress: { @Sendable bytes, elapsed in
                let needleMbps = ulLiveSampler.observeUseful(totalBytes: bytes, elapsedMs: elapsed * 1000.0)
                progress?(.measurement(phase: .upload, serverName: serverName, elapsed: elapsed,
                                       duration: usefulDuration, bytes: bytes, liveMbps: needleMbps))
            }
        )
        ulOutcome = ul
        try Task.checkCancellation()
        if ul.isUsable {
            ulStats = ul.samples.publicStats(
                windowMs: SpeedtestEngineConfig.publicPeakWindowMs, graceMs: 0,
                endMs: max(ul.duration, 0.001) * 1_000
            )
            if iperf3UploadStalled(p90Mbps: ulStats.p90) {
                ulStats = SpeedtestSamplesBox.PublicStats(p90: nil, p95: nil, peak: 0, windowCount: 0, seriesMbps: [])
                uploadFailure = .stalled
                ulOutcome = nil
                SpeedtestFailureProbe.current?.uploadFailed(code: "UPLOAD_UNVERIFIED", engine: "librespeed")
            } else {
                let ulGraph = ul.graphSeries(windowMs: SpeedtestEngineConfig.graphWindowMs)
                ulGraphSeries = ulGraph.warmup + ulGraph.useful
                ulGraceCount = ulGraph.warmup.count
                ulAverageMbps = ul.averageMbps
                ulPeakMbps = ul.samples.nperfPeakMbps(
                    usefulDurationMs: max(ul.duration, 0.001) * 1_000,
                    flooredAt: ulAverageMbps ?? 0
                )
            }
        } else {
            uploadFailure = ul.bytes > 0 ? .tooLittleData : .interrupted
            ulOutcome = nil
            SpeedtestFailureProbe.current?.uploadFailed(code: "CONNECTION_UNSTABLE", engine: "librespeed")
        }

        return try await finalizeRun(
            assemble(), startedAt: startedAt, pathStatus: pathStatus,
            location: location, context: contextTask, progress: progress
        )
    }

    /// Chaque essai est une vraie connexion de contrôle. Aucun pré-scan TCP,
    /// ni fermeture/réouverture entre le choix du port et la mesure.
    private func runIPerf3WithPortFallback(
        serverId: String,
        hostname: String,
        preferredPort: UInt16,
        portMin: UInt16,
        portMax: UInt16,
        streams: Int,
        durationSeconds: Int,
        omitSeconds: Int,
        isDownload: Bool,
        knownOpenPorts: [UInt16] = [],
        budget: inout IPerfSetupBudget,
        pinnedHost: @Sendable () -> String? = { nil },
        onReady: (@Sendable (String) async throws -> IPerfStreamPacing?)? = nil,
        onMeasurementEnd: (@Sendable () -> Void)? = nil,
        onStreamConnect: (@Sendable (_ connectMs: Double, _ sentAt: TimeInterval) -> Void)? = nil,
        onProgress: (@Sendable (_ bytesTransferred: Int, _ elapsedSeconds: Double) -> Void)?,
        onWarmup: (@Sendable (_ rawTotalBytes: Int, _ wallSeconds: Double) -> Void)? = nil,
        onPortAttempt: (@Sendable (_ port: UInt16, _ attempt: Int) -> Void)? = nil,
        acceptsSlow: Bool = false
    ) async throws -> (IPerf3Result, UInt16) {
        SpeedtestFailureProbe.current?.use(engine: "iperf3")
        let ports = iperfSessionPorts(preferred: preferredPort, known: knownOpenPorts, min: portMin, max: portMax)
        let attemptLog = IPerfAttemptScope.current
        var lastError: Error?
        for (index, port) in ports.prefix(isDownload ? 3 : 2).enumerated() {
            let timeout = try budget.beginAttempt()
            onPortAttempt?(port, index)
            try Task.checkCancellation()
            let progress = IPerfAttemptProgress()
            let start = speedtestMonotonicSeconds()
            let readyAt = OSAllocatedUnfairLock(initialState: TimeInterval?.none)
            func note(_ error: Error?) {
                let state = progress.snapshot
                let (stage, outcome, code) = IPerfAttempt.classify(
                    error, reached: state.reached, sawBytes: state.sawBytes, isDownload: isDownload)
                let ms = Int(((speedtestMonotonicSeconds() - start) * 1_000).rounded())
                attemptLog?.append(IPerfAttempt(serverId: serverId, port: Int(port), stage: stage, outcome: outcome,
                                               code: code, durationMs: min(max(0, ms), 120_000)))
            }
            defer {
                let end = readyAt.withLock { $0 } ?? speedtestMonotonicSeconds()
                budget.charge(end - start)
            }
            let runner = IPerf3Runner(
                hostname: pinnedHost() ?? hostname, port: port, streams: streams,
                durationSeconds: durationSeconds, omitSeconds: omitSeconds, isDownload: isDownload,
                controlTimeout: timeout,
                onReady: { address in
                    readyAt.withLock { $0 = speedtestMonotonicSeconds() }
                    return try await onReady?(address)
                },
                onStreamConnect: onStreamConnect, onProgress: onProgress, onWarmup: onWarmup,
                onMeasurementEnd: onMeasurementEnd, attemptProgress: progress
            )
            do {
                let result = try await runner.run()
                try Task.checkCancellation()
                // Sous 100 Ko, la réception ne passe que si l'appelant sait la juger (SPD-1) : octets > 0
                // sur au moins 1 s utile.
                let floor = acceptsSlow ? 0 : SpeedtestSlowFloor.bytes
                guard result.measuredBytes > floor, result.measuredDuration >= 1 else { throw IPerf3Error.incomplete }
                note(nil)
                return (result, port)
            } catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                note(error)
                let state = progress.snapshot
                // Après le démarrage, rejouer une mesure entière sur chaque
                // port multiplierait la charge. L'appelant décide du repli.
                guard state.reached != .running else { throw error }
                if case .dns? = error as? NWError { throw error }
                if state.reached == .none, case .timeout? = error as? IPerf3Error { throw error }
                guard isRetryableIPerfTransportError(error) || state.reached == .connected else { throw error }
                lastError = error
            }
        }
        throw lastError ?? SpeedtestEngineError.noServerReachable
    }

    private struct CellularOperatorContext: Sendable {
        let mobileOperator: String?
        let mcc: Int?
        let mnc: Int?
        let simPlmn: String?
        let marketCode: String?
        let operatorKey: String?
        /// AIRMOB-1 : marque d'un MVNO multi-réseaux reconnu à l'IP, sans réseau.
        /// Affichage seul, jamais dans `mobileOperator` ni `operatorKey`.
        var brandWithoutNetwork: String? = nil

        static let empty = CellularOperatorContext(
            mobileOperator: nil,
            mcc: nil,
            mnc: nil,
            simPlmn: nil,
            marketCode: nil,
            operatorKey: nil
        )
    }

    /// Fournisseur de la box, à l'adresse IP comme l'opérateur d'un test cellulaire. L'image de partage
    /// l'attendait en Wi-Fi, mais rien ne le cherchait : elle n'écrivait que « Wi-Fi ».
    func accessProviderName(for pathStatus: NetworkPathStatus) async -> String? {
        guard pathStatus.connection == .wifi || pathStatus.connection == .wired else { return nil }
        let viaVpn = vpnIsActive()
        // Trois secondes au plus, comme le lieu : ce nom ne retarde pas l'affichage du résultat.
        let detected = await withTaskGroup(of: DetectedOperator?.self) { [networkOperator] group in
            group.addTask { await networkOperator.resolve(viaVpn: viaVpn) }
            group.addTask {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
        // Sous VPN, l'adresse vue est celle du tunnel : aucun nom.
        guard let detected, detected.viaVpn != true else { return nil }
        return detected.shortLabel ?? detected.label
    }

    /// Construit le contexte opérateur d'un test cellulaire.
    ///
    /// CoreTelephony (`CTCarrier`) ne renvoie plus MCC/MNC/nom depuis iOS 16.4+
    /// (placeholders `--` / 65535, filtrés en amont → nil). On reconstruit donc le
    /// contexte comme la carte : opérateur via IP/ASN (`/api/speedtest/operator`,
    /// hors VPN) et marché via la localisation. Le PLMN CoreTelephony reste une
    /// information SIM séparée. Sous VPN la résolution IP renvoie un opérateur
    /// nul : on n'enregistre JAMAIS l'opérateur du tunnel.
    private func resolveCellularOperatorContext(
        pathStatus: NetworkPathStatus,
        location: Coordinates?
    ) async -> CellularOperatorContext {
        guard pathStatus.connection == .cellular else { return .empty }
        let ctMcc = pathStatus.operatorMcc
        let ctMnc = pathStatus.operatorMnc
        let registry = await markets.registry()

        // Le marché de mesure vient de la position, jamais du PLMN SIM : en
        // roaming, la SIM décrit le pays d'origine et non le réseau visité.
        var market: MarketRegistryEntry?
        if let location {
            market = await markets.marketForLocation(latitude: location.latitude, longitude: location.longitude)
            if let code = market?.code { lastKnownMarket.withLock { $0 = (code, Date()) } }
        }

        // Opérateur fiable sur iOS moderne : résolution IP/ASN côté backend.
        // `viaVpn` → le backend renvoie un opérateur nul sous tunnel (l'IP
        // refléterait le VPN), donc aucun faux opérateur n'est enregistré.
        let detected = await networkOperator.resolve(viaVpn: VPNDetector.isActive())
        let trusted = (detected?.viaVpn == true) ? nil : detected

        var operatorEntry: MarketRegistryOperator?
        if let key = trusted?.operatorKey {
            operatorEntry = market?.operatorEntry(forKey: key)
            // MCC muet (16.4+) : retrouve le marché via l'opérateur IP.
            if market == nil {
                market = registry.markets.first { $0.operatorEntry(forKey: key) != nil }
                operatorEntry = market?.operatorEntry(forKey: key)
            }
        }
        if let key = trusted?.operatorKey ?? operatorEntry?.key {
            lastResolvedOperatorKey.withLock { $0 = (key, Date()) }
        }
        return CellularOperatorContext(
            // Le réseau utilisé vient de la résolution IP ; le nom CoreTelephony
            // reste séparé dans `carrierName` comme information SIM.
            mobileOperator: trusted?.shortLabel ?? trusted?.label
                ?? operatorEntry?.shortLabel ?? operatorEntry?.label,
            // Ces deux entiers restent dans le résultat local historique, mais
            // `SpeedtestSubmission` ne les envoie plus comme preuve servante.
            mcc: ctMcc,
            mnc: ctMnc,
            simPlmn: pathStatus.simPlmn,
            marketCode: market?.marketCode,
            operatorKey: trusted?.operatorKey ?? operatorEntry?.key,
            brandWithoutNetwork: operatorEntry == nil ? trusted?.brandWithoutNetwork : nil
        )
    }

    /// Contexte d'un test d'expérience, résolu comme celui d'un speedtest : opérateur
    /// par IP/ASN (nul sous VPN), marché par la position, ville par le géocodeur.
    struct ExperienceContext: Sendable {
        let operatorKey: String?
        let marketCode: String?
        let city: String?
        let ssid: String?
    }

    func experienceContext(pathStatus: NetworkPathStatus, location: Coordinates?) async -> ExperienceContext {
        async let place = reverseGeocodedPlace(for: location)
        async let ssid = currentWiFiSSID(for: pathStatus)
        async let operatorContext = resolveCellularOperatorContext(pathStatus: pathStatus, location: location)
        let context = await operatorContext
        var marketCode = context.marketCode
        if marketCode == nil, let location {
            marketCode = await markets.marketForLocation(latitude: location.latitude, longitude: location.longitude)?.marketCode
        }
        return await ExperienceContext(operatorKey: context.operatorKey, marketCode: marketCode, city: place.city, ssid: ssid)
    }

    // MARK: Persistence

    func save(_ result: SpeedtestRunResult) async throws {
        try await save(result, streams: 4, publishToMap: true)
    }

    func save(_ result: SpeedtestRunResult, streams: Int) async throws {
        try await save(result, streams: streams, publishToMap: true)
    }

    func save(_ result: SpeedtestRunResult, streams: Int, publishToMap: Bool) async throws {
        try await save(
            result,
            streams: streams,
            publishToMap: publishToMap,
            shareExactLocation: true,
            driveSessionId: nil
        )
    }

    // Surcharge « drive test » : `driveSessionId` (id local de la session en cours)
    // rattache le speedtest à sa session côté serveur. Paramètre REQUIS (pas de valeur
    // par défaut) pour ne pas entrer en ambiguïté avec la surcharge sans session
    // ci-dessus, et pour laisser les 4 méthodes du protocole SpeedtestServicing intactes.
    func save(
        _ result: SpeedtestRunResult,
        streams: Int,
        publishToMap: Bool,
        driveSessionId: String?
    ) async throws {
        try await save(
            result,
            streams: streams,
            publishToMap: publishToMap,
            shareExactLocation: true,
            driveSessionId: driveSessionId
        )
    }

    func save(
        _ result: SpeedtestRunResult,
        streams: Int,
        publishToMap: Bool,
        shareExactLocation: Bool
    ) async throws {
        try await save(
            result,
            streams: streams,
            publishToMap: publishToMap,
            shareExactLocation: shareExactLocation,
            driveSessionId: nil
        )
    }

    func save(
        _ result: SpeedtestRunResult,
        streams: Int,
        publishToMap: Bool,
        shareExactLocation: Bool,
        driveSessionId: String?
    ) async throws {
        try await saveCoordinator.submit(id: result.id.uuidString) { [self] in
            try await queueAndSave(result, streams: streams, publishToMap: publishToMap,
                                   shareExactLocation: shareExactLocation, driveSessionId: driveSessionId)
        }
    }

    private let saveCoordinator = SpeedtestSubmissionCoordinator()
    private func queueAndSave(_ result: SpeedtestRunResult, streams: Int, publishToMap: Bool,
                              shareExactLocation: Bool, driveSessionId: String?) async throws {
        guard result.ownerScopeId == nil || result.ownerScopeId == LocalAccountScope.currentOwnerScopeId else { throw CancellationError() }
        let primary: [PendingSpeedtestSave]
        let primaryReadable: Bool
        do {
            primary = try await pendingStore.loadAllValidated()
            primaryReadable = true
        } catch {
            primary = []
            primaryReadable = false
            sqDebugLog("Primary speedtest queue retained unreadable: \(error)")
        }
        let rescue = try await rescueStore.loadAllValidated()
        if let existing = primary.first(where: { $0.id == result.id.uuidString }) {
            try await submitPendingSave(existing)
            try await pendingStore.removeValidated(id: existing.id)
            try? await rescueStore.removeValidated(id: existing.id)
            return
        }
        if let existing = rescue.first(where: { $0.id == result.id.uuidString }) {
            try await submitPendingSave(existing)
            try await rescueStore.removeValidated(id: existing.id)
            if primaryReadable { try? await pendingStore.removeValidated(id: existing.id) }
            return
        }
        let guestDeleteToken: String?
        if (result.ownerScopeId ?? LocalAccountScope.currentOwnerScopeId) == "guest" {
            guard let token = Self.makeGuestDeleteToken() else {
                throw GuestSpeedtestReceiptError.tokenGenerationFailed
            }
            guestDeleteToken = token
        } else {
            guestDeleteToken = nil
        }
        // Capture la garde actuelle seulement pour une nouvelle intention.
        // Une ancienne entrée trouvée plus haut conserve ses choix et son identité.
        let requestsPublication = publishToMap && !vpnIsActive()
        let pending = PendingSpeedtestSave(
            id: result.id.uuidString,
            result: result,
            streams: result.streamCount ?? (streams > 0 ? streams : SpeedtestEngineConfig.hardMaxStreams),
            deviceModel: await UIDevice.current.modelName,
            createdAt: Date(),
            isVisibleOnMap: requestsPublication,
            shareExactLocation: requestsPublication && shareExactLocation,
            guestDeleteToken: guestDeleteToken,
            driveSessionId: driveSessionId,
            ownerScopeId: result.ownerScopeId ?? LocalAccountScope.currentOwnerScopeId
        )
        var destination: SpeedtestPendingStoring = primaryReadable ? pendingStore : rescueStore
        do {
            try await destination.upsert(pending)
        } catch {
            guard primaryReadable else { throw error }
            destination = rescueStore
            try await destination.upsert(pending)
        }
        do {
            try await submitPendingSave(pending)
            try await destination.removeValidated(id: pending.id)
            try? await pendingStore.removeValidated(id: pending.id)
            try? await rescueStore.removeValidated(id: pending.id)
            try? await flushPendingSaves(excluding: Set([pending.id]))
        } catch {
            // Mesure finie écran éteint : le réveil des envois en attente est redemandé.
            await PendingQueueBackgroundTasks.queueDidFill()
            throw error
        }
    }

    func history() async -> [SpeedtestRunResult] {
        let key = historyCacheKey
        if let values = try? await historyCache.read([SpeedtestRunResult].self, for: key) { return values }
        try? await historyMutations.perform { [self] in
            guard (try? await historyCache.read([SpeedtestRunResult].self, for: key)) == nil else { return }
            let legacy = (try? await legacyHistoryCache.read([SpeedtestRunResult].self, for: key)) ?? []
            if !legacy.isEmpty { try await historyCache.write(legacy, for: key) }
        }
        return (try? await historyCache.read([SpeedtestRunResult].self, for: key)) ?? []
    }

    func retryPendingSaves() async {
        do { try await flushPendingSaves() }
        catch { sqDebugLog("Pending speedtest replay retained: \(error)") }
    }

    /// Parcours utilisateur : un échec de relecture ou de renvoi reste visible,
    /// au lieu d'effacer le bandeau après un bouton Réessayer sans accusé serveur.
    func retryPendingSavesReporting() async throws {
        try await flushPendingSaves()
    }

    func details(id: String) async throws -> SpeedtestDetail {
        // Démo : le détail des tests de démo, sans réseau.
        if AppEnvironment.usesDemoData, let demo = SpeedtestDemoHistory.detail(id: id) { return demo }
        let owner = LocalAccountScope.currentOwnerScopeId
        let session = LocalAccountScope.sessionSnapshot()
        let token = owner == "guest" ? "" : api.credentials.accessToken()
        guard owner == "guest" || (token.map { session?.matchesAuthToken($0) == true } == true) else { throw APIError.missingAuthToken }
        let encodedId = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let (data, http) = try await api.performSingleAttempt(
            APIEndpoint(path: "/api/speedtests/\(encodedId)", authenticated: false),
            fixedAuthToken: token, expectedSession: session)
        guard (200..<300).contains(http.statusCode) else {
            // Le code distingue un détail réservé à l'auteur (zone privée) d'un test introuvable.
            let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let code = body?["code"] as? String ?? (body?["error"] as? [String: Any])?["code"] as? String
            throw APIError.http(status: http.statusCode, code: code, message: "", requestId: nil, retryAfter: nil)
        }
        guard owner == LocalAccountScope.currentOwnerScopeId else { throw CancellationError() }
        if owner != "guest" {
            guard let currentToken = api.credentials.accessToken(), session?.matchesAuthToken(currentToken) == true else { throw CancellationError() }
        }
        return try JSONDecoder.signalQuest.decode(SpeedtestDetail.self, from: data)
    }

    func guestDeletionReceipts() -> [GuestSpeedtestDeletionReceipt] {
        guestReceiptStore.all()
    }

    func deleteGuestSpeedtest(_ receipt: GuestSpeedtestDeletionReceipt) async throws {
        let encodedId = receipt.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? receipt.id
        let _: SuccessResponse = try await api.request(
            APIEndpoint(
                path: "/api/speedtests/\(encodedId)",
                method: .delete,
                headers: ["X-Speedtest-Delete-Token": receipt.deleteToken],
                authenticated: false
            ),
            as: SuccessResponse.self
        )
        guestReceiptStore.remove(id: receipt.id)
    }

    private let historyMutations = SpeedtestMutationQueue()
    /// Le serveur a reconnu un test fait à l'étranger : l'historique de l'iPhone le dit aussi.
    private func markRoaming(_ id: UUID, ownerScopeId: String) async throws {
        try await historyMutations.perform { [self] in
            let key = "history-\(LocalAccountScope.storageNamespace(for: ownerScopeId))"
            guard var values = try await historyCache.read([SpeedtestRunResult].self, for: key),
                  let index = values.firstIndex(where: { $0.id == id }) else { return }
            values[index].roamsWithoutNetwork = true
            try await historyCache.write(values, for: key)
        }
    }

    private func appendHistory(_ result: SpeedtestRunResult) async throws {
        try await historyMutations.perform { [self] in try await appendOwnedHistory(result) }
    }

    private func appendOwnedHistory(_ result: SpeedtestRunResult) async throws {
        let key = "history-\(LocalAccountScope.storageNamespace(for: result.ownerScopeId ?? LocalAccountScope.currentOwnerScopeId))"
        let archived = try? await historyCache.read([SpeedtestRunResult].self, for: key)
        let legacy = archived == nil ? (try? await legacyHistoryCache.read([SpeedtestRunResult].self, for: key)) : nil
        var values = archived ?? legacy ?? []
        values.removeAll { $0.id == result.id }
        values.insert(result, at: 0)
        if values.count > 20 { values = Array(values.prefix(20)) }
        try await historyCache.write(values, for: key)
        guard result.ownerScopeId == nil || result.ownerScopeId == LocalAccountScope.currentOwnerScopeId else { return }
        // Partage le dernier résultat avec le widget (App Group), rafraîchit le
        // widget et indexe l'item Spotlight.
        let snapshot = SpeedtestWidgetSnapshot(
            downloadMbps: result.downloadMbps,
            uploadMbps: result.uploadMbps,
            pingMs: result.primaryPingMs,
            jitterMs: result.jitterMs,
            // Jamais le nom du Wi-Fi dans l'App Group : le widget s'affiche écran verrouillé.
            network: Self.widgetNetworkLabel(for: result),
            label: result.label,
            date: result.createdAt
        )
        WidgetSharedStore.saveLastSpeedtest(snapshot)
        // « Réseau autour de moi » : nourri après chaque test mobile, plus
        // seulement pendant un Drive Test (décision du 29/09). L'antenne la plus
        // proche n'est pas connue ici : mieux vaut aucune qu'une distance périmée.
        if result.connectionType == .cellular {
            WidgetSharedStore.saveNetworkGlance(NetworkGlanceSnapshot(
                operatorLabel: result.displayOperatorName,
                // Libellé affiché par le widget : « LTE » pour un test canadien (décision du 04/12).
                generation: result.cellularTechnology?.displayName(in: result.networkVocabulary),
                nearestDistanceMeters: nil,
                nearestOperator: nil,
                lastDownloadMbps: result.downloadMbps,
                date: result.createdAt
            ))
        }
        WidgetCenter.shared.reloadAllTimelines()
        SQSpotlight.donateLastSpeedtest(snapshot)
    }

    /// Tests de l'historique encore dans la file d'envoi : l'onglet Tester
    /// les marque « À envoyer ».
    func pendingClientIds() async -> Set<UUID> {
        Set(await pendingEntries().items.map(\.save.result.id))
    }

    private struct PendingEntry {
        let save: PendingSpeedtestSave
        let store: SpeedtestPendingStoring
    }

    private func pendingEntries() async -> (items: [PendingEntry], readError: Error?) {
        let ownerScopeId = LocalAccountScope.currentOwnerScopeId
        var entries: [PendingEntry] = []
        var seen = Set<String>()
        var firstError: Error?
        for store in [pendingStore, rescueStore] {
            do {
                for save in try await store.loadAllValidated() where save.ownerScopeId == ownerScopeId {
                    if seen.insert(save.id).inserted { entries.append(PendingEntry(save: save, store: store)) }
                }
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        return (entries, firstError)
    }

    private let submissionCoordinator = SpeedtestSubmissionCoordinator()

    private func submitPendingSave(_ pending: PendingSpeedtestSave) async throws {
        try await submissionCoordinator.submit(id: pending.id) { [self] in
            try await submitOwnedPendingSave(pending)
        }
    }

    private func submitOwnedPendingSave(_ pending: PendingSpeedtestSave) async throws {
        guard let ownerScopeId = pending.ownerScopeId, ownerScopeId == LocalAccountScope.currentOwnerScopeId else {
            // La session a changé entre la lecture et l'envoi : conserver l'entrée
            // pour son propriétaire, sans l'attribuer au compte désormais actif.
            throw CancellationError()
        }
        // Reprendre la provenance capturée avec la mesure, jamais celle du
        // mode ou du trajet actuellement affiché. Une panne conserve la file.
        if pending.result.runOrigin != nil {
            try await appendHistory(pending.result)
        }
        let retryKey = Self.retryAfterKey(for: ownerScopeId)
        if let notBefore = try await pendingCache.read(Date.self, for: retryKey), notBefore > Date() {
            throw SpeedtestRetryDeferredError()
        }
        let payload = SpeedtestSubmission.iosPayload(
            from: pending.result,
            streams: pending.streams,
            deviceModel: pending.deviceModel,
            isVisibleOnMap: pending.isVisibleOnMap ?? false,
            shareExactLocation: pending.shareExactLocation ?? false,
            guestDeleteToken: pending.guestDeleteToken,
            sessionId: pending.driveSessionId
        )
        let session = LocalAccountScope.sessionSnapshot()
        let token = pending.ownerScopeId == "guest" ? "" : api.credentials.accessToken()
        guard pending.ownerScopeId == "guest" || (token.map { session?.matchesAuthToken($0) == true } == true) else { throw APIError.missingAuthToken }
        guard pending.ownerScopeId == LocalAccountScope.currentOwnerScopeId else { throw CancellationError() }
        let endpoint = APIEndpoint(path: "/api/speedtests", method: .post,
            headers: ["Content-Type": "application/json"], body: try JSONEncoder.signalQuest.encode(payload),
            authenticated: false, idempotencyKey: pending.id)
        // Jamais d'envoi d'échecs dans la même minute qu'un speedtest réussi (SPEEDTEST-FAIL-1).
        SpeedtestFailureReporter.noteSpeedtestPost()
        let (data, http) = try await api.performSingleAttempt(endpoint, fixedAuthToken: token, expectedSession: session)
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 429 {
                let seconds = max(1, min(3_600,
                    http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init) ?? 60))
                try await pendingCache.write(Date().addingTimeInterval(TimeInterval(seconds)), for: retryKey)
            }
            throw APIError.http(status: http.statusCode, code: nil,
                message: HTTPURLResponse.localizedString(forStatusCode: http.statusCode), requestId: nil,
                retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init))
        }
        let response = try JSONDecoder.signalQuest.decode(SpeedtestSaveResponse.self, from: data)
        if ownerScopeId != "guest" {
            guard let currentToken = api.credentials.accessToken(), session?.matchesAuthToken(currentToken) == true else { throw CancellationError() }
        }
        guard response.success, let resolvedID = response.resolvedID,
              !resolvedID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw APIError.decoding("Unacknowledged speedtest submission")
        }
        guard pending.ownerScopeId == LocalAccountScope.currentOwnerScopeId else { throw CancellationError() }
        await pendingCache.remove(retryKey)
        // Classements v1 : reçu lu à part, après l'accusé de réception, sans effet sur l'envoi.
        if let receipt = SpeedtestLeaderboardReceipt.decode(fromSaveResponse: data) {
            SpeedtestLeaderboardReceiptStore.put(receipt, forClientId: pending.id)
        }
        if let association = response.physicalSiteAssociation {
            try await rememberPhysicalSiteAssociation(
                association,
                keys: [pending.id, response.resolvedID].compactMap { $0 },
                ownerScopeId: ownerScopeId
            )
        }
        if response.roamsWithoutNetwork { try? await markRoaming(pending.result.id, ownerScopeId: ownerScopeId) }
        if let serverId = response.resolvedID {
            // Mémorisé pour TOUS : sans cet id, un test de l'historique ne peut
            // plus être ciblé (publication a posteriori). Il n'était conservé
            // que pour les invités, via le reçu de suppression.
            try await rememberServerId(serverId, forClientId: pending.id, ownerScopeId: ownerScopeId)
            if let deleteToken = response.deleteToken ?? pending.guestDeleteToken {
                guestReceiptStore.upsert(GuestSpeedtestDeletionReceipt(
                    id: serverId,
                    clientSubmissionId: pending.id,
                    deleteToken: deleteToken,
                    createdAt: pending.createdAt
                ))
            }
        }
    }

    // MARK: - Correspondance id client → id serveur

    private var historyCacheKey: String { "history-\(LocalAccountScope.storageNamespace)" }
    private var serverIdMapKey: String { "serverIds-\(LocalAccountScope.storageNamespace)" }
    private func physicalSiteAssociationCacheKey(_ id: String) -> String {
        "physicalSiteAssociation-\(LocalAccountScope.storageNamespace)-\(id)"
    }

    private func rememberPhysicalSiteAssociation(
        _ association: SpeedtestPhysicalSiteAssociation,
        keys: [String],
        ownerScopeId: String
    ) async throws {
        // Une cle par mesure evite le read-modify-write d'un dictionnaire global :
        // deux POST termines en parallele ne peuvent pas perdre l'association de
        // l'autre. Le brut radio reste dans le resultat, jamais remplace ici.
        let namespace = LocalAccountScope.storageNamespace(for: ownerScopeId)
        for key in keys where !key.isEmpty {
            try await historyCache.write(association, for: "physicalSiteAssociation-\(namespace)-\(key)")
        }
    }

    func physicalSiteAssociation(forClientId clientId: UUID) async -> SpeedtestPhysicalSiteAssociation? {
        try? await historyCache.read(
            SpeedtestPhysicalSiteAssociation.self,
            for: physicalSiteAssociationCacheKey(clientId.uuidString)
        )
    }

    /// Déconnexion volontaire : l'historique, les correspondances serveur, les
    /// mesures en attente d'envoi (positions comprises) et le délai d'attente du
    /// compte quittent l'appareil. Les mesures des autres propriétaires restent.
    func eraseLocalData(ownerScopeId: String) async {
        let namespace = LocalAccountScope.storageNamespace(for: ownerScopeId)
        for prefix in ["history-", "serverIds-", "physicalSiteAssociation-", "visibilityPending-"] {
            await historyCache.removeAll(withPrefix: prefix + namespace)
        }
        await pendingCache.remove(Self.retryAfterKey(for: ownerScopeId))
        for store in [pendingStore, rescueStore] {
            guard let saves = try? await store.loadAllValidated() else { continue }
            let kept = saves.filter { $0.ownerScopeId != ownerScopeId }
            if kept.count != saves.count { try? await store.replaceAll(kept) }
        }
    }

    private func rememberServerId(_ serverId: String, forClientId clientId: String, ownerScopeId: String) async throws {
        let namespace = LocalAccountScope.storageNamespace(for: ownerScopeId)
        let key = "serverIds-\(namespace)"
        // Independent durable mapping: concurrent A/B responses cannot lose each other.
        try await historyCache.write(serverId, for: "\(key)-\(clientId)")
        var map = (try? await historyCache.read([String: String].self, for: key)) ?? [:]
        guard map[clientId] != serverId else { return }
        map[clientId] = serverId
        // Bornée comme l'historique : inutile de garder des ids dont le test a
        // déjà disparu de la liste.
        if map.count > 60 {
            let keep = Set(((try? await historyCache.read([SpeedtestRunResult].self, for: "history-\(namespace)")) ?? []).map(\.id.uuidString))
            map = map.filter { keep.contains($0.key) || $0.key == clientId }
        }
        try await historyCache.write(map, for: key)
    }

    func serverId(forClientId clientId: UUID) async -> String? {
        if let id = try? await historyCache.read(String.self, for: "\(serverIdMapKey)-\(clientId.uuidString)") { return id }
        let map = (try? await historyCache.read([String: String].self, for: serverIdMapKey)) ?? [:]
        if let id = map[clientId.uuidString] { return id }
        let legacy = (try? await legacyHistoryCache.read([String: String].self, for: serverIdMapKey)) ?? [:]
        return legacy[clientId.uuidString]
    }

    func publishOnMap(clientId: UUID, shareExactLocation: Bool) async throws {
        guard let serverId = await serverId(forClientId: clientId) else {
            throw SpeedtestPublishError.unknownServerId
        }
        // PATCH et non POST : re-soumettre le même test renverrait la réponse
        // idempotente d'origine sans rien modifier — publication silencieusement
        // sans effet (vérifié côté backend).
        try await api.requestJSON(
            "/api/speedtests/\(serverId)",
            method: .patch,
            body: SpeedtestVisibilityUpdate(
                isVisibleOnMap: true,
                shareExactLocation: shareExactLocation
            )
        )
    }

    private static func makeGuestDeleteToken() -> String? {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else {
            return nil
        }
        return Data(bytes).base64URLEncodedNoPadding()
    }

    private func flushPendingSaves(excluding excludedIds: Set<String> = []) async throws {
        let snapshot = await pendingEntries()
        var firstError = snapshot.readError
        // Retrait par id APRÈS chaque envoi réussi, plutôt qu'un `replaceAll` final
        // depuis ce snapshot périmé : un test sauvegardé hors-ligne pendant la
        // fenêtre réseau du flush n'est plus écrasé (ROB-11). Les entrées exclues
        // et les échecs restent simplement en place.
        for entry in snapshot.items where !excludedIds.contains(entry.save.id) {
            do {
                try await submitPendingSave(entry.save)
                try await entry.store.removeValidated(id: entry.save.id)
                try? await pendingStore.removeValidated(id: entry.save.id)
                try? await rescueStore.removeValidated(id: entry.save.id)
            } catch where Self.shouldAbandonPending(entry.save, after: error) {
                // Le résultat reste dans l'historique local ; seul l'envoi est abandonné.
                sqDebugLog("Pending speedtest abandoned after \(error)")
                SQDiagnostics.record(error, area: .speedtestQueue, context: ["action": "abandoned"])
                try? await entry.store.removeValidated(id: entry.save.id)
                try? await pendingStore.removeValidated(id: entry.save.id)
                try? await rescueStore.removeValidated(id: entry.save.id)
            } catch {
                if firstError == nil { firstError = error }
                if let apiError = error as? APIError,
                   case .http(let status, _, _, _, _) = apiError, status == 429 { break }
                if error is SpeedtestRetryDeferredError { break }
            }
        }
        if let firstError { throw firstError }
    }

    static let pendingLifetime: TimeInterval = 30 * 24 * 3600

    /// MES-37 — Une mesure quitte la file quand le serveur l'a refusée pour de bon
    /// (400, 409, 413, 422 : la même requête sera toujours refusée), ou quand elle
    /// a plus de 30 jours et que le serveur, joignable, la refuse encore. 404 n'est
    /// pas définitif : il a déjà signalé une route mal servie, pas une mesure
    /// invalide. Hors ligne ou sans session, rien n'est abandonné.
    static func shouldAbandonPending(_ save: PendingSpeedtestSave, after error: Error, now: Date = Date()) -> Bool {
        guard let api = error as? APIError, case .http(let status, _, _, _, _) = api else { return false }
        if [400, 409, 413, 422].contains(status) { return true }
        return now.timeIntervalSince(save.createdAt) > pendingLifetime && ![401, 429].contains(status)
    }

    static func retryAfterKey(for ownerScopeId: String) -> String {
        "speedtest-retry-after-\(LocalAccountScope.storageNamespace(for: ownerScopeId))"
    }

    // MARK: - Ping

    struct PingOutcome: Sendable {
        let values: [Double]
        let protocolName: String
        var loss: SpeedtestPingLoss? = nil
    }

    struct PingAttemptResult: Sendable {
        let values: [Double]
        let attemptsUsed: Int

        /// Seules les tentatives terminées hors chauffe comptent pour la perte.
        var loss: SpeedtestPingLoss? {
            guard !values.isEmpty else { return nil }
            return speedtestPacketLoss(sent: attemptsUsed - SpeedtestIdlePingWindow.warmup, received: values.count)
        }
    }

    /// Latence à vide d'un POP iPerf3. ICMP d'abord : c'est le seul vrai RTT.
    ///
    /// `nil` quand l'hôte ne répond pas à l'ICMP (beaucoup d'opérateurs mobiles et de
    /// POP publics le filtrent, dont tous les POP Bouygues) : la latence est alors
    /// prise sur les connexions des flux du download, avant que les données ne
    /// circulent. L'ancien repli ouvrait jusqu'à 9 connexions TCP VIDES sur le port de
    /// mesure : un démon iPerf3 mono-place prend chacune pour un client et refuse
    /// ensuite le port un court instant — le download suivant tombait dessus. Il
    /// coûtait aussi près de 4 s, après les 12 s d'une série ICMP perdue.
    static func measureIPerfIdlePings(
        host: String,
        serverName: String,
        progress: SpeedtestProgressHandler?
    ) async -> PingOutcome? {
        let deadline = speedtestMonotonicSeconds() + SpeedtestIdlePingWindow.duration
        guard let series = await idleIcmpSeries(
            host: host, count: SpeedtestIdlePingWindow.attempts, deadline: deadline,
            startInterval: SpeedtestIdlePingWindow.interval,
            onAttempt: { running in
                guard !Task.isCancelled, running.attempts > SpeedtestIdlePingWindow.warmup else { return }
                progress?(.idleICMP(running, serverName: serverName))
            }
        ) else { return nil }

        let values = speedtestIcmpMeasuredValues(series.samples)
        guard values.count >= 2 else { return nil }
        // La fenêtre peut se terminer pendant une sonde. Le pinger ne compte
        // que les échos terminés, y compris les délais individuels écoulés.
        let loss = speedtestPacketLoss(sent: series.attempts - SpeedtestIdlePingWindow.warmup, received: values.count)
        return PingOutcome(values: values, protocolName: "ICMP", loss: loss)
    }

    // Le classement Auto conserve ses deux essais de 600 ms séparés de 120 ms.
    private static let candidateIcmpBudget: TimeInterval = 1.5

    private static func idleIcmpSeries(
        host: String,
        family: Int32 = AF_UNSPEC,
        count: Int,
        deadline: TimeInterval,
        startInterval: TimeInterval? = nil,
        onAttempt: (@Sendable (ICMPPinger.Series) -> Void)? = nil
    ) async -> ICMPPinger.Series? {
        // Auto reçoit un nom et le contrôle iPerf fournit l'adresse de la
        // session. Partager la mémoire du silence uniquement si elles coïncident.
        guard let resolved = try? await ICMPPinger.resolve(host: host, family: family, deadline: deadline),
              let address = resolved.addressText,
              await !IPerfEndpointCache.shared.isICMPSilent(address) else { return nil }
        let pinger = ICMPPinger(host: host, timeout: 0.6)
        let silenceLimit = SpeedtestEngineConfig.icmpGiveUpAfterLeadingLosses
        guard let series = try? await pinger.pingSeries(
            count: count, intervalMs: (startInterval ?? 0.12) * 1_000, deadline: deadline,
            resolvedHost: resolved, paceFromStart: startInterval != nil,
            onAttempt: onAttempt, giveUpAfterLeadingLosses: silenceLimit
        ), !Task.isCancelled else { return nil }
        if series.samples.isEmpty, series.attempts >= silenceLimit {
            await IPerfEndpointCache.shared.markICMPSilent(address)
        }
        return series
    }

    /// Classement Auto uniquement, sans connexion au démon. Ces deux échos ne
    /// font pas partie de la série de mesure affichée à l'utilisateur.
    static func autoCandidateIcmpLatencyMs(host: String, ipVersion: IPerfIPVersion = .dual) async -> Double? {
        let deadline = speedtestMonotonicSeconds() + candidateIcmpBudget
        let family: Int32 = switch ipVersion {
        case .ipv4: AF_INET
        case .ipv6: AF_INET6
        case .dual: AF_UNSPEC
        }
        guard let series = await idleIcmpSeries(host: host, family: family, count: 2, deadline: deadline) else { return nil }
        return series.samples.map(\.rttMs).filter { $0 > 0 }.min()
    }

    /// RTT ICMP sous charge (pendant DL/UL iPerf), pour peupler pingDl/Ul +
    /// jitterDl/Ul. Vide quand l'hôte filtre l'ICMP.
    static func collectIPerfLoadedIcmpPings(host: String, deadline: TimeInterval) async -> [Double] {
        guard await !IPerfEndpointCache.shared.isICMPSilent(host) else { return [] }
        let interval = SpeedtestEngineConfig.pingIntervalMs
        let remainingMs = (deadline - speedtestMonotonicSeconds()) * 1_000
        // La deadline borne les RTT lents. Réserver d'office 300 ms de RTT
        // par écho arrêtait la série à mi-transfert sur les accès rapides.
        let count = Int(ceil(remainingMs / interval))
        guard count > 0 else { return [] }
        let pinger = ICMPPinger(host: host, timeout: SpeedtestEngineConfig.pingTimeoutSeconds)
        let samples = (try? await pinger.pingSeries(count: count, intervalMs: interval, deadline: deadline))?.samples ?? []
        return samples.map(\.rttMs).filter { $0 > 0 && $0 < SpeedtestEngineConfig.pingTimeoutSeconds * 1_000 }
    }

    /// RTT TCP sous charge vers un serveur iPerf3 qui ne répond pas à l'ICMP : le
    /// port sondé est relu à chaque échantillon pour ne jamais viser le port actif
    /// (le port-walk peut le déplacer). Sans port sûr, l'échantillon est sauté.
    static func collectIPerfLoadedTcpPings(
        host: String,
        deadline: TimeInterval,
        tcpProbe: SpeedtestTCPProbing,
        port: @Sendable () -> UInt16?
    ) async -> [Double] {
        var values: [Double] = []
        // Adresse résolue une fois : un nom ferait entrer la résolution DNS dans la
        // fenêtre chronométrée (cf. `NetworkSpeedtestTCPProbe`).
        guard let address = try? await ICMPPinger.resolve(host: host, deadline: deadline).addressText else { return [] }
        while !Task.isCancelled {
            let remaining = deadline - speedtestMonotonicSeconds()
            guard remaining > 0, let target = port() else { break }
            if let elapsed = await iperfLoadedConnectRttMs(
                tcpProbe: tcpProbe, host: address, port: target,
                timeoutSeconds: min(remaining, SpeedtestEngineConfig.pingTimeoutSeconds)
            ), !Task.isCancelled, speedtestMonotonicSeconds() < deadline,
               port() == target, elapsed > 0, elapsed < SpeedtestEngineConfig.pingTimeoutSeconds * 1_000 {
                values.append(elapsed)
            }
            let pause = SpeedtestEngineConfig.pingIntervalMs / 1_000
            guard speedtestMonotonicSeconds() + pause < deadline else { break }
            try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
        }
        return values
    }

    /// RTT TCP sous charge (Cloudflare, LibreSpeed : serveurs HTTPS, pas iPerf3) :
    /// connect latency uniquement, pour peupler pingDl/Ul + jitterDl/Ul.
    private static func collectIPerfLoadedPings(
        host: String,
        port: UInt16,
        deadline: TimeInterval,
        tcpProbe: SpeedtestTCPProbing
    ) async -> [Double] {
        var values: [Double] = []
        while !Task.isCancelled {
            let remaining = deadline - speedtestMonotonicSeconds()
            guard remaining > 0 else { break }
            if let elapsed = try? await tcpProbe.connectLatencyMs(
                host: host, port: port,
                timeoutSeconds: min(remaining, SpeedtestEngineConfig.pingTimeoutSeconds)
            ), !Task.isCancelled, speedtestMonotonicSeconds() < deadline,
               elapsed > 0, elapsed < SpeedtestEngineConfig.pingTimeoutSeconds * 1_000 {
                values.append(elapsed)
            }
            let pause = SpeedtestEngineConfig.pingIntervalMs / 1_000
            guard speedtestMonotonicSeconds() + pause < deadline else { break }
            try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
        }
        return values
    }

    private func measureTcpPings(
        host: String,
        port: UInt16,
        serverName: String,
        progress: SpeedtestProgressHandler?,
        minimumValidSamples: Int = SpeedtestEngineConfig.pingMinimumValidSamples
    ) async -> PingAttemptResult {
        await Self.measureIdleTcpSeries(
            host: host, port: port, serverName: serverName,
            progress: progress, minimumValidSamples: minimumValidSamples,
            tcpProbe: tcpProbe
        )
    }

    /// Cloudflare et LibreSpeed partagent la même fenêtre. Espacer les départs
    /// sans ajouter la durée du RTT à la cadence ni superposer les connexions.
    static func measureIdleTcpSeries(
        host: String,
        port: UInt16,
        serverName: String,
        progress: SpeedtestProgressHandler?,
        minimumValidSamples: Int,
        tcpProbe: SpeedtestTCPProbing,
        deadline outerDeadline: TimeInterval = .infinity
    ) async -> PingAttemptResult {
        let deadline = min(outerDeadline, speedtestMonotonicSeconds() + SpeedtestIdlePingWindow.duration)
        var values: [Double] = []
        var sentAt: [TimeInterval] = []
        var timeouts: [TimeInterval] = []
        // Le résultat décompte la chauffe même si son ouverture a été refusée.
        var attemptsUsed = 0
        var nextStart = speedtestMonotonicSeconds()
        for index in 0..<SpeedtestIdlePingWindow.attempts {
            guard !Task.isCancelled, nextStart < deadline else { break }
            let pause = nextStart - speedtestMonotonicSeconds()
            if pause > 0 { try? await Task.sleep(for: .seconds(pause), tolerance: .milliseconds(1)) }
            let started = speedtestMonotonicSeconds()
            guard !Task.isCancelled, started < deadline else { break }
            nextStart = started + SpeedtestIdlePingWindow.interval
            let timeout = min(deadline - started, SpeedtestEngineConfig.pingTimeoutSeconds)
            let elapsed: Double?
            do {
                elapsed = try await tcpProbe.connectLatencyMs(host: host, port: port, timeoutSeconds: timeout)
            } catch SpeedtestEngineError.pingFailed, URLError.timedOut, NWError.posix(.ETIMEDOUT) {
                elapsed = nil
            } catch is CancellationError {
                return PingAttemptResult(values: [], attemptsUsed: attemptsUsed)
            } catch {
                // Refus explicite ou erreur locale : aucun silence à dessiner.
                if index == 0 { attemptsUsed = 1 }
                continue
            }
            guard !Task.isCancelled, speedtestMonotonicSeconds() < deadline else { break }
            if index < SpeedtestIdlePingWindow.warmup {
                attemptsUsed += 1
                continue
            }
            if let elapsed {
                guard elapsed > 0, elapsed < timeout * 1_000 else { continue }
            } else if timeout < SpeedtestEngineConfig.pingTimeoutSeconds {
                // Le reliquat de la fenêtre a limité le délai de cette sonde.
                break
            }
            attemptsUsed += 1
            if let elapsed {
                values.append(elapsed)
                sentAt.append(started)
            } else {
                timeouts.append(started)
            }
            progress?(.idlePing(
                values: values, protocolName: "TCP", target: SpeedtestIdlePingWindow.target,
                attempts: index, sentAt: sentAt, timeouts: timeouts, serverName: serverName
            ))
        }
        let valid = !Task.isCancelled && values.count >= minimumValidSamples
        return PingAttemptResult(values: valid ? values : [], attemptsUsed: attemptsUsed)
    }

    /// Session de MESURE persistante pour une phase (download OU upload),
    /// partagée par tous les streams : `httpMaximumConnectionsPerHost` = nombre
    /// de streams pour qu'ils conservent chacun leur connexion. Invalidée par
    /// l'appelant en fin de phase.
    private func makeMeasurementSession(maxConnectionsPerHost: Int, requestTimeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = max(1, maxConnectionsPerHost)
        config.timeoutIntervalForRequest = requestTimeout
        return URLSession(configuration: config, delegate: SpeedtestHTTPTaskDelegate(), delegateQueue: nil)
    }

    struct ResolvedPlace: Sendable {
        let city: String?
        let address: String?
    }

    private func reverseGeocodedPlace(for coordinate: Coordinates?) async -> ResolvedPlace {
        guard let coordinate else { return ResolvedPlace(city: nil, address: nil) }
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        return await withTaskGroup(of: ResolvedPlace?.self) { group in
            group.addTask {
                guard let placemark = try? await CLGeocoder().reverseGeocodeLocation(location).first else {
                    return nil
                }
                let city = [
                    placemark.locality,
                    placemark.subAdministrativeArea,
                    placemark.administrativeArea
                ]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty }
                return ResolvedPlace(
                    city: city,
                    address: Self.minimizedAddress(from: placemark, fallbackCity: city)
                )
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                return nil
            }
            let place = await group.next() ?? nil
            group.cancelAll()
            return place ?? ResolvedPlace(city: nil, address: nil)
        }
    }

    /// Compose une adresse « rue, code postal commune » à partir d'un placemark,
    /// sans le numéro de voirie (`subThoroughfare`) pour rester cohérent avec la
    /// minimisation des coordonnées (RGPD art. 5.1.c).
    private static func minimizedAddress(from placemark: CLPlacemark, fallbackCity: String?) -> String? {
        let street = placemark.thoroughfare?.trimmingCharacters(in: .whitespacesAndNewlines)
        let postalCode = placemark.postalCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        let city = placemark.locality?.trimmingCharacters(in: .whitespacesAndNewlines) ?? fallbackCity
        let locality = [postalCode, city]
            .compactMap { $0?.isEmpty == false ? $0 : nil }
            .joined(separator: " ")
        let parts = [street, locality.isEmpty ? nil : locality]
            .compactMap { $0?.isEmpty == false ? $0 : nil }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func currentWiFiSSID(for pathStatus: NetworkPathStatus) async -> String? {
        guard pathStatus.connection == .wifi else { return nil }
        return await WiFiSSIDProvider.currentSSID()
    }
}

struct IPerfPublicServer: Sendable, Equatable {
    /// Identifiant de catalogue, STABLE À VIE : c'est lui qui part en base dans
    /// `Speedtest.downloadServerId`. Il vaut le `rawValue` de la cible
    /// correspondante et il est commun à Android — l'hôte, lui, peut changer.
    let id: String
    let hostname: String
    let name: String
    let latitude: Double
    let longitude: Double
    /// Code court (RBX, PAR-BBR, …).
    let code: String
    let countryCode: String
    let provider: IPerfServerProvider
    let portMin: UInt16
    let portMax: UInt16
    /// Port vérifié par handshake iPerf3 réel, point de départ du port-walk.
    ///
    /// Le premier port d'une plage est très souvent inutilisable, et un port MUET
    /// (TCP ouvert, daemon qui ne répond jamais) coûte un timeout complet là où un
    /// port refusé est instantané. Démarrer sur `portMin` faisait donc payer une
    /// attente à chaque test — mesuré le 2026-08-10 : Scaleway est muet sur 5200,
    /// Bouygues refuse 9200 sur la plupart de ses POPs, Clouvider Londres est muet
    /// de 5200 à 5206.
    let portPreferred: UInt16
    /// Visible dans les choix manuels de l'utilisateur.
    let selectable: Bool
    /// Autorisé dans la sélection automatique mesurée.
    let autoEligible: Bool
    /// Malus géographique fourni par le catalogue, sans effet sur un choix manuel.
    let autoPenaltyKm: Double
    let ipVersion: IPerfIPVersion
    /// Information de diagnostic uniquement : elle ne décide jamais du vainqueur.
    let linkGbps: Double?
    /// Latence artificielle injectée par une mire de test.
    let syntheticLatencyMs: Int

    init(
        id: String,
        hostname: String,
        name: String,
        latitude: Double,
        longitude: Double,
        code: String,
        countryCode: String,
        provider: IPerfServerProvider,
        portMin: UInt16,
        portMax: UInt16,
        portPreferred: UInt16? = nil,
        selectable: Bool = true,
        autoEligible: Bool = true,
        autoPenaltyKm: Double = 0,
        ipVersion: IPerfIPVersion = .ipv4,
        linkGbps: Double? = nil,
        syntheticLatencyMs: Int = 0
    ) {
        self.id = id
        self.hostname = hostname
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.code = code
        self.countryCode = countryCode
        self.provider = provider
        self.portMin = portMin
        self.portMax = portMax
        // Par défaut le premier port de la plage : on ne surcharge que les POPs dont
        // la mesure a montré qu'il ne répond pas.
        self.portPreferred = portPreferred ?? portMin
        self.selectable = selectable
        self.autoEligible = autoEligible
        self.autoPenaltyKm = autoPenaltyKm
        self.ipVersion = ipVersion
        self.linkGbps = linkGbps
        self.syntheticLatencyMs = syntheticLatencyMs
    }

    var defaultPort: UInt16 { portPreferred }
}

enum IPerfIPVersion: String, Sendable {
    case ipv4
    case ipv6
    case dual
}

enum IPerfServerProvider: String, Sendable {
    case ovh
    case bouygues
    case scaleway
    case milkywan
    case moji
    case clouvider
    case leaseweb
    case init7
    /// POPs publics sans marque propre, et **repli pour tout fournisseur inconnu**
    /// servi par l'API : le catalogue distant doit pouvoir introduire un
    /// fournisseur que ce binaire ne connaît pas encore sans que le POP disparaisse.
    case community

    /// Nom de l'hébergeur tel qu'on l'écrit (« hébergé par OVH ») ; aucun pour
    /// un POP communautaire, qu'on ne prête à personne.
    var label: String? {
        switch self {
        case .ovh: "OVH"
        case .bouygues: "Bouygues"
        case .scaleway: "Scaleway"
        case .milkywan: "MilkyWan"
        case .moji: "Moji"
        case .clouvider: "Clouvider"
        case .leaseweb: "Leaseweb"
        case .init7: "Init7"
        case .community: nil
        }
    }
}

/// Catalogue ACTIF : celui servi par `/api/speedtest/servers` dès qu'il a été chargé,
/// sinon le catalogue embarqué ci-dessous.
///
/// C'est ce qui permet de corriger un POP mort côté serveur sans release App Store.
/// L'embarqué n'est plus la vérité, seulement la valeur de départ — indispensable
/// au tout premier lancement, hors ligne, ou si l'API est injoignable.
private let activeIPerfCatalogLock = OSAllocatedUnfairLock<[IPerfPublicServer]?>(initialState: nil)

var activeIPerfServers: [IPerfPublicServer] {
    activeIPerfCatalogLock.withLock { $0 } ?? iperfPublicServers
}

/// Publie un catalogue chargé à distance. `nil` revient à l'embarqué.
/// Un catalogue vide est ignoré : mieux vaut l'embarqué que plus aucun serveur.
/// Port de la latence sous charge sur un démon iPerf3 (miroir de
/// `computeLoadedLatencyProbePort` d'Android) : le HAUT de la plage, qui ne gêne
/// ni le download (parti du bas) ni l'upload (son voisin) ; un cran plus bas si le
/// port actif y est arrivé ; `nil` pour une plage d'un seul port.
func iperfLoadedProbePort(active: UInt16?, min: UInt16, max: UInt16) -> UInt16? {
    let lo = Swift.min(min, max), hi = Swift.max(min, max)
    guard hi > lo else { return nil }
    if active != hi { return hi }
    return hi - 1 >= lo ? hi - 1 : nil
}

/// Port actif d'une phase iPerf3, relu par la sonde de latence sous charge.
final class SpeedtestPortBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: UInt16?
    init(_ port: UInt16?) { storage = port }
    var value: UInt16? {
        get { lock.lock(); defer { lock.unlock() }; return storage }
        set { lock.lock(); storage = newValue; lock.unlock() }
    }
}

func setActiveIPerfServers(_ servers: [IPerfPublicServer]?) {
    activeIPerfCatalogLock.withLock { current in
        guard let servers else { current = nil; return }
        guard !servers.isEmpty else { return }
        current = servers
    }
}

/// Catalogue des serveurs iPerf3 publics EMBARQUÉ — valeur de repli.
///
/// Copie à l'identique de `GET /api/speedtest/servers` (révision `5bb4cb791742`,
/// 91 POP, relue le 20/10/2026) : ports vérifiés par handshake réel, POPs
/// morts retirés côté serveur (Beauharnois, Ashburn, `poi.cubic.iperf.bytel.fr`…).
/// Pour la mettre à jour, la régénérer depuis la route, jamais à la main : un
/// identifiant part en base (`downloadServerId`) et doit rester celui du serveur.
let iperfPublicServers: [IPerfPublicServer] = [
    IPerfPublicServer(id: "bytel_paris_bbr", hostname: "paris.bbr.iperf.bytel.fr", name: "Paris BBR (Bouygues)", latitude: 48.8566, longitude: 2.3522, code: "PAR-BBR", countryCode: "FR", provider: .bouygues, portMin: 9200, portMax: 9240, portPreferred: 9201),
    IPerfPublicServer(id: "bytel_paris_cubic", hostname: "paris.cubic.iperf.bytel.fr", name: "Paris CUBIC (Bouygues)", latitude: 48.8566, longitude: 2.3522, code: "PAR-CUBIC", countryCode: "FR", provider: .bouygues, portMin: 9200, portMax: 9240, portPreferred: 9200),
    IPerfPublicServer(id: "bytel_mrs_bbr", hostname: "mrs.bbr.iperf.bytel.fr", name: "Marseille BBR (Bouygues)", latitude: 43.2965, longitude: 5.3698, code: "MRS-BBR", countryCode: "FR", provider: .bouygues, portMin: 9200, portMax: 9240, portPreferred: 9214),
    IPerfPublicServer(id: "bytel_mrs_cubic", hostname: "mrs.cubic.iperf.bytel.fr", name: "Marseille CUBIC (Bouygues)", latitude: 43.2965, longitude: 5.3698, code: "MRS-CUBIC", countryCode: "FR", provider: .bouygues, portMin: 9200, portMax: 9240, portPreferred: 9204),
    IPerfPublicServer(id: "bytel_lyo_bbr", hostname: "lyo.bbr.iperf.bytel.fr", name: "Lyon BBR (Bouygues)", latitude: 45.764, longitude: 4.8357, code: "LYO-BBR", countryCode: "FR", provider: .bouygues, portMin: 9200, portMax: 9240, portPreferred: 9210),
    IPerfPublicServer(id: "bytel_lyo_cubic", hostname: "lyo.cubic.iperf.bytel.fr", name: "Lyon CUBIC (Bouygues)", latitude: 45.764, longitude: 4.8357, code: "LYO-CUBIC", countryCode: "FR", provider: .bouygues, portMin: 9200, portMax: 9240, portPreferred: 9210),
    IPerfPublicServer(id: "bytel_tls_bbr", hostname: "tls.bbr.iperf.bytel.fr", name: "Toulouse BBR (Bouygues)", latitude: 43.6047, longitude: 1.4442, code: "TLS-BBR", countryCode: "FR", provider: .bouygues, portMin: 9200, portMax: 9240, portPreferred: 9210),
    IPerfPublicServer(id: "bytel_tls_cubic", hostname: "tls.cubic.iperf.bytel.fr", name: "Toulouse CUBIC (Bouygues)", latitude: 43.6047, longitude: 1.4442, code: "TLS-CUBIC", countryCode: "FR", provider: .bouygues, portMin: 9200, portMax: 9240, portPreferred: 9214),
    IPerfPublicServer(id: "bytel_str_bbr", hostname: "str.bbr.iperf.bytel.fr", name: "Strasbourg BBR (Bouygues)", latitude: 48.5734, longitude: 7.7521, code: "STR-BBR", countryCode: "FR", provider: .bouygues, portMin: 9200, portMax: 9240, portPreferred: 9204),
    IPerfPublicServer(id: "bytel_str_cubic", hostname: "str.cubic.iperf.bytel.fr", name: "Strasbourg CUBIC (Bouygues)", latitude: 48.5734, longitude: 7.7521, code: "STR-CUBIC", countryCode: "FR", provider: .bouygues, portMin: 9200, portMax: 9240, portPreferred: 9203),
    IPerfPublicServer(id: "bytel_poi_bbr", hostname: "poi.bbr.iperf.bytel.fr", name: "Poitiers BBR (Bouygues)", latitude: 46.5802, longitude: 0.3404, code: "POI-BBR", countryCode: "FR", provider: .bouygues, portMin: 9200, portMax: 9240, portPreferred: 9210),
    IPerfPublicServer(id: "bytel_ren_bbr", hostname: "ren.bbr.iperf.bytel.fr", name: "Rennes BBR (Bouygues)", latitude: 48.1173, longitude: -1.6778, code: "REN-BBR", countryCode: "FR", provider: .bouygues, portMin: 9200, portMax: 9240, portPreferred: 9210),
    IPerfPublicServer(id: "bytel_ren_cubic", hostname: "ren.cubic.iperf.bytel.fr", name: "Rennes CUBIC (Bouygues)", latitude: 48.1173, longitude: -1.6778, code: "REN-CUBIC", countryCode: "FR", provider: .bouygues, portMin: 9200, portMax: 9240, portPreferred: 9208),
    IPerfPublicServer(id: "online_net", hostname: "ping.online.net", name: "Paris (Scaleway)", latitude: 48.8566, longitude: 2.3522, code: "SCW", countryCode: "FR", provider: .scaleway, portMin: 5200, portMax: 5209, portPreferred: 5202, linkGbps: 100),
    IPerfPublicServer(id: "online_net_iperf", hostname: "iperf.online.net", name: "Paris 100G (Scaleway)", latitude: 48.8566, longitude: 2.3522, code: "SCW-100G", countryCode: "FR", provider: .scaleway, portMin: 5200, portMax: 5209, portPreferred: 5202, linkGbps: 100),
    IPerfPublicServer(id: "online_net6", hostname: "ping6.online.net", name: "Paris IPv6 (Scaleway)", latitude: 48.8566, longitude: 2.3522, code: "SCW6", countryCode: "FR", provider: .scaleway, portMin: 5200, portMax: 5209, portPreferred: 5201, autoEligible: false, ipVersion: .ipv6, linkGbps: 100),
    IPerfPublicServer(id: "online_net_90ms", hostname: "ping-90ms.online.net", name: "Paris +90 ms (Scaleway, debug)", latitude: 48.8566, longitude: 2.3522, code: "SCW90", countryCode: "FR", provider: .scaleway, portMin: 5200, portMax: 5209, portPreferred: 5200, selectable: false, autoEligible: false, linkGbps: 100, syntheticLatencyMs: 90),
    IPerfPublicServer(id: "online_net6_90ms", hostname: "ping6-90ms.online.net", name: "Paris IPv6 +90 ms (Scaleway, debug)", latitude: 48.8566, longitude: 2.3522, code: "SCW690", countryCode: "FR", provider: .scaleway, portMin: 5200, portMax: 5209, portPreferred: 5201, selectable: false, autoEligible: false, ipVersion: .ipv6, linkGbps: 100, syntheticLatencyMs: 90),
    IPerfPublicServer(id: "online_net_ams", hostname: "ping-ams1.online.net", name: "Amsterdam (Scaleway)", latitude: 52.3676, longitude: 4.9041, code: "SCW-AMS", countryCode: "NL", provider: .scaleway, portMin: 5201, portMax: 5209, portPreferred: 5205, linkGbps: 10),
    IPerfPublicServer(id: "rbx", hostname: "rbx.proof.ovh.net", name: "Roubaix (OVH RBX)", latitude: 50.692, longitude: 3.178, code: "RBX", countryCode: "FR", provider: .ovh, portMin: 5201, portMax: 5210, portPreferred: 5201),
    IPerfPublicServer(id: "gra", hostname: "gra.proof.ovh.net", name: "Gravelines (OVH GRA)", latitude: 50.986, longitude: 2.124, code: "GRA", countryCode: "FR", provider: .ovh, portMin: 5201, portMax: 5210, portPreferred: 5201),
    IPerfPublicServer(id: "sbg", hostname: "sbg.proof.ovh.net", name: "Strasbourg (OVH SBG)", latitude: 48.573, longitude: 7.752, code: "SBG", countryCode: "FR", provider: .ovh, portMin: 5201, portMax: 5210, portPreferred: 5201),
    IPerfPublicServer(id: "bom", hostname: "bom.proof.ovh.net", name: "Mumbai (OVH YNM)", latitude: 19.076, longitude: 72.877, code: "YNM", countryCode: "IN", provider: .ovh, portMin: 5201, portMax: 5210, portPreferred: 5201, selectable: false, autoEligible: false),
    IPerfPublicServer(id: "ovh_par", hostname: "ipv4-par3-cch.speedtest.network.ovh.net", name: "Paris (OVH)", latitude: 48.8566, longitude: 2.3522, code: "PAR-OVH", countryCode: "FR", provider: .ovh, portMin: 5201, portMax: 5210, portPreferred: 5202, linkGbps: 2),
    IPerfPublicServer(id: "ovh_eri", hostname: "ipv4-lon1-eri.speedtest.network.ovh.net", name: "Londres (OVH ERI)", latitude: 51.48, longitude: 0.178, code: "ERI-OVH", countryCode: "GB", provider: .ovh, portMin: 5201, portMax: 5210, portPreferred: 5202, linkGbps: 5),
    IPerfPublicServer(id: "ovh_bhs", hostname: "ipv4-ymq1-bhs.speedtest.network.ovh.net", name: "Beauharnois (OVH BHS)", latitude: 45.3151, longitude: -73.8779, code: "BHS-OVH", countryCode: "CA", provider: .ovh, portMin: 5201, portMax: 5210, portPreferred: 5202, linkGbps: 4),
    IPerfPublicServer(id: "ovh_vin", hostname: "ipv4-was1-vin.speedtest.network.ovh.net", name: "Vint Hill (OVH VIN)", latitude: 38.7465, longitude: -77.6739, code: "VIN-OVH", countryCode: "US", provider: .ovh, portMin: 5201, portMax: 5210, portPreferred: 5202, linkGbps: 4),
    IPerfPublicServer(id: "ovh_hil", hostname: "ipv4-pdx1-hil.speedtest.network.ovh.net", name: "Hillsboro (OVH HIL)", latitude: 45.5229, longitude: -122.9898, code: "HIL-OVH", countryCode: "US", provider: .ovh, portMin: 5201, portMax: 5210, portPreferred: 5202, linkGbps: 4),
    IPerfPublicServer(id: "ovh_sgp", hostname: "ipv4-sin1-sgp.speedtest.network.ovh.net", name: "Singapour (OVH SGP)", latitude: 1.3521, longitude: 103.8198, code: "SGP-OVH", countryCode: "SG", provider: .ovh, portMin: 5201, portMax: 5210, portPreferred: 5202, linkGbps: 1),
    IPerfPublicServer(id: "ovh_syd", hostname: "ipv4-syd1-sy2.speedtest.network.ovh.net", name: "Sydney (OVH SYD)", latitude: -33.8688, longitude: 151.2093, code: "SYD-OVH", countryCode: "AU", provider: .ovh, portMin: 5201, portMax: 5210, portPreferred: 5202, linkGbps: 1),
    IPerfPublicServer(id: "milkywan_cbo", hostname: "speedtest.milkywan.fr", name: "Croissy-Beaubourg (MilkyWan)", latitude: 48.8412, longitude: 2.6724, code: "CBO", countryCode: "FR", provider: .milkywan, portMin: 9200, portMax: 9240, portPreferred: 9201, linkGbps: 40),
    IPerfPublicServer(id: "moji_paris", hostname: "iperf3.moji.fr", name: "Paris (Moji)", latitude: 48.8566, longitude: 2.3522, code: "MOJI", countryCode: "FR", provider: .moji, portMin: 5200, portMax: 5240, portPreferred: 5200, linkGbps: 100),
    IPerfPublicServer(id: "clouvider_fra", hostname: "fra.speedtest.clouvider.net", name: "Francfort (Clouvider)", latitude: 50.1109, longitude: 8.6821, code: "FRA-CLV", countryCode: "DE", provider: .clouvider, portMin: 5200, portMax: 5209, portPreferred: 5200, linkGbps: 10),
    IPerfPublicServer(id: "clouvider_ams", hostname: "ams.speedtest.clouvider.net", name: "Amsterdam (Clouvider)", latitude: 52.3676, longitude: 4.9041, code: "AMS-CLV", countryCode: "NL", provider: .clouvider, portMin: 5200, portMax: 5209, portPreferred: 5200, linkGbps: 10),
    IPerfPublicServer(id: "clouvider_lon", hostname: "lon.speedtest.clouvider.net", name: "Londres (Clouvider)", latitude: 51.5074, longitude: -0.1278, code: "LON-CLV", countryCode: "GB", provider: .clouvider, portMin: 5200, portMax: 5209, portPreferred: 5207, linkGbps: 10),
    IPerfPublicServer(id: "clouvider_man", hostname: "man.speedtest.clouvider.net", name: "Manchester (Clouvider)", latitude: 53.4808, longitude: -2.2426, code: "MAN-CLV", countryCode: "GB", provider: .clouvider, portMin: 5200, portMax: 5209, portPreferred: 5200, linkGbps: 10),
    IPerfPublicServer(id: "clouvider_ash", hostname: "ash.speedtest.clouvider.net", name: "Ashburn (Clouvider)", latitude: 39.0438, longitude: -77.4874, code: "ASH-CLV", countryCode: "US", provider: .clouvider, portMin: 5200, portMax: 5209, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "clouvider_atl", hostname: "atl.speedtest.clouvider.net", name: "Atlanta (Clouvider)", latitude: 33.749, longitude: -84.388, code: "ATL-CLV", countryCode: "US", provider: .clouvider, portMin: 5200, portMax: 5209, portPreferred: 5200, linkGbps: 10),
    IPerfPublicServer(id: "leaseweb_fra", hostname: "speedtest.fra1.de.leaseweb.net", name: "Francfort (Leaseweb)", latitude: 50.1109, longitude: 8.6821, code: "FRA-LSW", countryCode: "DE", provider: .leaseweb, portMin: 5201, portMax: 5210, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "leaseweb_lon", hostname: "speedtest.lon1.uk.leaseweb.net", name: "Londres (Leaseweb)", latitude: 51.5074, longitude: -0.1278, code: "LON-LSW", countryCode: "GB", provider: .leaseweb, portMin: 5202, portMax: 5210, portPreferred: 5202, linkGbps: 10),
    IPerfPublicServer(id: "leaseweb_mtl", hostname: "speedtest.mtl2.ca.leaseweb.net", name: "Montréal (Leaseweb)", latitude: 45.5017, longitude: -73.5673, code: "MTL-LSW", countryCode: "CA", provider: .leaseweb, portMin: 5201, portMax: 5210, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "leaseweb_mia", hostname: "speedtest.mia11.us.leaseweb.net", name: "Miami (Leaseweb)", latitude: 25.7617, longitude: -80.1918, code: "MIA-LSW", countryCode: "US", provider: .leaseweb, portMin: 5201, portMax: 5210, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "leaseweb_nyc", hostname: "speedtest.nyc1.us.leaseweb.net", name: "New York (Leaseweb)", latitude: 40.7128, longitude: -74.006, code: "NYC-LSW", countryCode: "US", provider: .leaseweb, portMin: 5201, portMax: 5210, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "leaseweb_wdc", hostname: "speedtest.wdc2.us.leaseweb.net", name: "Washington (Leaseweb)", latitude: 38.9072, longitude: -77.0369, code: "WDC-LSW", countryCode: "US", provider: .leaseweb, portMin: 5201, portMax: 5210, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "leaseweb_chi", hostname: "speedtest.chi11.us.leaseweb.net", name: "Chicago (Leaseweb)", latitude: 41.8781, longitude: -87.6298, code: "CHI-LSW", countryCode: "US", provider: .leaseweb, portMin: 5201, portMax: 5210, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "leaseweb_dal", hostname: "speedtest.dal13.us.leaseweb.net", name: "Dallas (Leaseweb)", latitude: 32.7767, longitude: -96.797, code: "DAL-LSW", countryCode: "US", provider: .leaseweb, portMin: 5201, portMax: 5210, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "leaseweb_phx", hostname: "speedtest.phx1.us.leaseweb.net", name: "Phoenix (Leaseweb)", latitude: 33.4484, longitude: -112.074, code: "PHX-LSW", countryCode: "US", provider: .leaseweb, portMin: 5201, portMax: 5210, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "leaseweb_lax", hostname: "speedtest.lax12.us.leaseweb.net", name: "Los Angeles (Leaseweb)", latitude: 34.0522, longitude: -118.2437, code: "LAX-LSW", countryCode: "US", provider: .leaseweb, portMin: 5201, portMax: 5210, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "leaseweb_sfo", hostname: "speedtest.sfo12.us.leaseweb.net", name: "San Francisco (Leaseweb)", latitude: 37.7749, longitude: -122.4194, code: "SFO-LSW", countryCode: "US", provider: .leaseweb, portMin: 5201, portMax: 5210, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "leaseweb_sea", hostname: "speedtest.sea11.us.leaseweb.net", name: "Seattle (Leaseweb)", latitude: 47.6062, longitude: -122.3321, code: "SEA-LSW", countryCode: "US", provider: .leaseweb, portMin: 5201, portMax: 5210, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "leaseweb_sin", hostname: "speedtest.sin1.sg.leaseweb.net", name: "Singapour (Leaseweb)", latitude: 1.3521, longitude: 103.8198, code: "SIN-LSW", countryCode: "SG", provider: .leaseweb, portMin: 5201, portMax: 5210, portPreferred: 5202, linkGbps: 10),
    IPerfPublicServer(id: "leaseweb_tyo", hostname: "speedtest.tyo11.jp.leaseweb.net", name: "Tokyo (Leaseweb)", latitude: 35.6762, longitude: 139.6503, code: "TYO-LSW", countryCode: "JP", provider: .leaseweb, portMin: 5201, portMax: 5210, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "leaseweb_syd", hostname: "speedtest.syd12.au.leaseweb.net", name: "Sydney (Leaseweb)", latitude: -33.8688, longitude: 151.2093, code: "SYD-LSW", countryCode: "AU", provider: .leaseweb, portMin: 5201, portMax: 5210, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "init7_ch", hostname: "speedtest.init7.net", name: "Winterthour (Init7)", latitude: 47.4989, longitude: 8.7286, code: "WIN-I7", countryCode: "CH", provider: .init7, portMin: 5201, portMax: 5204, portPreferred: 5202, linkGbps: 20),
    IPerfPublicServer(id: "pub_marseille", hostname: "138.199.14.66", name: "Marseille (POP public)", latitude: 43.2965, longitude: 5.3698, code: "MRS-PUB", countryCode: "FR", provider: .community, portMin: 5201, portMax: 5201, portPreferred: 5201, linkGbps: 20),
    IPerfPublicServer(id: "pub_paris", hostname: "185.93.2.193", name: "Paris (POP public)", latitude: 48.8566, longitude: 2.3522, code: "PAR-PUB", countryCode: "FR", provider: .community, portMin: 5201, portMax: 5201, portPreferred: 5201, linkGbps: 20),
    IPerfPublicServer(id: "pub_paris_30k", hostname: "96.45.42.156", name: "Paris (POP public 30k)", latitude: 48.8566, longitude: 2.3522, code: "PAR-30K", countryCode: "FR", provider: .community, portMin: 30001, portMax: 30009, portPreferred: 30001, linkGbps: 10),
    IPerfPublicServer(id: "pub_valbonne", hostname: "96.45.41.167", name: "Valbonne (POP public)", latitude: 43.6417, longitude: 7.0556, code: "VBN-PUB", countryCode: "FR", provider: .community, portMin: 30001, portMax: 30009, portPreferred: 30001, linkGbps: 10),
    IPerfPublicServer(id: "pub_liege", hostname: "185.3.160.57", name: "Liège (POP public)", latitude: 50.6326, longitude: 5.5797, code: "LGG-PUB", countryCode: "BE", provider: .community, portMin: 5201, portMax: 5240, portPreferred: 5201),
    IPerfPublicServer(id: "pub_bruxelles", hostname: "207.211.214.65", name: "Bruxelles (POP public)", latitude: 50.8503, longitude: 4.3517, code: "BRU-PUB", countryCode: "BE", provider: .community, portMin: 5201, portMax: 5201, portPreferred: 5201, linkGbps: 20),
    IPerfPublicServer(id: "pub_madrid", hostname: "185.93.3.50", name: "Madrid (POP public)", latitude: 40.4168, longitude: -3.7038, code: "MAD-PUB", countryCode: "ES", provider: .community, portMin: 5201, portMax: 5201, portPreferred: 5201, linkGbps: 20),
    IPerfPublicServer(id: "pub_schaffhouse", hostname: "speedtest.shinternet.ch", name: "Schaffhouse (SH Internet)", latitude: 47.696, longitude: 8.634, code: "SHA-PUB", countryCode: "CH", provider: .community, portMin: 5200, portMax: 5209, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "pub_zurich_iway", hostname: "speedtest.iway.ch", name: "Zurich (iway)", latitude: 47.3769, longitude: 8.5417, code: "ZRH-IWA", countryCode: "CH", provider: .community, portMin: 5201, portMax: 5201, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "pub_zurich", hostname: "89.187.165.1", name: "Zurich (POP public)", latitude: 47.3769, longitude: 8.5417, code: "ZRH-PUB", countryCode: "CH", provider: .community, portMin: 5201, portMax: 5201, portPreferred: 5201, linkGbps: 20),
    IPerfPublicServer(id: "pub_cscs", hostname: "t5.cscs.ch", name: "Zurich 100G (CSCS)", latitude: 47.3769, longitude: 8.5417, code: "ZRH-CSC", countryCode: "CH", provider: .community, portMin: 5201, portMax: 5203, portPreferred: 5201, linkGbps: 100),
    IPerfPublicServer(id: "pub_level66", hostname: "speedtest.level66.services", name: "Francfort (Level66)", latitude: 50.1109, longitude: 8.6821, code: "FRA-L66", countryCode: "DE", provider: .community, portMin: 5201, portMax: 5205, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "pub_wtnet", hostname: "speedtest.wtnet.de", name: "Norderstedt 40G (wtnet)", latitude: 53.706, longitude: 9.995, code: "NOR-WT", countryCode: "DE", provider: .community, portMin: 5200, portMax: 5209, portPreferred: 5205, linkGbps: 40),
    IPerfPublicServer(id: "pub_eranium", hostname: "iperf-ams-nl.eranium.net", name: "Amsterdam 100G (Eranium)", latitude: 52.3676, longitude: 4.9041, code: "AMS-ERA", countryCode: "NL", provider: .community, portMin: 5201, portMax: 5210, portPreferred: 5201, linkGbps: 100),
    IPerfPublicServer(id: "pub_as42831", hostname: "iperf.as42831.net", name: "Londres (AS42831)", latitude: 51.5074, longitude: -0.1278, code: "LON-4283", countryCode: "GB", provider: .community, portMin: 5300, portMax: 5400, portPreferred: 5300),
    IPerfPublicServer(id: "pub_arezzo", hostname: "it1.speedtest.aruba.it", name: "Arezzo (Aruba)", latitude: 43.4633, longitude: 11.8796, code: "ARZ-ARU", countryCode: "IT", provider: .community, portMin: 5201, portMax: 5201, portPreferred: 5201),
    IPerfPublicServer(id: "pub_rome", hostname: "speed-cb.dimensione.com", name: "Rome (Dimensione)", latitude: 41.9028, longitude: 12.4964, code: "ROM-DIM", countryCode: "IT", provider: .community, portMin: 5201, portMax: 5209, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "goco_mtl", hostname: "speedtest.goco.ca", name: "Montréal (GoCo)", latitude: 45.5017, longitude: -73.5673, code: "MTL-GOC", countryCode: "CA", provider: .community, portMin: 9203, portMax: 9240, portPreferred: 9204, linkGbps: 10),
    IPerfPublicServer(id: "pub_ottawa", hostname: "173.243.131.29", name: "Ottawa (POP public)", latitude: 45.4215, longitude: -75.6972, code: "OTT-PUB", countryCode: "CA", provider: .community, portMin: 30001, portMax: 30009, portPreferred: 30002, linkGbps: 10),
    IPerfPublicServer(id: "pub_toronto", hostname: "96.45.43.6", name: "Toronto (POP public)", latitude: 43.6532, longitude: -79.3832, code: "TOR-PUB", countryCode: "CA", provider: .community, portMin: 30001, portMax: 30009, portPreferred: 30002, linkGbps: 10),
    IPerfPublicServer(id: "pub_toronto_20g", hostname: "138.199.57.129", name: "Toronto 20G (POP public)", latitude: 43.6532, longitude: -79.3832, code: "TOR-20G", countryCode: "CA", provider: .community, portMin: 5201, portMax: 5201, portPreferred: 5201, selectable: false, autoEligible: false, linkGbps: 20),
    IPerfPublicServer(id: "pub_vancouver", hostname: "66.35.30.9", name: "Vancouver (POP public)", latitude: 49.2827, longitude: -123.1207, code: "VAN-PUB", countryCode: "CA", provider: .community, portMin: 30001, portMax: 30009, portPreferred: 30001, selectable: false, autoEligible: false, linkGbps: 10),
    IPerfPublicServer(id: "xplore_yyc", hostname: "yyc-speedtest.xplore.ca", name: "Calgary (Xplore)", latitude: 51.0447, longitude: -114.0719, code: "YYC-XPL", countryCode: "CA", provider: .community, portMin: 8070, portMax: 8071, portPreferred: 8070),
    IPerfPublicServer(id: "pub_alger", hostname: "41.110.39.130", name: "Alger (POP public)", latitude: 36.7538, longitude: 3.0588, code: "ALG-PUB", countryCode: "DZ", provider: .community, portMin: 5201, portMax: 5201, portPreferred: 5201, linkGbps: 10),
    IPerfPublicServer(id: "pub_luanda", hostname: "160.242.19.254", name: "Luanda (Paratus)", latitude: -8.839, longitude: 13.2894, code: "LAD-PAR", countryCode: "AO", provider: .community, portMin: 9210, portMax: 9240, portPreferred: 9210),
    IPerfPublicServer(id: "pub_istanbul", hostname: "156.146.52.1", name: "Istanbul (POP public)", latitude: 41.0082, longitude: 28.9784, code: "IST-PUB", countryCode: "TR", provider: .community, portMin: 5201, portMax: 5201, portPreferred: 5201, linkGbps: 20),
    IPerfPublicServer(id: "pub_telaviv", hostname: "169.150.202.193", name: "Tel Aviv (POP public)", latitude: 32.0853, longitude: 34.7818, code: "TLV-PUB", countryCode: "IL", provider: .community, portMin: 5201, portMax: 5201, portPreferred: 5201, linkGbps: 20),
    IPerfPublicServer(id: "pub_dubai", hostname: "69.48.238.200", name: "Dubaï (POP public)", latitude: 25.2048, longitude: 55.2708, code: "DXB-PUB", countryCode: "AE", provider: .community, portMin: 30001, portMax: 30009, portPreferred: 30001, linkGbps: 10),
    IPerfPublicServer(id: "pub_tachkent", hostname: "speedtest.uztelecom.uz", name: "Tachkent (Uztelecom)", latitude: 41.2995, longitude: 69.2401, code: "TAS-UZT", countryCode: "UZ", provider: .community, portMin: 5200, portMax: 5209, portPreferred: 5200, linkGbps: 10),
    IPerfPublicServer(id: "pub_santa_ana_ec", hostname: "speedtest.masnet.ec", name: "Santa Ana (MásNet)", latitude: -1.2167, longitude: -80.3833, code: "EC-MAS", countryCode: "EC", provider: .community, portMin: 5201, portMax: 5209, portPreferred: 5201, linkGbps: 1),
    IPerfPublicServer(id: "pub_auckland", hostname: "akl.linetest.nz", name: "Auckland (2degrees)", latitude: -36.8485, longitude: 174.7633, code: "AKL-2DG", countryCode: "NZ", provider: .community, portMin: 5301, portMax: 5309, portPreferred: 5301, linkGbps: 10),
    IPerfPublicServer(id: "telecom_mu", hostname: "197.227.12.18", name: "Maurice (Mauritius Telecom)", latitude: -20.2989, longitude: 57.4967, code: "MRU", countryCode: "MU", provider: .community, portMin: 5201, portMax: 5209, portPreferred: 5201),
    IPerfPublicServer(id: "flow_jm", hostname: "speedtest1.flowjamaica.com", name: "Jamaïque (Flow)", latitude: 17.95, longitude: -76.88, code: "JAM", countryCode: "JM", provider: .community, portMin: 5506, portMax: 5520, portPreferred: 5506, linkGbps: 1),
    IPerfPublicServer(id: "pub_miami", hostname: "195.181.162.195", name: "Miami (POP public)", latitude: 25.7617, longitude: -80.1918, code: "MIA-PUB", countryCode: "US", provider: .community, portMin: 5201, portMax: 5201, portPreferred: 5201, linkGbps: 20),
    IPerfPublicServer(id: "cw_panama", hostname: "speedtest1.cwpanama.net", name: "Panama (C&W)", latitude: 9.3547, longitude: -79.9, code: "PTY", countryCode: "PA", provider: .community, portMin: 5505, portMax: 5509, portPreferred: 5506, linkGbps: 1),
    IPerfPublicServer(id: "pub_saopaulo", hostname: "148.230.60.200", name: "São Paulo (POP public)", latitude: -23.5505, longitude: -46.6333, code: "SAO-PUB", countryCode: "BR", provider: .community, portMin: 30001, portMax: 30009, portPreferred: 30001, linkGbps: 10),
    IPerfPublicServer(id: "lagoon_nc", hostname: "speedtest.lagoon.nc", name: "Nouméa (Lagoon)", latitude: -22.2758, longitude: 166.458, code: "NOU", countryCode: "NC", provider: .community, portMin: 5202, portMax: 5210, portPreferred: 5202, linkGbps: 10),
]

class ConcurrencyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func testAndSet() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if flag { return true }
        flag = true
        return false
    }
}

/// Série de latences remplie depuis plusieurs files (connexions de flux iPerf3).
final class SpeedtestLatencyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [(rtt: Double, start: TimeInterval)] = []

    /// Garder chaque RTT avec son départ réel, même si les ouvertures sont irrégulières.
    @discardableResult
    func append(_ value: Double, sentAt start: TimeInterval) -> (values: [Double], starts: [TimeInterval]) {
        lock.withLock {
            storage.append((value, start))
            return (storage.map(\.rtt), storage.map(\.start))
        }
    }

    func reset() { lock.withLock { storage.removeAll(keepingCapacity: true) } }

    var values: [Double] { lock.withLock { storage.map(\.rtt) } }
}

class AtomicBool: @unchecked Sendable {
    private let lock = NSLock()
    private var val: Bool

    init(_ val: Bool) { self.val = val }

    var value: Bool {
        get {
            lock.lock(); defer { lock.unlock() }
            return val
        }
        set {
            lock.lock(); val = newValue; lock.unlock()
        }
    }
}

func haversineDistanceKm(from c1: Coordinates, to c2: Coordinates) -> Double {
    let lat1 = c1.latitude * .pi / 180.0
    let lon1 = c1.longitude * .pi / 180.0
    let lat2 = c2.latitude * .pi / 180.0
    let lon2 = c2.longitude * .pi / 180.0
    let dlat = lat2 - lat1
    let dlon = lon2 - lon1
    let a = sin(dlat / 2) * sin(dlat / 2) + cos(lat1) * cos(lat2) * sin(dlon / 2) * sin(dlon / 2)
    let c = 2 * atan2(sqrt(a), sqrt(1 - a))
    return 6371.0 * c
}

/// SPD-1 : après une première réception sous 100 Ko, un autre essai part une seule fois, et seulement si le
/// mode Auto peut encore changer de moteur. Sinon la valeur déjà mesurée est publiée.
func speedtestSlowRelaunches(isSlow: Bool, canRelaunch: Bool, secondTryStarted: Bool) -> Bool {
    isSlow && canRelaunch && !secondTryStarted
}

/// SPD-8 : centre du pays pour classer les serveurs quand la position manque. `nil` pour la France,
/// dont la liste par défaut est déjà celle de ses serveurs, et sans centre exploitable.
func speedtestMarketCentre(countryCode: String, mapCenter: [Double]) -> Coordinates? {
    guard countryCode.uppercased() != "FR", mapCenter.count >= 2,
          mapCenter[0].isFinite, mapCenter[1].isFinite,
          (-90...90).contains(mapCenter[0]), (-180...180).contains(mapCenter[1]) else { return nil }
    return Coordinates(latitude: mapCenter[0], longitude: mapCenter[1])
}

/// Mode Auto : le bord Cloudflare passe avant le serveur de tête s'il a 20 ms d'avance. Quand ce serveur
/// ne répond pas au ping (les POP Bouygues filtrent l'ICMP) et qu'on ne connaît ni position ni pays,
/// il n'y a rien à lui opposer : le bord Cloudflare, proche où qu'on soit, est préféré à un serveur
/// français peut-être à l'autre bout du monde (SPD-8).
func speedtestEdgeBeatsCandidate(edgeMs: Double, candidateMs: Double?, countryKnown: Bool) -> Bool {
    guard let candidateMs else { return !countryKnown }
    return edgeMs + CloudflareSpeedtestConfig.autoAdvantageMs < candidateMs
}

func iperfServersSortedByDistance(
    from location: Coordinates?,
    servers: [IPerfPublicServer] = activeIPerfServers
) -> [IPerfPublicServer] {
    let automaticServers = servers.filter(\.autoEligible)
    guard let location else {
        // Sans GPS : ordre de repli déterministe. Les POPs non éligibles (IPv6-only,
        // mires synthétiques, POP désactivé côté serveur) ont déjà été exclus.
        let preferred = [
            "paris.bbr.iperf.bytel.fr",
            "speedtest.milkywan.fr",
            "ping.online.net",
            "lyo.bbr.iperf.bytel.fr",
            "paris.cubic.iperf.bytel.fr",
            "gra.proof.ovh.net",
            "rbx.proof.ovh.net",
            "sbg.proof.ovh.net",
        ]
        return automaticServers.sorted { a, b in
            let ia = preferred.firstIndex(of: a.hostname) ?? 99
            let ib = preferred.firstIndex(of: b.hostname) ?? 99
            if ia != ib { return ia < ib }
            if a.autoPenaltyKm != b.autoPenaltyKm { return a.autoPenaltyKm < b.autoPenaltyKm }
            return a.name < b.name
        }
    }
    // L'index d'origine départage explicitement les égalités : le classement reste
    // déterministe même pour deux POPs co-localisés.
    return automaticServers.enumerated().sorted { lhs, rhs in
        let d1 = haversineDistanceKm(
            from: location,
            to: Coordinates(latitude: lhs.element.latitude, longitude: lhs.element.longitude)
        ) + lhs.element.autoPenaltyKm
        let d2 = haversineDistanceKm(
            from: location,
            to: Coordinates(latitude: rhs.element.latitude, longitude: rhs.element.longitude)
        ) + rhs.element.autoPenaltyKm
        return d1 == d2 ? lhs.offset < rhs.offset : d1 < d2
    }.map(\.element)
}

func findClosestIPerfServer(
    to location: Coordinates?,
    servers: [IPerfPublicServer] = activeIPerfServers
) -> IPerfPublicServer {
    iperfServersSortedByDistance(from: location, servers: servers).first
        ?? iperfPublicServers.first(where: \.autoEligible)
        ?? iperfPublicServers[0]
}

/// Résout uniquement un choix manuel réellement autorisé par le catalogue actif.
/// `nil` signifie que la cible a disparu ou a été désactivée : l'appelant doit
/// annoncer son repli, jamais faire croire qu'elle a été honorée.
func selectableIPerfServer(
    for target: SpeedtestDownloadTarget,
    location: Coordinates?,
    catalogId: String? = nil,
    servers: [IPerfPublicServer] = activeIPerfServers
) -> IPerfPublicServer? {
    // 1. POP choisi dans le catalogue distant. Il n'a pas forcément de cas d'enum :
    //    c'est précisément ce qui permet à l'API d'introduire un serveur sans
    //    attendre une mise à jour de l'app.
    if target.migrated == .iperfCatalog,
       let catalogId,
       let server = servers.first(where: { $0.id == catalogId && $0.selectable }) {
        return server
    }
    // 2. Les ids de catalogue et les rawValues de cible partagent le même espace de
    //    noms (aligné avec Android) : quand le catalogue connaît la cible demandée,
    //    c'est LUI qui fait foi — ports corrigés compris — et non la table en dur.
    if let server = servers.first(where: { $0.id == target.migrated.rawValue && $0.selectable }) {
        return server
    }
    // 3. Table historique, pour les cibles qu'aucun catalogue ne décrit encore.
    let host: String?
    switch target.migrated {
    case .rbx: host = "rbx.proof.ovh.net"
    case .sbg: host = "sbg.proof.ovh.net"
    case .gra: host = "gra.proof.ovh.net"
    case .bom: host = "bom.proof.ovh.net"
    // Branche désormais INATTEIGNABLE : `.us` migre vers `.hybridAuto` depuis que
    // `proof.ovh.us` est mort. Conservée pour l'exhaustivité du switch, qui refuse
    // qu'on oublie un cas — c'est ce filet qui a rendu visibles les deux POPs
    // nord-américains manquants ci-dessous.
    case .us: host = "proof.ovh.us"
    case .clouviderAsh: host = "ash.speedtest.clouvider.net"
    case .leasewebMtl: host = "speedtest.mtl2.ca.leaseweb.net"
    case .bytelParisBbr: host = "paris.bbr.iperf.bytel.fr"
    case .bytelParisCubic: host = "paris.cubic.iperf.bytel.fr"
    case .bytelMrsBbr: host = "mrs.bbr.iperf.bytel.fr"
    case .bytelMrsCubic: host = "mrs.cubic.iperf.bytel.fr"
    case .bytelLyoBbr: host = "lyo.bbr.iperf.bytel.fr"
    case .bytelLyoCubic: host = "lyo.cubic.iperf.bytel.fr"
    case .bytelTlsBbr: host = "tls.bbr.iperf.bytel.fr"
    case .bytelTlsCubic: host = "tls.cubic.iperf.bytel.fr"
    case .bytelStrBbr: host = "str.bbr.iperf.bytel.fr"
    case .bytelStrCubic: host = "str.cubic.iperf.bytel.fr"
    case .bytelPoiBbr: host = "poi.bbr.iperf.bytel.fr"
    case .bytelRenBbr: host = "ren.bbr.iperf.bytel.fr"
    case .bytelRenCubic: host = "ren.cubic.iperf.bytel.fr"
    case .onlineNet: host = "ping.online.net"
    case .onlineNet6: host = "ping6.online.net"
    case .onlineNet90ms: host = "ping-90ms.online.net"
    case .onlineNet6_90ms: host = "ping6-90ms.online.net"
    case .milkywan: host = "speedtest.milkywan.fr"
    case .mojiParis: host = "iperf3.moji.fr"
    case .clouviderFra: host = "fra.speedtest.clouvider.net"
    case .clouviderAms: host = "ams.speedtest.clouvider.net"
    case .clouviderLon: host = "lon.speedtest.clouvider.net"
    case .clouviderMan: host = "man.speedtest.clouvider.net"
    case .leasewebFra: host = "speedtest.fra1.de.leaseweb.net"
    case .init7: host = "speedtest.init7.net"
    // .cloudflare n'est pas un serveur iPerf3 : le moteur HTTPS est choisi en
    // amont dans run(). `.iperfCatalog` sans id résolvable, ou une cible héritée
    // disparue du catalogue, renvoie `nil` afin que l'appelant annonce le repli.
    case .hybridAuto, .cloudflare, .libreSpeed, .iperfCatalog, .bytelPoiCubic, .bhs, .cloudflareR2, .awsCloudFront, .vpsInternal:
        host = nil
    }
    if let host, let server = servers.first(where: { $0.hostname == host && $0.selectable }) {
        return server
    }
    return nil
}

/// Compatibilité des appelants historiques : cible explicite si elle existe,
/// sinon premier candidat Auto du snapshot fourni.
func selectIPerfServer(
    for target: SpeedtestDownloadTarget,
    location: Coordinates?,
    catalogId: String? = nil,
    servers: [IPerfPublicServer] = activeIPerfServers
) -> IPerfPublicServer {
    selectableIPerfServer(
        for: target,
        location: location,
        catalogId: catalogId,
        servers: servers
    ) ?? findClosestIPerfServer(to: location, servers: servers)
}

struct IPerfLatencyCandidate: Sendable, Equatable {
    let server: IPerfPublicServer
    let latencyMs: Double?
    let sourceOrder: Int
}

/// Les observations réelles passent avant les échecs ; une égalité conserve
/// l'ordre géographique initial.
func rankIPerfLatencyCandidates(_ candidates: [IPerfLatencyCandidate]) -> [IPerfLatencyCandidate] {
    candidates.sorted { lhs, rhs in
        let l = lhs.latencyMs.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let r = rhs.latencyMs.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        switch (l, r) {
        case let (left?, right?):
            return left == right ? lhs.sourceOrder < rhs.sourceOrder : left < right
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            return lhs.sourceOrder < rhs.sourceOrder
        }
    }
}

/// Ordre Auto : la distance d'abord, l'ICMP ensuite là où il répond. Les POPs
/// mesurés se classent entre eux par latence dans les places qu'ils occupent ; un
/// POP qui filtre l'ICMP (tous les Bouygues) garde sa place géographique au lieu de
/// reculer derrière un POP plus lointain qui, lui, répond.
func rankIPerfAutoCandidates(_ candidates: [IPerfLatencyCandidate]) -> [IPerfLatencyCandidate] {
    func isMeasured(_ candidate: IPerfLatencyCandidate) -> Bool {
        candidate.latencyMs.map { $0.isFinite && $0 >= 0 } ?? false
    }
    let byDistance = candidates.sorted { $0.sourceOrder < $1.sourceOrder }
    var measured = rankIPerfLatencyCandidates(byDistance.filter(isMeasured)).makeIterator()
    return byDistance.map { isMeasured($0) ? measured.next() ?? $0 : $0 }
}

func iperfAutoCandidateShortlist(
    from location: Coordinates?,
    servers: [IPerfPublicServer] = activeIPerfServers,
    limit: Int = 4,
    excludingHostnames: Set<String> = []
) -> [IPerfPublicServer] {
    guard limit > 0 else { return [] }
    return Array(
        iperfServersSortedByDistance(from: location, servers: servers)
            .lazy
            .filter { !excludingHostnames.contains($0.hostname) }
            .prefix(limit)
    )
}

struct IPerfEndpoint: Sendable {
    let port: UInt16
    /// Ports qui ont déjà mesuré (le dernier bon port), essayés juste après `port`
    /// et préférés pour l'upload.
    let openPorts: [UInt16]

    init(port: UInt16, openPorts: [UInt16] = []) {
        self.port = port
        self.openPorts = openPorts
    }
}

/// Mémoire courte des VRAIS tests, positive ET négative : le dernier port qui a
/// mesuré, ou `nil` quand aucun port n'a pu mesurer (le POP est alors écarté, et
/// Auto passe au suivant sans le réessayer à chaque itération du Drive Test).
///
/// L'échec est mis en cache plus longtemps que le succès : un serveur injoignable
/// le reste, alors qu'un port ouvert peut se remplir.
actor IPerfEndpointCache {
    static let shared = IPerfEndpointCache()

    private struct Entry {
        let endpoint: IPerfEndpoint?
        let expiry: Date
    }

    private var entries: [String: Entry] = [:]
    /// Hôtes qui n'ont renvoyé aucun écho ICMP : les POP iPerf Bouygues filtrent
    /// l'ICMP. Sans cette mémoire, chaque test repayait la série perdue avant de
    /// prendre la latence sur les connexions du test.
    private var icmpSilentHosts: [String: Date] = [:]
    private var networkSignature: String?
    private static let successTTL: TimeInterval = 600   // 10 min
    private static let failureTTL: TimeInterval = 900   // 15 min

    /// La configuration de ports fait partie de l'identité de cache. Le catalogue
    /// distant peut corriger une plage ou un port préféré sans changer le hostname ;
    /// réutiliser alors l'ancien résultat ferait mesurer (ou déclarer indisponible)
    /// un endpoint qui n'appartient plus à la révision active.
    private static func key(for server: IPerfPublicServer) -> String {
        "\(server.hostname.lowercased())|\(server.portMin)-\(server.portMax)|\(server.portPreferred)|\(server.ipVersion.rawValue)"
    }

    /// Le réseau a changé (cellulaire ↔ WiFi, changement d'opérateur, itinérance) :
    /// ce qui était injoignable peut très bien répondre maintenant. Appelé une fois
    /// au début de chaque test plutôt que dispersé dans les appelants.
    func invalidateIfNetworkChanged(_ signature: String) {
        guard networkSignature != signature else { return }
        networkSignature = signature
        entries.removeAll()
        icmpSilentHosts.removeAll()
    }

    func isICMPSilent(_ hostname: String) -> Bool {
        let key = hostname.lowercased()
        guard let expiry = icmpSilentHosts[key] else { return false }
        guard expiry > Date() else { icmpSilentHosts[key] = nil; return false }
        return true
    }

    func markICMPSilent(_ hostname: String) {
        icmpSilentHosts[hostname.lowercased()] = Date().addingTimeInterval(Self.failureTTL)
    }

    func cached(_ server: IPerfPublicServer) -> IPerfEndpoint?? {
        let key = Self.key(for: server)
        guard let entry = entries[key] else { return nil }
        guard entry.expiry > Date() else { entries[key] = nil; return nil }
        return .some(entry.endpoint)
    }

    func store(_ endpoint: IPerfEndpoint?, for server: IPerfPublicServer) {
        let ttl = endpoint == nil ? Self.failureTTL : Self.successTTL
        entries[Self.key(for: server)] = Entry(
            endpoint: endpoint,
            expiry: Date().addingTimeInterval(ttl)
        )
    }

    /// Oublie l'endpoint mémorisé pour cet hôte, pour forcer un nouveau sondage.
    ///
    /// Nécessaire en rafale : le port retenu est mis en cache 10 min, mais un démon
    /// iPerf3 public est souvent MONO-SLOT. Le test suivant, lancé moins d'une seconde
    /// après, rejouait donc le même port encore occupé → `ACCESS_DENIED` → repli
    /// Cloudflare dégradé, à répétition. C'est ce qui donnait « le premier test donne
    /// un vrai chiffre, les suivants non ».
    func invalidate(_ hostname: String) {
        let prefix = "\(hostname.lowercased())|"
        for key in entries.keys.filter({ $0.hasPrefix(prefix) }) {
            entries[key] = nil
        }
    }

    func invalidateAll() {
        entries.removeAll()
        icmpSilentHosts.removeAll()
        networkSignature = nil
    }
}

/// Ports à essayer pour un POP, SANS AUCUNE connexion : `portPreferred` puis le
/// dernier port qui a mesuré. `nil` quand un vrai test récent n'a abouti sur aucun
/// port.
///
/// L'ancien sondage ouvrait jusqu'à 18 connexions TCP vides par serveur. Un démon
/// iPerf3 mono-place prend chacune pour un client et refuse ensuite le port un court
/// instant (mesuré par le backend le 19/10) : la sonde gênait le test qui la suivait,
/// et ceux des autres utilisateurs du POP. Elle ne validait de toute façon que le
/// connect TCP — un port muet la passait. Refus, occupation et silence sont gérés par
/// `runIPerf3WithPortFallback`, au moment du vrai test.
func resolveIPerfEndpoint(for server: IPerfPublicServer) async -> IPerfEndpoint? {
    guard let hit = await IPerfEndpointCache.shared.cached(server) else {
        return IPerfEndpoint(port: server.portPreferred)
    }
    guard let lastGood = hit?.port else { return nil }
    return IPerfEndpoint(
        port: server.portPreferred,
        openPorts: lastGood == server.portPreferred ? [] : [lastGood]
    )
}

/// Ordre du port-walk après l'échec du port préféré : les ports déjà connus (le
/// dernier qui a mesuré), puis les voisins, sans doublon ni le port préféré.
func iperfFallbackPortOrder(preferred: UInt16, known: [UInt16], siblings: [UInt16]) -> [UInt16] {
    var seen: Set<UInt16> = [preferred]
    return (known + siblings).filter { seen.insert($0).inserted }
}

/// Les voisins immédiats priment sur le début d'une très grande plage.
/// Les ports connus restent prioritaires, y compris pour l'envoi après le DL.
func iperfSessionPorts(preferred: UInt16, known: [UInt16], min lo: UInt16, max hi: UInt16) -> [UInt16] {
    guard lo > 0, lo <= hi, (lo...hi).contains(preferred) else { return [] }
    let neighbors = [Int(preferred) + 1, Int(preferred) - 1].compactMap { UInt16(exactly: $0) }
    let siblings = iperfSiblingCandidatePorts(preferred: preferred, min: lo, max: hi)
    return [preferred] + iperfFallbackPortOrder(
        preferred: preferred, known: known, siblings: neighbors + siblings
    ).filter { (lo...hi).contains($0) }
}

private let iperfPortSamplingThreshold = 15
private let iperfPortSampleMax = 18
private let iperfPortNeighborRadius = 4
private let iperfPortRangePrefix = 4

/// Ports de découverte bornés. Sur une plage large, le port annoncé et ses
/// voisins immédiats passent avant quelques bornes et points répartis.
///
/// L'ancien stride 9200/9203/9206 sautait 9202 et 9204, seuls ports réellement
/// actifs sur certains POP Bouygues.
func iperfDiscoveryPorts(
    min portMin: UInt16,
    max portMax: UInt16,
    preferred: UInt16? = nil
) -> [UInt16] {
    let lo = Swift.min(portMin, portMax)
    let hi = Swift.max(portMin, portMax)
    let all = Array(lo...hi)
    guard all.count > iperfPortSamplingThreshold + 1 else { return all }
    return prioritizedWideIPerfPortSample(min: lo, max: hi, preferred: preferred).sorted()
}

private func prioritizedWideIPerfPortSample(
    min portMin: UInt16,
    max portMax: UInt16,
    preferred: UInt16?
) -> [UInt16] {
    let lo = Int(Swift.min(portMin, portMax))
    let hi = Int(Swift.max(portMin, portMax))
    let requested = preferred.map(Int.init)
    let anchor = requested.flatMap { (lo...hi).contains($0) ? $0 : nil } ?? lo
    var sample: [UInt16] = []
    var seen = Set<UInt16>()

    func add(_ candidate: Int) {
        guard sample.count < iperfPortSampleMax, (lo...hi).contains(candidate) else { return }
        let port = UInt16(candidate)
        if seen.insert(port).inserted { sample.append(port) }
    }

    add(anchor)
    for offset in 1...iperfPortNeighborRadius {
        add(anchor - offset)
        add(anchor + offset)
    }
    for port in lo...Swift.min(hi, lo + iperfPortRangePrefix - 1) { add(port) }
    add(hi)

    let span = hi - lo
    for index in 1..<iperfPortSampleMax {
        add(lo + (span * index) / iperfPortSampleMax)
    }
    return sample
}

func iperfSiblingCandidatePorts(
    preferred: UInt16,
    min portMin: UInt16,
    max portMax: UInt16
) -> [UInt16] {
    let lo = Swift.min(portMin, portMax)
    let hi = Swift.max(portMin, portMax)
    let siblings = Array(lo...hi).filter { $0 != preferred }
    guard siblings.count > iperfPortSamplingThreshold else { return siblings }
    return prioritizedWideIPerfPortSample(min: lo, max: hi, preferred: preferred)
        .filter { $0 != preferred }
}

/// Un refus (RST) ne fait PAS échouer une `NWConnection` : elle passe en `.waiting`
/// et réessaie au prochain changement de chemin. Pour un connect iPerf3 c'est
/// pourtant une réponse définitive — attendre le délai (5 s) ne faisait que retarder
/// le passage au port suivant.
/// Les autres attentes (pas de réseau, pas de route) gardent leur délai.
/// Connexion refusée tout de suite (RST), avec le temps écoulé jusqu'au refus.
struct SpeedtestTCPRefusal: Error {
    let elapsedMs: Double
}

/// Aller-retour d'une sonde sous charge vers un serveur iPerf3 : une connexion
/// acceptée OU refusée compte, seul le silence est perdu (choix d'Alexandre, 09/11).
/// Le refus vient du noyau du serveur, à la même distance : à Lyon (Bouygues), 9240
/// n'a pas de démon et refuse en 7,6 ms médians quand 9200 accepte en 7,4 ms
/// (10 essais depuis le Mac, 09/11). Sans ça, ce POP ne donnait aucune latence
/// sous charge. Un port refusé n'occupe en plus aucun démon.
func iperfLoadedConnectRttMs(
    tcpProbe: SpeedtestTCPProbing, host: String, port: UInt16,
    timeoutSeconds: TimeInterval = SpeedtestEngineConfig.pingTimeoutSeconds
) async -> Double? {
    do {
        return try await tcpProbe.connectLatencyMs(host: host, port: port, timeoutSeconds: timeoutSeconds)
    } catch let refusal as SpeedtestTCPRefusal {
        return refusal.elapsedMs
    } catch {
        return nil
    }
}

func isImmediateConnectRefusal(_ error: NWError) -> Bool {
    if case .posix(let code) = error, code == .ECONNREFUSED { return true }
    return false
}

func iperfTCPParameters() -> NWParameters {
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    tcp.enableKeepalive = false
    tcp.connectionTimeout = 3
    let params = NWParameters(tls: nil, tcp: tcp)
    params.serviceClass = .responsiveData
    params.allowLocalEndpointReuse = true
    return params
}

/// Erreurs transport / serveur iPerf qu'on peut retenter (autre port / moins de flux).
/// Inclut explicitement ECONNRESET (54) — cause n°1 des UL vides sur POP publics.
func isRetryableIPerfTransportError(_ error: Error) -> Bool {
    if let e = error as? IPerf3Error { return e.isRetryable }
    if let nw = error as? NWError {
        switch nw {
        case .posix(let code):
            switch code {
            case .ECONNRESET, .ECONNREFUSED, .ETIMEDOUT, .ENETDOWN,
                 .EHOSTUNREACH, .ENETUNREACH, .EPIPE, .ECONNABORTED:
                return true
            default:
                break
            }
        case .dns:
            return true
        default:
            break
        }
    }
    let desc = (error as NSError).localizedDescription.lowercased()
    return desc.contains("reset")
        || desc.contains("refused")
        || desc.contains("timed out")
        || desc.contains("timeout")
        || desc.contains("network is down")
        || desc.contains("broken pipe")
        || desc.contains("aborted")
        || desc.contains("socket is not connected")
}

/// Port voisin public (hors classe service) — tests / helpers.
///
/// Sert à choisir un port de DONNÉES de repli (l'upload, qui ne peut pas réutiliser
/// le port du download).
func iperfSiblingPort(preferred: UInt16, min portMin: UInt16, max portMax: UInt16) -> UInt16 {
    let lo = min(portMin, portMax)
    let hi = max(portMin, portMax)
    guard hi > lo else { return preferred }
    if preferred < hi { return preferred &+ 1 }
    return lo
}

private func connectNW(_ connection: NWConnection, queue: DispatchQueue, timeoutSeconds: TimeInterval) async throws {
    let gate = ConcurrencyGate()
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if !gate.testAndSet() { continuation.resume() }
            case .failed(let error):
                if !gate.testAndSet() { continuation.resume(throwing: error) }
            case .waiting(let error):
                if isImmediateConnectRefusal(error), !gate.testAndSet() {
                    connection.cancel()
                    continuation.resume(throwing: error)
                }
            case .cancelled:
                if !gate.testAndSet() {
                    continuation.resume(throwing: IPerf3Error.cancelled)
                }
            default:
                break
            }
        }
        queue.asyncAfter(deadline: .now() + timeoutSeconds) {
            if !gate.testAndSet() {
                connection.cancel()
                continuation.resume(throwing: IPerf3Error.timeout)
            }
        }
        connection.start(queue: queue)
    }
}

private func sendNW(_ connection: NWConnection, _ data: Data) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        connection.send(content: data, completion: .contentProcessed { error in
            if let error { continuation.resume(throwing: error) }
            else { continuation.resume() }
        })
    }
}

private func readExactNW(_ connection: NWConnection, count: Int, timeoutSeconds: TimeInterval = 30) async throws -> Data {
    var buffer = Data()
    buffer.reserveCapacity(count)
    let deadline = speedtestMonotonicSeconds() + timeoutSeconds
    while buffer.count < count {
        let remaining = count - buffer.count
        let remainingTime = deadline - speedtestMonotonicSeconds()
        guard remainingTime > 0 else { throw IPerf3Error.timeout }
        let alreadyRead = buffer.count
        let chunk: Data = try await withCheckedThrowingContinuation { continuation in
            let gate = ConcurrencyGate()
            // Échéance ferme : un serveur qui accepte le TCP puis se tait ne
            // doit pas suspendre la boucle de contrôle indéfiniment. Le gate
            // absorbe la complétion tardive du receive.
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + remainingTime) {
                if !gate.testAndSet() {
                    continuation.resume(throwing: IPerf3Error.timeout)
                }
            }
            connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { data, _, isComplete, error in
                if !gate.testAndSet() {
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else if isComplete {
                        continuation.resume(throwing: IPerf3Error.connectionClosed(got: alreadyRead, expected: count))
                    } else {
                        continuation.resume(throwing: IPerf3Error.emptyRead)
                    }
                }
            }
        }
        buffer.append(chunk)
    }
    return buffer
}

class ProgressState: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var lastBytes = 0
    private(set) var lastTime = 0.0

    func interval(bytes: Int, time: Double) -> (start: Double, end: Double, bytes: Int)? {
        lock.lock(); defer { lock.unlock() }
        guard bytes >= lastBytes, time > lastTime else { return nil }
        let result = (start: lastTime, end: time, bytes: bytes - lastBytes)
        lastBytes = bytes; lastTime = time
        return result
    }
    func update(bytes: Int, time: Double) -> Int { interval(bytes: bytes, time: time)?.bytes ?? 0 }
    func reset() { lock.lock(); lastBytes = 0; lastTime = 0; lock.unlock() }
}

private func speedtestMonotonicSeconds() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

class SafeCounter: @unchecked Sendable {
    struct TimedSnapshot: Sendable { let timestamp: TimeInterval; let bytes: Int }
    private let lock = NSLock()
    private var bytes: Int = 0
    private var closedSnapshot: TimedSnapshot?
    private var baselineSnapshot: TimedSnapshot?
    private let onDelta: (@Sendable (Int) -> Void)?

    init(onDelta: (@Sendable (Int) -> Void)? = nil) { self.onDelta = onDelta }

    func add(_ count: Int) {
        lock.lock()
        // The sender also uses this type for its in-flight slot count: decrements
        // must release slots. Measurement counters only receive positive bytes.
        bytes = max(0, bytes + count)
        if count > 0 { onDelta?(count) }
        lock.unlock()
    }
    var value: Int {
        lock.lock(); defer { lock.unlock() }
        return closedSnapshot?.bytes ?? bytes
    }
    var trafficValue: Int {
        lock.lock(); defer { lock.unlock() }
        return bytes
    }
    func snapshot() -> Int { value }
    func timedSnapshot() -> TimedSnapshot {
        lock.lock(); defer { lock.unlock() }
        return closedSnapshot ?? TimedSnapshot(timestamp: speedtestMonotonicSeconds(), bytes: bytes)
    }
    func markMeasurementStart() -> TimedSnapshot {
        lock.lock(); defer { lock.unlock() }
        if let baselineSnapshot { return baselineSnapshot }
        let snapshot = TimedSnapshot(timestamp: speedtestMonotonicSeconds(), bytes: bytes)
        baselineSnapshot = snapshot
        return snapshot
    }
    var measurementStart: TimedSnapshot? {
        lock.lock(); defer { lock.unlock() }
        return baselineSnapshot
    }
    func close() -> TimedSnapshot {
        lock.lock(); defer { lock.unlock() }
        if let closedSnapshot { return closedSnapshot }
        let snapshot = TimedSnapshot(timestamp: speedtestMonotonicSeconds(), bytes: bytes)
        closedSnapshot = snapshot
        return snapshot
    }
}

/// Separate display windows for warmup and useful bytes. The useful window and
/// its smoothing always start at the observed measurement boundary. Warmup upload
/// writes can fill local TCP buffers, so their rate is not shown as throughput.
final class SpeedtestPhaseLiveSampler: Sendable {
    private let warmupSampler: SpeedtestLiveSampler
    private let usefulSampler: SpeedtestLiveSampler
    private let showsWarmupRate: Bool

    /// `countsTraffic: false` quand le trafic est déjà compté ailleurs (envoi HTTPS).
    init(showsWarmupRate: Bool, smoothing: Double = 0.35, smoothBatchedWrites: Bool = false, countsTraffic: Bool = true) {
        self.showsWarmupRate = showsWarmupRate
        warmupSampler = SpeedtestLiveSampler(smoothing: smoothing, countsTraffic: countsTraffic)
        usefulSampler = SpeedtestLiveSampler(smoothing: smoothing, smoothBatchedWrites: smoothBatchedWrites,
                                             countsTraffic: countsTraffic)
    }

    func reset() { warmupSampler.reset(); usefulSampler.reset() }

    func observeWarmup(totalBytes: Int, elapsedMs: Double) -> Double {
        // Keep traffic accounting, including the observed closing warmup snapshot.
        let rate = warmupSampler.observe(totalBytes: totalBytes, elapsedMs: elapsedMs)
        return showsWarmupRate ? rate : 0
    }

    func observeUseful(totalBytes: Int, elapsedMs: Double) -> Double {
        usefulSampler.observe(totalBytes: totalBytes, elapsedMs: elapsedMs)
    }
}

// MARK: - Tentatives iPerf3 (IPERF-2)

/// Un port essayé pour une étape, tel que le serveur le recense (contrat IPERF-2,
/// `POST /api/speedtest/attempts`) : de quoi repérer un port qui refuse ou un POP
/// saturé, sans rien qui désigne la personne ni son réseau.
struct IPerfAttempt: Encodable, Equatable, Sendable {
    enum Stage: String, Encodable, Sendable { case dns, connect, handshake, download, upload }
    enum Outcome: String, Encodable, Sendable { case ok, fail }
    enum Code: String, Encodable, Sendable {
        case refused, busy, timeout, mute, reset, other
        case dnsError = "dns_error"
    }

    let serverId: String
    let port: Int
    let stage: Stage
    let outcome: Outcome
    /// Absent quand `outcome == .ok`.
    let code: Code?
    let durationMs: Int

    /// Où une tentative s'est arrêtée, et pourquoi. Les définitions des codes sont
    /// celles du contrat, communes à iOS et Android.
    static func classify(
        _ error: Error?, reached: IPerfAttemptProgress.Reached, sawBytes: Bool, isDownload: Bool
    ) -> (Stage, Outcome, Code?) {
        let transfer: Stage = isDownload ? .download : .upload
        guard let error else { return (transfer, .ok, nil) }
        if let nw = error as? NWError, case .dns = nw { return (.dns, .fail, .dnsError) }
        let posix: POSIXErrorCode? = {
            if let nw = error as? NWError, case .posix(let code) = nw { return code }
            return nil
        }()
        let isTimeout = (error as? IPerf3Error).map { if case .timeout = $0 { return true } else { return false } } ?? false
            || posix == .ETIMEDOUT
        let isReset: Bool = {
            if posix == .ECONNRESET || posix == .EPIPE || posix == .ECONNABORTED { return true }
            switch error as? IPerf3Error {
            case .connectionClosed, .emptyRead: return true
            default: return false
            }
        }()
        switch reached {
        case .none:
            if posix == .ECONNREFUSED { return (.connect, .fail, .refused) }
            if isTimeout { return (.connect, .fail, .timeout) }
            return (.connect, .fail, isReset ? .reset : .other)
        case .connected:
            if case .accessDenied? = error as? IPerf3Error { return (.handshake, .fail, .busy) }
            if isTimeout { return (.handshake, .fail, .timeout) }
            return (.handshake, .fail, isReset ? .reset : .other)
        case .running:
            if !sawBytes { return (transfer, .fail, .mute) }
            return (transfer, .fail, isReset ? .reset : .other)
        }
    }
}

/// Jusqu'où une tentative est allée, renseigné par `IPerf3Runner` au fil du
/// protocole.
final class IPerfAttemptProgress: @unchecked Sendable {
    enum Reached: Int, Sendable { case none, connected, running }

    private let state = OSAllocatedUnfairLock(initialState: (reached: Reached.none, sawBytes: false))

    func reach(_ step: Reached) {
        state.withLock { if step.rawValue > $0.reached.rawValue { $0.reached = step } }
    }

    func sawBytes() {
        state.withLock { $0.sawBytes = true }
    }

    var snapshot: (reached: Reached, sawBytes: Bool) {
        state.withLock { ($0.reached, $0.sawBytes) }
    }
}

/// Les tentatives d'un test, dans l'ordre d'essai.
final class IPerfAttemptLog: @unchecked Sendable {
    private let entries = OSAllocatedUnfairLock(initialState: [IPerfAttempt]())

    func append(_ attempt: IPerfAttempt) {
        entries.withLock { $0.append(attempt) }
    }

    var attempts: [IPerfAttempt] {
        entries.withLock { $0 }
    }
}

enum IPerfAttemptScope {
    /// Posé par `SpeedtestService.run` pour la durée d'un test.
    @TaskLocal static var current: IPerfAttemptLog?
}

/// Envoi du lot, APRÈS le test : jamais pendant, pour ne pas fausser la mesure.
/// Anonyme par construction : session éphémère sans cookie, ni compte, ni
/// opérateur, ni position. Un échec abandonne le lot, sans file de rejeu : ce
/// n'est pas une donnée de l'utilisateur.
enum IPerfAttemptReporter {
    static let maxAttempts = 64
    private static let logger = Logger(subsystem: "fr.signalquest.ios", category: "IPerfAttempts")

    struct Batch: Encodable, Equatable {
        let platform: String
        let build: String
        let networkType: String?
        let attempts: [IPerfAttempt]
        let truncated: Bool
    }

    /// `nil` sans tentative. Au-delà de 64, les 64 DERNIÈRES : le succès final
    /// est toujours dedans.
    static func batch(_ attempts: [IPerfAttempt], build: String, networkType: String?) -> Batch? {
        guard !attempts.isEmpty else { return nil }
        let kept = Array(attempts.suffix(maxAttempts))
        return Batch(platform: "ios", build: String(build.prefix(20)), networkType: networkType,
                     attempts: kept, truncated: kept.count < attempts.count)
    }

    /// `other` sous VPN : le chemin vu est celui du tunnel.
    static func networkType(_ connection: NetworkConnectionKind, viaVpn: Bool) -> String {
        if viaVpn { return "other" }
        switch connection {
        case .wifi: return "wifi"
        case .cellular: return "cellular"
        case .wired: return "ethernet"
        case .other: return "other"
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    static func send(_ attempts: [IPerfAttempt], networkType: String?) {
        // Identifiants de catalogue, ports et codes : rien de personnel.
        let summary = attempts.map {
            "\($0.serverId):\($0.port) \($0.stage.rawValue)/\($0.code?.rawValue ?? "ok") \($0.durationMs)ms"
        }.joined(separator: ", ")
        logger.debug("SQ_IPERF_ATTEMPTS lot \(summary, privacy: .public)")
        // Ni démonstration ni tests automatiques : leurs serveurs locaux ne
        // décrivent pas le réseau d'un testeur.
        guard !AppEnvironment.usesDemoData,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        guard let batch = batch(attempts, build: build, networkType: networkType),
              let body = try? JSONEncoder().encode(batch) else { return }
        var request = URLRequest(url: AppConfig.current.apiBaseURL.appendingPathComponent("api/speedtest/attempts"))
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        Task.detached(priority: .background) {
            let status = (try? await session.data(for: request)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
            logger.debug("SQ_IPERF_ATTEMPTS envoi \(batch.attempts.count) → \(status.map(String.init) ?? "échec", privacy: .public)")
        }
    }
}

enum IPerf3Error: Error, LocalizedError {
    case cancelled
    case timeout
    case emptyRead
    case connectionClosed(got: Int, expected: Int)
    case accessDenied
    case serverError
    case invalidJSON
    case incomplete
    case invalidPort
    case unexpectedState(Int8)

    var isRetryable: Bool {
        switch self {
        case .accessDenied, .timeout, .cancelled, .connectionClosed, .serverError:
            return true
        default:
            return false
        }
    }

    /// Ce qui s'est passé et quoi faire, sans le vocabulaire du protocole :
    /// « Connexion iPerf3 fermée (123/456 octets) » s'affichait tel quel (MES-16).
    /// Le cas exact reste lisible dans les journaux de debug (`\(error)`).
    var errorDescription: String? {
        switch self {
        case .cancelled:
            return String(localized: "Mesure annulée.")
        case .timeout:
            return String(localized: "Le serveur de mesure ne répond pas. Réessaie, ou choisis un autre serveur.")
        case .accessDenied:
            return String(localized: "Ce serveur de mesure est occupé. Réessaie dans un instant, ou choisis-en un autre.")
        case .invalidPort:
            return String(localized: "Ce serveur de mesure est mal configuré. Choisis-en un autre.")
        case .emptyRead, .connectionClosed, .serverError, .invalidJSON, .incomplete, .unexpectedState:
            return String(localized: "La mesure s’est interrompue en cours de route. Réessaie dans un instant.")
        }
    }
}

struct IPerf3Result: Sendable {
    /// Octets utiles après omit (côté client, ou serveur si disponible pour l'upload).
    let measuredBytes: Int
    let clientBytes: Int
    let serverBytes: Int?
    /// Durée utile (hors omit) en secondes.
    let measuredDuration: Double
    /// Durée murale totale (omit + mesure).
    let wallDuration: Double
    var serverBytesUsed: Bool = false
    var clientMeasuredDuration: Double? = nil
    var clientDuration: Double { clientMeasuredDuration ?? measuredDuration }
    var finalServerMeasurement: SpeedtestFinalMeasurement? {
        guard serverBytesUsed else { return nil }
        let duration = max(1, Int64((measuredDuration * 1000).rounded()))
        return .init(bytes: Int64(measuredBytes), durationMs: duration, source: "server-received",
            averageMbps: SpeedtestTraceMath.mbps(bytes: Double(measuredBytes), durationMs: duration), maxMbps: nil,
            peakWindowMs: max(1000, Int64(Double(duration) * 0.3)), samples: [])
    }

    var averageMbps: Double {
        guard measuredBytes > 0, measuredDuration > 0 else { return 0 }
        let mbps = (Double(measuredBytes) * 8.0 / 1_000_000.0) / measuredDuration
        return mbps.isFinite && mbps >= 0 ? mbps : 0
    }

    /// Compat : ancien champ `duration`.
    var duration: Double { measuredDuration }
}

struct IPerf3ServerMeasurement: Equatable, Sendable {
    let bytes: Int
    let duration: Double
}

private func iperf3Number(_ value: Any?) -> Double? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
          number.doubleValue.isFinite, number.doubleValue >= 0 else { return nil }
    return number.doubleValue
}

/// Compteur reçu, même pour les anciens serveurs sans horloge. Un flux
/// manquant ou illisible invalide la somme au lieu de la sous-estimer.
func iperf3ExtractStreamBytes(from json: [String: Any]?) -> Int? {
    func count(_ value: Any?) -> Int? {
        guard let value = iperf3Number(value), value <= 9_007_199_254_740_991,
              value.rounded(.down) == value else { return nil }
        return Int(value)
    }
    if let raw = json?["streams"] {
        guard let streams = raw as? [[String: Any]], !streams.isEmpty else { return nil }
        var total = 0
        for stream in streams {
            guard let bytes = count(stream["bytes"]), total <= 9_007_199_254_740_991 - bytes else { return nil }
            total += bytes
        }
        return total
    }
    let end = json?["end"] as? [String: Any]
    let received = end?["sum_received"] as? [String: Any]
    return count(received?["bytes"])
}

/// ESnet EXCHANGE_RESULTS streams carry their own post-omit start_time/end_time.
/// Never divide a server byte counter by the client's clock or nominal duration.
func iperf3ExtractServerMeasurement(from json: [String: Any]?) -> IPerf3ServerMeasurement? {
    guard let bytes = iperf3ExtractStreamBytes(from: json) else { return nil }
    if let streams = json?["streams"] as? [[String: Any]], !streams.isEmpty {
        var start = Double.infinity, end = -Double.infinity
        for stream in streams {
            guard let lower = iperf3Number(stream["start_time"]),
                  let upper = iperf3Number(stream["end_time"]), upper > lower else { return nil }
            start = min(start, lower)
            end = max(end, upper)
        }
        guard end - start >= 0.001, (end - start) * 1000 <= 9_007_199_254_740_991 else { return nil }
        return .init(bytes: bytes, duration: end - start)
    }
    if let end = json?["end"] as? [String: Any], let received = end["sum_received"] as? [String: Any],
       let seconds = iperf3Number(received["seconds"]), seconds >= 0.001, seconds * 1000 <= 9_007_199_254_740_991 {
        return .init(bytes: bytes, duration: seconds)
    }
    return nil
}

/// Un envoi traité par la pile locale ne confirme aucune réception. Le repli
/// « client-written » exige un reçu positif d'un ancien serveur sans horloge.
func iperf3UploadReceipt(from json: [String: Any], expectedStreams: Int) throws -> IPerf3ServerMeasurement? {
    guard json["error"] == nil, let received = iperf3ExtractStreamBytes(from: json),
          received > 0 else { throw IPerf3Error.incomplete }
    if let streams = json["streams"] as? [[String: Any]] {
        guard streams.count == expectedStreams else { throw IPerf3Error.incomplete }
        if streams.contains(where: { $0["id"] != nil }) {
            var ids = Set<Double>()
            for stream in streams {
                guard let id = iperf3Number(stream["id"]), id.rounded() == id,
                      ids.insert(id).inserted else { throw IPerf3Error.invalidJSON }
            }
        }
        if streams.allSatisfy({ $0["start_time"] == nil && $0["end_time"] == nil }) { return nil }
    } else if let end = json["end"] as? [String: Any], let sum = end["sum_received"] as? [String: Any],
              sum["seconds"] == nil {
        return nil
    }
    guard let server = iperf3ExtractServerMeasurement(from: json) else { throw IPerf3Error.invalidJSON }
    return server
}

/// Sur un lien montant lent, les écritures de chauffe peuvent encore être
/// reçues durant la fenêtre utile. Seul un reçu chronométré peut alors
/// établir un débit. Le client conserve zéro octet utile, sans courbe.
func iperf3ExchangeResult(clientBytes: Int, totalBytes: Int, clientDuration: Double, wallDuration: Double,
                          isDownload: Bool, streams: Int, serverResults: [String: Any]) throws -> IPerf3Result {
    let receipt = isDownload
        ? iperf3ExtractServerMeasurement(from: serverResults)
        : try iperf3UploadReceipt(from: serverResults, expectedStreams: streams)
    guard clientBytes > 0 || (!isDownload && totalBytes > 0 && receipt != nil) else {
        throw IPerf3Error.incomplete
    }
    return iperf3SelectMeasurement(clientBytes: clientBytes, clientDuration: clientDuration,
                                   wallDuration: wallDuration, isDownload: isDownload, server: receipt)
}

/// Envoi figé : un P90 nul (au moins 90 % des fenêtres d'une seconde sans octet remis à TCP).
/// Un tel envoi ne vaut pas 0 Mb/s : il est absent. Sans P90 (rien d'écrit pendant la mesure,
/// seul le relevé du serveur existe), ce n'est pas cette règle.
func iperf3UploadStalled(p90Mbps: Double?) -> Bool {
    guard let p90Mbps else { return false }
    return p90Mbps <= 0
}

func iperf3SelectMeasurement(clientBytes: Int, clientDuration: Double, wallDuration: Double,
                            isDownload: Bool, server: IPerf3ServerMeasurement?) -> IPerf3Result {
    if !isDownload, let server {
        return .init(measuredBytes: server.bytes, clientBytes: clientBytes, serverBytes: server.bytes,
            measuredDuration: server.duration, wallDuration: wallDuration, serverBytesUsed: true,
            clientMeasuredDuration: clientDuration)
    }
    return .init(measuredBytes: clientBytes, clientBytes: clientBytes, serverBytes: server?.bytes,
        measuredDuration: clientDuration, wallDuration: wallDuration, serverBytesUsed: false,
        clientMeasuredDuration: clientDuration)
}

// MARK: - Moteur Cloudflare (HTTPS anycast, couverture mondiale)

/// Endpoints du speedtest Cloudflare (`speed.cloudflare.com`) — mêmes
/// endpoints que le client officiel open-source `cloudflare/speedtest`.
/// DL, UL, ping et pings chargés touchent le MÊME edge anycast.
enum CloudflareSpeedtestConfig {
    static let host = "speed.cloudflare.com"
    /// Port sondé pour le ping (handshake TCP pur = 1 RTT, comme iPerf3).
    static let httpsPort: UInt16 = 443
    static let traceURL = URL(string: "https://speed.cloudflare.com/cdn-cgi/trace")!
    static let upURL = URL(string: "https://speed.cloudflare.com/__up")!
    /// Plafond dur de `__down` : l'edge répond **403** dès `bytes >= 1e8`
    /// (vérifié en ligne : 99 999 999 → 200, 100 000 000 → 403). Dépasser ce
    /// seuil fait échouer TOUTES les requêtes du download.
    static let downloadMaxBytesPerRequest = 100_000_000
    /// Octets par requête DL : sous le plafond avec marge, et assez gros pour
    /// qu'un lien rapide n'enchaîne pas les requêtes (la deadline borne le
    /// transfert, la boucle relance tant qu'il reste du temps).
    static let downloadBytesPerRequest = 90_000_000
    /// Corps UL partagé entre les flux (Data immuable → une seule allocation).
    static let uploadBytesPerRequest = 32_000_000
    /// Flux concurrents maximum vers l'edge (politesse anycast).
    static let maxStreams = 6
    static let maxUploadStreams = 4
    /// Avantage de latence exigé pour préférer Cloudflare en mode Auto —
    /// garde les serveurs opérateurs iPerf3 prioritaires en France.
    static let autoAdvantageMs: Double = 20

    static func downURL(bytes: Int) -> URL {
        var components = URLComponents(string: "https://speed.cloudflare.com/__down")!
        components.queryItems = [URLQueryItem(name: "bytes", value: String(max(0, bytes)))]
        return components.url!
    }
}

// MARK: - LibreSpeed (moteur HTTPS open-source, alternative propre à Ookla)

/// Schéma de chemin d'un backend LibreSpeed. Le préfixe varie selon le
/// déploiement : PHP « standard » sous `/backend/`, PHP à la racine, ou backend
/// Go (endpoints sans extension `.php`). Chaque serveur porte donc le sien.
enum LibreSpeedPathScheme: String, Sendable {
    case backendPHP   // /backend/garbage.php, /backend/empty.php
    case rootPHP      // /garbage.php, /empty.php
    case go           // /garbage, /empty  (backend Go, sans .php)
}

/// Un backend LibreSpeed public (HTTPS, cert valide → ATS-OK). Sélectionné par
/// distance en mode `.libreSpeed`. Data-driven : ajouter un serveur = une entrée.
struct LibreSpeedServer: Sendable {
    let hostname: String
    let name: String
    let latitude: Double
    let longitude: Double
    let countryCode: String
    let pathScheme: LibreSpeedPathScheme

    private var prefix: String { pathScheme == .backendPHP ? "/backend" : "" }
    private var ext: String { pathScheme == .go ? "" : ".php" }

    /// Download : renvoie `ckSizeMiB` Mio de données incompressibles (chunké,
    /// souvent sans Content-Length → compter les octets REÇUS).
    func downloadURL(ckSizeMiB: Int) -> URL {
        var c = URLComponents()
        c.scheme = "https"; c.host = hostname
        c.path = "\(prefix)/garbage\(ext)"
        c.queryItems = [URLQueryItem(name: "ckSize", value: String(max(1, ckSizeMiB)))]
        return c.url!
    }

    /// Upload : puits qui absorbe le corps POST (limité en taille côté serveur).
    var uploadURL: URL {
        URL(string: "https://\(hostname)\(prefix)/empty\(ext)")!
    }
}

enum LibreSpeedConfig {
    static let httpsPort: UInt16 = 443
    /// Taille demandée par requête DL (le serveur plafonne ~1024 Mio ; assez gros
    /// pour qu'un lien rapide n'enchaîne pas les requêtes, la deadline borne).
    static let downloadCkSizeMiB = 200
    /// Corps par requête UL. Les serveurs LibreSpeed plafonnent le POST via
    /// `post_max_size` — très variable : Clouvider accepte ~5 Mo, mais HostKey
    /// Paris **refuse dès 1,5 Mo** (413). Un bloc trop gros fait échouer TOUT
    /// l'upload sur ces serveurs. On prend donc une taille universellement sûre
    /// (1 Mo, sous la limite HostKey) et on sature par la concurrence (6 flux).
    static let uploadBytesPerRequest = 1_000_000
    static let maxStreams = 6
    static let maxUploadStreams = 6
}

/// Catalogue LibreSpeed public — HTTPS cert valide vérifié (2026-07). Les POP
/// Clouvider font iPerf3 ET LibreSpeed ; HostKey Paris est un hébergeur FR.
/// Étendu au fil des découvertes (recherche mondiale). Sélection par distance.
let libreSpeedServers: [LibreSpeedServer] = [
    // Clouvider — Europe (proches FR d'abord)
    LibreSpeedServer(hostname: "fra.speedtest.clouvider.net", name: "Francfort (Clouvider)", latitude: 50.1109, longitude: 8.6821, countryCode: "DE", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "ams.speedtest.clouvider.net", name: "Amsterdam (Clouvider)", latitude: 52.3676, longitude: 4.9041, countryCode: "NL", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "lon.speedtest.clouvider.net", name: "Londres (Clouvider)", latitude: 51.5074, longitude: -0.1278, countryCode: "GB", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "man.speedtest.clouvider.net", name: "Manchester (Clouvider)", latitude: 53.4808, longitude: -2.2426, countryCode: "GB", pathScheme: .backendPHP),
    // NB : HostKey Paris (spd-frsrv.hostkey.com) RETIRÉ — son TLS passe `curl`
    // mais est refusé par l'ATS iOS (« TLS error »), donc inutilisable par l'app.
    // (Un utilisateur FR tombe sur Clouvider Londres/Amsterdam, les plus proches.)
    // Clouvider — USA
    LibreSpeedServer(hostname: "nyc.speedtest.clouvider.net", name: "New York (Clouvider)", latitude: 40.7128, longitude: -74.0060, countryCode: "US", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "atl.speedtest.clouvider.net", name: "Atlanta (Clouvider)", latitude: 33.7490, longitude: -84.3880, countryCode: "US", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "dal.speedtest.clouvider.net", name: "Dallas (Clouvider)", latitude: 32.7767, longitude: -96.7970, countryCode: "US", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "la.speedtest.clouvider.net", name: "Los Angeles (Clouvider)", latitude: 34.0522, longitude: -118.2437, countryCode: "US", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "phx.speedtest.clouvider.net", name: "Phoenix (Clouvider)", latitude: 33.4484, longitude: -112.0740, countryCode: "US", pathScheme: .backendPHP),
    // Europe — communautaires vérifiés (HTTPS cert valide, ckSize honoré, juil. 2026)
    LibreSpeedServer(hostname: "amsspeed.sharktech.net", name: "Amsterdam (Sharktech)", latitude: 52.3676, longitude: 4.9041, countryCode: "NL", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "de3.backend.librespeed.org", name: "Nuremberg (LibreSpeed)", latitude: 49.4521, longitude: 11.0767, countryCode: "DE", pathScheme: .rootPHP),
    LibreSpeedServer(hostname: "de5.backend.librespeed.org", name: "Nuremberg (LibreSpeed)", latitude: 49.4521, longitude: 11.0767, countryCode: "DE", pathScheme: .rootPHP),
    LibreSpeedServer(hostname: "speedtest.retzo.net", name: "Falkenstein (Retzo)", latitude: 50.4779, longitude: 12.3713, countryCode: "DE", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "librespeed.turris.cz", name: "Prague (Turris)", latitude: 50.0755, longitude: 14.4378, countryCode: "CZ", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "speedtest.cesnet.cz", name: "Prague (CESNET)", latitude: 50.0755, longitude: 14.4378, countryCode: "CZ", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "speedtest.kamilszczepanski.com", name: "Poznań", latitude: 52.4064, longitude: 16.9252, countryCode: "PL", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "www.librespeed.fi", name: "Helsinki (LibreSpeed.fi)", latitude: 60.1699, longitude: 24.9384, countryCode: "FI", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "argalasti.skoultsos.eu", name: "Argalasti", latitude: 39.2333, longitude: 23.2333, countryCode: "GR", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "st-be-rm2.infra.garr.it", name: "Rome (GARR)", latitude: 41.9028, longitude: 12.4964, countryCode: "IT", pathScheme: .rootPHP),
    // Amérique du Nord — Sharktech / RackGenius (hors Clouvider)
    LibreSpeedServer(hostname: "chispeed.sharktech.net", name: "Chicago (Sharktech)", latitude: 41.8781, longitude: -87.6298, countryCode: "US", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "mispeed.rackgenius.com", name: "Grand Rapids (RackGenius)", latitude: 42.9634, longitude: -85.6681, countryCode: "US", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "denspeed.sharktech.net", name: "Denver (Sharktech)", latitude: 39.7392, longitude: -104.9903, countryCode: "US", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "laxspeed.sharktech.net", name: "Los Angeles (Sharktech)", latitude: 34.0522, longitude: -118.2437, countryCode: "US", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "lasspeed.sharktech.net", name: "Las Vegas (Sharktech)", latitude: 36.1699, longitude: -115.1398, countryCode: "US", pathScheme: .backendPHP),
    // Amérique du Sud (seules options publiques valides)
    LibreSpeedServer(hostname: "speedtest.tdi.ind.br", name: "Brésil (TDI)", latitude: -23.5505, longitude: -46.6333, countryCode: "BR", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "blm.testepower.com.br", name: "Blumenau", latitude: -26.9194, longitude: -49.0661, countryCode: "BR", pathScheme: .backendPHP),
    LibreSpeedServer(hostname: "speedtest.dpt.gba.gob.ar", name: "Buenos Aires", latitude: -34.6037, longitude: -58.3816, countryCode: "AR", pathScheme: .backendPHP),
    // Asie (unique nœud public à cert valide ; filtre UA curl, OK avec l'UA iOS)
    LibreSpeedServer(hostname: "librespeed.a573.net", name: "Tokyo", latitude: 35.6762, longitude: 139.6503, countryCode: "JP", pathScheme: .backendPHP),
]

/// POP LibreSpeed le plus proche (repli sur le 1er du catalogue sans GPS).
func nearestLibreSpeedServer(to location: Coordinates?) -> LibreSpeedServer {
    guard let location else { return libreSpeedServers[0] }
    return libreSpeedServers.min { a, b in
        haversineDistanceKm(from: location, to: Coordinates(latitude: a.latitude, longitude: a.longitude))
            < haversineDistanceKm(from: location, to: Coordinates(latitude: b.latitude, longitude: b.longitude))
    } ?? libreSpeedServers[0]
}

/// Continent d'un POP LibreSpeed. L'ordre du sélecteur vient de l'énumération
/// et le libellé n'est traduit qu'à l'affichage : le rang était lu dans un
/// dictionnaire à clés françaises, et l'app anglaise rangeait l'Amérique ou
/// l'Océanie en dernier, sous des titres restés en français (TRX-06).
enum LibreSpeedContinent: Int {
    case europe, northAmerica, southAmerica, asia, oceania, other

    var label: String {
        switch self {
        case .europe: return String(localized: "Europe")
        case .northAmerica: return String(localized: "Amérique du Nord")
        case .southAmerica: return String(localized: "Amérique du Sud")
        case .asia: return String(localized: "Asie")
        case .oceania: return String(localized: "Océanie")
        case .other: return String(localized: "Autres")
        }
    }
}

extension LibreSpeedServer {
    var continentKind: LibreSpeedContinent {
        switch countryCode {
        case "FR", "DE", "NL", "GB", "CZ", "PL", "FI", "GR", "IT", "ES", "CH", "SE", "NO", "DK", "AT", "BE", "IE", "PT":
            return .europe
        case "US", "CA": return .northAmerica
        case "BR", "AR", "CL", "CO", "PE", "UY": return .southAmerica
        case "JP", "CN", "KR", "IN", "SG", "HK", "TW", "TH", "VN", "MY", "ID": return .asia
        case "AU", "NZ": return .oceania
        default: return .other
        }
    }
    /// Continent affiché (pour le regroupement du sélecteur).
    var continent: String { continentKind.label }
    var continentRank: Int { continentKind.rawValue }
    /// Sous-titre du sélecteur : « Pays · hostname ».
    var pickerSubtitle: String { "\(countryCode) · \(hostname)" }
}

/// Serveurs LibreSpeed groupés par continent (ordre stable) pour le sélecteur.
func libreSpeedPickerGroups() -> [(region: String, servers: [LibreSpeedServer])] {
    let sorted = libreSpeedServers.sorted {
        $0.continentRank != $1.continentRank ? $0.continentRank < $1.continentRank : $0.name < $1.name
    }
    var groups: [(region: String, servers: [LibreSpeedServer])] = []
    for s in sorted {
        if let i = groups.firstIndex(where: { $0.region == s.continent }) { groups[i].servers.append(s) }
        else { groups.append((region: s.continent, servers: [s])) }
    }
    return groups
}

/// Parse le champ `colo=` (code IATA de l'edge) d'une réponse
/// `/cdn-cgi/trace` (lignes `clé=valeur`).
func cloudflareParseColo(fromTrace text: String) -> String? {
    for line in text.split(separator: "\n") {
        guard line.hasPrefix("colo=") else { continue }
        let value = line.dropFirst("colo=".count).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value.uppercased()
    }
    return nil
}

/// Nom lisible d'un colo Cloudflare — villes FR/CA + voisines usuelles,
/// repli sur le code IATA brut sinon.
func cloudflareServerName(colo: String?) -> String {
    guard let colo, !colo.isEmpty else { return "Cloudflare · edge anycast" }
    let cities: [String: String] = [
        "CDG": "Paris", "ORY": "Paris", "MRS": "Marseille", "LYS": "Lyon",
        "BOD": "Bordeaux", "LIL": "Lille", "NCE": "Nice", "TLS": "Toulouse",
        "YUL": "Montréal", "YYZ": "Toronto", "YVR": "Vancouver", "YYC": "Calgary",
        "YOW": "Ottawa", "YHZ": "Halifax", "YWG": "Winnipeg", "YXE": "Saskatoon",
        "LHR": "Londres", "AMS": "Amsterdam", "FRA": "Francfort", "BRU": "Bruxelles",
        "GVA": "Genève", "ZRH": "Zurich", "MAD": "Madrid", "BCN": "Barcelone",
        "MXP": "Milan", "FCO": "Rome", "LIS": "Lisbonne", "DUB": "Dublin",
        "LUX": "Luxembourg", "EWR": "Newark", "JFK": "New York", "IAD": "Washington",
        "LAX": "Los Angeles", "BOM": "Mumbai", "DXB": "Dubaï", "SIN": "Singapour",
        "NRT": "Tokyo", "HND": "Tokyo", "GRU": "São Paulo", "SYD": "Sydney",
    ]
    let code = colo.uppercased()
    if let city = cities[code] {
        return "Cloudflare · \(city) (\(code))"
    }
    return "Cloudflare · \(code)"
}

/// Sac de connexions annulable : `NWConnection` ignore `Task.isCancelled`,
/// donc l'annulation coopérative passe par la coupure des connexions — les
/// receive/send en vol échouent et la boucle de contrôle se déroule en erreur
/// au lieu de continuer à transférer (ou de fuiter) après un « Arrêter ».
final class IPerf3ConnectionBag: @unchecked Sendable {
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func register(_ connection: NWConnection) {
        lock.lock()
        let wasCancelled = cancelled
        if !wasCancelled { connections.append(connection) }
        lock.unlock()
        if wasCancelled { connection.cancel() }
    }

    func cancelAll() {
        lock.lock()
        cancelled = true
        let toCancel = connections
        connections.removeAll()
        lock.unlock()
        for connection in toCancel { connection.cancel() }
    }
}

let iperfFirstControlStateTimeoutSeconds: TimeInterval = 3
let iperfSubsequentControlStateTimeoutSeconds: TimeInterval = 60

/// Le classement et les RTT TCP restent distincts. Avec 16 flux, viser un
/// départ toutes les 187,5 ms sur le temps restant après la tentative ICMP.
/// Avec peu de flux, la série est plus courte. Le premier flux part sans attendre.
struct IPerfStreamPacing: Sendable {
    let interval: TimeInterval

    init?(streams: Int, elapsed: TimeInterval) {
        let duration = SpeedtestIdlePingWindow.duration
        guard streams > 1, elapsed < duration else { return nil }
        interval = min(duration / Double(SpeedtestEngineConfig.hardMaxStreams),
                       (duration - max(0, elapsed)) / Double(streams))
    }

    /// Une échéance fixe par départ. Le temps passé à ouvrir les précédents
    /// n'est pas ajouté à l'attente, qui reste hors du chronomètre du RTT.
    func delay(before index: Int, elapsed: TimeInterval) -> TimeInterval {
        max(0, Double(index) * interval - elapsed)
    }
}

/// Un seul test iPerf3, un cookie commun et exactement les flux négociés.
/// À l'envoi, limiter le coût de 16 connexions en série sans lancer les 16
/// à la fois. En réception les RTT d'ouverture servent de latence au repos.
func iperf3StreamBatches(count: Int, isDownload: Bool) -> [Range<Int>] {
    let width = isDownload ? 1 : 4
    return stride(from: 0, to: count, by: width).map { $0..<min($0 + width, count) }
}

/// Ne pas amputer la fenêtre utile si la chauffe vaut zéro, ni dépasser
/// l'échéance de presque un tick si la durée n'est pas un multiple de 150 ms.
func iperf3NextTickDelay(now: TimeInterval, deadline: TimeInterval) -> TimeInterval? {
    now < deadline ? min(0.150, deadline - now) : nil
}

/// Taille de lecture du récepteur iPerf3 en UL, indépendante des écritures
/// locales. Un flux lent peut mettre plusieurs secondes à livrer 128 Kio.
let iperf3UploadReceiveBlockSize = 16_384

actor IPerf3Runner {
    let hostname: String
    let port: UInt16
    let streams: Int
    let durationSeconds: Int
    let omitSeconds: Int
    let isDownload: Bool
    let controlTimeout: TimeInterval
    let onReady: (@Sendable (String) async throws -> IPerfStreamPacing?)?
    /// Temps d'établissement de chaque connexion de flux (ms), mesuré avant que les
    /// données ne circulent : sert de latence à vide quand l'hôte filtre l'ICMP.
    let onStreamConnect: (@Sendable (_ connectMs: Double, _ sentAt: TimeInterval) -> Void)?
    let onProgress: (@Sendable (_ bytesTransferred: Int, _ elapsedSeconds: Double) -> Void)?
    /// Callback émis toutes les ~150 ms PENDANT la phase omit (warm-up TCP)
    /// avec les octets bruts cumulés et le temps mural. Permet au cadran de
    /// montrer le débit dès le début du transfert sans attendre la fin de l'omit.
    let onWarmup: (@Sendable (_ rawTotalBytes: Int, _ wallSeconds: Double) -> Void)?
    let onMeasurementEnd: (@Sendable () -> Void)?
    /// Étape atteinte, pour classer la tentative si elle échoue (IPERF-2).
    let attemptProgress: IPerfAttemptProgress?

    private var samplingTask: Task<Void, Never>?
    private var activeSenders: [StreamSender] = []
    private var activeReceivers: [StreamReceiver] = []

    init(
        hostname: String,
        port: UInt16,
        streams: Int,
        durationSeconds: Int,
        omitSeconds: Int = SpeedtestEngineConfig.iperf3OmitSeconds,
        isDownload: Bool,
        controlTimeout: TimeInterval = iperfFirstControlStateTimeoutSeconds,
        onReady: (@Sendable (String) async throws -> IPerfStreamPacing?)? = nil,
        onStreamConnect: (@Sendable (_ connectMs: Double, _ sentAt: TimeInterval) -> Void)? = nil,
        onProgress: (@Sendable (_ bytesTransferred: Int, _ elapsedSeconds: Double) -> Void)? = nil,
        onWarmup: (@Sendable (_ rawTotalBytes: Int, _ wallSeconds: Double) -> Void)? = nil,
        onMeasurementEnd: (@Sendable () -> Void)? = nil,
        attemptProgress: IPerfAttemptProgress? = nil
    ) {
        self.controlTimeout = controlTimeout
        self.onReady = onReady
        self.attemptProgress = attemptProgress
        self.hostname = hostname
        self.port = port
        self.streams = max(1, streams)
        self.durationSeconds = max(1, durationSeconds)
        self.omitSeconds = max(0, omitSeconds)
        self.isDownload = isDownload
        self.onStreamConnect = onStreamConnect
        self.onProgress = onProgress
        self.onWarmup = onWarmup
        self.onMeasurementEnd = onMeasurementEnd
    }

    private func makeCookie() -> Data {
        let chars = Array("abcdefghijklmnopqrstuvwxyz234567".utf8)
        var data = Data(capacity: 37)
        for _ in 0..<36 {
            data.append(chars[Int.random(in: 0..<chars.count)])
        }
        data.append(0)
        return data
    }

    func run() async throws -> IPerf3Result {
        guard let portEndpoint = NWEndpoint.Port(rawValue: port) else {
            throw IPerf3Error.invalidPort
        }
        let bag = IPerf3ConnectionBag()
        let isTestRunning = AtomicBool(false)
        // Filet de sécurité : `onCancel` ne s'exécute QUE sur annulation. Si
        // `runInternal` lève (timeout de lecture, erreur serveur iPerf3), le
        // ticker de progression — qui boucle sur `while isTestRunning.value` —
        // continuait d'émettre pendant que le repli Cloudflare pilotait déjà
        // l'aiguille et la Live Activity : deux sources concurrentes sur le même
        // cadran. Le `defer` couvre succès, échec et annulation.
        defer {
            isTestRunning.value = false
            stopSampling()
            bag.cancelAll()
        }
        return try await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                return try await runInternal(portEndpoint: portEndpoint, bag: bag, isTestRunning: isTestRunning)
            } catch {
                try Task.checkCancellation()
                if bag.isCancelled { throw IPerf3Error.timeout }
                throw error
            }
        } onCancel: {
            // Stoppe l'ender-task et coupe toutes les connexions : les
            // receive/send en vol échouent → la boucle de contrôle se déroule.
            isTestRunning.value = false
            bag.cancelAll()
        }
    }

    private func runInternal(
        portEndpoint: NWEndpoint.Port,
        bag: IPerf3ConnectionBag,
        isTestRunning: AtomicBool
    ) async throws -> IPerf3Result {
        let recorder = SpeedtestTraceScope.current
        let attemptId = UUID().uuidString
        let attemptStart = speedtestMonotonicSeconds()
        var retained = false
        // Relevé de blocage de l'envoi (#2088), seulement si l'interrupteur est ouvert.
        var stallMonitor: SpeedtestStallMonitor?
        defer {
            if !retained { recorder?.abandon(phase: isDownload ? "download" : "upload", id: attemptId,
                                             start: attemptStart, reason: "TRANSFER_FAILED",
                                             stall: recorder.flatMap { stallMonitor?.summary(offset: $0.offset) }) }
        }
        let traceSamples = SpeedtestSamplesBox()
        let traceState = ProgressState()
        let queue = DispatchQueue(label: "fr.signalquest.iperf.client.\(port)", qos: .userInitiated)
        let params = iperfTCPParameters()

        // Le même délai couvre DNS, TCP, cookie et acceptation des paramètres.
        // Couper aussi les envois en vol, qui n'ont pas de délai intégré.
        let handshake = ConcurrencyGate()
        let connectingStreams = ConcurrencyGate()
        let streamTimeout = DispatchSource.makeTimerSource(queue: queue)
        streamTimeout.setEventHandler {
            if !connectingStreams.testAndSet() { bag.cancelAll() }
        }
        streamTimeout.activate()
        defer {
            streamTimeout.cancel()
            _ = handshake.testAndSet()
            _ = connectingStreams.testAndSet()
        }
        queue.asyncAfter(deadline: .now() + controlTimeout) {
            if !handshake.testAndSet() { bag.cancelAll() }
        }
        let controlConnection = NWConnection(host: NWEndpoint.Host(hostname), port: portEndpoint, using: params)
        bag.register(controlConnection)
        try await connectNW(controlConnection, queue: queue, timeoutSeconds: controlTimeout)
        try Task.checkCancellation()
        attemptProgress?.reach(.connected)
        // Épingler aussi bien les flux que l'ICMP à l'adresse retenue par
        // Network.framework (dont IPv6 / NAT64), sans la publier.
        let host: NWEndpoint.Host
        if case .hostPort(let remote, _)? = controlConnection.currentPath?.remoteEndpoint {
            host = remote
        } else {
            host = NWEndpoint.Host(hostname)
        }

        let cookieData = makeCookie()
        let cookieString = String(data: cookieData.prefix(36), encoding: .ascii) ?? ""
        try await sendNW(controlConnection, cookieData)

        var dataConnections: [NWConnection] = []
        defer {
            for conn in dataConnections { conn.cancel() }
        }

        let phaseName = isDownload ? "download" : "upload"
        let progressOfAttempt = attemptProgress
        let totalBytesCounter = SafeCounter(onDelta: { bytes in
            recorder?.recordTraffic(phase: phaseName, bytes: bytes)
            if bytes > 0 { progressOfAttempt?.sawBytes() }
        })
        var startTestTime: TimeInterval?
        var finishedResult: IPerf3Result?
        var enderStarted = false

        var setupDeadline = attemptStart + controlTimeout
        var sentParameters = false
        while finishedResult == nil {
            try Task.checkCancellation()
            let timeout = enderStarted
                ? min(iperfSubsequentControlStateTimeoutSeconds, Double(durationSeconds + omitSeconds + 5))
                : setupDeadline - speedtestMonotonicSeconds()
            let raw = try await readExactNW(controlConnection, count: 1, timeoutSeconds: timeout)
            let signed = Int8(bitPattern: raw[0])
            switch signed {
            case 9: // PARAM_EXCHANGE
                guard !sentParameters else { throw IPerf3Error.unexpectedState(signed) }
                sentParameters = true
                var paramsJSON: [String: Any] = [
                    "client_version": "3.17.1",
                    "omit": omitSeconds,
                    "parallel": streams,
                    "pacing_timer": 1000,
                    "time": durationSeconds,
                    "num": 0,
                    "blockcount": 0,
                    "tcp": true,
                    "len": isDownload ? SpeedtestEngineConfig.iperf3BlockSize : iperf3UploadReceiveBlockSize,
                    "cookie": cookieString
                ]
                if isDownload {
                    paramsJSON["reverse"] = true
                }
                try await sendJSON(controlConnection, paramsJSON)

            case 10: // CREATE_STREAMS
                guard sentParameters, dataConnections.isEmpty else { throw IPerf3Error.unexpectedState(signed) }
                guard !handshake.testAndSet(), speedtestMonotonicSeconds() < setupDeadline else { throw IPerf3Error.timeout }
                try Task.checkCancellation()
                let address: String
                if case .ipv4(let v4) = host {
                    // getaddrinfo ne comprend pas le suffixe d'interface IPv4.
                    address = IPv4Address(v4.rawValue)?.debugDescription ?? hostname
                } else {
                    address = String(describing: host)
                }
                let pacing = try await onReady?(address)
                try Task.checkCancellation()
                let streamsStart = speedtestMonotonicSeconds()
                setupDeadline = streamsStart + 5
                streamTimeout.schedule(deadline: .now() + 5)
                let report = onStreamConnect
                for batch in iperf3StreamBatches(count: streams, isDownload: isDownload) {
                    if isDownload, let pacing {
                        let elapsed = speedtestMonotonicSeconds() - streamsStart
                        let pause = pacing.delay(before: batch.lowerBound, elapsed: elapsed)
                        if pause > 0 {
                            // Exclure uniquement les pauses du budget réseau de
                            // 5 s, en gardant la même échéance pour le coupe-circuit.
                            setupDeadline += pause
                            streamTimeout.schedule(deadline: .now() + (setupDeadline - speedtestMonotonicSeconds()))
                            try await Task.sleep(for: .seconds(pause), tolerance: .milliseconds(1))
                        }
                    }
                    try Task.checkCancellation()
                    let deadline = setupDeadline
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        for _ in batch {
                            let connection = NWConnection(host: host, port: portEndpoint, using: params)
                            bag.register(connection)
                            dataConnections.append(connection)
                            group.addTask {
                                try await withTaskCancellationHandler {
                                    try Task.checkCancellation()
                                    let start = speedtestMonotonicSeconds()
                                    guard start < deadline else { throw IPerf3Error.timeout }
                                    try await connectNW(connection, queue: queue, timeoutSeconds: deadline - start)
                                    try Task.checkCancellation()
                                    report?((speedtestMonotonicSeconds() - start) * 1_000, start)
                                    try await sendNW(connection, cookieData)
                                } onCancel: {
                                    connection.cancel()
                                }
                            }
                        }
                        while try await group.next() != nil {}
                    }
                }

            case 1: // TEST_START
                guard dataConnections.count == streams, !enderStarted else { throw IPerf3Error.unexpectedState(signed) }

            case 2: // TEST_RUNNING
                guard dataConnections.count == streams, !enderStarted else { throw IPerf3Error.unexpectedState(signed) }
                guard !connectingStreams.testAndSet() else { throw IPerf3Error.timeout }
                streamTimeout.cancel()
                enderStarted = true
                attemptProgress?.reach(.running)
                isTestRunning.value = true
                let start = speedtestMonotonicSeconds()
                startTestTime = start
                if omitSeconds == 0 { _ = totalBytesCounter.markMeasurementStart() }
                let monitor = !isDownload && SQFeatures.speedtestStallTrace
                    ? SpeedtestStallMonitor(streams: dataConnections.count) : nil
                stallMonitor = monitor
                let monitoredConnections = monitor == nil ? [] : dataConnections
                if let monitor {
                    for (index, conn) in dataConnections.enumerated() {
                        conn.viabilityUpdateHandler = { isViable in monitor.viability(stream: index, isViable) }
                    }
                }

                for (index, conn) in dataConnections.enumerated() {
                    if isDownload {
                        let receiver = StreamReceiver(
                            connection: conn,
                            totalBytes: totalBytesCounter,
                            isRunning: isTestRunning
                        )
                        activeReceivers.append(receiver)
                        receiver.start()
                    } else {
                        let payload = Data(repeating: 0x5a, count: SpeedtestEngineConfig.iperf3BlockSize)
                        let sender = StreamSender(
                            connection: conn,
                            payload: payload,
                            totalBytes: totalBytesCounter,
                            isRunning: isTestRunning,
                            stall: monitor.map { ($0, index) }
                        )
                        activeSenders.append(sender)
                        sender.start()
                    }
                }

                samplingTask = Task {
                    let warmupEnd = start + Double(omitSeconds)
                    while let delay = iperf3NextTickDelay(now: speedtestMonotonicSeconds(), deadline: warmupEnd) {
                        try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
                        guard isTestRunning.value, !Task.isCancelled else { return }
                        let snapshot = totalBytesCounter.timedSnapshot()
                        if snapshot.timestamp >= warmupEnd { break }
                        onWarmup?(snapshot.bytes, snapshot.timestamp - start)
                    }
                    guard isTestRunning.value, !Task.isCancelled else { return }
                    let baseline = totalBytesCounter.markMeasurementStart()
                    monitor?.begin(at: baseline.timestamp)
                    if omitSeconds > 0 { onWarmup?(baseline.bytes, baseline.timestamp - start) }
                    // Signaler la frontière immédiatement. Ce point à t = 0
                    // n’ajoute aucun intervalle ni octet à la trace.
                    guard isTestRunning.value, !Task.isCancelled else { return }
                    onProgress?(0, 0)
                    let end = baseline.timestamp + Double(durationSeconds)
                    while isTestRunning.value {
                        if let delay = iperf3NextTickDelay(now: speedtestMonotonicSeconds(), deadline: end) {
                            try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
                        }
                        guard isTestRunning.value, !Task.isCancelled else { return }
                        let finished = speedtestMonotonicSeconds() >= end
                        let current = finished ? totalBytesCounter.close() : totalBytesCounter.timedSnapshot()
                        let elapsed = current.timestamp - baseline.timestamp
                        let bytes = current.bytes - baseline.bytes
                        if let interval = traceState.interval(bytes: bytes, time: elapsed * 1000) {
                            traceSamples.append(start: interval.start, end: interval.end, bytes: interval.bytes)
                        }
                        onProgress?(bytes, elapsed)
                        monitor?.sample(at: current.timestamp, connections: monitoredConnections)
                        if finished { break }
                    }
                    guard isTestRunning.value, !Task.isCancelled, !bag.isCancelled else { return }
                    isTestRunning.value = false
                    samplingTask = nil
                    onMeasurementEnd?()
                    try? await sendCommand(controlConnection, 4) // TEST_END
                }

            case 4: // TEST_END (server-initiated)
                guard isTestRunning.value else { throw IPerf3Error.unexpectedState(signed) }
                isTestRunning.value = false
                _ = totalBytesCounter.close()
                stopSampling()

            case 13: // EXCHANGE_RESULTS
                isTestRunning.value = false
                let frozen = totalBytesCounter.close()
                stopSampling()
                for conn in dataConnections { conn.cancel() }
                dataConnections.removeAll()
                activeSenders.removeAll()
                activeReceivers.removeAll()

                let wall = frozen.timestamp - (startTestTime ?? frozen.timestamp)
                guard let baseline = totalBytesCounter.measurementStart else { throw IPerf3Error.incomplete }
                let measuredDuration = max(0.001, frozen.timestamp - baseline.timestamp)
                let clientUseful = max(0, frozen.bytes - baseline.bytes)

                // Un seul stream id=1 avec le total : accepté par le serveur
                // (évite le quirk d'IDs 1,3,4… et l'erreur « invalid id »).
                let clientResults: [String: Any] = [
                    "cpu_util_total": 0.0,
                    "cpu_util_user": 0.0,
                    "cpu_util_system": 0.0,
                    "sender_has_retransmits": isDownload ? -1 : 0,
                    "congestion_used": "cubic",
                    "streams": [[
                        "id": 1,
                        "bytes": clientUseful,
                        "retransmits": isDownload ? -1 : 0,
                        "jitter": 0.0,
                        "errors": 0,
                        "packets": 0,
                        "start_time": 0.0,
                        "end_time": measuredDuration
                    ]]
                ]
                // Le serveur attend IPERF_DONE après DISPLAY_RESULTS. Fermer dès
                // le reçu peut laisser le démon occupé pour la phase suivante.
                let exchange = ConcurrencyGate()
                let deadline = speedtestMonotonicSeconds() + 4
                defer { _ = exchange.testAndSet() }
                queue.asyncAfter(deadline: .now() + 4) {
                    if !exchange.testAndSet() { bag.cancelAll() }
                }
                try await sendJSON(controlConnection, clientResults)
                let serverResults = try await readJSON(controlConnection, deadline: deadline)
                let display = try await readExactNW(controlConnection, count: 1,
                                                    timeoutSeconds: deadline - speedtestMonotonicSeconds())
                guard display[0] == 14 else { throw IPerf3Error.unexpectedState(Int8(bitPattern: display[0])) }
                try await sendCommand(controlConnection, 16) // IPERF_DONE
                try Task.checkCancellation()
                finishedResult = try iperf3ExchangeResult(
                    clientBytes: clientUseful, totalBytes: frozen.bytes, clientDuration: measuredDuration,
                    wallDuration: max(measuredDuration, wall), isDownload: isDownload,
                    streams: streams, serverResults: serverResults
                )

            case -1: // ACCESS_DENIED (busy)
                throw IPerf3Error.accessDenied

            case -2: // SERVER_ERROR
                throw IPerf3Error.serverError

            case 11: // SERVER_TERMINATE
                throw IPerf3Error.serverError

            default:
                throw IPerf3Error.unexpectedState(signed)
            }
        }

        guard let result = finishedResult, result.measuredBytes > 0 else {
            throw IPerf3Error.incomplete
        }
        if let baseline = totalBytesCounter.measurementStart {
            let final = totalBytesCounter.close()
            let durationMs = (final.timestamp - baseline.timestamp) * 1000
            let bytes = max(0, final.bytes - baseline.bytes)
            if let interval = traceState.interval(bytes: bytes, time: durationMs) {
                traceSamples.append(start: interval.start, end: interval.end, bytes: interval.bytes)
            }
            recorder?.retain(phase: isDownload ? "download" : "upload", id: attemptId,
                start: attemptStart, baseline: baseline.timestamp, end: final.timestamp,
                measuredBytes: result.clientBytes, totalBytes: totalBytesCounter.trafficValue,
                source: isDownload ? "client-received" : "client-written",
                samples: result.clientBytes > 0 ? traceSamples.snapshotIntervals() : [],
                finalMeasurement: result.finalServerMeasurement,
                stall: recorder.flatMap { stallMonitor?.summary(offset: $0.offset) })
            retained = true
        }
        return result
    }

    private func stopSampling() {
        guard let samplingTask else { return }
        self.samplingTask = nil
        samplingTask.cancel()
        onMeasurementEnd?()
    }

    private func sendCommand(_ connection: NWConnection, _ cmd: UInt8) async throws {
        try await sendNW(connection, Data([cmd]))
    }

    private func sendJSON(_ connection: NWConnection, _ dictionary: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: dictionary, options: [])
        var length = UInt32(data.count).bigEndian
        var packet = Data(bytes: &length, count: 4)
        packet.append(data)
        // Envoyer en un seul write (évite une race rare sur le framing).
        try await sendNW(connection, packet)
    }

    private func readJSON(_ connection: NWConnection, deadline: TimeInterval) async throws -> [String: Any] {
        let lengthData = try await readExactNW(connection, count: 4, timeoutSeconds: deadline - speedtestMonotonicSeconds())
        // `load(as:)` EXIGE un pointeur aligné sur 4 octets pour UInt32 et trappe
        // sinon (« load from misaligned raw pointer »). `lengthData` est
        // reconstruite depuis des buffers réseau : son adresse de base n'offre
        // aucune garantie d'alignement. `loadUnaligned` (iOS 16+) est l'idiome sûr.
        let length = UInt32(bigEndian: lengthData.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard length > 0, length < 16_000_000 else { throw IPerf3Error.invalidJSON }
        let jsonData = try await readExactNW(connection, count: Int(length), timeoutSeconds: deadline - speedtestMonotonicSeconds())
        guard let json = try JSONSerialization.jsonObject(with: jsonData, options: []) as? [String: Any] else {
            throw IPerf3Error.invalidJSON
        }
        return json
    }
}

/// Enveloppe partagée du détecteur de blocage : les remises de blocs arrivent des files de
/// NWConnection, les relevés de la boucle de mesure.
final class SpeedtestStallMonitor: @unchecked Sendable {
    private let state: OSAllocatedUnfairLock<(detector: SpeedtestStallDetector?, viable: [Bool])>
    let streams: Int

    init(streams: Int) {
        self.streams = streams
        state = OSAllocatedUnfairLock(initialState: (nil, Array(repeating: true, count: max(0, streams))))
    }

    /// Début de la fenêtre de mesure : les blocages de la chauffe ne comptent pas.
    func begin(at start: Double) {
        state.withLock { current in
            var detector = SpeedtestStallDetector(streams: streams, start: start)
            for (stream, isViable) in current.viable.enumerated() where !isViable {
                detector.viability(stream: stream, false)
            }
            current.detector = detector
        }
    }

    func progress(stream: Int, at time: Double) {
        state.withLock { $0.detector?.progress(stream: stream, at: time) }
    }

    func viability(stream: Int, _ isViable: Bool) {
        state.withLock { current in
            if current.viable.indices.contains(stream) { current.viable[stream] = isViable }
            current.detector?.viability(stream: stream, isViable)
        }
    }

    func sample(at time: Double, connections: [NWConnection]) {
        let buffers = connections.map { connection -> Int? in
            (connection.metadata(definition: NWProtocolTCP.definition) as? NWProtocolTCP.Metadata)
                .map { Int($0.availableSendBuffer) }
        }
        state.withLock { $0.detector?.sample(at: time, availableSendBuffers: buffers) }
    }

    func summary(offset: (Double) -> Int64) -> SpeedtestStall? {
        state.withLock { $0.detector }?.summary(offset: offset)
    }
}

class StreamSender: @unchecked Sendable {
    private let connection: NWConnection
    private let payload: Data
    /// Fenêtre d'envois concurrents par flux. 8 × 128 KiB ≈ 1 Mo en vol —
    /// assez pour saturer un lien asymétrique sans provoquer de RST sur les
    /// POP publics (l'ancien 12 avec 16 flux tuait l'UL).
    private let limit = 8
    private let outstanding = SafeCounter()
    private let totalBytes: SafeCounter
    private let isRunning: AtomicBool
    /// Relevé de blocage (#2088) et rang du flux, quand l'interrupteur est ouvert.
    private let stall: (monitor: SpeedtestStallMonitor, stream: Int)?

    init(connection: NWConnection, payload: Data, totalBytes: SafeCounter, isRunning: AtomicBool,
         stall: (monitor: SpeedtestStallMonitor, stream: Int)? = nil) {
        self.connection = connection
        self.payload = payload
        self.totalBytes = totalBytes
        self.isRunning = isRunning
        self.stall = stall
    }

    func start() { sendNext() }

    private func sendNext() {
        guard isRunning.value else { return }
        while outstanding.value < limit && isRunning.value {
            outstanding.add(1)
            let size = payload.count
            connection.send(content: payload, completion: .contentProcessed({ [weak self] error in
                guard let self else { return }
                self.outstanding.add(-1)
                // Erreur (RST) : on arrête ce flux mais on ne propage pas —
                // le runner contrôle la fin via TEST_END / EXCHANGE_RESULTS.
                if error == nil {
                    self.totalBytes.add(size)
                    if let stall = self.stall { stall.monitor.progress(stream: stall.stream, at: speedtestMonotonicSeconds()) }
                    if self.isRunning.value { self.sendNext() }
                }
            }))
        }
    }
}

class StreamReceiver: @unchecked Sendable {
    private let connection: NWConnection
    private let totalBytes: SafeCounter
    private let isRunning: AtomicBool

    init(connection: NWConnection, totalBytes: SafeCounter, isRunning: AtomicBool) {
        self.connection = connection
        self.totalBytes = totalBytes
        self.isRunning = isRunning
    }

    func start() { receiveNext() }

    private func receiveNext() {
        guard isRunning.value else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.totalBytes.add(data.count)
            }
            if error == nil && !isComplete && self.isRunning.value {
                self.receiveNext()
            }
        }
    }
}

// MARK: - Helpers

/// Échelle de repli de l'upload, du plus ambitieux au plus prudent.
///
/// Fonction libre pour rester testable : la configuration du moteur est `private`, et
/// c'est exactement le genre de logique qui casse en silence — une échelle qui remonte,
/// ou qui rejoue deux fois le même palier, ne se voit dans aucune capture.
///
/// Strictement décroissante et dédoublonnée : demander 4 flux doit donner `[4]`, pas
/// `[4, 8, 4]` — qui essaierait plus haut que la demande puis répéterait un échec.
func speedtestUploadStreamLadder(requested: Int, hardMax: Int, fallback: Int, last: Int) -> [Int] {
    let top = min(max(requested, 1), max(hardMax, 1))
    var ladder: [Int] = []
    for rung in [top, fallback, last] where rung >= 1 && rung <= top && !ladder.contains(rung) {
        ladder.append(rung)
    }
    return ladder
}

/// Échantillons ICMP RETENUS pour la mesure, à partir de la série brute.
///
/// Le premier écho est écarté : il paie la mise en route du chemin radio et sa
/// valeur est systématiquement gonflée. Les RTT nuls ou négatifs le sont aussi —
/// ce sont des échos perdus, pas des latences de 0 ms.
///
/// Fonction dédiée parce que cette transformation sert DEUX fois : pour la valeur
/// affichée en direct pendant la mesure, et pour le résultat final. Les écrire
/// séparément les laisserait diverger, et la divergence serait invisible en test
/// tout en étant parfaitement visible à l'écran — la latence affichée changerait
/// au moment où le résultat remplace le direct.
/// Perte d'une série de pings (IOS-037, comme Android) : échos sans réponse sur échos envoyés,
/// chauffe exclue, à une décimale ; `nil` sans écho envoyé (perte inconnue, pas 0 %).
struct SpeedtestPingLoss: Sendable, Equatable {
    let percent: Double
    let samples: Int
}

func speedtestPacketLoss(sent: Int, received: Int) -> SpeedtestPingLoss? {
    guard sent > 0 else { return nil }
    let lost = sent - min(max(0, received), sent)
    return SpeedtestPingLoss(percent: (Double(lost) / Double(sent) * 1_000).rounded() / 10, samples: sent)
}

private func speedtestIcmpMeasuredSamples(_ samples: [ICMPPinger.Sample]) -> [ICMPPinger.Sample] {
    samples.filter { $0.sequence != 0 && $0.rttMs.isFinite && $0.rttMs > 0 }
}

func speedtestIcmpMeasuredValues(_ samples: [ICMPPinger.Sample]) -> [Double] {
    speedtestIcmpMeasuredSamples(samples).map(\.rttMs)
}

private struct SpeedtestRateLimitedError: Error {
    var retryAfter: Int? = nil
}

/// Un 429 vu pendant un transfert : l'attente la plus longue annoncée, `nil` si aucun `Retry-After`.
struct SpeedtestRateLimitHit: Sendable, Equatable {
    var retryAfter: Int?
}

private final class SpeedtestRateLimitBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: SpeedtestRateLimitHit?

    var hit: SpeedtestRateLimitHit? { lock.lock(); defer { lock.unlock() }; return value }

    func record(retryAfter: Int?) {
        lock.lock()
        defer { lock.unlock() }
        let longest = [value?.retryAfter, retryAfter].compactMap { $0 }.max()
        value = SpeedtestRateLimitHit(retryAfter: longest)
    }
}

/// Taille du prochain POST d'un flux d'envoi HTTPS (SPD-2) : le premier est une sonde courte ; les
/// suivants durent ~1,5 s au débit mesuré du flux, pour que des POST se terminent aussi sur une liaison
/// lente. Près de l'échéance le corps rétrécit pour tenir avant elle ; `nil` s'il n'y a plus de place.
func speedtestUploadBodySize(rateBytesPerSecond: Double?, remainingSeconds: Double, ceiling: Int) -> Int? {
    let config = SpeedtestEngineConfig.self
    guard let rate = rateBytesPerSecond, rate.isFinite, rate > 0 else {
        return remainingSeconds > config.uploadPostTailSeconds ? min(ceiling, config.uploadProbeBytes) : nil
    }
    let room = remainingSeconds - config.uploadPostTailSeconds
    guard room > 0 else { return nil }
    let bytes = max(config.uploadPostMinBytes, Int(rate * min(config.uploadPostTargetSeconds, room)))
    // Même le plus petit corps doit avoir le temps d'arriver et d'être confirmé.
    guard Double(bytes) / rate <= room else { return nil }
    return min(ceiling, bytes)
}

/// Débit d'un flux d'après son dernier POST confirmé. La hausse est bornée à ×8 par POST : la sonde de
/// 16 Kio mesure surtout l'aller-retour, et un corps brusquement énorme gâcherait la fin de la fenêtre.
func speedtestUploadRate(previous: Double?, bytes: Int, seconds: Double) -> Double {
    let measured = Double(bytes) / max(0.05, seconds)
    guard let previous, previous > 0 else { return measured }
    return min(measured, previous * 8)
}

/// Octets d'un envoi HTTPS, par flux, jusqu'au verdict du serveur (SPD-2). Un POST ne compte qu'une
/// fois confirmé (2xx) ; ses octets se répartissent alors entre son départ et la réponse, seule chose
/// que le serveur prouve. Les compter à leur remise au système, par paquets et en avance, gonflait le
/// P90, donc le débit d'envoi gardé par le serveur. Le compteur de trafic, lui, reste exhaustif.
final class SpeedtestHTTPUpload: Sendable {
    private struct Post { let startMs: Double; let endMs: Double; let bytes: Int }
    private struct State {
        var posts: [Post] = []
        /// Octets remis au système depuis la fin de la chauffe, par flux, sans verdict : l'aiguille seule les lit.
        var pending: [Int: Int] = [:]
        var liveConfirmed = 0
        var validated: Set<Int> = []
        var measurementStartMs: Double?
        var lastConfirmationMs: Double?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func sent(_ bytes: Int, stream: Int) {
        state.withLock { s in
            guard bytes > 0 else { return }
            s.pending[stream, default: 0] += bytes
        }
    }

    /// Verdict d'un POST de `bytes` octets parti à `startMs`. Seul un 2xx le confirme : refusé ou coupé,
    /// il ne compte pas. La sonde du départ valide le flux sans qualifier un débit.
    @discardableResult
    func complete(stream: Int, status: Int?, isProbe: Bool = false, bytes: Int = 0,
                  startMs: Double = 0, endMs: Double = 0) -> Bool {
        state.withLock { s in
            let pending = s.pending.removeValue(forKey: stream) ?? 0
            guard (200..<300).contains(status ?? 0) else {
                s.validated.remove(stream)
                return false
            }
            s.validated.insert(stream)
            guard !isProbe, bytes > 0, endMs > startMs else { return true }
            s.posts.append(Post(startMs: startMs, endMs: endMs, bytes: bytes))
            s.liveConfirmed += pending
            s.lastConfirmationMs = max(s.lastConfirmationMs ?? 0, endMs)
            return true
        }
    }

    /// Fin de la chauffe : la mesure et l'aiguille ne comptent plus que la suite.
    func beginMeasurement(atMs: Double) {
        state.withLock { s in
            s.measurementStartMs = atMs
            s.liveConfirmed = 0
            for stream in s.pending.keys { s.pending[stream] = 0 }
        }
    }

    /// Pour l'aiguille : ce qui est confirmé, plus l'envoi en cours des flux validés (provisoire).
    func liveBytes() -> Int {
        state.withLock { s in
            s.liveConfirmed + s.pending.reduce(0) { $0 + (s.validated.contains($1.key) ? $1.value : 0) }
        }
    }

    /// Fin de la fenêtre utile : la dernière confirmation, à condition qu'elle précède la fermeture d'au
    /// plus `forgiveMs`. Un POST coupé ne pénalise donc pas le débit ; un silence plus long, si.
    func measurementEnd(closeMs: Double, forgiveMs: Double) -> Double {
        state.withLock { s in
            guard let last = s.lastConfirmationMs else { return closeMs }
            return min(closeMs, max(last, closeMs - forgiveMs))
        }
    }

    /// Tout l'envoi depuis le départ, chauffe comprise.
    func samples(endMs: Double) -> SpeedtestSamplesBox { samples(fromMs: 0, endMs: endMs) }

    /// La fenêtre utile seule, le zéro étant la fin de la chauffe.
    func usefulSamples(endMs: Double) -> SpeedtestSamplesBox {
        samples(fromMs: state.withLock { $0.measurementStartMs ?? 0 }, endMs: endMs)
    }

    private func samples(fromMs: Double, endMs: Double) -> SpeedtestSamplesBox {
        let result = SpeedtestSamplesBox()
        let posts = state.withLock { $0.posts }
        /// Octets arrivés à l'instant `t` ; arrondi sur le cumul, donc aucun octet perdu ni compté deux fois.
        func arrived(by t: Double) -> Int {
            Int(posts.reduce(0.0) { sum, post in
                sum + Double(post.bytes) * min(1, max(0, (t - post.startMs) / (post.endMs - post.startMs)))
            }.rounded())
        }
        var start = fromMs
        var before = arrived(by: fromMs)
        while start < endMs {
            var end = min(endMs, start + SpeedtestEngineConfig.uploadSampleMs)
            // Pas de miette en fin de fenêtre : le dernier intervalle l'absorbe.
            if endMs - end < SpeedtestEngineConfig.uploadSampleMs / 2 { end = endMs }
            let after = arrived(by: end)
            result.append(start: start - fromMs, end: end - fromMs, bytes: after - before)
            start = end
            before = after
        }
        return result
    }
}

private struct SpeedtestUploadTaskResult: Sendable {
    let httpStatusCode: Int?
    let atDeadline: Bool
}

private final class SpeedtestURLSessionTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var cancelled = false

    func set(_ task: URLSessionTask) {
        lock.lock()
        self.task = task
        let cancelNow = cancelled
        lock.unlock()
        if cancelNow { task.cancel() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = task
        lock.unlock()
        task?.cancel()
    }
}

/// Une redirection pourrait transformer le POST en GET ou changer la cible
/// après la phase de latence. Seul le verdict de la route mesurée fait foi.
private class SpeedtestHTTPTaskDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private final class SpeedtestDownloadDelegate: SpeedtestHTTPTaskDelegate, URLSessionDataDelegate, @unchecked Sendable {
    private let deadline: TimeInterval
    private let onBytes: @Sendable (Int) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var responseError: Error?
    private var receivedBytes = 0

    init(deadline: TimeInterval, onBytes: @escaping @Sendable (Int) -> Void) {
        self.deadline = deadline
        self.onBytes = onBytes
    }

    func run(task: URLSessionDataTask) async throws {
        let taskBox = SpeedtestURLSessionTaskBox()
        let timeoutTask = Task { [deadline, taskBox] in
            let seconds = max(0, deadline - speedtestMonotonicSeconds())
            if seconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            }
            taskBox.cancel()
        }
        defer { timeoutTask.cancel() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                self.continuation = continuation
                lock.unlock()
                taskBox.set(task)
                task.resume()
            }
        } onCancel: {
            taskBox.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.allow)
            return
        }
        guard (200..<300).contains(http.statusCode) else {
            lock.lock()
            responseError = http.statusCode == 429
                ? SpeedtestRateLimitedError(retryAfter: APIClient.retryAfterSeconds(http.value(forHTTPHeaderField: "Retry-After")))
                : APIError.http(
                    status: http.statusCode,
                    code: nil,
                    message: HTTPURLResponse.localizedString(forStatusCode: http.statusCode),
                    requestId: nil,
                    retryAfter: nil
                )
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let count = data.count
        guard count > 0 else { return }
        lock.lock()
        receivedBytes += count
        lock.unlock()
        onBytes(count)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let storedError: Error?
        let byteCount: Int
        lock.lock()
        storedError = responseError
        byteCount = receivedBytes
        lock.unlock()

        if let storedError {
            finish(.failure(storedError))
            return
        }
        if let error {
            if speedtestHTTPDeadlineReached(error: error, now: speedtestMonotonicSeconds(), deadline: deadline), byteCount > 0 {
                finish(.success(()))
            } else {
                finish(.failure(error))
            }
            return
        }
        finish(.success(()))
    }

    private func finish(_ result: Result<Void, Error>) {
        let continuation: CheckedContinuation<Void, Error>?
        lock.lock()
        continuation = self.continuation
        self.continuation = nil
        lock.unlock()

        guard let continuation else { return }
        switch result {
        case .success:
            continuation.resume()
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }
}

private final class SpeedtestUploadDelegate: SpeedtestHTTPTaskDelegate, URLSessionDataDelegate, @unchecked Sendable {
    private let deadline: TimeInterval
    private let onBytesSent: @Sendable (Int) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<SpeedtestUploadTaskResult, Error>?
    private var httpStatusCode: Int?

    init(deadline: TimeInterval, onBytesSent: @escaping @Sendable (Int) -> Void) {
        self.deadline = deadline
        self.onBytesSent = onBytesSent
    }

    func run(task: URLSessionUploadTask) async throws -> SpeedtestUploadTaskResult {
        let taskBox = SpeedtestURLSessionTaskBox()
        let timeoutTask = Task { [deadline, taskBox] in
            let seconds = max(0, deadline - speedtestMonotonicSeconds())
            if seconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            }
            taskBox.cancel()
        }
        defer { timeoutTask.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<SpeedtestUploadTaskResult, Error>) in
                lock.lock()
                self.continuation = continuation
                lock.unlock()
                taskBox.set(task)
                task.resume()
            }
        } onCancel: {
            taskBox.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let status = (response as? HTTPURLResponse)?.statusCode
        lock.lock()
        httpStatusCode = status
        lock.unlock()
        completionHandler((200..<300).contains(status ?? 0) ? .allow : .cancel)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        let count = max(0, Int(bytesSent))
        guard count > 0 else { return }
        onBytesSent(count)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let status = httpStatusCode ?? (task.response as? HTTPURLResponse)?.statusCode
        lock.unlock()
        let expired = speedtestHTTPDeadlineReached(error: error, now: speedtestMonotonicSeconds(), deadline: deadline)
        if let error, !expired, (status == nil || (200..<300).contains(status ?? 0)) {
            finish(.failure(error))
            return
        }
        finish(.success(.init(httpStatusCode: status, atDeadline: expired)))
    }

    private func finish(_ result: Result<SpeedtestUploadTaskResult, Error>) {
        let continuation: CheckedContinuation<SpeedtestUploadTaskResult, Error>?
        lock.lock()
        continuation = self.continuation
        self.continuation = nil
        lock.unlock()

        guard let continuation else { return }
        switch result {
        case .success(let uploadResult):
            continuation.resume(returning: uploadResult)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }
}

func speedtestHTTPDeadlineReached(error: Error?, now: TimeInterval, deadline: TimeInterval) -> Bool {
    guard now >= deadline, let error else { return false }
    if error is CancellationError { return true }
    // URLSession peut remettre un NSError qui ne se convertit pas en URLError.
    let nsError = error as NSError
    return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
}

/// Collected (start, end, bytes) samples used to derive p90 / p95 / peak via
/// 1-second windows post-test, mirroring `measuredThroughputWindows` on
/// Android.
///
/// Lock-based (pas actor) : les callbacks iPerf poussaient `append` via
/// `Task { await box.append }` sans attendre, ce qui faisait perdre des
/// samples au moment de `publicStats` → séries vides / graphes plats faux.
final class SpeedtestSamplesBox: @unchecked Sendable {
    struct Sample: Sendable { let startMs: Double; let endMs: Double; let bytes: Int }
    private let lock = NSLock()
    private var samples: [Sample] = []

    func reset() { lock.lock(); samples.removeAll(keepingCapacity: true); lock.unlock() }

    func append(start: Double, end: Double, bytes: Int) {
        guard bytes >= 0, end > start else { return }
        lock.lock()
        samples.append(Sample(startMs: start, endMs: end, bytes: bytes))
        lock.unlock()
    }

    struct PublicStats: Sendable {
        let p90: Double?
        let p95: Double?
        let peak: Double
        let windowCount: Int
        let seriesMbps: [Double]
    }

    /// Débit crête « nPerf » : moyenne de la MEILLEURE fenêtre glissante couvrant
    /// `SpeedtestEngineConfig.peakWindowRatio` de la durée utile.
    ///
    /// Remplace l'ancien « max des fenêtres d'1 s », qui mesurait autre chose : une
    /// rafale de 600 ms suffisait à le faire doubler, alors qu'elle ne représente
    /// pas un débit tenu. Trois conséquences voulues — la valeur baisse sur les
    /// liens instables (c'est le but), elle devient comparable au débit crête
    /// annoncé par nPerf, et elle s'élargit avec la durée du test au lieu de rester
    /// figée à 1 s.
    ///
    /// Fenêtres ancrées sur la FIN de chaque échantillon, pas tuilées depuis zéro :
    /// une tuile fixe coupe en deux une rafale à cheval sur sa frontière et la
    /// dilue. C'est aussi ce que fait déjà Android, et les deux plateformes doivent
    /// donner le même nombre sur la même trace.
    ///
    /// `flooredAt` garde le filet existant : un pic ne peut pas être sous la
    /// moyenne du test.
    func snapshotIntervals() -> [SpeedtestMeasurementInterval] {
        lock.lock()
        defer { lock.unlock() }
        var result: [SpeedtestMeasurementInterval] = []
        for sample in samples {
            let start = Int64(sample.startMs.rounded()), end = Int64(sample.endMs.rounded())
            if end > start {
                result.append(.init(startMs: start, endMs: end, bytes: Int64(sample.bytes)))
            } else if let previous = result.popLast() {
                result.append(.init(startMs: previous.startMs, endMs: previous.endMs, bytes: previous.bytes + Int64(sample.bytes)))
            }
        }
        return result
    }

    func nperfPeakMbps(usefulDurationMs: Double, flooredAt average: Double) -> Double {
        let window = max(1000, Int64((usefulDurationMs * 0.30).rounded(.down)))
        return max(average, SpeedtestTraceMath.windows(snapshotIntervals(), windowMs: window).map(\.mbps).max() ?? 0)
    }

    func publicStats(windowMs: Double, graceMs: Double, endMs: Double) -> PublicStats {
        let start = Int64(graceMs.rounded()), end = Int64(endMs.rounded())
        let clipped = snapshotIntervals().compactMap { sample -> SpeedtestMeasurementInterval? in
            let lower = max(start, sample.startMs), upper = min(end, sample.endMs)
            guard upper > lower else { return nil }
            let bytes = (Double(sample.bytes) * Double(upper - lower) / Double(sample.endMs - sample.startMs)).rounded()
            return SpeedtestMeasurementInterval(startMs: lower, endMs: upper, bytes: Int64(bytes))
        }
        let speeds = SpeedtestTraceMath.windows(clipped, windowMs: Int64(windowMs.rounded())).map(\.mbps)
        return PublicStats(p90: SpeedtestTraceMath.percentile(speeds, 0.90), p95: SpeedtestTraceMath.percentile(speeds, 0.95),
                           peak: speeds.max() ?? 0, windowCount: speeds.count, seriesMbps: speeds)
    }

}

/// Émetteur du débit live pour l'aiguille du cadran : débit INSTANTANÉ calculé
/// sur une fenêtre GLISSANTE (~1 s) de relevés cumulés, lissé par un léger EMA
/// pour éviter le tremblement. L'aiguille suit ainsi le réseau en temps réel —
/// l'ancienne version affichait la moyenne cumulée lissée, qui traînait
/// systématiquement derrière le débit courant. La valeur FINALE affichée reste
/// la moyenne cumulée post-grace, calculée en fin de phase (inchangée).
/// `@unchecked Sendable` : la conformité est assurée par le verrou ci-dessous,
/// pas par le compilateur. L'état était auparavant muté SANS synchronisation
/// alors que `observe(...)` est appelé depuis les callbacks `NWConnection`
/// (queues réseau) : deux `append`/`removeFirst` concurrents sur un `Array`
/// Swift corrompent le buffer et font crasher le processus.
/// Volume de données consommé par les speedtests, tous moteurs confondus.
///
/// Un Drive Test enchaîne les tests, et un test vaut débit × durée : ~375 Mo à
/// 300 Mb/s sur 10 s. Sans compteur, une session pouvait engloutir plusieurs
/// dizaines de gigaoctets du forfait de l'utilisateur sans que rien ne l'indique.
///
/// Le comptage utilise les deltas des échantillonneurs, sauf pour les envois
/// HTTPS où le compteur de trafic inclut aussi les requêtes invalidées.
final class SpeedtestDataMeter: @unchecked Sendable {
    static let shared = SpeedtestDataMeter()

    private let total = OSAllocatedUnfairLock(initialState: 0)

    /// Octets consommés depuis le dernier `reset()`.
    var bytes: Int { total.withLock { $0 } }

    func add(_ delta: Int) {
        guard delta > 0 else { return }
        total.withLock { $0 += delta }
    }

    func reset() { total.withLock { $0 = 0 } }
}

final class SpeedtestLiveSampler: @unchecked Sendable {
    private struct Point {
        let elapsedMs: Double
        let totalBytes: Int
    }

    private struct State {
        var points: [Point] = []
        var emaMbps: Double = 0
        /// Dernier débit instantané NON lissé (fenêtre glissante brute) — sert
        /// notamment à la décision de grace adaptative.
        var lastInstantMbps: Double = 0
        /// Dernier total cumulé vu, pour n'ajouter au compteur global que le
        /// delta — un total ne s'additionne pas, il se dérive.
        var lastCountedTotal: Int = 0
    }

    private let windowMs: Double
    private let smoothing: Double
    private let smoothBatchedWrites: Bool
    private let countsTraffic: Bool
    private let state = OSAllocatedUnfairLock(initialState: State())

    func reset() { state.withLock { $0 = State() } }

    var lastInstantMbps: Double { state.withLock { $0.lastInstantMbps } }

    init(windowMs: Double = 1_000, smoothing: Double = 0.35,
         smoothBatchedWrites: Bool = false, countsTraffic: Bool = true) {
        self.smoothBatchedWrites = smoothBatchedWrites
        self.countsTraffic = countsTraffic
        self.windowMs = max(1, windowMs)
        self.smoothing = min(1, max(0.01, smoothing))
    }

    /// À appeler à chaque tick avec le TOTAL cumulé d'octets : renvoie le débit
    /// instantané lissé (fenêtre glissante), indépendant de la grace — pendant
    /// le warm-up l'aiguille montre déjà le débit réel, seule la moyenne
    /// l'exclut.
    func observe(totalBytes: Int, elapsedMs: Double) -> Double {
        state.withLock { s in
            // Comptabilise le volume AVANT toute sortie anticipée : les premiers
            // ticks repartent par `guard s.points.count >= 2` et leurs octets
            // seraient sinon perdus du compteur.
            if countsTraffic { SpeedtestDataMeter.shared.add(totalBytes - s.lastCountedTotal) }
            s.lastCountedTotal = max(s.lastCountedTotal, totalBytes)
            guard elapsedMs.isFinite, elapsedMs > 0, totalBytes >= 0 else { return s.emaMbps }
            if s.points.isEmpty { s.points.append(Point(elapsedMs: 0, totalBytes: 0)) }
            guard let previous = s.points.last, elapsedMs > previous.elapsedMs, totalBytes >= previous.totalBytes else { return s.emaMbps }
            let tickMs = elapsedMs - previous.elapsedMs
            s.points.append(Point(elapsedMs: elapsedMs, totalBytes: totalBytes))
            // Conserve un point au-delà de la fenêtre pour que le delta couvre
            // toujours ~windowMs une fois la fenêtre remplie.
            while s.points.count > 2, s.points[1].elapsedMs <= elapsedMs - windowMs {
                s.points.removeFirst()
            }
            guard s.points.count >= 2, let first = s.points.first else { return s.emaMbps }
            let lower = max(0, elapsedMs - windowMs)
            let second = s.points[1]
            let ratio = max(0, min(1, (lower - first.elapsedMs) / (second.elapsedMs - first.elapsedMs)))
            let baseline = Double(first.totalBytes) + Double(second.totalBytes - first.totalBytes) * ratio
            let spanMs = elapsedMs - lower
            guard spanMs > 0 else { return s.emaMbps }
            let instant = max(0, Double(totalBytes) - baseline) * 8 / spanMs / 1000
            s.lastInstantMbps = instant
            if s.emaMbps == 0 {
                s.emaMbps = instant
            } else {
                // En UL les écritures peuvent être confirmées par rafales.
                // Amortir uniquement l'aiguille en cas de palier dans la fenêtre.
                // Le débit initial, les intervalles et le bilan restent bruts.
                let gap = smoothBatchedWrites && zip(s.points, s.points.dropFirst()).contains { a, b in
                    a.elapsedMs > 0 && a.elapsedMs >= lower && a.totalBytes == b.totalBytes
                }
                let weight = gap ? min(0.20, smoothing) : smoothing
                let alpha = 1 - pow(1 - weight, tickMs / 150)
                s.emaMbps = (alpha * instant) + ((1 - alpha) * s.emaMbps)
            }
            return s.emaMbps
        }
    }
}

// MARK: - Persistance des sauvegardes speedtest (SwiftData iOS 17+ / repli JSON iOS 16)

/// Sauvegarde speedtest en attente d'envoi (persistée AVANT le POST, renvoyée plus tard).
/// Au niveau fichier (au lieu d'imbriquée dans SpeedtestService) pour être référencée par
/// le protocole de store et l'entité SwiftData.
struct PendingSpeedtestSave: Codable, Equatable, Sendable {
    let id: String
    let result: SpeedtestRunResult
    let streams: Int
    let deviceModel: String
    let createdAt: Date
    /// Intention de visibilité capturée à la création. Les anciennes entrées
    /// conservent leur choix (`nil` = non publié), même après le changement de
    /// valeur par défaut pour les nouvelles mesures.
    let isVisibleOnMap: Bool?
    /// Précision capturée ; optionnelle pour préserver les anciennes files locales.
    let shareExactLocation: Bool?
    /// Généré et persisté AVANT le POST : le même secret survit à un commit serveur dont
    /// la réponse aurait été perdue.
    let guestDeleteToken: String?
    /// Id LOCAL de la session Drive Test en cours (UUID) si ce speedtest a été lancé
    /// pendant un drive → rattachement serveur. Optionnel pour décoder les files locales
    /// sérialisées avant cet ajout (`nil` = speedtest hors drive).
    let driveSessionId: String?
    /// Portée capturée à la création. `nil` désigne une ancienne entrée mise en
    /// quarantaine et jamais attribuée automatiquement au compte courant.
    var ownerScopeId: String? = LocalAccountScope.currentOwnerScopeId
}

/// File des sauvegardes speedtest en attente, abstraite pour offrir deux implémentations
/// derrière la MÊME API asynchrone :
/// - **iOS 17+** : `SwiftDataSpeedtestPendingStore` (vraie base embarquée SwiftData) ;
/// - **iOS 16**  : repli `DiskCacheSpeedtestPendingStore` (JSON durable, Application Support).
protocol SpeedtestPendingStoring: Sendable {
    func loadAll() async -> [PendingSpeedtestSave]
    /// Les chemins produit doivent distinguer une file vide d'une lecture
    /// impossible ; aucune écriture ne peut écraser une source illisible.
    func loadAllValidated() async throws -> [PendingSpeedtestSave]
    func replaceAll(_ values: [PendingSpeedtestSave]) async throws
    /// Insère/remplace UNE entrée (par `id`) de façon atomique côté store. Évite le
    /// read-modify-write multi-appels de l'ancien chemin, où deux ajouts concurrents
    /// (ou un ajout concurrent d'un flush réseau en cours) s'écrasaient (ROB-11).
    func upsert(_ value: PendingSpeedtestSave) async throws
    /// Retire UNE entrée par `id` de façon atomique (no-op si absente).
    func remove(id: String) async
    func removeValidated(id: String) async throws
}

extension SpeedtestPendingStoring {
    func loadAllValidated() async throws -> [PendingSpeedtestSave] { await loadAll() }
    func removeValidated(id: String) async throws { await remove(id: id) }
}

enum SpeedtestPendingStoreError: LocalizedError {
    case migrationIncomplete
    var errorDescription: String? {
        String(localized: "La file de mesures en attente ne peut pas être lue. Les données d’origine sont conservées ; réessaie plus tard.")
    }
}

/// Élément de file lu sans exiger qu'il soit décodable : une entrée abîmée ou
/// écrite par une ancienne version ne rend plus toute la file illisible (MES-37).
/// Un fichier qui n'est pas un tableau reste, lui, une erreur de lecture.
struct LossyPendingSpeedtestSave: Codable {
    let save: PendingSpeedtestSave?
    let raw: JSONValue

    init(from decoder: Decoder) throws {
        save = try? PendingSpeedtestSave(from: decoder)
        raw = save == nil ? try JSONValue(from: decoder) : .null
    }

    func encode(to encoder: Encoder) throws {
        if let save { try save.encode(to: encoder) } else { try raw.encode(to: encoder) }
    }
}

/// Entrées de file illisibles, copiées telles quelles hors de la file pour
/// qu'elles ne bloquent plus les autres mesures (MES-37). Gardées 30 jours pour
/// diagnostic, puis effacées ; jamais renvoyées automatiquement.
struct SpeedtestPendingQuarantine: Sendable {
    static let lifetime: TimeInterval = 30 * 24 * 3600
    let directory: URL

    static let standard: SpeedtestPendingQuarantine = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return SpeedtestPendingQuarantine(directory: appSupport
            .appendingPathComponent("SignalQuest", isDirectory: true)
            .appendingPathComponent("SpeedtestPendingQuarantine", isDirectory: true))
    }()

    /// Lève si une copie échoue : l'appelant garde alors l'entrée dans la file.
    func store(_ payloads: [Data], now: Date = Date()) throws {
        guard !payloads.isEmpty else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        purgeExpired(now: now)
        for payload in payloads {
            let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("json")
            try payload.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        SQDiagnostics.recordReport("quarantine", area: .speedtestQueue, info: ["count": String(payloads.count)])
    }

    func files() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    }

    func purgeExpired(now: Date = Date()) {
        let key: URLResourceKey = .contentModificationDateKey
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [key]) else { return }
        for url in urls {
            let date = (try? url.resourceValues(forKeys: [key]).contentModificationDate) ?? now
            if now.timeIntervalSince(date) > Self.lifetime { try? FileManager.default.removeItem(at: url) }
        }
    }
}

extension DiskCache {
    /// Lecture tolérante d'une file JSON de sauvegardes en attente (MES-37).
    func readPendingSaves(for key: String) async throws -> [LossyPendingSpeedtestSave] {
        try await read([LossyPendingSpeedtestSave].self, for: key) ?? []
    }
}

/// Fabrique : SwiftData si iOS 17+ ET l'init réussit (migration depuis la file durable),
/// sinon repli sur la file durable JSON (`DiskCache`).
enum SpeedtestPendingStoreFactory {
    static func make(durableCache: DiskCache, key: String) -> SpeedtestPendingStoring {
        if #available(iOS 17, *) {
            return DeferredSpeedtestPendingStore(durableCache: durableCache, key: key)
        }
        return DiskCacheSpeedtestPendingStore(cache: durableCache, key: key)
    }
}

/// Ouvre la base SwiftData au premier accès, sur l'exécuteur de l'acteur, et non
/// plus à la construction des services : le premier chargement de SwiftData
/// coûtait ~60 ms au thread principal avant la première image (TRX-29). Le repli
/// JSON, si la base ne s'ouvre pas, et la migration restent ceux d'avant.
@available(iOS 17, *)
actor DeferredSpeedtestPendingStore: SpeedtestPendingStoring {
    private let durableCache: DiskCache
    private let key: String
    private let storeURL: URL?
    private var opened: SpeedtestPendingStoring?

    init(durableCache: DiskCache, key: String, storeURL: URL? = nil) {
        self.durableCache = durableCache
        self.key = key
        self.storeURL = storeURL
    }

    /// Synchrone dans l'acteur : deux premiers accès concurrents ouvrent une seule base.
    private func store() -> SpeedtestPendingStoring {
        if let opened { return opened }
        let store: SpeedtestPendingStoring = SwiftDataSpeedtestPendingStore(
            storeURL: storeURL, legacyCache: durableCache, legacyKey: key
        ) ?? DiskCacheSpeedtestPendingStore(cache: durableCache, key: key)
        opened = store
        return store
    }

    var isOpened: Bool { opened != nil }

    func loadAll() async -> [PendingSpeedtestSave] { await store().loadAll() }
    func loadAllValidated() async throws -> [PendingSpeedtestSave] { try await store().loadAllValidated() }
    func replaceAll(_ values: [PendingSpeedtestSave]) async throws { try await store().replaceAll(values) }
    func upsert(_ value: PendingSpeedtestSave) async throws { try await store().upsert(value) }
    func remove(id: String) async { await store().remove(id: id) }
    func removeValidated(id: String) async throws { try await store().removeValidated(id: id) }
}

/// Repli iOS 16 : lit/écrit tout le tableau dans la file durable (`DiskCache` en
/// Application Support). Comportement identique à l'accès direct précédent.
struct DiskCacheSpeedtestPendingStore: SpeedtestPendingStoring {
    let cache: DiskCache
    let key: String
    let quarantine: SpeedtestPendingQuarantine
    private let mutations = SpeedtestMutationQueue()

    init(cache: DiskCache, key: String, quarantine: SpeedtestPendingQuarantine = .standard) {
        self.cache = cache; self.key = key; self.quarantine = quarantine
    }

    func loadAll() async -> [PendingSpeedtestSave] {
        (try? await loadAllValidated()) ?? []
    }

    /// Les entrées illisibles sont ignorées ici ; la prochaine écriture les
    /// déplace en quarantaine.
    func loadAllValidated() async throws -> [PendingSpeedtestSave] {
        try await cache.readPendingSaves(for: key).compactMap(\.save)
    }

    func replaceAll(_ values: [PendingSpeedtestSave]) async throws {
        // Un fichier illisible en entier lève ici et n'est jamais écrasé. Les
        // seules entrées illisibles sont copiées en quarantaine AVANT de quitter
        // la file.
        let unreadable = try await cache.readPendingSaves(for: key).filter { $0.save == nil }
        try quarantine.store(try unreadable.map { try JSONEncoder().encode($0.raw) })
        if values.isEmpty {
            await cache.remove(key)
        } else {
            try await cache.write(values, for: key)
        }
    }

    // Serialize the full read-modify-write operation across suspension points.
    func upsert(_ value: PendingSpeedtestSave) async throws {
        try await mutations.perform {
            var values = try await loadAllValidated().filter { $0.id != value.id }
            values.append(value)
            try await replaceAll(values)
        }
    }

    func remove(id: String) async {
        try? await removeValidated(id: id)
    }

    func removeValidated(id: String) async throws {
        try await mutations.perform {
            let values = try await loadAllValidated().filter { $0.id != id }
            try await replaceAll(values)
        }
    }

}

/// Entité SwiftData d'une sauvegarde en attente : la sauvegarde est stockée telle quelle
/// en `payload` JSON (toujours lue/écrite d'un bloc) ; `createdAtMs` sert au tri.
@available(iOS 17, *)
@Model
final class SpeedtestPendingEntity {
    @Attribute(.unique) var saveId: String
    var createdAtMs: Int
    var payload: Data

    init(saveId: String, createdAtMs: Int, payload: Data) {
        self.saveId = saveId
        self.createdAtMs = createdAtMs
        self.payload = payload
    }
}

/// Store SwiftData des sauvegardes en attente. L'API du protocole étant ASYNCHRONE, on
/// l'implémente en `actor` : SwiftData n'est utilisé que sous isolation d'acteur (un seul
/// `ModelContext`, jamais partagé entre threads), sans verrou manuel.
/// ⚠️ À compiler/tester dans Xcode (indisponible sous Linux).
@available(iOS 17, *)
actor SwiftDataSpeedtestPendingStore: SpeedtestPendingStoring {
    private let container: ModelContainer
    /// Créé au premier accès sur l'exécuteur de l'acteur. Le construire dans
    /// `init` liait le contexte a la main queue lorsque AppServices demarrait,
    /// puis l'utilisait hors de cette queue dans les methodes de l'acteur.
    private lazy var context: ModelContext = {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }()
    private let legacyCache: DiskCache?
    private let legacyKey: String
    private let encoder = JSONEncoder.signalQuest
    private let decoder = JSONDecoder.signalQuest
    private let beforeMigrationSave: (@Sendable () throws -> Void)?
    private let quarantine: SpeedtestPendingQuarantine

    /// `init?` : si le `ModelContainer` ne peut pas être créé, la fabrique retombe sur JSON.
    init?(storeURL: URL? = nil, legacyCache: DiskCache? = nil, legacyKey: String,
          beforeMigrationSave: (@Sendable () throws -> Void)? = nil,
          quarantine: SpeedtestPendingQuarantine = .standard) {
        self.beforeMigrationSave = beforeMigrationSave
        self.legacyCache = legacyCache
        self.legacyKey = legacyKey
        self.quarantine = quarantine
        let url = storeURL ?? Self.defaultStoreURL()
        guard let container = try? ModelContainer(
            for: SpeedtestPendingEntity.self,
            configurations: ModelConfiguration(url: url)
        ) else { return nil }
        self.container = container
    }

    func loadAll() async -> [PendingSpeedtestSave] {
        (try? await loadAllValidated()) ?? []
    }

    func loadAllValidated() async throws -> [PendingSpeedtestSave] {
        await importLegacyIfPresent()
        try await ensureLegacyMigrated()
        try quarantineUnreadableRows()
        var descriptor = FetchDescriptor<SpeedtestPendingEntity>()
        descriptor.sortBy = [SortDescriptor(\SpeedtestPendingEntity.createdAtMs, order: .forward)]
        return try context.fetch(descriptor).map { try decoder.decode(PendingSpeedtestSave.self, from: $0.payload) }
    }

    func replaceAll(_ values: [PendingSpeedtestSave]) async throws {
        await importLegacyIfPresent()
        try await ensureLegacyMigrated()
        // Une ligne illisible ne peut jamais être effacée par un replace-all.
        let existing = try validatedEntities()
        // Encoder AVANT toute suppression : une valeur non sérialisable ne
        // laisse pas le ModelContext avec des effacements en attente.
        let encoded = try values.map { save in
            (save, try encoder.encode(save))
        }
        for entity in existing {
            context.delete(entity)
        }
        for (save, payload) in encoded {
            context.insert(SpeedtestPendingEntity(
                saveId: save.id,
                createdAtMs: Int(save.createdAt.timeIntervalSince1970 * 1_000),
                payload: payload
            ))
        }
        try saveContextOrRollback()
    }

    func upsert(_ value: PendingSpeedtestSave) async throws {
        await importLegacyIfPresent()
        try await ensureLegacyMigrated()
        // Après ce point de suspension, tout est synchrone (encode/fetch/delete/
        // insert/save) : la réentrance d'acteur ne peut PAS s'intercaler, donc le
        // remplacement de cette entrée est atomique vis-à-vis d'un autre upsert /
        // remove concurrent (ROB-11).
        let payload = try encoder.encode(value)
        let targetId = value.id
        let existing = try validatedEntities().filter { $0.saveId == targetId }
        for entity in existing { context.delete(entity) }
        context.insert(SpeedtestPendingEntity(
            saveId: value.id,
            createdAtMs: Int(value.createdAt.timeIntervalSince1970 * 1_000),
            payload: payload
        ))
        try saveContextOrRollback()
    }

    func remove(id: String) async {
        try? await removeValidated(id: id)
    }

    func removeValidated(id: String) async throws {
        await importLegacyIfPresent()
        try await ensureLegacyMigrated()
        let matches = try validatedEntities().filter { $0.saveId == id }
        guard !matches.isEmpty else { return }
        for entity in matches { context.delete(entity) }
        try saveContextOrRollback()
    }

    private func validatedEntities() throws -> [SpeedtestPendingEntity] {
        try quarantineUnreadableRows()
        let entities = try context.fetch(FetchDescriptor<SpeedtestPendingEntity>())
        for entity in entities { _ = try decoder.decode(PendingSpeedtestSave.self, from: entity.payload) }
        return entities
    }

    /// Une ligne illisible bloquait toute la file (MES-37). Elle est copiée telle
    /// quelle en quarantaine, PUIS retirée de la base ; si la copie échoue, elle
    /// reste en place et la lecture échoue comme avant. Sans suspension : la
    /// réentrance d'acteur ne peut pas s'intercaler.
    private func quarantineUnreadableRows() throws {
        let unreadable = try context.fetch(FetchDescriptor<SpeedtestPendingEntity>()).filter {
            (try? decoder.decode(PendingSpeedtestSave.self, from: $0.payload)) == nil
        }
        guard !unreadable.isEmpty else { return }
        try quarantine.store(unreadable.map(\.payload))
        for entity in unreadable { context.delete(entity) }
        try saveContextOrRollback()
    }

    private func ensureLegacyMigrated() async throws {
        guard let legacyCache else { return }
        let remaining = try await legacyCache.readPendingSaves(for: legacyKey)
        if !remaining.isEmpty { throw SpeedtestPendingStoreError.migrationIncomplete }
    }

    /// Import unique depuis la file durable JSON (`DiskCache`) au premier `loadAll`, puis
    /// purge de cette file. Idempotent (unicité `saveId`) ; une fois la file legacy vidée,
    /// cette méthode devient un no-op. La logique d'insertion est synchrone (sans point de
    /// suspension) → pas de conflit d'unicité en cas de réentrance d'acteur.
    private func importLegacyIfPresent() async {
        guard let legacyCache else { return }
        let legacy = (try? await legacyCache.readPendingSaves(for: legacyKey)) ?? []
        guard !legacy.isEmpty else { return }
        do {
            let existing = Set(try validatedEntities().map(\.saveId))
            var inserted = false
            for save in legacy.compactMap(\.save) where !existing.contains(save.id) {
                let payload = try encoder.encode(save)
                context.insert(SpeedtestPendingEntity(saveId: save.id,
                    createdAtMs: Int(save.createdAt.timeIntervalSince1970 * 1000), payload: payload))
                inserted = true
            }
            if inserted {
                try beforeMigrationSave?()
                try saveContextOrRollback()
            }
            // Une entrée illisible de l'ancienne file ne bloque plus la migration.
            try quarantine.store(try legacy.filter { $0.save == nil }.map { try JSONEncoder().encode($0.raw) })
        } catch {
            context.rollback()
            return // The source journal remains the recoverable authority.
        }
        await legacyCache.remove(legacyKey)
    }

    private func saveContextOrRollback() throws {
        do { try context.save() } catch { context.rollback(); throw error }
    }

    private static func defaultStoreURL() -> URL {
        let fileManager = FileManager.default
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = appSupport.appendingPathComponent("SignalQuest", isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("SpeedtestPending.store", isDirectory: false)
    }
}


actor SpeedtestSubmissionCoordinator {
    private var active: [String: Task<Void, Error>] = [:]
    func submit(id: String, operation: @escaping @Sendable () async throws -> Void) async throws {
        if let task = active[id] { return try await task.value }
        let task = Task { try await operation() }
        active[id] = task
        defer { active[id] = nil }
        try await task.value
    }
}


actor SpeedtestMutationQueue {
    private var tail: Task<Void, Never>?
    func perform(_ operation: @escaping @Sendable () async throws -> Void) async throws {
        let previous = tail
        let task = Task {
            await previous?.value
            try await operation()
        }
        tail = Task { _ = try? await task.value }
        try await task.value
    }
}


// MARK: - Visibilité propriétaire, isolée de la fiche et des caches d’un autre compte

extension SpeedtestService: SpeedtestVisibilityServicing {
    var visibilitySession: SpeedtestVisibilitySession? {
        let credentials = api.credentials.snapshot()
        guard credentials.accessToken != nil, let owner = LocalAccountScope.sessionSnapshot(),
              api.credentials.isCurrent(credentials), owner.isCurrent else { return nil }
        return SpeedtestVisibilitySession(
            credentialSessionID: credentials.sessionID,
            ownerScopeID: owner.ownerScopeId, localSessionID: owner.sessionId
        )
    }

    private func requireVisibilitySession(_ session: SpeedtestVisibilitySession) throws {
        guard visibilitySession == session else { throw SpeedtestVisibilityError.sessionChanged }
        try Task.checkCancellation()
    }

    private func pendingVisibilityKey(serverID: String, session: SpeedtestVisibilitySession) -> String {
        let scope = "visibility-v1|\(api.config.apiBaseURL.absoluteString)|\(session.ownerScopeID)|\(serverID)"
        return "visibilityPending-\(LocalAccountScope.storageNamespace(for: scope))"
    }

    /// Le registre partagé sérialise les écritures entre deux instances du service.
    /// Aucune requête réseau ni purge de carte ne conserve cette file.
    private static let visibilityJournal = SpeedtestVisibilityMutationRegistry()

    private func reconcileVisibility(
        _ pending: PendingSpeedtestVisibilityMutation, key: String,
        serverID: String, isSharedOnMap: Bool, mapEpoch: Int64?,
        session: SpeedtestVisibilitySession
    ) async throws {
        try requireVisibilitySession(session)
        // Une lecture démarrée pendant un PATCH ne confirme pas sa valeur finale.
        guard !Self.visibilityJournal.isActive(key: key),
              try await historyCache.read(PendingSpeedtestVisibilityMutation.self, for: key) == pending else { return }
        await invalidatePublicMap()
        try requireVisibilitySession(session)
        try await Self.visibilityJournal.mutations.perform { [self] in
            guard try await historyCache.read(PendingSpeedtestVisibilityMutation.self, for: key) == pending,
                  !Self.visibilityJournal.isActive(key: key) else { return }
            try requireVisibilitySession(session)
            // La génération est revérifiée APRÈS la purge : une intention plus
            // récente ne doit recevoir ni cet ancien événement ni cet effacement.
            NotificationCenter.default.post(name: .sqSpeedtestMapVisibilityChanged, object:
                SpeedtestMapVisibilityChange(serverID: serverID, session: session,
                                             isSharedOnMap: isSharedOnMap, mapEpoch: mapEpoch))
            await historyCache.remove(key)
        }
    }

    func visibility(forClientID clientID: UUID, session: SpeedtestVisibilitySession) async throws -> SpeedtestVisibilityState? {
        try requireVisibilitySession(session)
        // La clé est calculée à partir du propriétaire capturé, jamais relue depuis
        // le compte global après un await de DiskCache.
        let key = "serverIds-\(LocalAccountScope.storageNamespace(for: session.ownerScopeID))"
        let serverID: String?
        if let independent = try await historyCache.read(String.self, for: "\(key)-\(clientID.uuidString)") {
            serverID = independent
        } else {
            try requireVisibilitySession(session)
            let ids = try await historyCache.read([String: String].self, for: key) ?? [:]
            if let durable = ids[clientID.uuidString] {
                serverID = durable
            } else {
                try requireVisibilitySession(session)
                let legacy = try await legacyHistoryCache.read([String: String].self, for: key) ?? [:]
                serverID = legacy[clientID.uuidString]
            }
        }
        try requireVisibilitySession(session)
        guard let serverID, !serverID.isEmpty else { return nil }
        guard let encodedID = serverID.addingPercentEncoding(withAllowedCharacters:
            .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) else {
            throw SpeedtestVisibilityError.unconfirmedResponse
        }
        let pendingKey = pendingVisibilityKey(serverID: serverID, session: session)
        // Capturer avant GET évite de traiter sa réponse comme confirmation
        // d'une intention qui n'existait pas au début de la lecture.
        let pending = try await historyCache.read(PendingSpeedtestVisibilityMutation.self, for: pendingKey)
        let pendingWasActive = Self.visibilityJournal.isActive(key: pendingKey)
        try requireVisibilitySession(session)
        let detail = try await api.request(
            APIEndpoint(path: "/api/speedtests/\(encodedID)", headers: ["Cache-Control": "no-cache"]),
            as: SpeedtestDetail.self, expectedSessionID: session.credentialSessionID
        )
        try requireVisibilitySession(session)
        guard detail.id == serverID,
              let isOwner = detail.isOwner, let isVisible = detail.isVisibleOnMap,
              let isPublic = detail.isPublic else {
            throw SpeedtestVisibilityError.unconfirmedResponse
        }
        let hasPosition: Bool
        if let latitude = detail.latitude, let longitude = detail.longitude {
            hasPosition = latitude.isFinite && longitude.isFinite
                && abs(latitude) <= 90 && abs(longitude) <= 180
        } else { hasPosition = false }
        let state = SpeedtestVisibilityState(
            id: serverID, isOwner: isOwner, isVisibleOnMap: isVisible,
            isPublic: isPublic, hasMapPosition: hasPosition
        )
        if isOwner, let pending, !pendingWasActive {
            try await reconcileVisibility(pending, key: pendingKey, serverID: serverID,
                                          isSharedOnMap: state.isSharedOnMap, mapEpoch: nil, session: session)
        }
        try requireVisibilitySession(session)
        return state
    }

    func setVisibility(serverID: String, visible: Bool, session: SpeedtestVisibilitySession) async throws -> SpeedtestVisibilityResponse {
        try requireVisibilitySession(session)
        guard !serverID.isEmpty,
              let encodedID = serverID.addingPercentEncoding(withAllowedCharacters:
                .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) else {
            throw SpeedtestVisibilityError.unconfirmedResponse
        }
        let body = try JSONEncoder.signalQuest.encode(
            ["isVisibleOnMap": visible]
        )
        let pending = PendingSpeedtestVisibilityMutation(generation: UUID())
        let pendingKey = pendingVisibilityKey(serverID: serverID, session: session)
        Self.visibilityJournal.begin(pending.generation, key: pendingKey)
        defer { Self.visibilityJournal.end(pending.generation) }
        // Pas de PATCH sans journal durable : crash ou réponse perdue pourront
        // être réconciliés par un GET propriétaire, même après relance.
        try await Self.visibilityJournal.mutations.perform { [self] in
            try requireVisibilitySession(session)
            try await historyCache.write(pending, for: pendingKey)
        }
        try requireVisibilitySession(session)
        let response = try await api.request(
            APIEndpoint(path: "/api/speedtests/\(encodedID)", method: .patch,
                        headers: ["Content-Type": "application/json"], body: body),
            as: SpeedtestVisibilityResponse.self, expectedSessionID: session.credentialSessionID
        )
        try requireVisibilitySession(session)
        try response.validate(serverID: serverID, requestedVisibility: visible)
        Self.visibilityJournal.end(pending.generation)
        try await reconcileVisibility(pending, key: pendingKey, serverID: serverID,
                                      isSharedOnMap: response.isSharedOnMap, mapEpoch: response.mapEpoch,
                                      session: session)
        return response
    }
}

/// Aucune mesure ni coordonnée dans le journal : une génération de réconciliation.
private struct PendingSpeedtestVisibilityMutation: Codable, Equatable, Sendable {
    let generation: UUID
}

private final class SpeedtestVisibilityMutationRegistry: @unchecked Sendable {
    let mutations = SpeedtestMutationQueue()
    private let lock = NSLock()
    private var active: [UUID: String] = [:]
    func begin(_ id: UUID, key: String) { lock.withLock { active[id] = key } }
    func end(_ id: UUID) { lock.withLock { _ = active.removeValue(forKey: id) } }
    func isActive(key: String) -> Bool { lock.withLock { active.values.contains(key) } }
}

#if DEBUG && targetEnvironment(simulator)
/// Parcours du cadran sur simulateur, sans réseau, télémétrie ni résultat à enregistrer.
private enum SpeedtestOfflineQA {
    static func replay(_ progress: SpeedtestProgressHandler?) async throws -> Never {
        if AppEnvironment.hasQAFlag("speedtest-stability-live") {
            try await replayLiveStability(progress)
        }
        if AppEnvironment.hasQAFlag("speedtest-fail") {
            try await Task.sleep(for: .milliseconds(350))
            throw SpeedtestEngineError.pingFailed
        }
        if ProcessInfo.processInfo.environment["SQ_QA_SPEEDTEST_ADAPTIVE_SCALE"] == "1" {
            try await replayAdaptiveScale(progress)
        }
        let name = "Laboratoire B"
        let states: [SpeedtestLiveProgress] = [
            .init(phase: .ping, stage: "preparation"),
            .init(phase: .ping, serverName: name, notice: "Laboratoire A occupé — test sur Laboratoire B",
                  stage: "serverChange"),
            .idlePing(values: Array(repeating: 12, count: 7), protocolName: "ICMP", target: 7, serverName: name),
            .init(phase: .download, serverName: name, stage: "portChange"),
            // À débit égal, l'arc ne se déplace pas au démarrage du chronomètre.
            .init(phase: .download, currentMbps: 120, fraction: 0, downloadLiveMbps: 120,
                  serverName: name, stage: "warmup", usefulElapsedSeconds: 0),
            .init(phase: .download, currentMbps: 120, fraction: 0.3, downloadLiveMbps: 120,
                  downloadAverageMbps: 120, serverName: name, stage: "measurement", usefulElapsedSeconds: 3,
                  usefulDurationSeconds: 10),
            // Le débit baisse pendant que le temps avance.
            .init(phase: .download, currentMbps: 40, fraction: 0.6, downloadLiveMbps: 40,
                  downloadAverageMbps: 80, serverName: name, stage: "measurement", usefulElapsedSeconds: 6,
                  usefulDurationSeconds: 10),
            .init(phase: .upload, serverName: name, stage: "warmup", usefulElapsedSeconds: 0),
            // La mesure a commencé, le client n’a encore confirmé aucune écriture utile.
            .measurement(phase: .upload, serverName: name, elapsed: 2, duration: 10, bytes: 0, liveMbps: 0),
            .init(phase: .upload, currentMbps: 20, fraction: 0.5, downloadAverageMbps: 80,
                  uploadLiveMbps: 20, uploadAverageMbps: 20, serverName: name, stage: "measurement",
                  usefulElapsedSeconds: 5, usefulDurationSeconds: 10)
        ]
        for state in states {
            try Task.checkCancellation()
            if !state.pingSamples.isEmpty, AppEnvironment.hasQAFlag("speedtest-stability") {
                let values: [Double] = [19, 15, 14, 18, 12, 13, 14]
                for count in 1...values.count {
                    try Task.checkCancellation()
                    progress?(.idlePing(values: Array(values.prefix(count)), protocolName: "ICMP",
                                        target: values.count, serverName: name))
                    // Les échos intermédiaires suivent le rythme ICMP réel.
                    if count < values.count {
                        try await Task.sleep(for: .milliseconds(count == 1 ? 3_800 : 120))
                    }
                }
                // Aucune pause après le dernier écho, comme le moteur iPerf.
                progress?(.init(phase: .download, pingFinalMs: values.min(), jitterMs: SpeedMetricCalculator.jitter(values),
                                pingProtocol: "ICMP", serverName: name, stage: "preparation", usefulElapsedSeconds: 0))
                try await Task.sleep(for: .seconds(4))
                continue
            }
            progress?(state)
            try await Task.sleep(for: .seconds(3))
        }
        throw CancellationError()
    }

    /// La boucle TCP du moteur conserve sa cadence et écarte elle-même la chauffe.
    private static func replayLiveStability(_ progress: SpeedtestProgressHandler?) async throws -> Never {
        actor LocalProbe: SpeedtestTCPProbing {
            private var delays = [28, 19, 17, 15, 14, 16, 19, 17, 15, 13, 12, 14, 18, 16, 14, 13, 15, 14, 16]
            private let simulateLoss = AppEnvironment.hasQAFlag("speedtest-stability-loss")

            func connectLatencyMs(host: String, port: UInt16, timeoutSeconds: TimeInterval) async throws -> Double {
                guard !delays.isEmpty else { throw URLError(.timedOut) }
                let delay = delays.removeFirst()
                if simulateLoss && delays.count == 12 {
                    try await Task.sleep(for: .seconds(timeoutSeconds))
                    throw URLError(.timedOut)
                }
                try await Task.sleep(for: .milliseconds(delay))
                return Double(delay)
            }
        }

        let name = "SignalQuest · Démo locale"
        progress?(.init(phase: .ping, pingSampleTarget: SpeedtestIdlePingWindow.target, serverName: name))
        let series = await SpeedtestService.measureIdleTcpSeries(
            host: "127.0.0.1", port: 443, serverName: name, progress: progress,
            minimumValidSamples: 2, tcpProbe: LocalProbe()
        )
        try Task.checkCancellation()
        progress?(.init(phase: .download, pingFinalMs: series.values.min(),
                        jitterMs: SpeedMetricCalculator.jitter(series.values), pingProtocol: "TCP",
                        serverName: name, stage: "preparation", usefulElapsedSeconds: 0))
        try await Task.sleep(for: .milliseconds(600))

        let rates: [Double] = [
            96, 237, 461, 606, 726, 814, 788, 842, 842, 842, 842, 842, 842, 842, 842,
            933, 1_084, 1_238, 1_347, 1_288, 1_378, 1_457, 1_512, 1_488, 1_503, 1_492, 1_506, 1_498, 1_510,
            1_504, 1_508, 1_498, 1_512, 1_503, 1_514
        ]
        var sum = 0.0
        for (index, rate) in rates.enumerated() {
            try Task.checkCancellation()
            let count = Double(index + 1)
            let elapsed = count * 0.15
            sum += rate
            progress?(.init(phase: .download, currentMbps: rate, fraction: elapsed / 10,
                            downloadLiveMbps: rate, downloadAverageMbps: sum / count, serverName: name,
                            stage: "measurement", usefulElapsedSeconds: elapsed, usefulDurationSeconds: 10))
            try await Task.sleep(for: .milliseconds(150))
        }
        throw CancellationError()
    }

    /// Le scénario ne fournit que des débits et des temps. Le cadran décide
    /// lui-même des changements de plafond et du moment où ils sont stabilisés.
    private static func replayAdaptiveScale(_ progress: SpeedtestProgressHandler?) async throws -> Never {
        let name = "Laboratoire B"
        progress?(.init(phase: .ping, stage: "preparation"))
        try await Task.sleep(for: .seconds(1))
        progress?(.idlePing(values: Array(repeating: 12, count: 7), protocolName: "ICMP", target: 7, serverName: name))
        try await Task.sleep(for: .seconds(1))

        // Huit échantillons par seconde sur 30 s. Quatre paliers de 5 s,
        // quatre oscillations de 500 ms autour du giga, puis 8 s stables.
        let plateaus: [Double] = [842, 1_800, 4_200, 8_640]
        var rates = plateaus.flatMap { Array(repeating: $0, count: 40) }
        for _ in 0..<4 { rates += [960, 960, 1_040, 1_040] }
        rates += Array(repeating: 842, count: 64)
        var sum = 0.0
        for (index, rate) in rates.enumerated() {
            try Task.checkCancellation()
            let count = Double(index + 1)
            sum += rate
            progress?(.init(phase: .download, currentMbps: rate, fraction: count / Double(rates.count),
                            downloadLiveMbps: rate, downloadAverageMbps: sum / count, serverName: name,
                            stage: "measurement", usefulElapsedSeconds: count / 8, usefulDurationSeconds: 30))
            try await Task.sleep(for: .milliseconds(125))
        }
        let average = sum / Double(rates.count)
        // Un envoi 5G, puis celui d'une fibre à plus d'un gigabit.
        for sample in 1...96 {
            try Task.checkCancellation()
            let elapsed = Double(sample) / 8
            let rate = sample <= 48 ? 120.0 : 1_334
            progress?(.init(phase: .upload, currentMbps: rate, fraction: elapsed / 30,
                            downloadAverageMbps: average, uploadLiveMbps: rate, uploadAverageMbps: rate,
                            serverName: name, stage: "measurement", usefulElapsedSeconds: elapsed, usefulDurationSeconds: 30))
            try await Task.sleep(for: .milliseconds(125))
        }
        throw CancellationError()
    }
}
#endif

/// Démo (`--demo-data`) : les trois tests « Sur ton compte » et leur détail, à Lyon, ville neutre
/// de la démo. Les dates suivent l'heure du lancement.
enum SpeedtestDemoHistory {
    private struct Entry {
        let id: String
        let download: Double
        let upload: Double
        let ping: Double
        let networkType: String
        let daysAgo: Double
    }

    private static let entries = [
        Entry(id: "demo-a", download: 412.6, upload: 61.3, ping: 19, networkType: "NR", daysAgo: 2),
        Entry(id: "demo-b", download: 58.4, upload: 12.1, ping: 34, networkType: "LTE", daysAgo: 6),
        Entry(id: "demo-c", download: 7.9, upload: 1.8, ping: 72, networkType: "LTE", daysAgo: 11),
    ]

    static func tests(now: Date = Date()) -> [SocialShareableSpeedtest] {
        entries.map {
            SocialShareableSpeedtest(id: $0.id, downloadSpeed: $0.download, uploadSpeed: $0.upload, ping: $0.ping,
                                     networkType: $0.networkType, mobileOperator: "Orange",
                                     timestamp: now.addingTimeInterval(-86_400 * $0.daysAgo))
        }
    }

    static func detail(id: String, now: Date = Date()) -> SpeedtestDetail? {
        guard let entry = entries.first(where: { $0.id == id }) else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = formatter.string(from: now.addingTimeInterval(-86_400 * entry.daysAgo))
        let json = """
        {"id": "\(entry.id)", "timestamp": "\(date)", "measuredAt": "\(date)", "createdAt": "\(date)",
         "downloadSpeed": \(entry.download), "averageSpeed": \(entry.download), "downloadAvg": \(entry.download),
         "downloadMax": \(entry.download * 1.12), "uploadSpeed": \(entry.upload), "uploadAvg": \(entry.upload),
         "uploadMax": \(entry.upload * 1.1), "ping": \(entry.ping), "pingAvg": \(entry.ping),
         "pingMin": \(entry.ping - 3), "pingMax": \(entry.ping + 9), "jitter": 2.4, "testDuration": 15,
         "connectionType": "cellular", "networkType": "\(entry.networkType)", "mobileOperator": "Orange",
         "connectionKind": "\(entry.networkType == "NR" ? "CELLULAR_5G_NSA" : "CELLULAR_4G")",
         "mcc": 208, "mnc": 1, "marketCode": "FR", "latitude": 45.764, "longitude": 4.8357, "city": "Lyon",
         "deviceType": "ios", "deviceModel": "iPhone", "isPublic": true, "isOwner": true}
        """
        return try? JSONDecoder.signalQuest.decode(SpeedtestDetail.self, from: Data(json.utf8))
    }
}
