import AVFoundation
import Foundation

/// Enregistreur de note vocale.
///
/// Format **m4a/AAC** : c'est ce que le backend attend pour la transcription
/// (`audio/m4a` côté route Groq) et c'est le seul conteneur qu'iOS encode
/// nativement en AAC sans dépendance. Un WAV serait dix fois plus lourd pour un
/// message qui transite chiffré.
///
/// Les niveaux sont échantillonnés pendant l'enregistrement pour dessiner la
/// forme d'onde : les recalculer après coup demanderait de relire tout le
/// fichier, ce qui est exactement le travail qu'on veut éviter sur un appareil
/// mobile.
@MainActor
final class VoiceNoteRecorder: NSObject, ObservableObject {

    /// Durée maximale. Au-delà, ce n'est plus une note vocale mais un fichier —
    /// et le coût de transcription grimpe avec la durée.
    static let maximumDuration: TimeInterval = 120
    /// Limite de CET enregistreur : 120 s en messagerie, 60 s pour une note du fil (comme Android).
    let limit: TimeInterval

    init(limit: TimeInterval = VoiceNoteRecorder.maximumDuration) {
        self.limit = limit
        super.init()
    }
    /// Une note plus courte est un appui accidentel, pas un message.
    static let minimumDuration: TimeInterval = 0.6
    /// Nombre de barres de la forme d'onde. Fixé pour que l'affichage ne dépende
    /// pas de la durée : une note de 5 s et une de 90 s ont la même largeur.
    ///
    /// `nonisolated` : sert de valeur par défaut à `waveform(from:bars:)`, qui
    /// l'est aussi — une constante isolée MainActor y serait refusée.
    nonisolated static let waveformBars = 40

    enum State: Equatable {
        case idle
        case recording
        case finished(URL, duration: TimeInterval)
        case permissionDenied
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var duration: TimeInterval = 0
    /// Niveaux normalisés 0…1, échantillonnés pendant l'enregistrement.
    @Published private(set) var levels: [Float] = []

    private var recorder: AVAudioRecorder?
    private var audioSession: VoiceNoteAudioSession?
    private var meterTask: Task<Void, Never>?
    private var startedAt: Date?

    var isRecording: Bool { state == .recording }

    /// Le micro n'a qu'un enregistrement à la fois : dit si une note est en cours, sans tenir son écran.
    static var isRecordingNow: Bool { current?.isRecording == true }
    private static weak var current: VoiceNoteRecorder?

