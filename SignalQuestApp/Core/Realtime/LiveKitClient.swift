import CryptoKit
import Foundation
import AVFAudio
import AVFoundation
import Combine
import Network
import os
#if os(iOS)
import AVKit
import UIKit
#endif
#if canImport(LiveKit)
import LiveKit
#endif
#if canImport(LiveKitWebRTC)
import LiveKitWebRTC
#endif

enum CallAudioRoutePolicy {
    static func wantsSpeaker(
        video: Bool,
        userOverride: Bool?,
        hasExternalRoute: Bool
    ) -> Bool {
        if let userOverride { return userOverride }
        return video && !hasExternalRoute
    }

    /// Sortie choisie ailleurs que dans l'app (haut-parleur de l'écran d'appel d'iOS) :
    /// iOS la signale par un changement de route « override » que l'app n'a pas
    /// demandé, et qui contredit ce qu'elle voulait. Elle devient alors le choix de
    /// la personne, au lieu d'être annulée aussitôt (APL-8).
    static func speakerChoiceMadeOutsideTheApp(
        isOverrideChange: Bool,
        onSpeaker: Bool,
        desiredSpeaker: Bool
    ) -> Bool? {
        guard isOverrideChange, onSpeaker != desiredSpeaker else { return nil }
        return onSpeaker
    }
}

enum CallBackgroundMediaPolicy {
    /// iOS cannot keep arbitrary camera capture alive in the background. Remote
    /// video remains available to the system PiP controller.
    static let suspendLocalVideoTracks = true
}

/// Pourquoi un appel chiffré a été coupé, pour le dire à l'écran.
enum E2EEV2CallTrustLoss: Equatable, Sendable {
    /// Clé, chiffrement ou déchiffrement en échec.
    case verification
    /// Preuve de jonction invalide, ou absente 10 secondes après une arrivée.
    case joinProof
    /// Reconnexion complète : le SDK y réarme le marqueur SIF et réintègre les
    /// participants sans événement. Un appel chiffré n'y survit pas.
    case reconnected
}

/// Phrase maison d'une panne de micro ou de caméra pendant l'appel : le texte du SDK est en anglais.
enum CallMediaErrorText {
    struct Message: Equatable {
        let text: String
        /// Vrai quand seule une autorisation iOS peut régler le problème : l'écran propose « Ouvrir les Réglages ».
        let opensSettings: Bool
    }

    static func deviceError(microphoneDenied: Bool, cameraDenied: Bool) -> Message {
        if microphoneDenied {
            return Message(
                text: String(localized: "Le micro est refusé pour SignalQuest. Autorise-le dans les Réglages pour te faire entendre."),
                opensSettings: true
            )
        }
        if cameraDenied {
            return Message(
                text: String(localized: "La caméra est refusée pour SignalQuest. Autorise-la dans les Réglages pour qu’on te voie."),
                opensSettings: true
            )
        }
        return Message(text: String(localized: "Le micro ou la caméra n’a pas pu démarrer. Réessaie."), opensSettings: false)
    }

    /// Autorisations lues à l'instant de l'erreur. La caméra ne compte que dans un appel vidéo ; bloquée
    /// par Temps d'écran (`.restricted`), aucun réglage de l'app ne la rend.
    static func currentDeviceError(video: Bool) -> Message {
        let micDenied: Bool
        if #available(iOS 17.0, *) {
            micDenied = AVAudioApplication.shared.recordPermission == .denied
        } else {
            micDenied = AVAudioSession.sharedInstance().recordPermission == .denied
        }
        let cameraDenied = video && AVCaptureDevice.authorizationStatus(for: .video) == .denied
        return deviceError(microphoneDenied: micDenied, cameraDenied: cameraDenied)
    }
}

@MainActor
final class LiveKitClient: ObservableObject {
    enum State: Equatable { case idle, connecting, connected, failed(String), ended }

    enum MediaSetupMode: Equatable {
        case standard
        #if DEBUG
        /// Évite uniquement le helper SwiftUI `LocalMedia` sur simulateur, où
        /// son changement synchrone de mute-mode WebRTC peut deadlocker
        /// RemoteIO. Les tracks restent créées/publiées par le SDK LiveKit réel.
        case localQADataOnly
        #endif
    }

    enum MediaControlError: LocalizedError {
        case screenSharingDisabled

        var errorDescription: String? {
            switch self {
            case .screenSharingDisabled:
                return String(localized: "Le partage d’écran n’est pas encore disponible sur iOS.")
            }
        }
    }

    enum DataChannelError: LocalizedError {
        case notConnected
        case invalidPayload
        case e2eeNotVerified

        var errorDescription: String? {
            switch self {
            case .notConnected: "L’appel n’est pas connecté."
            case .invalidPayload: "Les données de l’appel sont invalides ou trop volumineuses."
            case .e2eeNotVerified: "Le canal chiffré de l’appel n’est pas encore vérifié."
            }
        }
    }

    @Published private(set) var state: State = .idle
    /// CALL-RTC-C : vrai quand LiveKit a perdu la liaison d'un appel ÉTABLI et
    /// tente de la rétablir (reconnexion quick ou full). On garde volontairement
    /// `state == .connected` plutôt que d'ajouter un cas `.reconnecting` à `State` :
    /// cela évite de rompre la logique existante et les `switch` exhaustifs sur
    /// `State` hors de ce fichier (CallSessionView). L'UI superpose un indicateur
    /// « Reconnexion… » tant que ce drapeau est vrai ; il revient à false dès que la
    /// liaison est rétablie ou que l'appel se termine.
    @Published private(set) var isReconnecting = false {
        didSet { if oldValue != isReconnecting { logger.info("Call reconnecting: \(self.isReconnecting, privacy: .public)") } }
    }
    /// Arrivée du premier participant distant : la sonnerie s'arrête et le
    /// minuteur de l'appel démarre. Une room connectée où personne n'a encore
    /// décroché affichait « En appel » (SOC-13).
    @Published private(set) var remoteJoinedAt: Date?
    /// Première preuve acceptée d'un appel chiffré : avant elle, personne n'est entendu ni compté (§10.6).
    @Published private var firstProvenAt: Date?
    /// Début de la conversation, d'où part la durée affichée.
    var talkingSince: Date? {
#if canImport(LiveKit)
        if activeE2eeSession?.joinVerifier != nil { return firstProvenAt }
#endif
        return remoteJoinedAt
    }
    @Published private(set) var isMicMuted = false
    @Published private(set) var isCameraOn = false
    @Published private(set) var canSwitchCamera = false
    @Published private(set) var isSpeakerOn = false
    @Published private(set) var mediaErrorMessage: String? {
        didSet { mediaErrorOpensSettings = false }
    }
    /// Vrai quand l'erreur affichée se règle dans les Réglages d'iOS (micro ou caméra refusés) ; tout
    /// nouveau message le remet à faux.
    @Published private(set) var mediaErrorOpensSettings = false
    @Published private(set) var isPictureInPictureActive = false
    @Published private(set) var canStartPictureInPicture = false
    /// True only after every expected LiveKit track cryptor reports `.ok`.
    @Published private(set) var isE2EEVerified = false {
        didSet { if oldValue != isE2EEVerified { logger.info("Call lock verified: \(self.isE2EEVerified, privacy: .public)") } }
    }
    /// Cadenas à montrer : jamais pendant une coupure, même si une preuve arrive entre-temps.
    var showsVerifiedLock: Bool { isE2EEVerified && !isReconnecting && !isEveryoneLost && !isAwaitingUnproven }
    /// Une personne partie avant d'avoir prouvé son appareil est attendue (§10.6).
    @Published private(set) var isAwaitingUnproven = false
    /// Personnes dont LiveKit dit la liaison perdue, bien avant de les retirer de la salle. Affichage seulement.
    @Published private(set) var lostUserIds: Set<String> = []
    @Published private(set) var isEveryoneLost = false
    /// Retirées de la salle alors que leur liaison était déjà perdue : l'écran continue de les attendre.
    private(set) var lostBeforeLeaving: Set<String> = []
    /// Compteur de preuves négatives : incrémenté uniquement lorsque LiveKit
    /// signale qu'un paquet data chiffré n'a pas pu être déchiffré.
    @Published private(set) var e2eeDataDecryptionFailureCount = 0
#if canImport(LiveKit)
    struct RemoteVideo: Identifiable {
        let id: String
        let participantID: String
        let displayName: String
        let track: any VideoTrack
        let isScreenShare: Bool
    }

    struct RemoteAudio: Identifiable {
        let id: String
        let participantID: String
        let track: any AudioTrack
    }

    @Published private(set) var remoteVideos: [RemoteVideo] = []
    @Published private(set) var remoteAudios: [RemoteAudio] = []
    @Published private(set) var localVideoTrack: (any VideoTrack)?
#endif

    /// CALL-RTC-01 : appelé sur le MainActor quand la room se déconnecte en cours
    /// d'appel (l'autre participant part, room fermée, ou réseau tombé). Câblé par
    /// CallManager pour clôturer l'appel CallKit.
    /// `networkLost` : la room s'est fermée faute de réseau, pas parce que l'autre
    /// a raccroché (APL-3).
    var onRemoteDisconnect: (@MainActor (_ networkLost: Bool) -> Void)?
    /// A verified E2EE call encountered a terminal cryptor/revocation failure.
    /// CallManager closes CallKit and queues the participant leave fail-closed.
    var onE2EETrustLost: (@MainActor (E2EEV2CallTrustLoss) -> Void)?
    /// Appel chiffré : la salle est perdue, l'app doit la quitter et rejoindre le même appel (§10.6).
    var onRejoinNeeded: (@MainActor () -> Void)?
    /// Départ de la salle d'une personne, prouvée ou non : raccrochage ou coupure, le serveur tranche (§10.6).
    var onParticipantLeft: (@MainActor (_ userId: String) -> Void)?
    /// Point d'extension minimal pour les données d'appel (réactions, radio QA).
    /// Le SDK a déjà déchiffré `data` avant cet appel ; les paquets non-GCM sont
    /// refusés lorsque la session exige E2EE v2.
    var onDataReceived: (@MainActor (_ senderIdentity: String?, _ data: Data, _ topic: String) -> Void)?
#if DEBUG
    /// Essais locaux seulement : trace des paquets reçus et des preuves envoyées
    /// (sujet, chiffrement, verdict), sans identité ni contenu.
    nonisolated(unsafe) static var qaDataTrace: (@Sendable (String) -> Void)?
#endif
    /// Appel prouvé : nom d'un utilisateur prouvé, lu sur l'appareil. Le nom
    /// du jeton, choisi par le serveur, n'y sert jamais (§10.4).
    var participantName: (@MainActor (_ userId: String) -> String?)?

    private let logger = Logger(subsystem: "fr.signalquest.ios", category: "LiveKit")
    private let session = AVAudioSession.sharedInstance()
    /// When false, the audio session lifecycle is owned by CallKit and we must
    /// not activate/deactivate it ourselves.
    private var managesAudioSession = true
    /// CallKit a activé la session audio partagée. Tant qu'il ne l'a pas fait,
    /// le moteur audio de LiveKit reste éteint : démarré sur une session
    /// inactive (décroché depuis l'écran verrouillé, app réveillée en arrière-plan),
    /// il ne capte ni ne joue rien, des deux côtés de l'appel.
    private var callKitAudioActive = false
    /// Micro en cours de publication, encore coupé : le moteur audio attend qu'elle soit faite (`publishEncrypted`).
    private var isPublishingMutedMicrophone = false
    /// Le micro n'a pas pu démarrer à la jonction (autorisation pas encore
    /// demandée, app réveillée en arrière-plan) : il est relancé au premier plan.
    private var microphoneStartFailed = false
    /// Observateur des interruptions audio (appel entrant, Siri, alarme…).
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    /// Vrai quand c'est NOUS qui avons coupé le micro à cause d'une interruption
    /// audio (appel GSM, Siri, alarme). Sert à le rétablir à la fin — sinon
    /// l'utilisateur reste muet pour le reste de l'appel sans le savoir (CALL-RTC-A).
    private var micAutoMutedByInterruption = false
    /// CALL-RTC-05 : invalidé à chaque disconnect()/nouvelle connect() pour fermer
    /// une room devenue orpheline si un raccrochage survient pendant le connect.
    private var connectGeneration = 0
    /// CALL-RTC-01 : vrai pendant un disconnect() local, pour NE PAS traiter le
    /// didDisconnect provoqué par notre propre raccrochage comme une fin distante.
    private var isTearingDown = false
    /// CALL-RTC-B : mis à vrai par onDisconnect si la room se déconnecte pendant la
    /// fenêtre `.connecting` — c.-à-d. une fin distante / chute réseau survenue
    /// AVANT que connect() ait pu passer à `.connected`, notamment aux points de
    /// suspension `await media.toggleMicrophone()` / `toggleCamera()`. connect() le
    /// consulte avant de marquer l'appel connecté pour NE PAS forcer `.connected`
    /// sur une room morte (« appel fantôme »). Réinitialisé à chaque connect().
    private var didDisconnectDuringConnect = false
    private var didE2EEFailDuringConnect = false
    /// Heure de jonction de notre preuve, identique à chaque renvoi.
    private var localJoinedAtMs: Int64 = 0
    private var callHasVideo = false
    private var userSpeakerOverride: Bool?
    /// Temps et essais d'une reprise (§10.6) ; le chronomètre part au premier signe de coupure.
    private(set) var rejoinBudget = E2EEV2CallRejoinBudget()
    /// Vrai de la sortie de l'ancienne salle à la jonction de la nouvelle : `state` reste `.connected`,
    /// l'appel est en cours pour l'écran et pour CallKit.
    private(set) var isRejoining = false
    private var rejoinAttemptFailed = false
    private var quickReconnectTask: Task<Void, Never>?
    /// Le SDK n'écoute pas iOS : sans réseau, il ne remarque le silence qu'au bout de 7 secondes environ.
    private var networkMonitor: NWPathMonitor?
    private var networkLossTask: Task<Void, Never>?
    private var isNetworkLost = false
    private var isSDKReconnecting = false
    /// Notre preuve est partie au moins une fois dans la salle actuelle.
    private var hasSentJoinProof = false
    private var joinProofBroadcasts = 0
    /// Réglages voulus par la personne, même changés pendant la coupure.
    private var wantsMicrophone = true
    /// Micro coupé par le membre : lui seul le rouvre.
    private(set) var isMutedByMember = false
    private var wantsCamera = false
    private var mediaSetup = MediaSetupMode.standard
    private var emptyRoomTask: Task<Void, Never>?
    /// Fin de la sonnerie, ou de l'attente d'une salle vide : une reprise ne la repousse pas.
    private var emptyRoomDeadline: ContinuousClock.Instant?
    private var mediaCancellables = Set<AnyCancellable>()
    private var allowsLocalQADataBootstrap = false
#if os(iOS) && canImport(LiveKit)
    private let pictureInPicture = LiveKitPictureInPictureController()
#endif
#if canImport(LiveKit)
    private var room: Room?
    /// Salle d'un essai de reprise en cours, à arrêter vraiment avant l'essai suivant.
    private var pendingRoom: Room?
    #if DEBUG && canImport(LiveKit)
    private var debugFeeders: [Task<Void, Never>] = []
    /// Banc local : suspend l'envoi de la vidéo synthétique.
    var debugVideoPaused = false
    /// Banc local : départ de la salle qui traîne, une fois le média coupé.
    var debugLeaveHold: Duration?
    #endif
    private var localMedia: LocalMedia?
    private var roomObserver: RoomConnectionObserver?
    private var activeE2eeSession: E2EEV2LiveKitSession?
    /// Attentes en cours, par piste distante indéchiffrable (`judgeLater`).
    private var judgements: [String: Task<Void, Never>] = [:]
    /// Appel chiffré : sources en cours de bascule. Une seconde bascule est
    /// ignorée au lieu de publier une seconde piste.
    /// Par connexion : une bascule restée dans la salle quittée ne bloque pas celle de la nouvelle.
    private var encryptedSourcesInFlight: [Track.Source: Int] = [:]
    #if DEBUG
    private var disabledAudioEngineForLocalQA = false
    enum DebugLocalTrackEvent: Equatable { case publishedMuted, cryptorOK, unmuted }
    /// Banc local : étapes de la publication d'une piste locale chiffrée.
    private(set) var debugLocalTrackEvents: [DebugLocalTrackEvent] = []
    #endif
#endif

