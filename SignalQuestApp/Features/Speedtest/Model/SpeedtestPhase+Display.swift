import SwiftUI

extension SpeedtestPhase {
    /// Vocabulaire du lexique, traduit : « Ping », « Sync » et « Erreur »
    /// restaient en français dans l'app anglaise (MES-24, TRX-25).
    var displayTitle: String {
        switch self {
        case .idle: return String(localized: "Prêt")
        case .ping: return String(localized: "Latence")
        case .download: return String(localized: "Réception")
        case .upload: return String(localized: "Envoi")
        case .saving: return String(localized: "Synchronisation")
        case .finished: return String(localized: "Résultat")
        case .failed: return String(localized: "Erreur")
        }
    }

    /// Libellé de phase du cadran (casse normale, DA « Crème & Terre cuite »).
    /// `displayTitle` reste utilisé tel quel par la Live Activity.
    var dialTitle: String {
        switch self {
        case .idle: return String(localized: "Prêt à mesurer")
        case .ping: return String(localized: "Latence")
        case .download: return String(localized: "Réception")
        case .upload: return String(localized: "Envoi")
        case .saving: return String(localized: "Synchronisation")
        case .finished: return String(localized: "Résultat")
        case .failed: return String(localized: "Erreur")
        }
    }

    var order: Int {
        switch self {
        case .idle: return 0
        case .ping: return 1
        case .download: return 2
        case .upload: return 3
        case .saving, .finished: return 4
        case .failed: return 0
        }
    }
}

/// Le moteur émet des mises à jour partielles. L'écran, le Drive Test et CarPlay
/// partagent les mêmes règles de présentation et d'invalidation des mesures.
extension SpeedtestLiveProgress {
    var isSelectingServer: Bool {
        phase == .ping && (stage == "preparation" || stage == "serverChange")
    }

    var showsStability: Bool {
        phase == .ping || (phase == .download && stage == "preparation" && !pingSamples.isEmpty)
    }

    var resetsTransfer: Bool {
        stage == "preparation" || stage == "portChange" || stage == "reconnecting"
    }

    var displayTitle: String {
        switch stage {
        case "serverChange": return String(localized: "Changement de serveur")
        case "portChange": return String(localized: "Changement de port")
        case "reconnecting": return String(localized: "Reconnexion")
        case "preparation": return String(localized: "Préparation")
        case "warmup": return String(localized: "Chauffe")
        default: return phase.displayTitle
        }
    }

    /// Avant le premier octet utile, le zéro d'initialisation n'est pas un débit.
    /// Un vrai zéro de latence reste affichable.
    var gaugeValue: Double? {
        guard !isSelectingServer, !resetsTransfer else { return nil }
        let live: Double?
        let average: Double?
        switch phase {
        case .ping: return pingLiveMs ?? pingFinalMs
        case .download:
            live = downloadLiveMbps
            average = downloadAverageMbps
        case .upload:
            guard stage != "warmup" else { return nil }
            live = uploadLiveMbps
            average = uploadAverageMbps
        case .saving, .finished: return uploadAverageMbps ?? downloadAverageMbps
        default: return nil
        }
        let value = live ?? average ?? currentMbps
        guard value.isFinite, value > 0 || (value == 0 && (average ?? 0) > 0) else { return nil }
        return value
    }

    func merging(_ next: Self) -> Self {
        // Le signal explicite couvre également deux hôtes homonymes. Un retour
        // à la latence après transfert invalide aussi la cible précédente.
        if next.isSelectingServer || (next.phase == .ping && phase != .ping) { return next }
        if let previous = serverName, let target = next.serverName, previous != target, !isSelectingServer {
            return next
        }
        let finalizing = next.phase == .saving || next.phase == .finished
        // Même sans premier octet utile, la valeur de chauffe cesse d’être valide.
        let startsMeasurement = next.stage == "measurement" && (stage != "measurement" || next.usefulElapsedSeconds == 0)
        let resetTransfer = next.resetsTransfer || startsMeasurement
        let resetDownload = finalizing || (resetTransfer && next.phase == .download)
        let resetUpload = finalizing || (resetTransfer && next.phase == .upload)
        // Sans ICMP, les RTT viennent des connexions des flux descendants.
        // Le changement de démon rend ces seuls RTT caducs.
        let retryingTCP = next.phase == .download && next.stage == "portChange" && pingProtocol == "TCP"
        // Une réponse isolée peut faire bouger la jauge mais ne suffit pas à
        // valider la série. Ne pas la prolonger dans la Live Activity.
        // Chaque événement de latence est un instantané complet, y compris
        // après une reprise sur le même hôte ou un changement de protocole.
        let resetPing = next.phase == .ping || retryingTCP || (phase == .ping && next.phase == .download && pingFinalMs == nil)
        // La préparation suit immédiatement le dernier écho, parfois avant le
        // prochain rendu. Garder la série confirmée jusqu’à la chauffe sans
        // différer le moindre débit. Ni les reprises ni les flux ne la réutilisent.
        let keepSeries = phase == .ping && next.phase == .download && next.stage == "preparation"
            && pingFinalMs != nil && next.pingFinalMs == pingFinalMs && next.pingProtocol == pingProtocol
        return Self(
            phase: next.phase,
            currentMbps: next.currentMbps,
            fraction: next.fraction,
            downloadLiveMbps: next.downloadLiveMbps ?? (resetDownload ? nil : downloadLiveMbps),
            downloadAverageMbps: next.downloadAverageMbps ?? (resetDownload ? nil : downloadAverageMbps),
            uploadLiveMbps: next.uploadLiveMbps ?? (resetUpload ? nil : uploadLiveMbps),
            uploadAverageMbps: next.uploadAverageMbps ?? (resetUpload ? nil : uploadAverageMbps),
            pingLiveMs: next.pingLiveMs ?? (resetPing ? nil : pingLiveMs),
            pingFinalMs: next.pingFinalMs ?? (resetPing ? nil : pingFinalMs),
            jitterMs: next.jitterMs ?? (resetPing ? nil : jitterMs),
            pingProtocol: next.pingProtocol ?? (resetPing ? nil : pingProtocol),
            pingSampleCount: resetPing || next.pingSampleCount > 0 ? next.pingSampleCount : pingSampleCount,
            pingSampleTarget: resetPing || next.pingSampleTarget > 0 ? next.pingSampleTarget : pingSampleTarget,
            pingSamples: keepSeries ? pingSamples : next.pingSamples,
            pingTimeouts: keepSeries ? pingTimeouts : next.pingTimeouts,
            serverName: next.serverName ?? serverName,
            notice: next.notice ?? notice,
            stage: next.stage,
            usefulElapsedSeconds: next.usefulElapsedSeconds,
            usefulDurationSeconds: next.usefulDurationSeconds ?? (next.phase == phase && !resetTransfer ? usefulDurationSeconds : nil),
            totalElapsedSeconds: next.totalElapsedSeconds ?? totalElapsedSeconds
        )
    }
}