    /// Demande l'autorisation micro. Séparé du démarrage : l'appel système
    /// affiche une alerte, et l'enchaîner avec l'enregistrement ferait perdre
    /// les premières secondes du message.
    static func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            if #available(iOS 17.0, *) {
                AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
            } else {
                AVAudioSession.sharedInstance().requestRecordPermission { continuation.resume(returning: $0) }
            }
        }
    }

    func start() async {
        guard state != .recording else { return }
        if case .finished = state { return }
        // Le micro appartient à l'appel : pas de note vocale tant qu'il dure.
        guard !CallManager.isCallInProgress else {
            state = .failed(String(localized: "Indisponible pendant un appel"))
            return
        }
        guard await Self.requestPermission() else {
            state = .permissionDenied
            return
        }

        do {
            // `.playAndRecord` et non `.record` : sans lui, réécouter la note
            // juste après l'avoir enregistrée resterait muet.
            audioSession = try VoiceNoteAudioSession.begin(
                category: .playAndRecord,
                mode: .spokenAudio,
                options: [.duckOthers, .defaultToSpeaker]
            )

            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("voice-\(UUID().uuidString).m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                // 22,05 kHz mono à 32 kbit/s : la voix n'a pas besoin de plus, et
                // une note d'une minute pèse ~240 Ko au lieu de plusieurs Mo.
                AVSampleRateKey: 22_050,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 32_000,
                AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue
            ]
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            recorder.delegate = self
            guard recorder.record(forDuration: limit) else {
                releaseAudioSession()
                state = .failed(String(localized: "Impossible de démarrer l'enregistrement."))
                return
            }
            self.recorder = recorder
            Self.current = self
            startedAt = Date()
            duration = 0
            levels = []
            state = .recording
            startMetering()
            observeInterruptions()
        } catch {
            releaseAudioSession()
            state = .failed(String(localized: "Impossible de démarrer l'enregistrement."))
        }
    }

    /// Rend la session audio dans l'état où la note l'avait trouvée.
    private func releaseAudioSession() {
        audioSession?.end()
        audioSession = nil
    }

    /// Arrête et renvoie le fichier. `nil` si la note est trop courte — un appui
    /// accidentel ne doit pas produire un message.
    @discardableResult
    func stop() -> URL? {
        stopObservingInterruptions()
        meterTask?.cancel()
        meterTask = nil
        guard let recorder else { return nil }
        let url = recorder.url
        let elapsed = min(limit, startedAt.map { Date().timeIntervalSince($0) } ?? 0)
        recorder.stop()
        self.recorder = nil
        releaseAudioSession()

        guard elapsed >= Self.minimumDuration else {
            try? FileManager.default.removeItem(at: url)
            state = .idle
            return nil
        }
        guard restoreFinishedDraft(url: url, duration: elapsed) else {
            state = .failed(String(localized: "La note vocale n’a pas pu être conservée."))
            return nil
        }
        return url
    }

    /// Vérifie le fichier avant de présenter une note prête.
    @discardableResult
    func restoreFinishedDraft(url: URL, duration: TimeInterval) -> Bool {
        guard duration >= Self.minimumDuration,
              FileManager.default.fileExists(atPath: url.path) else { return false }
        let boundedDuration = min(limit, duration)
        self.duration = boundedDuration
        state = .finished(url, duration: boundedDuration)
        return true
    }

    /// Même chose en rendant aussi la forme d'onde, pour reposer une note gardée à la sortie de la conversation.
    @discardableResult
    func restoreFinishedDraft(url: URL, duration: TimeInterval, levels: [Float]) -> Bool {
        guard restoreFinishedDraft(url: url, duration: duration) else { return false }
        self.levels = levels
        return true
    }

    /// Met la note terminée de côté sans supprimer son fichier (quitter la conversation) : le
    /// recorder redevient libre et le parent garde le fichier pour la proposer au retour.
    /// Une lecture en cours de l'aperçu s'arrête.
    func parkFinished() -> (url: URL, duration: TimeInterval, levels: [Float])? {
        guard case let .finished(url, duration) = state else { return nil }
        let waveform = levels
        if VoiceNotePlayer.shared.isPlaying(url) { VoiceNotePlayer.shared.stop() }
        state = .idle
        self.duration = 0
        levels = []
        startedAt = nil
        return (url, duration, waveform)
    }

    /// Transfère la note terminée à la file d'envoi, une seule fois. Le parent
    /// devient responsable du fichier ; un second toucher ne peut pas le renvoyer.
    func takeFinished() -> (url: URL, duration: TimeInterval)? {
        guard case let .finished(url, duration) = state else { return nil }
        if VoiceNotePlayer.shared.isPlaying(url) { VoiceNotePlayer.shared.stop() }
        state = .idle
        self.duration = 0
        levels = []
        startedAt = nil
        return (url, duration)
    }

    /// iOS a arrêté l'enregistrement en cours de route (disque plein…) : le fichier est tronqué,
    /// on ne le propose pas comme une note valide.
    private func failRecording() {
        stopObservingInterruptions()
        meterTask?.cancel()
        meterTask = nil
        if let recorder {
            let url = recorder.url
            recorder.stop()
            try? FileManager.default.removeItem(at: url)
        }
        recorder = nil
        startedAt = nil
        releaseAudioSession()
        duration = 0
        levels = []
        state = .failed(String(localized: "L’enregistrement a échoué. Vérifie l’espace libre sur ton appareil."))
    }

    /// Fin d'enregistrement signalée par iOS : la limite de durée atteinte (`successfully`),
    /// ou un échec (`!successfully`).
    func recordingDidFinish(successfully: Bool) {
        guard state == .recording else { return }
        if successfully { _ = stop() } else { failRecording() }
    }

    /// Abandon explicite : le fichier est supprimé.
    func cancel() {
        stopObservingInterruptions()
        meterTask?.cancel()
        meterTask = nil
        if case let .finished(url, _) = state {
            if VoiceNotePlayer.shared.isPlaying(url) { VoiceNotePlayer.shared.stop() }
            try? FileManager.default.removeItem(at: url)
        }
        if let recorder {
            let url = recorder.url
            recorder.stop()
            try? FileManager.default.removeItem(at: url)
        }
        recorder = nil
        startedAt = nil
        releaseAudioSession()
        state = .idle
        duration = 0
        levels = []
    }

    /// Un appel ou une autre app qui prend le micro interrompt la session : la
    /// note s'arrête et reste en brouillon, au lieu d'un enregistrement figé qui
    /// garde l'audio des autres apps atténué (AF-MSG-10).
    private var interruptionObserver: NSObjectProtocol?

    private func observeInterruptions() {
        stopObservingInterruptions()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .began else { return }
            MainActor.assumeIsolated {
                guard let self, self.isRecording else { return }
                self.stop()
            }
        }
    }

    private func stopObservingInterruptions() {
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = nil
    }

    private func startMetering() {
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard let self, let recorder = self.recorder, recorder.isRecording else { return }
                recorder.updateMeters()
                self.levels.append(Self.normalizedLevel(recorder.averagePower(forChannel: 0)))
                if let startedAt = self.startedAt {
                    self.duration = Date().timeIntervalSince(startedAt)
                }
            }
        }
    }

    /// Convertit les décibels d'`AVAudioRecorder` (−160…0) en 0…1.
    ///
    /// L'échelle est logarithmique : une conversion linéaire écraserait toute la
    /// parole normale dans le bas de la forme d'onde, qui paraîtrait plate.
    /// Le plancher à −50 dB coupe le bruit de fond plutôt que de le dessiner.
    nonisolated static func normalizedLevel(_ decibels: Float) -> Float {
        let floor: Float = -50
        guard decibels.isFinite else { return 0 }
        guard decibels > floor else { return 0 }
        let clamped = min(0, decibels)
        return min(1, max(0, (clamped - floor) / -floor))
    }

    /// Réduit les niveaux bruts au nombre de barres affichées, en moyennant
    /// chaque tranche. Prendre un échantillon sur N perdrait les pics, qui sont
    /// justement ce qui rend une forme d'onde lisible.
    nonisolated static func waveform(from levels: [Float], bars: Int = waveformBars) -> [Float] {
        guard !levels.isEmpty, bars > 0 else { return [] }
        guard levels.count > bars else {
            return levels + Array(repeating: 0, count: bars - levels.count)
        }
        let size = Double(levels.count) / Double(bars)
        return (0..<bars).map { index in
            let start = Int(Double(index) * size)
            let end = min(levels.count, max(start + 1, Int(Double(index + 1) * size)))
            let slice = levels[start..<end]
            return slice.reduce(0, +) / Float(slice.count)
        }
    }
}