    func prepareForCall() {
        guard state != .connecting, state != .connected else { return }
        state = .idle
        mediaErrorMessage = nil
    }

    /// Décroché avant la connexion (appel chiffré qui attend le déverrouillage) :
    /// CallKit active la session audio dès l'action accomplie. Elle doit déjà
    /// porter la catégorie et le mode d'un appel, comme le pose `connect`.
    func prepareCallKitAudioSession() {
        guard !allowsLocalQADataBootstrap, state != .connecting, state != .connected else { return }
        managesAudioSession = false
        try? session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
        #if canImport(LiveKit)
        AudioManager.shared.audioSession.isAutomaticConfigurationEnabled = false
        applyCallKitEngineAvailability()
        #endif
    }

    #if canImport(LiveKit)
    /// SDK LiveKit, parcours CallKit : moteur audio disponible seulement une
    /// fois la session activée par CallKit ; les demandes faites avant (micro,
    /// lecture) sont honorées à l'activation.
    private func applyCallKitEngineAvailability() {
        guard !managesAudioSession, !allowsLocalQADataBootstrap else { return }
        do {
            try AudioManager.shared.setEngineAvailability(callKitAudioActive && !isPublishingMutedMicrophone ? .default : .none)
        } catch {
            logger.error("Audio engine availability not applied: \(error.localizedDescription, privacy: .public)")
        }
    }
    #endif

    func connect(
        url: URL,
        token: String,
        room: String,
        video: Bool,
        managesAudioSession: Bool = true,
        e2eeSession: E2EEV2LiveKitSession? = nil,
        mediaSetupMode: MediaSetupMode = .standard
    ) async {
        // CALL-RTC-05 : marque cette tentative ; un disconnect() concurrent
        // incrémentera connectGeneration et on fermera la room au retour de l'await.
        connectGeneration &+= 1
        let myGeneration = connectGeneration
        isTearingDown = false
        didDisconnectDuringConnect = false
        didE2EEFailDuringConnect = false
        rejoinAttemptFailed = false
        isNetworkLost = false
        isSDKReconnecting = false
        hasSentJoinProof = false
        isReconnecting = isRejoining
        isE2EEVerified = false
        if !isRejoining {
            remoteJoinedAt = nil
            firstProvenAt = nil
            emptyRoomDeadline = nil
            e2eeDataDecryptionFailureCount = 0
            rejoinBudget = E2EEV2CallRejoinBudget()
            isMutedByMember = false
            mediaSetup = mediaSetupMode
        }
        emptyRoomTask?.cancel()
        emptyRoomTask = nil
        settle(.connecting)
        mediaErrorMessage = nil
#if canImport(LiveKit)
        remoteVideos = []
        remoteAudios = []
        localVideoTrack = nil
        #if DEBUG
        allowsLocalQADataBootstrap = mediaSetupMode == .localQADataOnly
        if allowsLocalQADataBootstrap {
            do {
                try AudioManager.shared.setEngineAvailability(.none)
                disabledAudioEngineForLocalQA = true
            } catch {
                settle(.failed(error.localizedDescription))
                return
            }
        }
        #endif
#endif
        mediaCancellables.removeAll()
        self.managesAudioSession = managesAudioSession
        if !isRejoining {
            callHasVideo = video
            userSpeakerOverride = nil
            isSpeakerOn = CallAudioRoutePolicy.wantsSpeaker(
                video: video,
                userOverride: nil,
                hasExternalRoute: hasExternalAudioRoute
            )
        }
        if !allowsLocalQADataBootstrap {
            #if canImport(LiveKit)
            AudioManager.shared.isSpeakerOutputPreferred = isSpeakerOn
            #endif
            startObservingInterruptions()
        }
        do {
            // CallKit owns activation/deactivation, but the app still owns the
            // category and mode used once CallKit activates the session. Without
            // this configuration an audio call can inherit a playback-only
            // category and publish no microphone on a real device.
            if !allowsLocalQADataBootstrap, !isRejoining {
                try session.setCategory(
                    .playAndRecord,
                    mode: .voiceChat,
                    // Ne pas utiliser `.defaultToSpeaker` : avec cette option,
                    // `overrideOutputAudioPort(.none)` ne revient pas fiablement à
                    // l'écouteur et le bouton haut-parleur mentirait à l'utilisateur.
                    options: [.allowBluetoothHFP]
                )
                if managesAudioSession {
                    try session.setActive(true, options: [])
                } else {
                    #if canImport(LiveKit)
                    AudioManager.shared.audioSession.isAutomaticConfigurationEnabled = false
                    applyCallKitEngineAvailability()
                    #endif
                }
                applySpeakerOutput()
            }
            // Le nom de room contient l'identifiant de conversation : ne jamais
            // l'émettre dans les journaux de production.
            logger.info("Connecting to LiveKit (video=\(video, privacy: .public))")
#if canImport(LiveKit)
            let observer = RoomConnectionObserver(
                leavesOnFullReconnect: e2eeSession?.joinVerifier != nil,
                onConnectionSeen: { [weak self] participantID, sid in
                    // La preuve s'attache à l'identité et au `sid` : un retour rapide le change sans aucun événement.
                    guard let joinVerifier = e2eeSession?.joinVerifier else { return }
                    switch joinVerifier.connection(participantID, sid: sid, at: Date()) {
                    case .first, .unchanged:
                        return
                    case .tooManyReturns:
                        e2eeSession?.verification.failGlobally()
                        Task { @MainActor in self?.handleE2EETrustLoss(.joinProof) }
                    case .returned:
                        e2eeSession?.verification.unprove(participantID)
                        Task { @MainActor in
                            self?.isE2EEVerified = e2eeSession?.verification.isVerified ?? false
                            self?.refreshRemoteMedia()
                            await self?.enforceRemoteTracks()
                            self?.scheduleJoinProofDeadline()
                            // Celui qui revient est reparti de zéro : notre preuve, inchangée, lui est renvoyée.
                            self?.broadcastJoinProofOnSchedule()
                        }
                    }
                },
                onDisconnect: { [weak self] networkLost in
                    Task { @MainActor in
                        guard let self, !self.isTearingDown else { return }
                        // CALL-RTC-B : la room est tombée pendant la fenêtre
                        // `.connecting` (avant que connect() ait pu passer à
                        // `.connected`, p.ex. aux await toggleMic/toggleCamera).
                        // La mémoriser pour que connect() termine proprement au lieu
                        // de forcer `.connected` sur une room morte.
                        if self.state == .connecting || self.isRejoining {
                            self.didDisconnectDuringConnect = true
                            return
                        }
                        guard self.state == .connected else { return }
                        // Appel chiffré : un réseau perdu se reprend, il ne met plus fin à l'appel (§10.6).
                        if networkLost, self.requestRejoin() { return }
                        // Déconnexion de LA ROOM (fin distante / chute réseau). Le
                        // départ d'un participant d'un groupe ne termine pas l'appel.
                        self.isReconnecting = false
                        self.state = .ended
                        self.onRemoteDisconnect?(networkLost)
                    }
                },
                onReconnectingChanged: { [weak self] reconnecting in
                    Task { @MainActor in
                        // La salle neuve d'une reprise s'annonce « connectée » avant que l'essai ait réussi.
                        guard let self, !self.isRejoining else { return }
                        self.isSDKReconnecting = reconnecting
                        self.reconnectingChanged(reconnecting)
                    }
                },
                onFullReconnectStarted: { [weak self] in
                    // Une reconnexion complète réarme le marqueur SIF et réintègre
                    // les participants sans événement : un appel chiffré quitte la salle et la rejoint (§10.6).
                    // Le SDK continue pendant ce temps : la clé est remplacée d'abord, rien n'est plus lisible.
                    guard let e2eeSession else { return }
                    e2eeSession.verification.failGlobally()
                    e2eeSession.discardKey()
                    Task { @MainActor in
                        guard let self, !self.requestRejoin() else { return }
                        self.handleE2EETrustLoss(.reconnected)
                    }
                },
                onRemoteTrackPublished: { [weak self] _, encryptionType in
                    // Une piste annoncée en clair met fin à un appel chiffré dès sa
                    // publication : elle n'est jamais abonnée.
                    guard E2EEV2CallMediaPolicy.accepts(
                        requiresE2EE: e2eeSession != nil, encryptionType: encryptionType
                    ) else {
                        e2eeSession?.verification.failGlobally()
                        Task { @MainActor in self?.handleE2EETrustLoss() }
                        return
                    }
                    Task { @MainActor in await self?.enforceRemoteTracks() }
                },
                onMediaChanged: { [weak self] in
                    Task { @MainActor in self?.refreshRemoteMedia() }
                },
                // Le cadenas se lit dans la tâche, jamais avant : deux événements proches arriveraient dans le désordre.
                onParticipantExpected: { [weak self] participantID in
                    e2eeSession?.verification.expectParticipant(participantID)
                    e2eeSession?.joinVerifier?.expect(participantID, at: Date())
                    Task { @MainActor in
                        self?.isE2EEVerified = e2eeSession?.verification.isVerified ?? false
                        guard e2eeSession?.joinVerifier != nil else { return }
                        self?.scheduleJoinProofDeadline()
                        // Le nouvel arrivant n'a pas reçu notre preuve de jonction.
                        self?.broadcastJoinProofOnSchedule()
                    }
                },
                onParticipantRemoved: { [weak self] participantID in
                    let userId = e2eeSession?.joinVerifier?.awaitedUserId(participantID)
                    e2eeSession?.joinVerifier?.remove(participantID)
                    e2eeSession?.verification.removeParticipant(participantID)
                    Task { @MainActor in
                        self?.isE2EEVerified = e2eeSession?.verification.isVerified ?? false
                        self?.refreshAwaitedUnproven()
                        if let userId { self?.onParticipantLeft?(userId) }
                    }
                },
                onCryptorExpected: { [weak self] participantID, trackID, encryptionType in
                    // Une piste publiée ou reçue en clair dans un appel chiffré
                    // y met fin : le micro ne part pas, rien n'est rendu.
                    guard E2EEV2CallMediaPolicy.accepts(
                        requiresE2EE: e2eeSession != nil, encryptionType: encryptionType
                    ) else {
                        e2eeSession?.verification.failGlobally()
                        Task { @MainActor in self?.handleE2EETrustLoss() }
                        return
                    }
                    e2eeSession?.verification.expect(participantID: participantID, trackID: trackID)
                    Task { @MainActor in self?.isE2EEVerified = e2eeSession?.verification.isVerified ?? false }
                },
                onCryptorRemoved: { [weak self] participantID, trackID in
                    e2eeSession?.verification.remove(participantID: participantID, trackID: trackID)
                    Task { @MainActor in self?.isE2EEVerified = e2eeSession?.verification.isVerified ?? false }
                },
                onCryptorState: { [weak self] trackID, state in
                    // État tardif d'une piste déjà retirée : il ne concerne plus l'appel.
                    let update = e2eeSession?.verification.update(trackID, state: state)
                    if update == .removed { return }
                    let terminal = E2EEV2CallCryptorPolicy.isTerminalFailure(state)
                    Task { @MainActor in
                        self?.isE2EEVerified = e2eeSession?.verification.isVerified ?? false
                        if terminal { self?.judgeCryptorFailure(state, trackID: trackID, update: update, verification: e2eeSession?.verification) }
                        // Une piste n'est montrée qu'une fois déchiffrée (« OK »).
                        self?.refreshRemoteMedia()
                    }
                },
                onRemoteMuted: { [weak self] trackID, muted in
                    let toJudge = e2eeSession?.verification.setMuted(trackID, muted) ?? false
                    Task { @MainActor in
                        guard let self, let verification = e2eeSession?.verification else { return }
                        self.isE2EEVerified = verification.isVerified
                        guard toJudge else { return }
                        self.judgeLater(trackID, verification: verification)
                    }
                },
                onCryptorGlobalFailure: { [weak self] in
                    e2eeSession?.verification.failGlobally()
                    Task { @MainActor in self?.handleE2EETrustLoss() }
                },
                onDataDecryptionFailure: { [weak self] in
                    Task { @MainActor in
                        self?.e2eeDataDecryptionFailureCount += 1
                        self?.isE2EEVerified = false
                    }
                },
                onDataReceived: { [weak self] resolvedSender, data, topic, encryptionType in
                    // D.11 : preuve sans émetteur résolu, attribuée à l'identité
                    // qu'elle nomme et vérifiée sous le même verrou.
                    var unattributed: (identity: String, outcome: E2EEV2CallJoinVerifier.Outcome)?
                    if let joinVerifier = e2eeSession?.joinVerifier,
                       E2EEV2CallDataPolicy.attributesByProof(resolvedSender: resolvedSender, topic: topic, encryptionType: encryptionType) {
                        unattributed = joinVerifier.receiveUnattributed(data)
                    }
                    // D.11 : un paquet `radio_data` chiffré sans émetteur résolu va à
                    // l'identité qu'il nomme, seulement si elle a prouvé sa jonction.
                    var radioIdentity: String?
                    if resolvedSender == nil, unattributed == nil, topic == CallRadioPacket.topic, encryptionType == .gcm,
                       let joinVerifier = e2eeSession?.joinVerifier, let packet = CallRadioPacket.parse(data) {
                        radioIdentity = CallRadioPacket.attribute(packet, resolvedSender: nil, isProven: joinVerifier.isProven)
                    }
                    let senderIdentity = resolvedSender ?? unattributed?.identity ?? radioIdentity
                    let verdict = E2EEV2CallDataPolicy.verdict(
                        requiresE2EE: e2eeSession != nil,
                        senderIdentity: senderIdentity,
                        encryptionType: encryptionType
                    )
#if DEBUG
                    LiveKitClient.qaDataTrace?("reçu sujet=\(topic) chiffrement=\(encryptionType) émetteur=\(resolvedSender != nil ? "résolu" : senderIdentity != nil ? "nommé par la preuve" : "inconnu") verdict=\(verdict) octets=\(data.count)")
#endif
                    switch verdict {
                    case .endCall:
                        e2eeSession?.verification.failGlobally()
                        Task { @MainActor in
                            self?.logger.error("Data packet refused: not encrypted")
                            self?.handleE2EETrustLoss()
                        }
                        return
                    case .ignore:
                        return
                    case .accept:
                        break
                    }
                    if let joinVerifier = e2eeSession?.joinVerifier {
                        // Appel prouvé (§10.4) : seule une preuve de jonction
                        // valide atteste un participant, et rien d'un
                        // participant non prouvé n'atteint l'app.
                        guard let senderIdentity else { return }
                        if topic == E2EEV2CallJoinProof.topic {
                            let outcome = unattributed?.outcome ?? joinVerifier.receive(data, from: senderIdentity)
#if DEBUG
                            LiveKitClient.qaDataTrace?("preuve reçue issue=\(outcome)")
#endif
                            guard outcome != .rejected else {
                                e2eeSession?.verification.failGlobally()
                                Task { @MainActor in
                                    self?.logger.error("Join proof rejected: the call ends")
                                    self?.handleE2EETrustLoss(.joinProof)
                                }
                                return
                            }
                            // Preuve d'avant une coupure : ni acceptée, ni motif de fin.
                            guard outcome != .stale else { return }
                            e2eeSession?.verification.markJoinProven(senderIdentity)
                            Task { @MainActor in
                                if outcome == .proven {
                                    self?.logger.info("Join proof accepted")
                                    self?.rejoinBudget.finished()
                                    self?.refreshAwaitedUnproven()
                                    if self?.firstProvenAt == nil { self?.firstProvenAt = Date() }
                                }
                                self?.isE2EEVerified = e2eeSession?.verification.isVerified ?? false
                                self?.refreshRemoteMedia()
                                await self?.enforceRemoteTracks()
                                // Réponse à sa première preuve : notre preuve lui
                                // parvient même s'il n'était pas prêt à son arrivée.
                                if outcome == .proven { await self?.sendJoinProof(to: senderIdentity) }
                            }
                            return
                        }
                        guard joinVerifier.isProven(senderIdentity) else { return }
                    } else if let senderIdentity {
                        e2eeSession?.verification.markDataVerified(senderIdentity)
                    }
                    Task { @MainActor in
                        self?.isE2EEVerified = e2eeSession?.verification.isVerified ?? false
                        self?.onDataReceived?(senderIdentity, data, topic)
                    }
                }
            )
            self.roomObserver = observer
            self.activeE2eeSession = e2eeSession
            let liveRoom = Room(
                delegate: observer,
                roomOptions: RoomOptions(
                    suspendLocalVideoTracksInBackground: CallBackgroundMediaPolicy.suspendLocalVideoTracks,
                    encryptionOptions: e2eeSession?.encryptionOptions,
                    // Deux liaisons, comme avant la 2.21 : c'est ce mode que les essais d'appel chiffré ont couvert.
                    singlePeerConnection: false
                )
            )
            pendingRoom = isRejoining ? liveRoom : nil
            // Appel prouvé : pas d'abonnement automatique, rien d'un participant
            // non prouvé n'est reçu (voir `enforceRemoteTracks`).
            try await liveRoom.connect(
                url: url.absoluteString, token: token,
                connectOptions: ConnectOptions(autoSubscribe: e2eeSession?.joinVerifier == nil)
            )
            e2eeSession?.neutralizeServerInjectedFrames()
            await enforceRemoteTracks(in: liveRoom)
            // Présents avant nous : leurs preuves s'attribuent dès maintenant (D.11),
            // pendant la mise en place des médias locaux ; leur délai part plus loin.
            for participant in liveRoom.remoteParticipants.values {
                if let identity = participant.identity?.stringValue { e2eeSession?.joinVerifier?.announce(identity) }
            }
            if didE2EEFailDuringConnect {
                await liveRoom.disconnect()
                settle(.failed(String(localized: "La vérification du chiffrement média a échoué.")))
                return
            }
            // Un raccrochage est survenu pendant le connect : fermer la room orpheline
            // au lieu de la marquer connectée (CALL-RTC-05).
            if myGeneration != connectGeneration {
                await liveRoom.disconnect()
                settle(.ended)
                return
            }
            let media: LocalMedia?
            switch mediaSetupMode {
            case .standard:
                let standardMedia = LocalMedia(room: liveRoom)
                // Pas de nouvelle piste après un échec du chiffrement.
                if let e2eeSession {
                    if !didE2EEFailDuringConnect, !isRejoining || wantsMicrophone {
                        await setEncryptedLocalTrack(.microphone, enabled: true, in: liveRoom, session: e2eeSession, media: standardMedia)
                    }
                    if video, !didE2EEFailDuringConnect {
                        await setEncryptedLocalTrack(.camera, enabled: true, in: liveRoom, session: e2eeSession, media: standardMedia)
                    }
                } else {
                    if !standardMedia.isMicrophoneEnabled, !didE2EEFailDuringConnect {
                        await standardMedia.toggleMicrophone()
                    }
                    if video && !standardMedia.isCameraEnabled, !didE2EEFailDuringConnect {
                        await standardMedia.toggleCamera()
                    }
                }
                // L'état du SDK, pas celui de `LocalMedia`, mis à jour un instant plus tard.
                microphoneStartFailed = !didE2EEFailDuringConnect && !liveRoom.localParticipant.isMicrophoneEnabled()
                    && (!isRejoining || wantsMicrophone)
                media = standardMedia
            #if DEBUG
            case .localQADataOnly:
                media = nil
            #endif
            }
            // CALL-RTC-B : une déconnexion de room (fin distante / chute réseau) a
            // pu survenir pendant la fenêtre `.connecting` — au retour de
            // liveRoom.connect() ou aux points de suspension toggleMicrophone/
            // toggleCamera ci-dessus. onDisconnect l'a alors signalée via
            // didDisconnectDuringConnect (et la room est retombée à .disconnected).
            // Marquer `.connected` créerait un « appel fantôme » sur une room morte,
            // nettoyé seulement par le filet de secours 45 s : terminer proprement
            // à la place. connectLiveKit() traite tout état != .connected comme un
            // échec et défait CallKit. (À partir d'ici plus aucun await ne précède
            // `state = .connected`, la fenêtre est donc close.)
            if didDisconnectDuringConnect || liveRoom.connectionState == .disconnected {
                await liveRoom.disconnect()
                settle(.ended)
                return
            }
            self.room = liveRoom
            self.localMedia = media
            if let localIdentity = liveRoom.localParticipant.identity?.stringValue {
                e2eeSession?.verification.expectParticipant(localIdentity)
            } else if e2eeSession != nil {
                e2eeSession?.verification.failGlobally()
            }
            let joinedAt = Date()
            liveRoom.remoteParticipants.values.forEach { participant in
                if let identity = participant.identity?.stringValue {
                    e2eeSession?.verification.expectParticipant(identity)
                    e2eeSession?.joinVerifier?.expect(identity, at: joinedAt)
                } else if e2eeSession != nil {
                    e2eeSession?.verification.failGlobally()
                }
            }
            localJoinedAtMs = E2EEV2CallJoinVerifier.nextJoinedAtMs(
                after: localJoinedAtMs, now: Int64(joinedAt.timeIntervalSince1970 * 1_000)
            )
            if e2eeSession?.joinVerifier != nil { scheduleJoinProofDeadline() }
            isE2EEVerified = e2eeSession?.verification.isVerified ?? false
            // CALL-RTC-09 : isMicMuted / isCameraOn dérivent de l'état RÉEL du SDK
            // (et non d'un toggle optimiste) → l'UI et CallKit restent honnêtes même
            // si une bascule de track échoue.
            if let media {
                media.$isMicrophoneEnabled
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] enabled in self?.isMicMuted = !enabled }
                    .store(in: &mediaCancellables)
                media.$isCameraEnabled
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] on in self?.isCameraOn = on }
                    .store(in: &mediaCancellables)
                media.$canSwitchCamera
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] canSwitch in self?.canSwitchCamera = canSwitch }
                    .store(in: &mediaCancellables)
                media.$cameraTrack
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] track in
                        self?.localVideoTrack = track
                        self?.refreshPictureInPictureTrack()
                    }
                    .store(in: &mediaCancellables)
                media.$error
                    .receive(on: DispatchQueue.main)
                    .compactMap { $0 }
                    .sink { [weak self] _ in self?.showDeviceError() }
                    .store(in: &mediaCancellables)
            } else {
                isMicMuted = false
                isCameraOn = video
                localVideoTrack = liveRoom.localParticipant.firstCameraVideoTrack
            }
            refreshRemoteMedia()
            if didE2EEFailDuringConnect {
                await liveRoom.disconnect()
                settle(.failed(String(localized: "La vérification du chiffrement média a échoué.")))
                return
            }
            let resumed = isRejoining
            if resumed {
                isRejoining = false
                isReconnecting = false
                rejoinBudget.joinedAgain()
            }
            state = .connected
            watchNetwork()
            // Notre preuve de jonction part dès que l'appel est établi (§10.4).
            if e2eeSession?.joinVerifier != nil {
                broadcastJoinProofOnSchedule()
            }
            if resumed { finishRejoinInEmptyRoom() }
            // Micro ou caméra touchés pendant l'essai : seul le souhait était noté. Personne ne nous entend
            // avant notre preuve, qui passe donc d'abord.
            if resumed, let e2eeSession, let media {
                Task { [wantsMicrophone, wantsCamera] in
                    if media.isMicrophoneEnabled != wantsMicrophone {
                        await setEncryptedLocalTrack(.microphone, enabled: wantsMicrophone, in: liveRoom, session: e2eeSession, media: media)
                    }
                    if media.isCameraEnabled != wantsCamera {
                        await setEncryptedLocalTrack(.camera, enabled: wantsCamera, in: liveRoom, session: e2eeSession, media: media)
                    }
                }
            }