extension VoiceNoteRecorder: AVAudioRecorderDelegate {
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        // Atteinte de `limit` : le système arrête tout seul, il faut
        // refléter l'état sans quoi l'UI resterait en « enregistrement ».
        // `successfully == false` : disque plein ou erreur d'encodage, le fichier est tronqué.
        Task { @MainActor [weak self] in
            self?.recordingDidFinish(successfully: flag)
        }
    }
}

/// Notes vocales enregistrées mais pas envoyées, gardées par compte et par conversation le temps
/// que le composeur est hors écran : comme le brouillon de texte, la note est reproposée au retour.
/// En mémoire : le fichier reste dans le dossier temporaire, l'app relancée ne la retrouve pas.
@MainActor
final class VoiceNoteDraftStore {
    static let shared = VoiceNoteDraftStore()

    struct Draft: Equatable {
        let url: URL
        let duration: TimeInterval
        let levels: [Float]
    }

    private var drafts: [String: [String: Draft]] = [:]

    /// Garde la note de cette conversation ; une note plus ancienne est supprimée.
    func keep(_ draft: Draft, for conversationID: String, ownerScopeId: String = LocalAccountScope.currentOwnerScopeId) {
        // Écran fermé après la déconnexion : la note part avec le compte.
        guard ownerScopeId.hasPrefix("user:") else {
            try? FileManager.default.removeItem(at: draft.url)
            return
        }
        if let old = drafts[ownerScopeId]?[conversationID], old.url != draft.url {
            try? FileManager.default.removeItem(at: old.url)
        }
        drafts[ownerScopeId, default: [:]][conversationID] = draft
    }

    /// Déconnexion ou autre compte : les notes gardées partent avec leurs fichiers.
    func purge(ownerScopeId: String) {
        for draft in (drafts.removeValue(forKey: ownerScopeId) ?? [:]).values {
            try? FileManager.default.removeItem(at: draft.url)
        }
    }

    /// Rend la note gardée, une seule fois ; `nil` si son fichier a disparu.
    func take(for conversationID: String, ownerScopeId: String = LocalAccountScope.currentOwnerScopeId) -> Draft? {
        guard let draft = drafts[ownerScopeId]?.removeValue(forKey: conversationID) else { return nil }
        guard FileManager.default.fileExists(atPath: draft.url.path) else { return nil }
        return draft
    }
}