#else
            throw LiveKitUnavailableError()
#endif
        } catch {
            isE2EEVerified = false
            // Essai de reprise manqué : la clé et les heures prouvées servent au suivant.
            guard !isRejoining else {
                rejoinAttemptFailed = true
                return
            }
            activeE2eeSession?.verification.reset()
            activeE2eeSession?.joinVerifier?.reset()
            activeE2eeSession = nil
            restoreLocalQAAudioEngineIfNeeded()
            state = .failed(error.localizedDescription)
        }
    }

    /// Pendant une reprise, `state` reste `.connected` : seul l'essai échoue.
    private func settle(_ next: State) {
        guard isRejoining else {
            state = next
            return
        }
        if next != .connecting { rejoinAttemptFailed = true }
    }

    // MARK: Reprise d'un appel chiffré (§10.6)

    enum RejoinResult: Equatable { case joined, failed, untrusted }

    /// Vrai si l'appel se reprend : la suite appartient à `onRejoinNeeded`.
    private func requestRejoin() -> Bool {
#if canImport(LiveKit)
        guard activeE2eeSession?.joinVerifier != nil, state == .connected, !isTearingDown, let onRejoinNeeded else { return false }
        guard !isRejoining else { return true }
        rejoinBudget.lost(at: .now)
        onRejoinNeeded()
        return true
#else
        return false
#endif
    }

    /// Liaison perdue ou retrouvée, d'après le SDK ou d'après iOS.
    private func reconnectingChanged(_ reconnecting: Bool) {
#if canImport(LiveKit)
        if reconnecting { isE2EEVerified = false }
        setReconnecting(reconnecting)
        guard !reconnecting else { return boundQuickReconnect() }
        networkLossTask?.cancel()
        isNetworkLost = false
        quickReconnectTask?.cancel()
        quickReconnectTask = nil
        rejoinBudget.restored()
        // Une reconnexion rapide garde les chiffreurs du SDK, qui
        // ne réannoncent « OK » qu'après une erreur : leurs états
        // restent valables. Une complète met fin à l'appel chiffré.
        isE2EEVerified = activeE2eeSession?.verification.isVerified ?? false
        refreshRemoteMedia()
        // Des paquets ont pu se perdre : notre preuve repart.
        broadcastJoinProofOnSchedule()
#endif
    }

    /// iOS annonce la perte ou le retour du réseau : premier signe de coupure (§10.6). Une seconde de patience avant de
    /// le montrer, car un passage du Wi-Fi à la 4G peut couper un instant.
    func networkChanged(isAvailable: Bool) {
#if canImport(LiveKit)
        guard state == .connected, !isRejoining, isNetworkLost == isAvailable else { return }
        isNetworkLost = !isAvailable
        networkLossTask?.cancel()
        guard !isAvailable else {
            // Si rien n'arrive malgré ce retour, le SDK le remarquera.
            if !isSDKReconnecting { reconnectingChanged(false) }
            return
        }
        if activeE2eeSession?.joinVerifier != nil { rejoinBudget.lost(at: .now) }
        let generation = connectGeneration
        networkLossTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1), clock: .continuous) } catch { return }
            guard let self, generation == self.connectGeneration, self.isNetworkLost, !self.isRejoining else { return }
            self.reconnectingChanged(true)
        }
#endif
    }

    private func watchNetwork() {
        guard networkMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status != .requiresConnection else { return }
            let isAvailable = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(isAvailable: isAvailable) }
        }
        monitor.start(queue: DispatchQueue(label: "fr.signalquest.call.network"))
        networkMonitor = monitor
    }

    /// Le SDK peut enchaîner plus de 46 secondes de reconnexions rapides : l'app s'arrête à 10.
    private func boundQuickReconnect() {
#if canImport(LiveKit)
        guard activeE2eeSession?.joinVerifier != nil, state == .connected, !isRejoining, onRejoinNeeded != nil else { return }
        rejoinBudget.lost(at: .now)
        guard quickReconnectTask == nil else { return }
        let generation = connectGeneration
        quickReconnectTask = Task { [weak self] in
            do { try await Task.sleep(for: E2EEV2CallRejoinBudget.quickReconnect, clock: .continuous) } catch { return }
            guard let self, generation == self.connectGeneration, self.isReconnecting else { return }
            self.quickReconnectTask = nil
            _ = self.requestRejoin()
        }
#endif
    }

    /// Personne n'entre dans la salle rejointe (l'appelant coupé pendant la sonnerie) : au bout de 10 secondes, le
    /// chronomètre s'arrête, pas l'appel. Sinon une seconde coupure le trouverait dépassé.
    private func finishRejoinInEmptyRoom() {
#if canImport(LiveKit)
        let generation = connectGeneration
        Task { [weak self] in
            repeat {
                try? await Task.sleep(for: E2EEV2CallRejoinBudget.emptyRoom, clock: .continuous)
                guard let self, generation == self.connectGeneration,
                      self.activeE2eeSession?.joinVerifier?.hasSeenSomeone == false else { return }
            } while self?.isReconnecting == true
            self?.rejoinBudget.finished()
        }
#endif
    }

    /// Quitte la salle sans raccrocher : plus rien n'est joué, montré ni envoyé, et l'ancienne salle est vraiment
    /// arrêtée au retour. Ses départs et ses échecs ne comptent plus.
    func leaveForRejoin() async {
#if canImport(LiveKit)
        guard !isRejoining, let session = activeE2eeSession, session.joinVerifier != nil else { return }
        wantsMicrophone = !isMicMuted && !isMutedByMember
        isMicMuted = !wantsMicrophone
        wantsCamera = isCameraOn
        isRejoining = true
        isReconnecting = true
        isE2EEVerified = false
        connectGeneration &+= 1
        quickReconnectTask?.cancel()
        quickReconnectTask = nil
        emptyRoomTask?.cancel()
        emptyRoomTask = nil
        roomObserver?.silence()
        roomObserver = nil
        mediaCancellables.removeAll()
        judgements.values.forEach { $0.cancel() }
        judgements.removeAll()
        let left = room
        room = nil
        localMedia = nil
        localVideoTrack = nil
        refreshRemoteMedia()
        // La clé de l'ancienne salle est remplacée après le départ, ou au bout de 2 secondes s'il traîne.
        let latest = Task {
            do { try await Task.sleep(for: .seconds(2), clock: .continuous) } catch { return }
            session.discardKey()
        }
        if let left {
            await stopMedia(in: left)
            #if DEBUG
            if let debugLeaveHold { try? await Task.sleep(for: debugLeaveHold) }
            #endif
            await left.disconnect()
        }
        latest.cancel()
        session.discardKey()
#endif
    }

#if canImport(LiveKit)
    /// Micro, caméra et lecture coupés sur cet appareil, sans attendre le réseau.
    private func stopMedia(in room: Room) async {
        for publication in room.localParticipant.trackPublications.values {
            try? await (publication as? LocalTrackPublication)?.mute()
        }
        for publication in room.remoteParticipants.values.flatMap({ $0.trackPublications.values }) {
            try? await publication.track?.stop()
        }
    }
#endif

    /// Un essai, une seule salle à la fois : annuler la tâche appelante abandonne la jonction en cours.
    func rejoin(url: URL, token: String, room: String) async -> RejoinResult {
#if canImport(LiveKit)
        guard isRejoining, let session = activeE2eeSession?.rejoining() else { return .untrusted }
        await connect(
            url: url, token: token, room: room, video: wantsCamera,
            managesAudioSession: managesAudioSession, e2eeSession: session, mediaSetupMode: mediaSetup
        )
        let pending = pendingRoom
        pendingRoom = nil
        // Raccroché pendant l'essai : `disconnect()` a déjà vidé la salle.
        if !isRejoining, !rejoinAttemptFailed, self.room != nil { return .joined }
        // Les autres nous ont vus entrer : cette salle compte, même si la liaison du son n'a pas abouti.
        if roomObserver?.wasAdmitted == true { rejoinBudget.enteredInVain() }
        roomObserver?.silence()
        await pending?.disconnect()
        return didE2EEFailDuringConnect ? .untrusted : .failed
#else
        return .untrusted
#endif
    }

    /// Personnes prouvées avant la coupure et absentes de la salle rejointe : leur réseau a pu couper aussi.
    func missingAfterRejoin() -> Set<String> {
#if canImport(LiveKit)
        (activeE2eeSession?.joinVerifier?.missingUserIds() ?? []).filter { !isInRoom(userId: $0) }
#else
        []
#endif
    }

    func rejoinNetworkReturned() { rejoinBudget.networkReturned() }

    func nextRejoinPause() -> Duration? { rejoinBudget.nextPause(at: .now) }

    /// Temps d'attente d'une personne partie sans raccrocher (§10.6).
    func patience(for userId: String) -> Duration {
#if canImport(LiveKit)
        let left = activeE2eeSession?.joinVerifier?.patience(for: userId, at: Date()) ?? .infinity
        if left < 35 { return .seconds(left) }
#endif
        return E2EEV2CallDeparture.patience
    }

    /// Cette personne n'est plus attendue.
    func stopAwaiting(_ userId: String) {
#if canImport(LiveKit)
        activeE2eeSession?.joinVerifier?.stopAwaiting(userId)
        refreshAwaitedUnproven()
#endif
    }

    private func refreshAwaitedUnproven() {
#if canImport(LiveKit)
        let awaits = activeE2eeSession?.joinVerifier?.awaitsAbsentUnproven ?? false
        if isAwaitingUnproven != awaits { isAwaitingUnproven = awaits }
#endif
    }

    /// Cette personne est-elle dans la salle, prouvée ou non ?
    func isInRoom(userId: String) -> Bool {
#if canImport(LiveKit)
        room?.remoteParticipants.keys.contains { $0.stringValue.hasPrefix(userId + ".") } ?? false
#else
        false
#endif
    }

    var remoteParticipantCount: Int {
#if canImport(LiveKit)
        room?.remoteParticipants.count ?? 0
#else
        0
#endif
    }

    func disconnect() async {
        // CALL-RTC-05 : invalide toute connect() en vol. CALL-RTC-01 : isTearingDown
        // évite que le didDisconnect provoqué par CE disconnect soit traité comme
        // une fin distante (pas de double clôture).
        connectGeneration &+= 1
        isTearingDown = true
        isRejoining = false
        quickReconnectTask?.cancel()
        quickReconnectTask = nil
        networkMonitor?.cancel()
        networkMonitor = nil
        networkLossTask?.cancel()
        emptyRoomTask?.cancel()
        emptyRoomTask = nil
        #if DEBUG && canImport(LiveKit)
        debugFeeders.forEach { $0.cancel() }
        debugFeeders.removeAll()
        #endif
        mediaCancellables.removeAll()
        stopObservingInterruptions()
#if os(iOS) && canImport(LiveKit)
        pictureInPicture.stop()
#endif
#if canImport(LiveKit)
        await room?.disconnect()
        room = nil
        localMedia = nil
        microphoneStartFailed = false
        roomObserver = nil
        judgements.values.forEach { $0.cancel() }
        judgements.removeAll()
        activeE2eeSession?.verification.reset()
        activeE2eeSession?.joinVerifier?.reset()
        activeE2eeSession = nil
        localJoinedAtMs = 0
        remoteVideos = []
        remoteAudios = []
        localVideoTrack = nil
        allowsLocalQADataBootstrap = false
#endif
        restoreLocalQAAudioEngineIfNeeded()
        if managesAudioSession {
            try? session.setActive(false, options: [.notifyOthersOnDeactivation])
        }
        state = .ended
        isReconnecting = false
        remoteJoinedAt = nil
        firstProvenAt = nil
        isMicMuted = false
        isCameraOn = false
        canSwitchCamera = false
        canStartPictureInPicture = false
        isPictureInPictureActive = false
        isE2EEVerified = false
        didE2EEFailDuringConnect = false
        callHasVideo = false
        userSpeakerOverride = nil
#if canImport(LiveKit)
        AudioManager.shared.isSpeakerOutputPreferred = false
        if !managesAudioSession {
            AudioManager.shared.audioSession.isAutomaticConfigurationEnabled = true
            // Hors appel, le moteur redevient disponible pour le prochain usage.
            try? AudioManager.shared.setEngineAvailability(.default)
        }
#endif
    }

    private func restoreLocalQAAudioEngineIfNeeded() {
        #if DEBUG && canImport(LiveKit)
        guard disabledAudioEngineForLocalQA else { return }
        try? AudioManager.shared.setEngineAvailability(.default)
        disabledAudioEngineForLocalQA = false
        #endif
    }

    /// CALL-RTC-C : reflète l'état de reconnexion remonté par LiveKit
    /// (`didUpdateConnectionState` `.reconnecting`/`.connected`, ou
    /// `didStart`/`didCompleteReconnectWithMode` que le SDK émet pour le mode
    /// `quick` — non couvert par `didUpdateConnectionState`). On ne signale une
    /// reconnexion que pour un appel DÉJÀ établi (`state == .connected`) afin de ne
    /// pas confondre avec l'établissement initial (`.connecting`, piloté par
    /// connect()). `state` reste `.connected` : la liaison est rétablie sans
    /// repasser par `.connecting`, et un échec définitif suit le flux `onDisconnect`
    /// habituel (didDisconnectWithError).
    private func setReconnecting(_ reconnecting: Bool) {
        guard !isTearingDown else { return }
        if reconnecting {
            guard state == .connected else { return }
            isReconnecting = true
        } else {
            isReconnecting = false
            #if canImport(LiveKit)
            guard let verification = activeE2eeSession?.verification else { return }
            for track in verification.postponeVerdicts() {
                judgeLater(track, verification: verification)
            }
            #endif
        }
    }

    #if canImport(LiveKit)
    /// Appel chiffré (§10.4) : une piste distante annoncée en clair met fin à
    /// l'appel, même déjà présente à la jonction. Appel prouvé : on ne s'abonne
    /// aux pistes d'un participant qu'une fois sa preuve de jonction vérifiée ;
    /// sans abonnement, WebRTC ne joue rien d'un participant non prouvé.
    private func enforceRemoteTracks(in room: Room) async {
        roomObserver?.noteConnections(in: room)
        guard let session = activeE2eeSession else { return }
        let publications = room.remoteParticipants.values.flatMap { participant in
            participant.trackPublications.values.compactMap { $0 as? RemoteTrackPublication }.map { (participant, $0) }
        }
        guard publications.allSatisfy({ $0.1.encryptionType == .gcm }) else {
            session.verification.failGlobally()
            handleE2EETrustLoss()
            return
        }
        guard let joinVerifier = session.joinVerifier else { return }
        for (participant, remote) in publications {
            let proven = participant.identity.map { joinVerifier.isProven($0.stringValue) } ?? false
            // Revenu sous une nouvelle connexion : plus rien de lui n'est joué avant sa nouvelle preuve.
            if proven != remote.isSubscribed { try? await remote.set(subscribed: proven) }
        }
    }

    private func enforceRemoteTracks() async {
        guard let room else { return }
        await enforceRemoteTracks(in: room)
    }

    /// Micro ou caméra d'un appel chiffré : jamais par `LocalMedia`, qui
    /// publierait ou réactiverait la piste sans attendre son chiffreur (§10.4).
    private func setEncryptedLocalTrack(
        _ source: Track.Source,
        enabled: Bool,
        in room: Room,
        session: E2EEV2LiveKitSession,
        media: LocalMedia?
    ) async {
        let generation = connectGeneration
        guard encryptedSourcesInFlight[source] != generation else { return }
        encryptedSourcesInFlight[source] = generation
        defer { if encryptedSourcesInFlight[source] == generation { encryptedSourcesInFlight[source] = nil } }
        do {
            let existing = room.localParticipant.trackPublications.values
                .first { $0.source == source } as? LocalTrackPublication
            if !enabled {
                try await existing?.mute()
            } else if let existing {
                try await unmuteWhenEncrypting(existing, session: session)
            } else if source == .camera {
                // Même appareil que `LocalMedia.toggleCamera()`.
                let device = try await CameraCapturer.captureDevices().first { $0.uniqueID == media?.selectedVideoDeviceID }
                let track = await LocalVideoTrack.createCameraTrack(options: CameraCaptureOptions(device: device))
                try await publishEncrypted(track, in: room, session: session)
            } else {
                let track = await LocalAudioTrack.createTrack()
                try await publishEncrypted(track, in: room, session: session)
            }
        } catch {
            guard generation == connectGeneration else { return }
            showDeviceError()
        }
    }

    private func showDeviceError() {
        let message = CallMediaErrorText.currentDeviceError(video: callHasVideo)
        mediaErrorMessage = message.text
        mediaErrorOpensSettings = message.opensSettings
    }

    /// Le SDK lance la capture et la négociation avant d'attacher le chiffreur,
    /// qui n'arrive qu'après la réponse du serveur à la publication : la piste
    /// est donc publiée muette (silence ou image noire, sans contenu).
    private func publishEncrypted(_ track: LocalTrack, in room: Room, session: E2EEV2LiveKitSession) async throws {
        try await track.mute()
        let publication: LocalTrackPublication
        if let video = track as? LocalVideoTrack {
            publication = try await room.localParticipant.publish(videoTrack: video)
        } else if let audio = track as? LocalAudioTrack {
            // Moteur audio disponible, le SDK attend un premier son avant de rendre la publication. Sur un vrai iPhone,
            // une piste coupée ne lui en donne aucun : il retirait le micro au bout de 5 secondes (28/12). Moteur
            // retenu, il n'attend pas ; rouvert aussitôt après, le silence de la piste suffit à la chiffrer.
            isPublishingMutedMicrophone = true
            applyCallKitEngineAvailability()
            defer {
                isPublishingMutedMicrophone = false
                applyCallKitEngineAvailability()
            }
            publication = try await room.localParticipant.publish(audioTrack: audio)
        } else {
            throw LiveKitError(.invalidState, message: "Piste locale inconnue")
        }
        #if DEBUG
        if publication.isMuted { debugLocalTrackEvents.append(.publishedMuted) }
        #endif
        try await unmuteWhenEncrypting(publication, session: session)
    }

    /// Réactive une piste locale une fois publiée en GCM et son chiffreur à
    /// « OK ». Sinon elle reste muette et l'appel prend fin.
    private func unmuteWhenEncrypting(_ publication: LocalTrackPublication, session: E2EEV2LiveKitSession) async throws {
        let deadline = ContinuousClock.now + Self.localCryptorTimeout
        let generation = connectGeneration
        while true {
            // Salle quittée pour une reprise : une piste publiée juste avant n'est pas un chiffrement raté.
            guard generation == connectGeneration else { return }
            guard state == .connecting || state == .connected, !didE2EEFailDuringConnect else { return }
            let cryptorState = session.verification.state(of: publication.sid.stringValue)
            if E2EEV2CallLocalTrackPolicy.mayUnmute(encryptionType: publication.encryptionType, cryptorState: cryptorState) {
                break
            }
            let failed = cryptorState.map(E2EEV2CallCryptorPolicy.isTerminalFailure) ?? false
            guard publication.encryptionType == .gcm, !failed, ContinuousClock.now < deadline else {
                logger.error("Local track never encrypted (audio active: \(self.callKitAudioActive, privacy: .public))")
                session.verification.failGlobally()
                handleE2EETrustLoss()
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #if DEBUG
        debugLocalTrackEvents.append(.cryptorOK)
        #endif
        try await publication.unmute()
        #if DEBUG
        debugLocalTrackEvents.append(.unmuted)
        #endif
    }

    /// Délai pour qu'une piste publiée muette soit chiffrée : silence et image
    /// noire passent par le chiffreur dès qu'il est attaché.
    private static let localCryptorTimeout: Duration = .seconds(10)
    #endif

    #if DEBUG && canImport(LiveKit)
    /// Banc local : provoque une reconnexion que le SDK sait simuler.
    func debugSimulate(_ scenario: SimulateScenario) async throws {
        try await room?.debug_simulate(scenario: scenario)
    }

    /// Banc local : publie une piste vidéo d'images synthétiques, alimentée
    /// tant que l'appel dure (le SDK attend une première image pour publier).
    /// `debugVideoPaused` : plus aucune image n'est envoyée, comme pendant une coupure de réseau d'en face.
    func debugPublishSyntheticVideo(frame: CVPixelBuffer) async throws {
        guard let room else { throw LiveKitError(.invalidState, message: "room absente") }
        let track = await LocalVideoTrack.createBufferTrack(name: "sq-test-video", source: .camera)
        guard let capturer = track.capturer as? BufferCapturer else {
            throw LiveKitError(.invalidState, message: "capteur absent")
        }
        let feeder = Task { [weak self, weak room] in
            while !Task.isCancelled, room?.connectionState != .disconnected {
                if self?.debugVideoPaused != true { capturer.capture(frame) }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        debugFeeders.append(feeder)
        if let session = activeE2eeSession {
            try await publishEncrypted(track, in: room, session: session)
        } else {
            _ = try await room.localParticipant.publish(videoTrack: track)
        }
    }

    /// Banc local : publie un micro sans matériel (rendu manuel du SDK : du silence, chiffré comme une voix).
    func debugPublishSyntheticMicrophone() async throws {
        guard let room, let session = activeE2eeSession else { throw LiveKitError(.invalidState, message: "room absente") }
        try AudioManager.shared.setManualRenderingMode(true)
        try AudioManager.shared.setEngineAvailability(.default)
        try await publishEncrypted(await LocalAudioTrack.createTrack(), in: room, session: session)
    }

    /// Banc local : pistes de cet appareil dans la salle.
    var debugLocalTracks: [Track] { room?.localParticipant.trackPublications.values.compactMap(\.track) ?? [] }

    /// Banc local : coupe ou remet le micro ou la caméra, par le même chemin que les boutons.
    func debugSetLocalTrack(_ source: Track.Source, enabled: Bool) async {
        guard let room, let session = activeE2eeSession else { return }
        await setEncryptedLocalTrack(source, enabled: enabled, in: room, session: session, media: nil)
    }

    /// Banc local : pistes de ce participant dont l'image ou le son se déchiffre.
    func debugVerifiedTracks(of participantID: String) -> Int {
        guard let verification = activeE2eeSession?.verification else { return 0 }
        return room?.remoteParticipants.values.first { $0.identity?.stringValue == participantID }?
            .trackPublications.values.filter { verification.isTrackVerified($0.sid.stringValue) }.count ?? 0
    }

    /// Banc : une image de ce participant ne se déchiffre plus, comme l'annoncerait le SDK.
    func debugFailDecryption(of participantID: String) {
        guard let verification = activeE2eeSession?.verification,
              let track = room?.remoteParticipants.values.first(where: { $0.identity?.stringValue == participantID })?
                  .trackPublications.values.first?.sid.stringValue else { return }
        let update = verification.update(track, state: .decryption_failed)
        isE2EEVerified = verification.isVerified
        judgeCryptorFailure(.decryption_failed, trackID: track, update: update, verification: verification)
        refreshRemoteMedia()
    }

    /// Banc local : pour chaque participant distant, s'il a une piste abonnée.
    func debugRemoteSubscriptions() -> [String: Bool] {
        guard let room else { return [:] }
        var result: [String: Bool] = [:]
        for participant in room.remoteParticipants.values {
            guard let identity = participant.identity?.stringValue else { continue }
            result[identity] = participant.trackPublications.values.contains { $0.isSubscribed }
        }
        return result
    }

    /// Banc local : participants distants ayant publié au moins une piste.
    func debugRemotePublishers() -> Set<String> {
        guard let room else { return [] }
        return Set(room.remoteParticipants.values.compactMap { participant in
            participant.trackPublications.isEmpty ? nil : participant.identity?.stringValue
        })
    }
    #endif

#if canImport(LiveKit)
    /// Un échec de déchiffrement peut n'être que le remplissage du serveur (`E2EEV2CallCryptorPolicy.fillerGrace`) :
    /// il est jugé après un délai. Tout autre échec coupe tout de suite.
    /// `update` dit à qui était la piste quand l'état est arrivé : elle peut avoir été retirée depuis.
    private func judgeCryptorFailure(_ state: E2EEState, trackID: String, update: E2EEV2LiveKitVerification.TrackUpdate?,
                                     verification: E2EEV2LiveKitVerification?) {
        let localIdentity = room?.localParticipant.identity?.stringValue
        guard let verification, case .tracked(let owner)? = update,
              E2EEV2CallCryptorPolicy.mayBeFiller(state, isRemote: localIdentity != nil && owner != localIdentity) else {
            handleE2EETrustLoss()
            return
        }
        judgeLater(trackID, verification: verification)
    }

    /// L'appel prend fin si la piste est toujours là, ouverte et indéchiffrable une fois son délai écoulé.
    /// Seules comptent les secondes où ses paquets arrivent (§10.4, v0.4.42) : sans paquet, rien à déchiffrer,
    /// donc rien à juger. Une attente à la fois par piste : le délai, lui, est tenu par `verification`.
    private func judgeLater(_ trackID: String, verification: E2EEV2LiveKitVerification) {
        guard judgements[trackID] == nil else { return }
        judgements[trackID] = Task { [weak self] in
            // Le SDK ne relève les paquets, une fois par seconde, que sur demande : ici, le temps de l'attente.
            await self?.remoteTrack(trackID)?.set(reportStatistics: true)
            var clock = E2EEV2CallPacketClock()
            var last = ProcessInfo.processInfo.systemUptime
            waiting: while true {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                guard !Task.isCancelled, self.activeE2eeSession?.verification === verification else { break }
                let now = ProcessInfo.processInfo.systemUptime
                // Une app suspendue n'a rien reçu : une pause n'est pas une longue seconde.
                let elapsed = min(now - last, 2)
                last = now
                // Pendant une reconnexion, rien n'arrive : `setReconnecting` redonnera un délai.
                if self.isReconnecting { continue }
                switch verification.count(clock.counted(elapsed, reading: self.packetReading(trackID)), on: trackID) {
                case .waiting: continue
                case .settled: break waiting
                case .failed:
                    self.judgements[trackID] = nil
                    self.handleE2EETrustLoss()
                    return
                }
            }
            guard let self else { return }
            self.judgements[trackID] = nil
            await self.remoteTrack(trackID)?.set(reportStatistics: false)
            // Une autre attente a pu commencer entre-temps.
            if self.judgements[trackID] != nil { await self.remoteTrack(trackID)?.set(reportStatistics: true) }
        }
    }

    private func remoteTrack(_ trackID: String) -> Track? {
        room?.remoteParticipants.values.lazy.flatMap { $0.trackPublications.values }
            .first { $0.sid.stringValue == trackID }?.track
    }

    /// Dernier relevé des paquets reçus sur une piste ; `nil` s'il n'est pas lisible.
    private func packetReading(_ trackID: String) -> E2EEV2CallPacketClock.Reading? {
        let streams = remoteTrack(trackID)?.statistics?.inboundRtpStream.filter { $0.packetsReceived != nil } ?? []
        guard let takenAt = streams.map(\.timestamp).max() else { return nil }
        return .init(packets: streams.reduce(0) { $0 &+ ($1.packetsReceived ?? 0) }, takenAt: takenAt)
    }
#endif

    private func handleE2EETrustLoss(_ reason: E2EEV2CallTrustLoss = .verification) {
#if canImport(LiveKit)
        // Raccrocher vide la room, et le SDK le lit comme un échec : l'appel se termine déjà.
        guard activeE2eeSession != nil, !isTearingDown else { return }
        isE2EEVerified = false
        mediaErrorMessage = String(localized: "La vérification du chiffrement média a échoué.")
        switch state {
        case .connecting:
            didE2EEFailDuringConnect = true
        case .connected where isRejoining:
            didE2EEFailDuringConnect = true
        case .connected:
            #if DEBUG
            // The explicit loopback interop fixture must remain connected long
            // enough to report its deliberate wrong-key probe. Production calls
            // always install CallManager's trust-loss closure and fail closed.
            if allowsLocalQADataBootstrap, onE2EETrustLost == nil { break }
            #endif
            state = .ended
            // Le média s'arrête tout de suite, avant toute réponse du serveur.
            let room = self.room
            Task { await room?.disconnect() }
            onE2EETrustLost?(reason)
        default:
            break
        }
#endif
    }

    /// Envoie notre preuve de jonction sur le canal de données chiffré, à tous
    /// ou au seul `destination` (§10.4). Sans canal chiffré, l'appel prend fin.
    /// Un envoi raté, non : la liaison coupe peut-être à cet instant, et la
    /// preuve repart à la diffusion suivante ou au retour de la liaison.
    private func sendJoinProof(to destination: String? = nil) async {
#if canImport(LiveKit)
        guard state == .connected, let room, room.connectionState == .connected, let session = activeE2eeSession,
              let joinVerifier = session.joinVerifier else { return }
        guard room.e2eeManager?.dataChannelEncryptionType == .gcm,
              let identity = room.localParticipant.identity?.stringValue else {
#if DEBUG
            Self.qaDataTrace?("preuve non envoyée : canal de données non chiffré")
#endif
            logger.error("Join proof not sent: data channel not encrypted")
            session.verification.failGlobally()
            handleE2EETrustLoss(.joinProof)
            return
        }
        do {
            let message = try joinVerifier.localProof(livekitIdentity: identity, joinedAtMs: localJoinedAtMs)
            try await room.localParticipant.publish(
                data: message,
                options: DataPublishOptions(
                    destinationIdentities: destination.map { [Participant.Identity(from: $0)] } ?? [],
                    topic: E2EEV2CallJoinProof.topic,
                    reliable: true
                )
            )
            // Partie pendant qu'on quittait la salle : elle ne dit rien de la suivante.
            guard room === self.room else { return }
            hasSentJoinProof = true
            session.verification.markJoinProven(identity)
            isE2EEVerified = session.verification.isVerified
            logger.info("Join proof sent")
#if DEBUG
            Self.qaDataTrace?("preuve envoyée vers=\(destination == nil ? "tous" : "un participant")")
#endif
        } catch {
#if DEBUG
            Self.qaDataTrace?("preuve non envoyée : \(error)")
#endif
            logger.error("Join proof not sent: \(String(describing: error), privacy: .public)")
        }
#endif
    }

    /// Diffuse notre preuve tout de suite, puis 1, 2, 4 et 7 secondes plus tard
    /// (§10.4) : le serveur perd un paquet envoyé avant d'avoir annoncé un
    /// participant, ce qui prend jusqu'à environ 3 secondes. Les doublons sont
    /// sans effet chez les autres.
    private func broadcastJoinProofOnSchedule() {
        let generation = connectGeneration
        joinProofBroadcasts += 1
        let broadcast = joinProofBroadcasts
        Task { [weak self] in
            await self?.sendJoinProof()
            for pause in [1, 1, 2, 3] {
                try? await Task.sleep(for: .seconds(pause))
                guard let self, generation == self.connectGeneration else { return }
                await self.sendJoinProof()
            }
            #if canImport(LiveKit)
            // Aucune preuve partie, sur une liaison saine : les autres couperaient l'appel de toute façon.
            guard let self, generation == self.connectGeneration, broadcast == self.joinProofBroadcasts,
                  !self.hasSentJoinProof, !self.isReconnecting, self.state == .connected,
                  let session = self.activeE2eeSession, session.joinVerifier != nil else { return }
            session.verification.failGlobally()
            self.handleE2EETrustLoss(.joinProof)
            #endif
        }
    }

    /// Contrôle, 10 secondes après une arrivée, que chacun a prouvé son appareil.
    private func scheduleJoinProofDeadline() {
        let generation = connectGeneration
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(E2EEV2CallJoinVerifier.deadline) + .milliseconds(250))
            self?.enforceJoinProofDeadline(generation: generation)
            try? await Task.sleep(for: .seconds(E2EEV2CallJoinVerifier.ceiling - E2EEV2CallJoinVerifier.deadline))
            self?.enforceJoinProofDeadline(generation: generation)
        }
    }

    private func enforceJoinProofDeadline(generation: Int) {
#if canImport(LiveKit)
        guard generation == connectGeneration, let session = activeE2eeSession,
              let joinVerifier = session.joinVerifier,
              !joinVerifier.overdue(at: Date()).isEmpty else { return }
        session.verification.failGlobally()
        handleE2EETrustLoss(.joinProof)
#endif
    }

    // MARK: Interruptions audio

    private func startObservingInterruptions() {
        if interruptionObserver == nil {
            interruptionObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: session,
                queue: .main
            ) { [weak self] note in
                // `Notification` n'est pas Sendable : on extrait les valeurs Sendable
                // (UInt) avant de franchir l'isolation MainActor.
                let info = note.userInfo
                let typeRaw = info?[AVAudioSessionInterruptionTypeKey] as? UInt
                let optionsRaw = info?[AVAudioSessionInterruptionOptionKey] as? UInt
                Task { @MainActor in
                    self?.handleInterruption(typeRaw: typeRaw, optionsRaw: optionsRaw)
                }
            }
        }
        if routeChangeObserver == nil {
            routeChangeObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: session,
                queue: .main
            ) { [weak self] note in
                // Valeur Sendable extraite avant de franchir l'isolation MainActor.
                let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                Task { @MainActor in self?.handleRouteChange(reasonRaw: reasonRaw) }
            }
        }
    }

    private func stopObservingInterruptions() {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
            self.routeChangeObserver = nil
        }
    }

    private func handleInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        switch type {
        case .began:
            // Interruption (appel téléphonique, Siri, alarme) : couper le micro
            // proprement pour ne pas diffuser pendant la suspension. On mémorise que
            // c'est automatique afin de le rétablir à la fin.
            logger.info("Audio session interrupted")
            if !isMicMuted {
                micAutoMutedByInterruption = true
                toggleMic()
            }
        case .ended:
            let options = optionsRaw
                .map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
            // On ne réactive la session que si on en a la responsabilité (sinon
            // c'est CallKit qui la gère) et que le système autorise la reprise.
            if managesAudioSession, options.contains(.shouldResume) {
                try? session.setActive(true, options: [])
            }
            // Rétablir le micro SI c'est nous qui l'avions coupé et qu'il l'est
            // toujours (l'utilisateur n'y a pas retouché entre-temps).
            if micAutoMutedByInterruption, isMicMuted {
                toggleMic()
            }
            micAutoMutedByInterruption = false
            logger.info("Audio session interruption ended (resume=\(options.contains(.shouldResume), privacy: .public))")
        @unknown default:
            break
        }
    }

    func setMuted(_ muted: Bool) {
        isMutedByMember = muted
        // A user/CallKit mute choice supersedes automatic interruption recovery.
        micAutoMutedByInterruption = false
        guard muted != isMicMuted else { return }
        toggleMic()
    }

    /// Called by CallManager when CallKit (de)activates the shared audio session.
    /// LiveKit manages its own audio engine; these are hook/log points and the
    /// place to add AudioManager coordination after on-device validation.
    func audioSessionDidActivate(_ audioSession: AVAudioSession) {
        logger.info("CallKit audio session activated")
        callKitAudioActive = true
        #if canImport(LiveKit)
        LKRTCAudioSession.sharedInstance().audioSessionDidActivate(audioSession)
        applyCallKitEngineAvailability()
        #endif
        applySpeakerOutput()
    }

    func audioSessionDidDeactivate(_ audioSession: AVAudioSession) {
        logger.info("CallKit audio session deactivated")
        callKitAudioActive = false
        #if canImport(LiveKit)
        LKRTCAudioSession.sharedInstance().audioSessionDidDeactivate(audioSession)
        if state == .connecting || state == .connected { applyCallKitEngineAvailability() }
        #endif
    }

    /// Retour au premier plan pendant l'appel : le micro qui n'avait pas pu
    /// démarrer est relancé (l'autorisation peut alors être demandée). Un micro
    /// coupé par l'utilisateur ne l'est jamais.
    func retryMicrophoneIfNeeded() {
        guard microphoneStartFailed, state == .connected, !isMutedByMember else { return }
        microphoneStartFailed = false
#if canImport(LiveKit)
        guard let localMedia, !localMedia.isMicrophoneEnabled else { return }
#endif
        logger.info("Retrying the microphone in the foreground")
        toggleMic()
    }

    func toggleMic() {
        guard !isRejoining else {
            wantsMicrophone.toggle()
            isMicMuted = !wantsMicrophone
            return
        }
        // CALL-RTC-09 : pas de bascule optimiste — isMicMuted est mis à jour par
        // l'abonnement Combine sur l'état réel du track.
        Task {
#if canImport(LiveKit)
            if let room, let session = activeE2eeSession, let localMedia {
                await setEncryptedLocalTrack(
                    .microphone, enabled: !localMedia.isMicrophoneEnabled, in: room, session: session, media: localMedia
                )
                return
            }
            await localMedia?.toggleMicrophone()
#endif
        }
    }

    func toggleCamera() {
        guard !isRejoining else {
            wantsCamera.toggle()
            isCameraOn = wantsCamera
            return
        }
        Task {
#if canImport(LiveKit)
            if let room, let session = activeE2eeSession, let localMedia {
                await setEncryptedLocalTrack(
                    .camera, enabled: !localMedia.isCameraEnabled, in: room, session: session, media: localMedia
                )
                return
            }
            await localMedia?.toggleCamera()
#endif
        }
    }

    func switchCamera() {
        guard canSwitchCamera else { return }
        Task {
#if canImport(LiveKit)
            await localMedia?.switchCamera()
#endif
        }
    }

    func toggleSpeaker() {
        setSpeakerOutput(!isSpeakerOn)
    }

    /// Présent pour préparer l'interopérabilité, mais rendu inatteignable par le
    /// feature flag tant que les tests Android↔iOS ne sont pas verts.
    func toggleScreenShare() async throws {
        guard SQFeatures.callScreenSharingEnabled else {
            throw MediaControlError.screenSharingDisabled
        }
#if canImport(LiveKit)
        // Appel chiffré : le partage d'écran ne suit pas la publication muette (§10.4).
        guard activeE2eeSession == nil else { throw MediaControlError.screenSharingDisabled }
        await localMedia?.toggleScreenShare(disableCamera: false)
#endif
    }

    /// Nom d'un participant distant, s'il en a un vrai (pas « Participant »).
    func remoteDisplayName(identity: String) -> String? {
#if canImport(LiveKit)
        guard let participant = room?.remoteParticipants.values.first(where: { $0.identity?.stringValue == identity })
        else { return nil }
        let name = displayName(of: participant)
        return name == "Participant" || name.isEmpty ? nil : name
#else
        nil
#endif
    }

    /// Identité LiveKit de cet appareil dans l'appel en cours.
    var localIdentity: String? {
#if canImport(LiveKit)
        room?.localParticipant.identity?.stringValue
#else
        nil
#endif
    }

    func publishData(_ data: Data, topic: String, reliable: Bool = true) async throws {
        guard !data.isEmpty, data.count <= 15_000,
              !topic.isEmpty, topic.count <= 160 else {
            throw DataChannelError.invalidPayload
        }
#if canImport(LiveKit)
        guard state == .connected, let room else { throw DataChannelError.notConnected }
        let verifiedForPublish = E2EEV2CallDataPolicy.canPublish(
            requiresE2EE: activeE2eeSession != nil,
            cryptorsVerified: isE2EEVerified
        )
        let localQABootstrap = allowsLocalQADataBootstrap && topic == "sq_e2ee_call_qa"
        guard verifiedForPublish || localQABootstrap else {
            throw DataChannelError.e2eeNotVerified
        }
        try await room.localParticipant.publish(
            data: data,
            options: DataPublishOptions(topic: topic, reliable: reliable)
        )
        if localQABootstrap,
           let localIdentity = room.localParticipant.identity?.stringValue {
            activeE2eeSession?.verification.markDataVerified(localIdentity)
            isE2EEVerified = activeE2eeSession?.verification.isVerified ?? false
        }
#else
        throw LiveKitUnavailableError()
#endif
    }

#if os(iOS)
    func configurePictureInPicture(sourceView: UIView) {
#if canImport(LiveKit)
        pictureInPicture.onStateChanged = { [weak self] active, possible in
            self?.showPictureInPicture(active: active, possible: possible)
        }
        pictureInPicture.configure(sourceView: sourceView, track: pictureInPictureTrack)
#endif
    }

#if canImport(LiveKit)
    /// Ne publie que ce qui change : l'écran d'appel vidéo rappelle `configurePictureInPicture` à chaque affichage,
    /// et une publication pour rien le relançait sans fin.
    private func showPictureInPicture(active: Bool, possible: Bool) {
        if isPictureInPictureActive != active { isPictureInPictureActive = active }
        let canStart = possible && pictureInPictureTrack != nil
        if canStartPictureInPicture != canStart { canStartPictureInPicture = canStart }
    }
#endif

    func togglePictureInPicture() {
#if canImport(LiveKit)
        guard pictureInPictureTrack != nil else { return }
        pictureInPicture.toggle()
#endif
    }
#endif

    /// Un changement de route venu du système (écran d'appel d'iOS) qui contredit la
    /// sortie voulue est un choix de la personne : on le suit au lieu de l'annuler.
    private func handleRouteChange(reasonRaw: UInt?) {
        let isOverride = reasonRaw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:)) == .override
        let onSpeaker = session.currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
        let desired = CallAudioRoutePolicy.wantsSpeaker(
            video: callHasVideo,
            userOverride: userSpeakerOverride,
            hasExternalRoute: hasExternalAudioRoute
        )
        if let choice = CallAudioRoutePolicy.speakerChoiceMadeOutsideTheApp(
            isOverrideChange: isOverride, onSpeaker: onSpeaker, desiredSpeaker: desired
        ) {
            userSpeakerOverride = choice
        }
        applySpeakerOutput()
    }

    private func setSpeakerOutput(_ enabled: Bool) {
        userSpeakerOverride = enabled
        applySpeakerOutput()
    }

    private func applySpeakerOutput() {
        let desiredSpeaker = CallAudioRoutePolicy.wantsSpeaker(
            video: callHasVideo,
            userOverride: userSpeakerOverride,
            hasExternalRoute: hasExternalAudioRoute
        )
#if canImport(LiveKit)
        AudioManager.shared.isSpeakerOutputPreferred = desiredSpeaker
#endif
        do {
            let currentlyOnSpeaker = session.currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
            if currentlyOnSpeaker != desiredSpeaker {
                try session.overrideOutputAudioPort(desiredSpeaker ? .speaker : .none)
            }
            isSpeakerOn = session.currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
        } catch {
            mediaErrorMessage = String(localized: "Sortie audio indisponible : \(error.userFacingMessage)")
            logger.error("Speaker route failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private var hasExternalAudioRoute: Bool {
        let ports = session.currentRoute.outputs.map(\.portType) +
            (session.availableInputs ?? []).map(\.portType)
        return ports.contains { port in
            switch port {
            case .bluetoothHFP, .bluetoothA2DP, .bluetoothLE,
                 .headphones, .headsetMic, .usbAudio, .carAudio, .airPlay:
                return true
            default:
                return false
            }
        }
    }

#if canImport(LiveKit)
    private var pictureInPictureTrack: (any VideoTrack)? {
        remoteVideos.first(where: { !$0.isScreenShare })?.track
            ?? remoteVideos.first?.track
            ?? localVideoTrack
    }

    private func displayName(of participant: RemoteParticipant) -> String {
        guard let joinVerifier = activeE2eeSession?.joinVerifier else { return participant.name ?? "Participant" }
        let userId = participant.identity.flatMap { joinVerifier.provenUserId($0.stringValue) }
        return userId.flatMap { participantName?($0) } ?? "Participant"
    }

    private func showLost(_ identities: [String]) {
        func userIds(_ identities: [String]) -> Set<String> {
            Set(identities.compactMap { $0.split(separator: ".").first.map(String.init) })
        }
        let users = userIds(identities)
        let present = userIds(room?.remoteParticipants.keys.map(\.stringValue) ?? [])
        lostBeforeLeaving = lostBeforeLeaving.union(lostUserIds).subtracting(present)
        // Liaison retrouvée : notre preuve s'est peut-être perdue pendant la coupure.
        if !lostUserIds.subtracting(users).isDisjoint(with: present), activeE2eeSession?.joinVerifier?.awaitsProof == true {
            broadcastJoinProofOnSchedule()
        }
        if lostUserIds != users { lostUserIds = users }
        let everyone = !identities.isEmpty && identities.count == room?.remoteParticipants.count
        if isEveryoneLost != everyone { isEveryoneLost = everyone }
    }

    private func refreshRemoteMedia() {
        guard let room else {
            remoteVideos = []
            remoteAudios = []
            showLost([])
            refreshPictureInPictureTrack()
            return
        }
        roomObserver?.noteConnections(in: room)
        showLost(room.remoteParticipants.values.filter { $0.connectionQuality == .lost }.map { $0.identity?.stringValue ?? "" })
        // Appel chiffré : une piste n'est montrée qu'une fois déchiffrée avec la
        // clé de l'appel (spec §10.4) ; avant, elle n'existe pas pour l'interface.
        let verification = activeE2eeSession?.verification
        func shown(_ publication: TrackPublication?) -> Bool {
            guard let verification else { return true }
            guard let publication else { return false }
            return verification.isTrackVerified(publication.sid.stringValue)
        }
        remoteAudios = room.remoteParticipants.values.flatMap { participant -> [RemoteAudio] in
            let participantID = participant.identity?.stringValue
                ?? participant.sid?.stringValue
                ?? "participant"
            return participant.audioTracks.compactMap { publication in
                guard shown(publication), let track = publication.track as? any AudioTrack else { return nil }
                return RemoteAudio(
                    id: "\(participantID):\(publication.sid.stringValue)",
                    participantID: participantID,
                    track: track
                )
            }
        }
        let tracks = room.remoteParticipants.values
            .sorted { ($0.name ?? $0.identity?.stringValue ?? "") < ($1.name ?? $1.identity?.stringValue ?? "") }
            .flatMap { participant -> [RemoteVideo] in
                let participantID = participant.identity?.stringValue
                    ?? participant.sid?.stringValue
                    ?? "participant"
                let displayName = displayName(of: participant)
                var videos: [RemoteVideo] = []
                if SQFeatures.callScreenSharingEnabled,
                   shown(participant.firstScreenSharePublication),
                   let track = participant.firstScreenShareVideoTrack {
                    videos.append(RemoteVideo(
                        id: "\(participantID):screen",
                        participantID: participantID,
                        displayName: displayName,
                        track: track,
                        isScreenShare: true
                    ))
                }
                if shown(participant.firstCameraPublication), let track = participant.firstCameraVideoTrack {
                    videos.append(RemoteVideo(
                        id: "\(participantID):camera",
                        participantID: participantID,
                        displayName: displayName,
                        track: track,
                        isScreenShare: false
                    ))
                }
                return videos
            }
        // Le produit limite un appel à huit personnes : sept vidéos distantes au
        // maximum, même face à une room backend mal configurée.
        remoteVideos = Array(tracks.prefix(7))
        reconcileRemoteParticipantPresence(in: room)
        refreshPictureInPictureTrack()
    }

    private func reconcileRemoteParticipantPresence(in room: Room) {
        if !room.remoteParticipants.isEmpty {
            emptyRoomTask?.cancel()
            emptyRoomTask = nil
            emptyRoomDeadline = nil
            if remoteJoinedAt == nil { remoteJoinedAt = Date() }
            return
        }
        guard state == .connected || state == .connecting, emptyRoomTask == nil else { return }
        // En groupe, une première personne peut partir pendant que d'autres
        // destinataires sonnent encore. Conserver toute la fenêtre de sonnerie
        // évite de couper l'appelant après le départ du premier participant.
        // En 1:1, la suppression normale de la room termine immédiatement via
        // didDisconnect ; ces 45 s ne sont qu'un filet si le backend échoue.
        // Appel chiffré déjà établi : `CallManager` décide au bout de 35 secondes, ou d'une minute de plus si
        // quelqu'un sonne encore. Ce filet passe après lui.
        let established = remoteJoinedAt != nil && activeE2eeSession?.joinVerifier != nil
        let deadline = emptyRoomDeadline ?? .now + .seconds(established ? 110 : 45)
        emptyRoomDeadline = deadline
        emptyRoomTask = Task { [weak self, weak room] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, let room,
                  !self.isTearingDown,
                  self.state == .connected,
                  room.remoteParticipants.isEmpty else { return }
            // Aucun participant distant après la sonnerie, ou tous les distants
            // sont partis sans que le backend ait fermé la room : terminer le
            // participant local évite un appel fantôme indéfini.
            self.state = .ended
            self.onRemoteDisconnect?(false)
        }
    }

    private func refreshPictureInPictureTrack() {
#if os(iOS)
        pictureInPicture.update(track: pictureInPictureTrack)
        canStartPictureInPicture = pictureInPicture.isPossible && pictureInPictureTrack != nil
#endif
    }
#endif
}

#if canImport(LiveKit)
/// Pourquoi une room s'est fermée. Une coupure du réseau n'est pas une fin décidée
/// par l'autre : l'écran ne dit pas « Pas de réponse » (APL-3).
enum LiveKitDisconnectCause {
    static func isNetworkLoss(_ error: LiveKitError?) -> Bool {
        guard let error else { return false }
        switch error.type {
        // `stateMismatch` : le serveur nous a déjà retirés pendant la coupure ; personne n'a raccroché.
        case .network, .timedOut, .serverPingTimedOut, .stateMismatch: return true
        default: return false
        }
    }
}

/// Forwarder RoomDelegate : le SDK LiveKit livre ces callbacks hors du MainActor.
/// On ne retient QUE la déconnexion (raccrochage distant / chute réseau) et on
/// notifie LiveKitClient via le closure (qui hop sur le MainActor). CALL-RTC-01.
private final class RoomConnectionObserver: NSObject, RoomDelegate, @unchecked Sendable {
    /// Appel prouvé : la salle est quittée dès qu'une reconnexion complète commence, et plus rien d'elle ne compte.
    private let leavesOnFullReconnect: Bool
    private let onConnectionSeen: @Sendable (String, String) -> Void
    private let onDisconnect: @Sendable (Bool) -> Void
    private let onReconnectingChanged: @Sendable (Bool) -> Void
    private let onFullReconnectStarted: @Sendable () -> Void
    private let onRemoteTrackPublished: @Sendable (String?, EncryptionType) -> Void
    private let onMediaChanged: @Sendable () -> Void
    private let onParticipantExpected: @Sendable (String) -> Void
    private let onParticipantRemoved: @Sendable (String) -> Void
    private let onCryptorExpected: @Sendable (String, String, EncryptionType) -> Void
    private let onCryptorRemoved: @Sendable (String, String) -> Void
    private let onCryptorState: @Sendable (String, E2EEState) -> Void
    private let onRemoteMuted: @Sendable (String, Bool) -> Void
    private let onCryptorGlobalFailure: @Sendable () -> Void
    private let onDataDecryptionFailure: @Sendable () -> Void
    private let onDataReceived: @Sendable (String?, Data, String, EncryptionType) -> Void

    private let lock = NSLock()
    private var silenced = false
    private var admitted = false
    /// Le serveur nous a-t-il mis dans la salle, même sans liaison établie ensuite ?
    var wasAdmitted: Bool { lock.withLock { admitted } }

    init(
        leavesOnFullReconnect: Bool,
        onConnectionSeen: @escaping @Sendable (String, String) -> Void,
        onDisconnect: @escaping @Sendable (Bool) -> Void,
        onReconnectingChanged: @escaping @Sendable (Bool) -> Void,
        onFullReconnectStarted: @escaping @Sendable () -> Void,
        onRemoteTrackPublished: @escaping @Sendable (String?, EncryptionType) -> Void,
        onMediaChanged: @escaping @Sendable () -> Void,
        onParticipantExpected: @escaping @Sendable (String) -> Void,
        onParticipantRemoved: @escaping @Sendable (String) -> Void,
        onCryptorExpected: @escaping @Sendable (String, String, EncryptionType) -> Void,
        onCryptorRemoved: @escaping @Sendable (String, String) -> Void,
        onCryptorState: @escaping @Sendable (String, E2EEState) -> Void,
        onRemoteMuted: @escaping @Sendable (String, Bool) -> Void,
        onCryptorGlobalFailure: @escaping @Sendable () -> Void,
        onDataDecryptionFailure: @escaping @Sendable () -> Void,
        onDataReceived: @escaping @Sendable (String?, Data, String, EncryptionType) -> Void
    ) {
        self.leavesOnFullReconnect = leavesOnFullReconnect
        self.onConnectionSeen = onConnectionSeen
        self.onDisconnect = onDisconnect
        self.onReconnectingChanged = onReconnectingChanged
        self.onFullReconnectStarted = onFullReconnectStarted
        self.onRemoteTrackPublished = onRemoteTrackPublished
        self.onMediaChanged = onMediaChanged
        self.onParticipantExpected = onParticipantExpected
        self.onParticipantRemoved = onParticipantRemoved
        self.onCryptorExpected = onCryptorExpected
        self.onCryptorRemoved = onCryptorRemoved
        self.onCryptorState = onCryptorState
        self.onRemoteMuted = onRemoteMuted
        self.onCryptorGlobalFailure = onCryptorGlobalFailure
        self.onDataDecryptionFailure = onDataDecryptionFailure
        self.onDataReceived = onDataReceived
        super.init()
    }
    /// Ancienne salle quittée pour une reprise : ses départs et ses échecs ne comptent plus.
    func silence() { lock.withLock { silenced = true } }

    private var isListening: Bool { lock.withLock { !silenced } }

    private func note(_ participant: RemoteParticipant) {
        guard let identity = participant.identity?.stringValue, let sid = participant.sid?.stringValue else { return }
        onConnectionSeen(identity, sid)
    }

    private func fullReconnectStarted() {
        if leavesOnFullReconnect { silence() }
        onFullReconnectStarted()
    }

    /// À chaque événement et à chaque piste : le SDK ne dit rien quand seule la connexion d'une personne change.
    func noteConnections(in room: Room) {
        guard isListening else { return }
        room.remoteParticipants.values.forEach(note)
    }

    func room(_ room: Room, didDisconnectWithError error: LiveKitError?) {
        guard isListening else { return }
        onDisconnect(LiveKitDisconnectCause.isNetworkLoss(error))
    }
    // CALL-RTC-C : état de connexion de la room. `.reconnecting`/`.connected`
    // pilotent l'indicateur de reconnexion ; `.disconnected` est déjà traité par
    // didDisconnectWithError. `ConnectionState` est Sendable, on n'en dérive qu'un
    // Bool avant le hop MainActor côté LiveKitClient.
    func room(_ room: Room, didUpdateConnectionState connectionState: ConnectionState, from oldConnectionState: ConnectionState) {
        guard isListening else { return }
        switch connectionState {
        case .reconnecting: onReconnectingChanged(true)
        case .connected: onReconnectingChanged(false)
        default: break
        }
    }
    // CALL-RTC-C : le SDK N'émet PAS didUpdateConnectionState pour le mode de
    // reconnexion `.quick` ; ces deux callbacks couvrent quick ET full.
    // Une reconnexion peut commencer rapide puis passer en complète : seul
    // `didUpdateReconnectMode` l'annonce alors. La fin d'une reconnexion
    // complète sert de filet de sécurité.
    func room(_ room: Room, didStartReconnectWithMode reconnectMode: ReconnectMode) {
        guard isListening else { return }
        onReconnectingChanged(true)
        if reconnectMode == .full { fullReconnectStarted() }
    }
    func room(_ room: Room, didUpdateReconnectMode reconnectMode: ReconnectMode) {
        guard isListening else { return }
        if reconnectMode == .full { fullReconnectStarted() }
    }
    func room(_ room: Room, didCompleteReconnectWithMode reconnectMode: ReconnectMode) {
        guard isListening else { return }
        onReconnectingChanged(false)
        if reconnectMode == .full { fullReconnectStarted() }
    }
    func room(_ room: Room, participantDidConnect participant: RemoteParticipant) {
        guard isListening else { return }
        note(participant)
        if let identity = participant.identity?.stringValue { onParticipantExpected(identity) }
        else { onCryptorGlobalFailure() }
        onMediaChanged()
    }
    func room(_ room: Room, participantDidDisconnect participant: RemoteParticipant) {
        guard isListening else { return }
        if let identity = participant.identity?.stringValue { onParticipantRemoved(identity) }
        else { onCryptorGlobalFailure() }
        onMediaChanged()
    }
    func room(_ room: Room, participant: RemoteParticipant, didSubscribeTrack publication: RemoteTrackPublication) {
        guard isListening else { return }
        note(participant)
        guard let identity = participant.identity?.stringValue else {
            onCryptorGlobalFailure()
            return
        }
        onCryptorExpected(identity, publication.sid.stringValue, publication.encryptionType)
        // Une personne arrivée micro coupé : aucun événement ne l'annonce.
        onRemoteMuted(publication.sid.stringValue, publication.isMuted)
        onMediaChanged()
    }
    func room(_ room: Room, participant: RemoteParticipant, didUnsubscribeTrack publication: RemoteTrackPublication) {
        guard isListening else { return }
        note(participant)
        guard let identity = participant.identity?.stringValue else {
            onCryptorGlobalFailure()
            return
        }
        onCryptorRemoved(identity, publication.sid.stringValue)
        onMediaChanged()
    }
    func room(_ room: Room, participant: RemoteParticipant, didPublishTrack publication: RemoteTrackPublication) {
        guard isListening else { return }
        note(participant)
        onRemoteTrackPublished(participant.identity?.stringValue, publication.encryptionType)
        onMediaChanged()
    }
    func room(_ room: Room, participant: LocalParticipant, didPublishTrack publication: LocalTrackPublication) {
        guard isListening else { return }
        guard let identity = participant.identity?.stringValue else {
            onCryptorGlobalFailure()
            return
        }
        onCryptorExpected(identity, publication.sid.stringValue, publication.encryptionType)
    }
    func room(_ room: Room, participant: LocalParticipant, didUnpublishTrack publication: LocalTrackPublication) {
        guard isListening else { return }
        // Salle fermée par le serveur : le SDK efface notre identité avant de retirer nos pistes. Une piste retirée
        // n'envoie plus rien : c'est la fin de l'appel, pas une vérification échouée.
        guard let identity = participant.identity?.stringValue else { return }
        onCryptorRemoved(identity, publication.sid.stringValue)
    }
    func room(_ room: Room, trackPublication: TrackPublication, didUpdateE2EEState state: E2EEState) {
        guard isListening else { return }
        onCryptorState(trackPublication.sid.stringValue, state)
    }
    func room(_ room: Room, didFailToDecryptDataWithEror error: LiveKitError) {
        guard isListening else { return }
        onDataDecryptionFailure()
        onCryptorGlobalFailure()
    }
    func room(
        _ room: Room,
        participant: RemoteParticipant?,
        didReceiveData data: Data,
        forTopic topic: String,
        encryptionType: EncryptionType
    ) {
        guard isListening else { return }
        // Émetteur pas toujours résolu : les connexions de toute la salle sont relues avant la preuve.
        noteConnections(in: room)
        onDataReceived(participant?.identity?.stringValue, data, topic, encryptionType)
    }
    func room(_ room: Room, participant: Participant, didUpdateState state: ParticipantState) {
        if participant is LocalParticipant, state != .unknown, state != .disconnected { lock.withLock { admitted = true } }
    }
    func room(_ room: Room, participant: Participant, didUpdateConnectionQuality quality: ConnectionQuality) {
        guard isListening, participant is RemoteParticipant else { return }
        onMediaChanged()
    }
    func room(_ room: Room, participant: Participant, trackPublication: TrackPublication, didUpdateIsMuted isMuted: Bool) {
        guard isListening else { return }
        if participant is RemoteParticipant { onRemoteMuted(trackPublication.sid.stringValue, isMuted) }
        onMediaChanged()
    }
}

/// Réseau partagé pendant un appel (D.11, v0.4.33) : paquet `radio_data`,
/// volontaire et coupé par défaut, en JSON canonique aux valeurs en chaînes.
/// Un iPhone n'envoie que la technologie et l'opérateur ; il affiche tout ce
/// qu'un autre appareil envoie, champs absents masqués. Affichage seulement :
/// aucune décision de sécurité n'en dépend.
struct CallRadioPacket: Equatable, Sendable {
    static let topic = "radio_data"
    static let version = "1"
    static let maxBytes = 2_048
    static let interval: Duration = .seconds(2)
    /// Une carte sans nouveau paquet depuis 6 s est retirée.
    static let expiry: TimeInterval = 6
    static let qualityLevels: Set<String> = ["EXCELLENT", "GOOD", "FAIR", "POOR", "NO_SIGNAL"]

    let livekitIdentity: String
    var technology: String?
    var operatorName: String?
    var rsrp: String?
    var pci: String?
    var enb: String?
    var gnb: String?
    var lteBands: [String] = []
    var nrBands: [String] = []
    var qualityLevel: String?

    /// Libellé de la spec : `4G LTE`, et non le `4G` affiché ailleurs dans l'app.
    static func technology(_ technology: CellularRadioTechnology) -> String {
        technology == .fourG ? "4G LTE" : technology.rawValue
    }

    func encoded() -> Data? {
        var object: [String: E2EEV2JSON] = ["v": .string(Self.version), "livekitIdentity": .string(livekitIdentity)]
        if let technology { object["technology"] = .string(technology) }
        if let operatorName, !operatorName.isEmpty { object["operator"] = .string(String(operatorName.prefix(64))) }
        let data = E2EEV2CanonicalJSON.encode(.object(object))
        return data.count <= Self.maxBytes ? data : nil
    }

    /// Lecture tolérante d'un paquet reçu : version « 1 », identité bornée ;
    /// les nombres sont acceptés en chaîne ou en entier, les clés inconnues
    /// ignorées. Toute autre forme est écartée.
    static func parse(_ data: Data) -> CallRadioPacket? {
        guard data.count <= maxBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["v"] as? String == version,
              let identity = object["livekitIdentity"] as? String, !identity.isEmpty, identity.count <= 256 else { return nil }
        func text(_ key: String, max: Int) -> String? {
            guard let value = object[key] as? String else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty || trimmed.count > max ? nil : trimmed
        }
        func integer(_ key: String) -> String? {
            if let value = object[key] as? String, value.range(of: #"^-?[0-9]{1,12}$"#, options: .regularExpression) != nil { return value }
            if let value = object[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
               value.doubleValue == value.doubleValue.rounded(), abs(value.doubleValue) < 1e12 { return String(value.int64Value) }
            return nil
        }
        func bands(_ key: String) -> [String] {
            guard let values = object[key] as? [Any], values.count <= 16 else { return [] }
            return values.compactMap { value in
                if let text = value as? String, text.range(of: #"^[0-9]{1,4}$"#, options: .regularExpression) != nil { return text }
                if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.intValue >= 0 { return String(number.intValue) }
                return nil
            }
        }
        let quality = text("qualityLevel", max: 16)
        return CallRadioPacket(
            livekitIdentity: identity,
            technology: text("technology", max: 32),
            operatorName: text("operator", max: 64),
            rsrp: integer("rsrp"), pci: integer("pci"), enb: integer("enb"), gnb: integer("gnb"),
            lteBands: bands("lteBands"), nrBands: bands("nrBands"),
            qualityLevel: quality.flatMap { qualityLevels.contains($0) ? $0 : nil }
        )
    }

    /// D.11 : l'émetteur résolu par le SDK prime, et le paquet doit le nommer ;
    /// sans émetteur résolu, seul un participant à la preuve de jonction
    /// vérifiée peut être nommé.
    static func attribute(_ packet: CallRadioPacket, resolvedSender: String?, isProven: (String) -> Bool) -> String? {
        if let resolvedSender { return packet.livekitIdentity == resolvedSender ? resolvedSender : nil }
        return isProven(packet.livekitIdentity) ? packet.livekitIdentity : nil
    }

    /// Rien à montrer : pas de carte.
    var isEmpty: Bool {
        technology == nil && operatorName == nil && rsrp == nil && pci == nil && enb == nil && gnb == nil
            && lteBands.isEmpty && nrBands.isEmpty && qualityLevel == nil
    }
}

enum E2EEV2CallDataPolicy {
    enum Verdict: Equatable {
        case accept
        /// Émetteur pas encore annoncé par le serveur : rien n'est conclu.
        case ignore
        case endCall
    }

    static func canPublish(requiresE2EE: Bool, cryptorsVerified: Bool) -> Bool {
        !requiresE2EE || cryptorsVerified
    }

    /// Un paquet en clair dans un appel chiffré y met fin. Un paquet chiffré
    /// peut arriver avant que le serveur annonce son émetteur (jusqu'à environ
    /// 3 secondes après sa jonction) : il est ignoré, sans couper l'appel.
    /// D.11 : seule une preuve de jonction chiffrée, dont le SDK n'a pas résolu
    /// l'émetteur, s'attribue à l'identité qu'elle nomme. Un émetteur résolu
    /// prime toujours.
    static func attributesByProof(resolvedSender: String?, topic: String, encryptionType: EncryptionType) -> Bool {
        resolvedSender == nil && topic == E2EEV2CallJoinProof.topic && encryptionType == .gcm
    }

    static func verdict(
        requiresE2EE: Bool,
        senderIdentity: String?,
        encryptionType: EncryptionType
    ) -> Verdict {
        guard requiresE2EE else { return .accept }
        guard encryptionType == .gcm else { return .endCall }
        guard senderIdentity?.isEmpty == false else { return .ignore }
        return .accept
    }
}

enum E2EEV2CallCryptorPolicy {
    /// Seul « OK » prouve un déchiffrement avec la clé de l'appel. Personne ne
    /// fait de ratchet (fenêtre à 0, `ratchetKey` interdit, spec §10.3) :
    /// « key_ratcheted » signale une clé qui a bougé, donc un échec.
    static func isVerified(_ state: E2EEState) -> Bool {
        state == .ok
    }

    static func isTerminalFailure(_ state: E2EEState) -> Bool {
        switch state {
        case .missing_key, .encryption_failed, .decryption_failed, .internal_error, .key_ratcheted:
            return true
        case .new, .ok:
            return false
        @unknown default:
            return true
        }
    }

    /// Le serveur média fabrique lui-même quelques images quand une personne s'en va, et quelques
    /// silences quand elle coupe son micro. Son marqueur neutralisé (§10.3), ce remplissage ne se déchiffre
    /// pas ; le SDK le jette, rien n'en est rendu. L'échec d'une piste distante n'est donc jugé qu'après ce
    /// délai, le temps que le départ ou la coupure soit annoncé (règle commune avec Android).
    /// Ce délai et le suivant ne comptent que le temps où des paquets de la piste arrivent.
    static let fillerGrace: TimeInterval = 5
    /// Micro ou caméra remis : délai pour recevoir une première trame déchiffrée.
    static let unmuteGrace: TimeInterval = 10

    /// Seul cet état, sur une piste distante, peut venir du remplissage ; tout autre échec coupe tout de suite.
    static func mayBeFiller(_ state: E2EEState, isRemote: Bool) -> Bool {
        isRemote && state == .decryption_failed
    }
}

/// Temps à compter dans l'attente d'une piste indéchiffrable (§10.4, v0.4.42) : celui où ses paquets arrivent.
/// Une coupure de réseau ne compte pas ; un compteur illisible ou figé, si : un échec réel n'est jamais oublié.
struct E2EEV2CallPacketClock {
    struct Reading: Equatable {
        let packets: UInt64
        /// Heure du relevé, donnée par WebRTC : elle avance même quand aucun paquet n'arrive.
        let takenAt: Double
    }

    /// Sans relevé nouveau pendant ce temps, le compteur est tenu pour illisible.
    static let staleAfter: TimeInterval = 3

    private var last: Reading?
    /// Temps écoulé depuis le dernier relevé comparé, pas encore attribué.
    private var unattributed: TimeInterval = 0

    /// `elapsed` : temps passé depuis l'appel précédent. Rend celui qui compte.
    mutating func counted(_ elapsed: TimeInterval, reading: Reading?) -> TimeInterval {
        unattributed += elapsed
        guard let reading, reading.takenAt != last?.takenAt else {
            return unattributed >= Self.staleAfter ? take() : 0
        }
        defer { last = reading }
        // Premier relevé : rien à comparer, le suivant dira si des paquets arrivaient.
        guard let last else { return 0 }
        if reading.packets != last.packets { return take() }
        unattributed = 0
        return 0
    }

    private mutating func take() -> TimeInterval {
        defer { unattributed = 0 }
        return unattributed
    }
}

enum E2EEV2CallMediaPolicy {
    /// Dans un appel chiffré, une piste n'existe que chiffrée en GCM, publiée
    /// comme reçue (spec §10.4) : toute autre met fin à l'appel.
    static func accepts(requiresE2EE: Bool, encryptionType: EncryptionType) -> Bool {
        !requiresE2EE || encryptionType == .gcm
    }
}

enum E2EEV2CallLocalTrackPolicy {
    /// Une piste locale d'un appel chiffré, publiée muette, n'est réactivée
    /// qu'une fois publiée en GCM et son chiffreur à « OK » (§10.4) : avant,
    /// rien ne prouve qu'il est attaché.
    static func mayUnmute(encryptionType: EncryptionType, cryptorState: E2EEState?) -> Bool {
        encryptionType == .gcm && cryptorState.map(E2EEV2CallCryptorPolicy.isVerified) == true
    }
}

final class E2EEV2LiveKitVerification: @unchecked Sendable {
    /// Appel prouvé (§10.4) : chaque participant, nous compris, doit avoir
    /// prouvé son appareil par une preuve de jonction.
    let requiresJoinProof: Bool

    private let lock = NSLock()
    private var expectedParticipants = Set<String>()
    private var trackOwners: [String: String] = [:]
    private var removedTracks = Set<String>()
    private var states: [String: E2EEState] = [:]
    private var mutedTracks = Set<String>()
    /// Échecs attribués au remplissage du serveur jusqu'au verdict : rien n'en est rendu, le cadenas reste.
    /// Réservé aux pistes coupées et à celles qui se déchiffraient déjà.
    private var excusedTracks = Set<String>()
    /// Temps qui reste à une piste ouverte et indéchiffrable, en secondes où ses paquets arrivent.
    private var remaining: [String: TimeInterval] = [:]
    private var dataVerifiedParticipants = Set<String>()
    /// Gardées à la reconnexion : l'appareil d'une identité ne change pas.
    private var provenParticipants = Set<String>()
    private var globalFailure = false

    init(requiresJoinProof: Bool = false) {
        self.requiresJoinProof = requiresJoinProof
    }

    func expectParticipant(_ participantID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard validIdentifier(participantID) else {
            globalFailure = true
            return
        }
        expectedParticipants.insert(participantID)
    }

    func removeParticipant(_ participantID: String) {
        lock.lock()
        defer { lock.unlock() }
        expectedParticipants.remove(participantID)
        dataVerifiedParticipants.remove(participantID)
        provenParticipants.remove(participantID)
        let ownedTracks = trackOwners.compactMap { trackID, owner in
            owner == participantID ? trackID : nil
        }
        ownedTracks.forEach {
            trackOwners.removeValue(forKey: $0)
            forget($0)
        }
        removedTracks.formUnion(ownedTracks)
    }

    /// Nouvelle connexion d'une personne : ses pistes attendent une nouvelle preuve.
    func unprove(_ participantID: String) {
        lock.lock()
        defer { lock.unlock() }
        provenParticipants.remove(participantID)
    }

    func expect(participantID: String, trackID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard validIdentifier(participantID), validIdentifier(trackID) else {
            globalFailure = true
            return
        }
        expectedParticipants.insert(participantID)
        if let existingOwner = trackOwners[trackID], existingOwner != participantID {
            globalFailure = true
            return
        }
        trackOwners[trackID] = participantID
        removedTracks.remove(trackID)
        if states[trackID] == nil { states[trackID] = .new }
    }

    enum TrackUpdate: Equatable {
        case tracked(owner: String)
        /// Suivie, puis retirée : son état tardif ne compte plus.
        case removed
        /// Jamais annoncée : un échec.
        case unknown
    }

    /// Note l'état d'une piste et dit à qui elle est, d'un seul tenant : un départ peut arriver au même instant.
    @discardableResult
    func update(_ trackID: String, state: E2EEState) -> TrackUpdate {
        lock.lock()
        defer { lock.unlock() }
        if removedTracks.contains(trackID) { return .removed }
        guard validIdentifier(trackID), let owner = trackOwners[trackID] else {
            globalFailure = true
            return .unknown
        }
        let previous = states.updateValue(state, forKey: trackID)
        guard state == .decryption_failed else {
            excusedTracks.remove(trackID)
            remaining.removeValue(forKey: trackID)
            return .tracked(owner: owner)
        }
        let muted = mutedTracks.contains(trackID)
        if muted || previous == .ok { excusedTracks.insert(trackID) }
        if !muted, remaining[trackID] == nil { remaining[trackID] = E2EEV2CallCryptorPolicy.fillerGrace }
        return .tracked(owner: owner)
    }

    /// Micro ou caméra d'un autre participant, coupé ou remis. Rend vrai si la piste est remise en échec :
    /// elle est alors à juger après `unmuteGrace`.
    func setMuted(_ trackID: String, _ muted: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard trackOwners[trackID] != nil else { return false }
        let failed = states[trackID] == .decryption_failed
        if muted {
            mutedTracks.insert(trackID)
            remaining.removeValue(forKey: trackID)
            if failed { excusedTracks.insert(trackID) }
            return false
        }
        guard mutedTracks.remove(trackID) != nil, failed else { return false }
        remaining[trackID] = E2EEV2CallCryptorPolicy.unmuteGrace
        return true
    }

    /// Fin d'une reconnexion : rien n'arrivait pendant la coupure, les pistes en échec ont un nouveau délai.
    func postponeVerdicts() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let tracks = Array(remaining.keys)
        for track in tracks { remaining[track] = E2EEV2CallCryptorPolicy.unmuteGrace }
        return tracks
    }

    enum Wait: Equatable {
        /// Rien à juger : déchiffrée, coupée ou partie.
        case settled
        case waiting
        /// Toujours là, ouverte et indéchiffrable au bout de son délai.
        case failed
    }

    /// Retire `seconds` du temps qui reste à une piste en attente et dit où elle en est.
    func count(_ seconds: TimeInterval, on trackID: String) -> Wait {
        lock.lock()
        defer { lock.unlock() }
        guard states[trackID] == .decryption_failed, let left = remaining[trackID] else { return .settled }
        remaining[trackID] = left - seconds
        return left - seconds > 0 ? .waiting : .failed
    }

    /// Sous le verrou : plus rien d'une piste retirée.
    private func forget(_ trackID: String) {
        states.removeValue(forKey: trackID)
        mutedTracks.remove(trackID)
        excusedTracks.remove(trackID)
        remaining.removeValue(forKey: trackID)
    }

    func remove(participantID: String, trackID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard !removedTracks.contains(trackID) else { return }
        guard trackOwners[trackID] == participantID else {
            globalFailure = true
            return
        }
        trackOwners.removeValue(forKey: trackID)
        forget(trackID)
        removedTracks.insert(trackID)
    }

    func markDataVerified(_ participantID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard validIdentifier(participantID) else {
            globalFailure = true
            return
        }
        expectedParticipants.insert(participantID)
        dataVerifiedParticipants.insert(participantID)
    }

    /// Preuve de jonction valide de ce participant, ou envoi de la nôtre.
    func markJoinProven(_ participantID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard validIdentifier(participantID) else {
            globalFailure = true
            return
        }
        expectedParticipants.insert(participantID)
        provenParticipants.insert(participantID)
    }

    func failGlobally() {
        lock.lock()
        defer { lock.unlock() }
        globalFailure = true
    }

    /// Dernier état connu du chiffreur d'une piste, la nôtre comprise.
    func state(of trackID: String) -> E2EEState? {
        lock.lock()
        defer { lock.unlock() }
        return globalFailure ? nil : states[trackID]
    }

    /// Piste déchiffrée avec la clé de l'appel, d'un participant prouvé quand
    /// l'appel l'exige : la seule qu'on montre.
    func isTrackVerified(_ trackID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !globalFailure, let state = states[trackID] else { return false }
        if requiresJoinProof {
            guard let owner = trackOwners[trackID], provenParticipants.contains(owner) else { return false }
        }
        return E2EEV2CallCryptorPolicy.isVerified(state)
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        expectedParticipants.removeAll()
        trackOwners.removeAll()
        removedTracks.removeAll()
        states.removeAll()
        mutedTracks.removeAll()
        excusedTracks.removeAll()
        remaining.removeAll()
        dataVerifiedParticipants.removeAll()
        provenParticipants.removeAll()
        globalFailure = false
    }

    var isVerified: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !globalFailure, expectedParticipants.count >= 2 else { return false }
        return expectedParticipants.allSatisfy { participantID in
            if requiresJoinProof, !provenParticipants.contains(participantID) { return false }
            let participantTracks = trackOwners.compactMap { trackID, owner in
                owner == participantID ? trackID : nil
            }
            if participantTracks.isEmpty {
                return requiresJoinProof || dataVerifiedParticipants.contains(participantID)
            }
            return participantTracks.allSatisfy { trackID in
                guard let state = states[trackID] else { return false }
                return E2EEV2CallCryptorPolicy.isVerified(state) || excusedTracks.contains(trackID)
            }
        }
    }

    private func validIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 160
    }
}

struct E2EEV2LiveKitSession {
    let encryptionOptions: EncryptionOptions
    let keyProvider: BaseKeyProvider
    /// Preuves de jonction (§10.4) ; nil pour le contrat d'appel v1 et le banc QA.
    let joinVerifier: E2EEV2CallJoinVerifier?
    fileprivate let verification: E2EEV2LiveKitVerification
    /// Clé de trame, en mémoire et jusqu'à la fin de l'appel : verrouillé, l'iPhone ne peut souvent pas relire
    /// celle de l'époque pour une reprise (§10.6).
    private let passphrase: String?

    init(
        encryptionOptions: EncryptionOptions,
        keyProvider: BaseKeyProvider,
        joinVerifier: E2EEV2CallJoinVerifier? = nil,
        passphrase: String? = nil
    ) {
        self.encryptionOptions = encryptionOptions
        self.keyProvider = keyProvider
        self.joinVerifier = joinVerifier
        self.passphrase = passphrase
        verification = E2EEV2LiveKitVerification(requiresJoinProof: joinVerifier != nil)
    }

    /// Réglages figés par la spec (§10.3), posés un par un sur les trois SDK :
    /// leurs défauts diffèrent. Pas de fenêtre de ratchet (une clé par appel),
    /// et aucune trame lue ni envoyée avant que la clé soit posée.
    static let keyProviderOptions = KeyProviderOptions(
        sharedKey: true,
        ratchetSalt: Data("LKFrameEncryptionKey".utf8),
        ratchetWindowSize: 0,
        uncryptedMagicBytes: Data("LK-ROCKS".utf8),
        failureTolerance: failureTolerance,
        keyRingSize: 16,
        discardFrameWhenCryptorNotReady: true,
        keyDerivationAlgorithm: .pbkdf2
    )

    /// Échecs de déchiffrement consécutifs tolérés avant l'état d'échec ; même
    /// valeur sur les trois plateformes (COM-1).
    static let failureTolerance: Int32 = 10

    static func make(
        epochKey: Data,
        context: E2EEV2CallFrameKeyContext,
        join: E2EEV2CallJoinConfiguration? = nil
    ) throws -> E2EEV2LiveKitSession {
        var frameKey = try E2EEV2CallFrameKey.derive(epochKey: epochKey, context: context)
        defer { frameKey.resetBytes(in: 0..<frameKey.count) }
        let passphrase = try E2EEV2CallFrameKey.liveKitSharedPassphrase(frameKey: frameKey)
        return session(passphrase: passphrase, join: join)
    }

    /// Clé de trame v2 (§10.2) : dérivée de la clé de l'époque que le
    /// descripteur signé désigne, et de son `callNonce`.
    static func make(
        epochKey: Data,
        descriptor: E2EEV2CallDescriptor,
        join: E2EEV2CallJoinConfiguration?
    ) throws -> E2EEV2LiveKitSession {
        guard try E2EEV2EpochCrypto.keyCommitment(epochKey) == descriptor.keyCommitmentB64 else {
            throw E2EEV2CallFormatError.invalidField
        }
        var frameKey = try E2EEV2CallFrameKeyV2.derive(
            epochKey: epochKey,
            conversationId: descriptor.conversationId,
            epochNumber: descriptor.epochNumber,
            callId: descriptor.callId,
            callNonceB64: descriptor.callNonceB64
        )
        defer { frameKey.resetBytes(in: 0..<frameKey.count) }
        return session(passphrase: E2EEV2CallFrameKeyV2.livekitPassphrase(frameKey), join: join)
    }

    private static func session(passphrase: String, join: E2EEV2CallJoinConfiguration?) -> E2EEV2LiveKitSession {
        session(passphrase: passphrase, joinVerifier: join.map(E2EEV2CallJoinVerifier.init(configuration:)))
    }

    private static func session(passphrase: String, joinVerifier: E2EEV2CallJoinVerifier?) -> E2EEV2LiveKitSession {
        let keyProvider = BaseKeyProvider(options: keyProviderOptions)
        keyProvider.setKey(key: passphrase, index: 0)
        return E2EEV2LiveKitSession(
            encryptionOptions: EncryptionOptions(keyProvider: keyProvider, encryptionType: .gcm),
            keyProvider: keyProvider,
            joinVerifier: joinVerifier,
            passphrase: passphrase
        )
    }

    /// Session d'une salle neuve pour le même appel : même clé de trame, chiffreurs et marqueur SIF neufs, plus
    /// personne de prouvé. Seules les dernières heures de jonction restent.
    func rejoining() -> E2EEV2LiveKitSession? {
        guard let passphrase, let joinVerifier else { return nil }
        joinVerifier.startRejoin()
        return Self.session(passphrase: passphrase, joinVerifier: joinVerifier)
    }

    /// L'ancienne salle ne lit ni n'écrit plus rien, même si le SDK continue un instant.
    func discardKey() {
        keyProvider.setKey(key: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }, index: 0)
#if DEBUG
        LiveKitClient.qaDataTrace?("clé remplacée")
#endif
    }

    /// Le SDK pose le marqueur SIF envoyé par le serveur à la jonction : une
    /// trame qui le porte passerait sans déchiffrement. Il est remplacé aussitôt
    /// par 32 octets aléatoires, inconnus du serveur : un marqueur vide n'est pas
    /// pris en compte par tous les SDK (le SDK JS l'ignore).
    func neutralizeServerInjectedFrames() {
        keyProvider.setSifTrailer(trailer: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }
}
#endif

#if os(iOS) && canImport(LiveKit)
@MainActor
private final class LiveKitPictureInPictureController: NSObject {
    var onStateChanged: ((Bool, Bool) -> Void)?
    private(set) var isPossible = false

    private weak var sourceView: UIView?
    private var controller: AVPictureInPictureController?
    private var possibilityObservation: AnyCancellable?
    private let contentController = AVPictureInPictureVideoCallViewController()
    private let videoView = VideoView()

    override init() {
        super.init()
        contentController.preferredContentSize = CGSize(width: 360, height: 640)
        contentController.view.backgroundColor = .black
        videoView.layoutMode = .fit
        videoView.translatesAutoresizingMaskIntoConstraints = false
        contentController.view.addSubview(videoView)
        NSLayoutConstraint.activate([
            videoView.leadingAnchor.constraint(equalTo: contentController.view.leadingAnchor),
            videoView.trailingAnchor.constraint(equalTo: contentController.view.trailingAnchor),
            videoView.topAnchor.constraint(equalTo: contentController.view.topAnchor),
            videoView.bottomAnchor.constraint(equalTo: contentController.view.bottomAnchor),
        ])
    }

    func configure(sourceView: UIView, track: (any VideoTrack)?) {
        update(track: track)
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            isPossible = false
            onStateChanged?(false, false)
            return
        }
        guard self.sourceView !== sourceView || controller == nil else {
            updatePossibility()
            return
        }
        controller?.stopPictureInPicture()
        possibilityObservation = nil
        self.sourceView = sourceView
        let source = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView: sourceView,
            contentViewController: contentController
        )
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        self.controller = controller
        possibilityObservation = controller.publisher(for: \.isPictureInPicturePossible)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updatePossibility() }
        updatePossibility()
    }

    func update(track: (any VideoTrack)?) {
        videoView.track = track
        updatePossibility()
    }

    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        }
    }

    func stop() {
        controller?.stopPictureInPicture()
        controller?.delegate = nil
        controller = nil
        possibilityObservation = nil
        sourceView = nil
        videoView.track = nil
        isPossible = false
        onStateChanged?(false, false)
    }

    private func updatePossibility() {
        isPossible = controller?.isPictureInPicturePossible == true && videoView.track != nil
        onStateChanged?(controller?.isPictureInPictureActive == true, isPossible)
    }
}

extension LiveKitPictureInPictureController: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in self.onStateChanged?(true, self.isPossible) }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in self.onStateChanged?(false, self.isPossible) }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor in self.onStateChanged?(false, self.isPossible) }
    }
}
#endif

private struct LiveKitUnavailableError: LocalizedError {
    var errorDescription: String? {
        "LiveKit SDK indisponible dans ce build. Regenere le projet avec XcodeGen pour activer les appels."
    }
}
