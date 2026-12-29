import SwiftUI
import PhotosUI
import UIKit
import UniformTypeIdentifiers
import CoreLocation
import MapKit
import CryptoKit
import CoreTransferable

struct ConversationDetailView: View {
    /// La conversation de la liste, avec le nom et les membres changés dans ce fil depuis.
    var conversation: MessageConversation { groupChange?.applied(to: listedConversation) ?? listedConversation }
    private let listedConversation: MessageConversation
    @State private var groupChange: ConversationGroupChange?
    /// Noms vus dans ce fil : un membre retiré garde le sien dans la ligne qui le dit.
    @State private var memberNames: [String: MessageUser] = [:]
    let service: MessagesServicing
    let e2ee: E2EEServicing?
    /// Message sur lequel la conversation s'ouvre (résultat de la recherche de la liste).
    var focusMessageId: String? = nil

    init(conversation: MessageConversation, service: MessagesServicing, e2ee: E2EEServicing?, focusMessageId: String? = nil) {
        listedConversation = conversation
        self.service = service
        self.e2ee = e2ee
        self.focusMessageId = focusMessageId
        // Le dernier réglage connu de cet appareil : le voile d'une conversation
        // protégée est en place dès la première image.
        _secretPolicy = State(initialValue: AppEnvironment.usesDemoData
            ? ConversationSecretPolicy()
            : ConversationSecretPolicyCache.policy(conversationId: conversation.id))
        // Demande de message (DM-REQ-1) : celle de la conversation, ou celle que vient d'annoncer la création.
        _requestState = State(initialValue: conversation.request
            ?? MessageRequestEvents.recentRequest(conversationId: conversation.id))
        _blockState = State(initialValue: conversation.block)
    }

    /// Blocage de ce tête-à-tête : la barre qui le dit remplace le compositeur, les appels et le
    /// partage en direct s'arrêtent (choix d'Alexandre du 21/12, comme Android).
    @State private var blockState: ConversationBlock
    @State private var confirmsUnblock = false
    @State private var isUnblocking = false

    /// Demande de message de cette conversation (DM-REQ-1) : `nil` pour une conversation ordinaire
    /// et pour un serveur qui ne connaît pas les demandes.
    @State private var requestState: MessageRequest?
    @State private var isDecidingRequest = false

    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var session: AuthSessionViewModel
    /// Masque le dock flottant global le temps de la conversation
    /// (router.isDockHidden, cf. spec Messages).
    @EnvironmentObject private var router: AppRouter
    /// Injecté à la racine (RootView) — observé ici pour griser l'appel hors-ligne
    /// (CALL-OFFLINE-21). On ne lit PAS services.networkPath (simple `let`, ne
    /// déclenche pas de re-render) : l'EnvironmentObject suit bien le @Published.
    @EnvironmentObject private var networkPath: NetworkPathMonitor
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var messages: [MessageItem] = []
    /// Vrai dès que le premier chargement a répondu (succès ou échec) : tant qu'il
    /// ne l'est pas, une liste vide veut dire « pas encore là », pas « vide ».
    @State private var hasLoadedOnce = false
    @State private var scheduledReencryptionChecked = false
    @State private var focusHandled = false
    @State private var olderCursor: String?
    /// Fil v2 : nombre de messages présentés (les plus récents) et existence de plus anciens.
    @State private var v2Limit = E2EEV2ThreadWindow.pageSize
    @State private var v2HasOlder = false
    /// Fil v2 : le magasin local a écarté des messages plus anciens (plafond), qu'on ne peut plus remonter.
    @State private var v2HistoryTrimmed = false
    /// Le chargement des messages plus anciens a échoué : « Réessayer » remplace la sentinelle.
    @State private var olderLoadFailed = false
    /// Tous les appareils des membres lisent les réactions chiffrées (D.16).
    @State private var v2ReactionsAvailable = false
    @State private var isLoadingOlder = false
    @State private var readReceipts: [ReadReceipt] = []
    /// Accusés « distribué » des autres membres, et vrai dès que `/receipts` a répondu :
    /// avant, seul le « Lu » de la page v1 s'affiche, comme auparavant.
    @State private var deliveryReceipts: [DeliveryReceipt] = []
    @State private var receiptsKnown = false
    /// Dernier « Lu » montré sous mon dernier message : un message lu ne redevient jamais
    /// non lu, même quand un rechargement remet un instant les accusés à vide (vidéo du 17/11).
    @State private var shownRead: (messageId: String, status: OwnMessageReceiptStatus)?
    @State private var receiptsTask: Task<Void, Never>?
    // PERF-MSG-01 : le texte saisi vit dans `MessageComposerBar` (sous-vue) pour que la
    // frappe n'invalide plus le corps de cette vue (et donc la liste des messages) à
    // chaque caractère. Le parent y POUSSE du texte (pré-remplissage édition, vidage
    // après envoi) via ce couple seed/token, et REÇOIT le texte courant via closures.
    @State private var composerSeed = ""
    @State private var composerSeedToken = 0
    /// « Répondre » et « Modifier » ouvrent le clavier, comme toucher le champ.
    @State private var composerFocusToken = 0
    /// Texte du composeur porté par la feuille elle-même : lu seulement dans la
    /// closure d'une `.sheet(isPresented:)`, il arrivait vide à l'ouverture.
    @State private var scheduleSeed: ScheduleSeed?
    /// Brouillon de la conversation, chiffré sur l'appareil (plan 3, vague 1).
    @Environment(\.sqConversationContinuity) private var continuity
    @State private var draftAutosaver: MessageDraftAutosaver?
    @State private var replyTarget: MessageItem?
    @State private var editTarget: MessageItem?
    @State private var errorMessage: String?
    @EnvironmentObject private var inAppNotifications: SQInAppNotificationCenter
    @State private var isSending = false
    @State private var showUnlockSheet = false
    /// Appel demandé dans une conversation chiffrée alors que la v2 n'est pas
    /// prête : on attend la confirmation « Appeler quand même » (mode audio/vidéo).
    @State private var pendingTransportOnlyCall: String?
    @State private var syncTask: Task<Void, Never>?
    /// Vrai entre l'apparition et la disparition de l'écran : ni la synchro ni la
    /// présence ne démarrent pour une conversation qui n'est plus affichée (SOC-03).
    @State private var isOnScreen = false
    @State private var isE2EEUnlocked = false
    /// Conversation v2 (§12), lue une fois à l'ouverture : messages programmés
    /// désactivés (§13).
    @State private var conversationIsV2 = false
    /// Membres sans chiffrement v2 activé : la conversation reste v1 à cause d'eux.
    @State private var membersNotActivated: [String] = []
    @State private var confirmsLocationShare = false
    /// Vrai une fois la nature v1/v2 de la conversation établie : le bandeau
    /// du mot de passe v1 ne doit jamais apparaître, même un instant, en v2.
    @State private var v2Resolved = false
    /// Avis du fil v2 (§2.4, §4.2, §4.3, §3.2), posés en tête.
    @State private var v2Notices: [E2EEV2ThreadPresentation.Notice] = []
    /// Moment des changements d'appareils cités par les avis, par membre (placement dans le fil).
    @State private var v2DeviceChangeTimesMs: [String: Int64] = [:]
    /// Lignes grises tirées de la chaîne d'appartenance gardée, relues à chaque relève du fil.
    @State private var v2MembershipEvents: [E2EEV2MembershipEvent] = []
    @State private var v2Imports: [String: E2EEV2ThreadPresentation.ImportLabel] = [:]
    /// Pièces chiffrées du fil (E2EE-AUTO §7.7), par `blobId`.
    @State private var v2Media: [String: E2EEAutoMediaRef] = [:]
    @State private var v2Cards: [String: E2EEAutoContentR17.PostCard] = [:]
    /// Enveloppe des messages qui citent des blobs : purgés après leur suppression (§7.4).
    @State private var v2BlobEnvelopes: [String: String] = [:]
    /// Bulles locales des pièces chiffrées en cours d'envoi → clé de leur envoi dans la file durable.
    @State private var pendingE2EEMedia: [String: String] = [:]
    /// Anciens messages v1 ou en clair d'une conversation passée en auto (E2EE-AUTO §8).
    @State private var v2Legacy: [MessageItem] = []
    /// Lu une fois par écran, pas à chaque retour de la recherche ou des réglages.
    @State private var legacyHistoryLoaded = false
    @State private var v2LegacyCaptions: [String: String] = [:]
    /// Lecture v1 de cet appareil, par identifiant v1 : affichée, puis importée.
    @State private var v2LegacyReadings: [String: String] = [:]
    @State private var v2ImportedV1Ids: Set<String> = []
    /// Messages v1 dont l'import est réglé ici (accepté, existant ou refusé).
    @State private var v2ImportSettled: Set<String> = []
    @State private var v2ImportRunning = false
    /// Mot de passe v1 demandé une seule fois, pour importer l'ancien historique (§8).
    @State private var showImportUnlock = false
    @State private var v2LoadInFlight = false
    @State private var v2LoadAgain = false
    /// Code de sécurité du chiffrement automatique (E2EE-AUTO §7).
    @State private var safetyCodePeer: SafetyNumberPeer?
    @State private var showEncryptionInfo = false
    /// Suivi du bas de la conversation : un message qui arrive pendant la
    /// lecture de l'historique n'y ramène plus de force (SOC-20).
    @State private var isNearBottom = true
    @State private var threadMotion = ThreadMotion()
    @State private var hasUnseenMessages = false
    /// Ouverture : la liste attend d'être placée avant d'apparaître.
    @State private var isPlacingOpening = false
    /// Le doigt a pris la liste depuis l'ouverture : les recalages prévus s'arrêtent.
    @State private var userScrolledSinceOpening = false
    /// Ouverture affichée depuis le magasin local, avant la relève : le repère
    /// « non lus » est calculé sur ces messages-là. S'il n'y en a pas parmi eux, il
    /// vient avec la relève et s'y place alors une fois.
    @State private var openedFromStore = false
    /// Actions destructives confirmées avant exécution (SOC-22).
    @State private var pendingDeletion: PendingMessageDeletion?
    @State private var reportTarget: MessageItem?
    @State private var confirmBlockOther = false
    @State private var pendingBlockSenderId: String?
    @State private var decryptedMessages: [String: String] = [:]
    /// MSG-API-01 — statut d'envoi optimiste, indexé par id LOCAL de bulle.
    /// Absent = message confirmé (rendu normal). `.sending` pendant l'appel
    /// réseau, `.failed` si l'envoi échoue (la bulle est conservée + action
    /// « Réessayer » au tap).
    @State private var sendStatus: [String: MessageSendStatus] = [:]
    /// Données pour rejouer un envoi échoué sans doublon : la même
    /// Idempotency-Key est réutilisée d'une tentative à l'autre.
    @State private var pendingSends: [String: PendingSend] = [:]
    /// Textes chiffrés v2 en panne passagère (QA-066) : bulle « En attente », la reprise les renvoie seule.
    @State private var queuedSends: Set<String> = []
    /// Photos et notes vocales en cours d'envoi, ou restées dans la file durable :
    /// leur bulle locale porte Renvoyer / Supprimer comme un texte non envoyé.
    @State private var pendingAttachmentSends: [String: PendingAttachmentSend] = [:]
    /// E2EE-UX-04 — vrai quand une rotation de clé (staleKey/409) a été détectée :
    /// affiche un bandeau « appuie pour resynchroniser » au lieu de bulles muettes.
    @State private var needsKeyResync = false
    @State private var isResyncingKey = false
    @State private var showReportUser = false
    @State private var showGroupSettings = false
    /// Posé par les réglages après un départ du groupe : la conversation se ferme.
    @State private var leftGroup = false
    @State private var typingUntil: Date?
    /// Qui écrit : son avatar, jamais le nôtre.
    @State private var typingUserId: String?
    @State private var lastTypingSignal: Date = .distantPast
    /// Borne du dernier sync delta — max des dates créé/édité/supprimé vues.
    @State private var lastSync: Date = .distantPast
    /// Présence « actif sur la conversation » : ids des participants regardant la conv.
    @State private var conversationViewers: [String] = []
    /// Vrai dès qu'un événement de présence a été lu : avant, l'état « en ligne »
    /// vient de la liste des conversations ; ensuite, des spectateurs en direct.
    @State private var viewersKnown = false
    @State private var activePingTask: Task<Void, Never>?
    /// Dates de lecture posées par nous, hors du cycle de rendu (type référence).
    @State private var readGate = OwnReadGate()

    // Messagerie avancée
    @State private var pinnedMessages: [PinnedMessage] = []
    /// Épinglé affiché dans la barre ; chaque toucher y mène puis passe au suivant.
    @State private var pinnedIndex = 0
    /// Sondages agrégés par id de message porteur, fusionnant la lecture du
    /// metadata et les réponses de /vote /close.
    @State private var pollsByMessageId: [String: MessagePoll] = [:]
    /// Messages de cette conversation que j'ai enregistrés (v1) : le menu propose alors de les retirer.
    @State private var savedMessageIds: Set<String> = []
    @State private var transcriptions: [String: String] = [:]
    @State private var transcriptionRequested: Set<String> = []
    @State private var scrollTargetId: String?
    /// Message momentanément surligné après un saut vers une citation (~850 ms).
    @State private var highlightedMessageId: String?
    /// MSG-FLUIDITY-01 — id du message qui était en tête AVANT un prepend ; sert
    /// à réancrer le scroll dessus (sans animation) pour figer la position de
    /// lecture quand on charge des messages plus anciens.
    @State private var prependAnchorId: String?
    @State private var threadTarget: MessageItem?
    /// Incrémenté à chaque événement du serveur : un fil ouvert se relit (B04).
    @State private var threadRefreshToken = 0
    /// Repère « N nouveaux messages », calculé une fois à l'ouverture (M05).
    @State private var unreadDivider: UnreadDivider?
    @State private var unreadDividerComputed = false
    /// Enveloppe du dernier message reçu en v2 : de quoi accuser « distribué » depuis le fil (U05).
    @State private var v2LastIncomingEnvelopeId: String?
    @State private var v2LastIncomingSequence: Int64?
    @State private var showSearch = false
    /// IOS-021 : profil de l'autre personne, depuis l'en-tête ou le menu ⋯ (conversation à deux).
    @State private var showPeerProfile = false
    @State private var showScheduled = false
    /// Conversation v2 : un envoi programmé avec une version d'avant attend encore.
    @State private var hasScheduledMessages = false
    @State private var showReminders = false
    @State private var showSaved = false
    /// Médias et fichiers de la conversation (plan 3, vague 2).
    @State private var showMedia = false
    /// Messages éphémères (parité Android) : quand actif, tout ce qui part
    /// (texte, photo, note vocale, position) porte un TTL de 24 h (le backend
    /// pose `expiresAt`).
    @State private var ephemeralEnabled = false
    /// 24 h par défaut ; la durée choisie dans les réglages « protégée » quand il y en a une.
    private var ephemeralSeconds: Int {
        let chosen = secretPolicy?.outgoingTTLSeconds ?? 0
        return chosen > 0 ? chosen : ConversationSecretPolicy.defaultEphemeralSeconds
    }
    private var ephemeralTTL: Int { ephemeralEnabled ? ephemeralSeconds : 0 }

    /// Citation et durée d'un envoi, prises au moment du geste. Une vidéo se prépare plusieurs secondes :
    /// lues à la fin, elles suivaient un réglage changé entre-temps, et un message éphémère restait.
    private struct SendIntent {
        var replyToId: String?
        let ttlSeconds: Int
    }

    private var sendIntent: SendIntent { SendIntent(replyToId: replyTarget?.id, ttlSeconds: ephemeralTTL) }

    /// La citation partie quitte le champ, pas celle choisie depuis.
    private func clearReply(sentWith intent: SendIntent) {
        if replyTarget?.id == intent.replyToId { replyTarget = nil }
    }

    @State private var isSharingLocation = false
    @State private var showLiveShare = false
    @State private var showNewPoll = false
    @State private var reminderTarget: MessageItem?
    /// Mon message dont on montre qui l'a lu ou reçu.
    @State private var messageInfoTarget: MessageItem?
    /// Texte ouvert dans une feuille où il se sélectionne librement.
    @State private var selectableText: SelectableText?
    /// Message auquel on réagit avec un emoji hors de la palette rapide.
    @State private var emojiPickerTarget: MessageItem?
    /// Bulle présentée par l'appui long (façon iMessage), et cadres des bulles visibles.
    @State private var focusedMessage: FocusedMessage?
    @State private var bubbleFrames = BubbleFrameRegistry()
    /// Réactions posées à l'instant (message|emoji) : leur pastille joue son geste en apparaissant.
    @State private var reactionBursts: [String: Date] = [:]
    /// Texte à transférer vers une autre conversation.
    @State private var forwardTarget: ForwardPayload?
    /// Photos, vidéos et fichiers en attente dans le compositeur (partage reçu,
    /// glisser-déposer, coller) : ils partent par les envois habituels, le texte
    /// tapé en légende de la première.
    @State private var stagedAttachments: [StagedAttachment] = []

    // Photos en grand + publications partagées interactives (parité Android).
    /// Photo de la conversation ouverte en plein écran (tap sur l'image).
    @State private var imageViewer: ImageViewerSession?
    /// Cache mémoire des publications partagées (1 fetch par postId) + actions
    /// like/repost optimistes, partagé par toutes les bulles de la conversation.
    @StateObject private var sharedPosts = SharedPostStore()
    /// Sheet commentaires d'une publication partagée.
    @State private var sharedPostComments: SharedPostCommentsTarget?
    /// Sheet « publication complète » (PostDetailView) d'une publication partagée.
    @State private var sharedPostDetail: SharedPostDetailTarget?
    /// Clé de cache du dernier post ouvert en sheet — rafraîchi au retour pour
    /// garder les compteurs de l'embed à jour.
    @State private var lastSharedPostKey: String?

    /// PERF-MSG-03 / PERF-MSG-04 — Cache de rendu mémoïsé (type référence, cf.
    /// `MessageRenderCache`) partagé par toutes les bulles et conservé entre les
    /// réévaluations du `body` : parsing des cartes de partage / positions +
    /// index O(1) d'un message dans la liste. Muter son contenu pendant le rendu
    /// ne réassigne pas le `@State` (référence inchangée) → ni warning « state
    /// during view update » ni re-render.
    @State private var renderCache = MessageRenderCache()

    // Appels dans le fil : insérés par date parmi les messages (lecture seule).
    @State private var callEvents: [CallThreadEvent] = []
    @State private var callsNextBefore: String?
    @State private var callsExhausted = false
    @State private var callsFetchedOnce = false
    /// Route absente ou refusée : aucun appel n'est affiché, sans erreur.
    @State private var callsUnavailable = false
    @State private var callsLoading = false
    @State private var lastCallRefresh: Date = .distantPast

    // Conversation protégée : Face ID, voile, alerte de capture, suppression automatique.
    @State private var secretPolicy: ConversationSecretPolicy?
    @State private var protectionUnlocked = false
    /// Invite refusée ou annulée : elle ne revient pas seule, le bouton « Déverrouiller » la redemande.
    @State private var unlockDeclined = false
    @State private var isAuthenticating = false
    @State private var isScreenCaptured = false
    @State private var policyFetchGaveUp = false
    @State private var ephemeralDefaultApplied = false
    @State private var showProtection = false
    /// Ce compte n'est plus membre en tête de la chaîne signée (404
    /// E2EE_CONVERSATION_NOT_FOUND en lecture) : aucun nouvel essai ne peut lire
    /// ce fil, l'écran le dit au lieu de proposer « Réessayer »
    /// (cmw9quitter0leave0a2deux1, choix d'Alexandre du 09/11).
    @State private var noLongerMember = false
    /// Cause servie d'un 403 « plus membre » ou 404 de conversation (CONV-MEMBERSHIP r1) ;
    /// nil sur le chemin chiffré, dont la carte garde ses textes.
    @State private var membershipLoss: ConversationMembershipLoss?
    @State private var isRemovingFromList = false
    @State private var confirmsLocalErase = false
    @State private var isStartingNewConversation = false
    /// Posé quand la conversation s'affiche à côté de la liste (iPad) : pas de retour.
    @Environment(\.sqMessagesCloseDetail) private var closeSplitDetail
    private var inSplitDetail: Bool { closeSplitDetail != nil }

    /// Phrase sous le titre : celle de la cause servie, sinon celle du chemin chiffré.
    private var noLongerMemberMessage: String? {
        guard let membershipLoss else {
            return String(localized: "Les messages envoyés depuis ton départ ne te sont plus destinés. Les anciens restent sur les appareils qui les ont reçus.")
        }
        return membershipLoss.message
    }

    /// Carte affichée quand ce compte ne fait plus partie de la conversation :
    /// ni « Réessayer » ni champ de saisie, seulement le retrait de la liste.
    private var noLongerMemberCard: some View {
        GlassCard {
            VStack(spacing: SQSpace.sm) {
                SQIconPastille(
                    systemImage: "person.crop.circle.badge.xmark",
                    size: 46,
                    tint: SQColor.labelSecondary,
                    fill: SQColor.chip,
                    font: SQFont.body(22, .medium, relativeTo: .title3)
                )
                .padding(.bottom, SQSpace.xs)
                Text(membershipLoss?.title ?? String(localized: "Tu ne fais plus partie de cette conversation"))
                    .font(SQType.stateTitle)
                    .foregroundStyle(SQColor.label)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                if let message = noLongerMemberMessage {
                    Text(message)
                        .font(SQType.callout)
                        .foregroundStyle(SQColor.labelSecondary)
                        .multilineTextAlignment(.center)
                }
                if otherParticipantId != nil {
                    GradientButton(
                        String(localized: "Nouvelle conversation"), systemImage: "square.and.pencil",
                        isBusy: isStartingNewConversation, style: .primary
                    ) {
                        Task { await startNewConversation() }
                    }
                    .accessibilityIdentifier("conversation.notMember.new")
                    .padding(.top, SQSpace.sm)
                }
                GradientButton(
                    String(localized: "Retirer de ma liste"), systemImage: "archivebox",
                    isBusy: isRemovingFromList, style: .secondary
                ) {
                    Task { await removeFromList() }
                }
                .accessibilityIdentifier("conversation.notMember.remove")
                .padding(.top, SQSpace.sm)
                GradientButton(
                    String(localized: "Effacer de cet iPhone"), systemImage: "trash",
                    isBusy: isRemovingFromList, style: .destructive
                ) {
                    confirmsLocalErase = true
                }
                .accessibilityIdentifier("conversation.notMember.erase")
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("conversation.notMember")
        // `.alert` et non une feuille d'actions : « Annuler » doit rester visible.
        .alert("Effacer cette conversation de cet iPhone ?", isPresented: $confirmsLocalErase) {
            Button("Effacer", role: .destructive) { Task { await eraseLocalCopy() } }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Les messages gardés sur cet iPhone seront effacés pour de bon. Les autres membres gardent les leurs.")
        }
    }

    /// Efface la copie locale (messages, clés, brouillon, notifications), puis
    /// retire la conversation de la liste et la ferme.
    /// `thenClose` : le geste manuel retire et ferme ; l'effacement automatique
    /// laisse la carte, pour que « Nouvelle conversation » reste à portée.
    private func eraseLocalCopy(thenClose: Bool = true) async {
        guard !isRemovingFromList else { return }
        guard services.e2eeV2Messaging.eraseLocalCopy(conversationId: conversation.id) else {
            showActionError(String(localized: "La conversation n’a pas pu être effacée de cet iPhone."))
            return
        }
        if let scope = LocalAccountScope.sessionSnapshot()?.ownerScopeId {
            try? await MessageDraftStore.shared.save("", conversationId: conversation.id, ownerScopeId: scope)
            try? await MessageDraftStore.shared.savePollDraft(nil, conversationId: conversation.id, ownerScopeId: scope)
        }
        messages = []
        if thenClose { await removeFromList() }
    }

    /// Tête-à-tête seulement : en ouvre un neuf avec la même personne. Le serveur
    /// ignore depuis la release 8b59d6a3c (#1031, 09/11) un tête-à-tête v2 dont
    /// l'un des deux n'est plus membre : sinon il rendrait l'ancien, illisible.
    private func startNewConversation() async {
        guard let peer = otherParticipantId, !isStartingNewConversation else { return }
        isStartingNewConversation = true
        defer { isStartingNewConversation = false }
        do {
            let id = try await services.createDirectConversation(with: peer)
            guard id != conversation.id else {
                showActionError(String(localized: "La nouvelle conversation n’a pas pu être créée. Réessaie plus tard."))
                return
            }
            closeConversation()
            router.route(toConversation: id)
        } catch {
            if !error.isCancellation { showActionError(error.userFacingMessage) }
        }
    }

    /// Archive pour soi, comme « Archiver » dans la liste, puis ferme le fil.
    private func removeFromList() async {
        guard !isRemovingFromList else { return }
        isRemovingFromList = true
        defer { isRemovingFromList = false }
        do {
            try await service.setConversationShelved(true, conversationId: conversation.id)
            closeConversation()
        } catch {
            if !error.isCancellation {
                showActionError(String(localized: "La conversation n’a pas pu être retirée de ta liste."))
            }
        }
    }

    /// Quitte la conversation : retour en arrière sur iPhone, sélection levée à côté de la liste (iPad).
    private func closeConversation() {
        if let closeSplitDetail { closeSplitDetail() } else { dismiss() }
    }

    /// Une conversation en clair passée en auto (E2EE-AUTO §8) est chiffrée dès sa genèse.
    private var isE2EE: Bool { conversation.e2eeEnabled == true || conversationIsV2 }
    /// Réactions en clair hors chiffrement ; chiffrées en v2 quand tous les
    /// appareils les lisent (D.16) ; jamais dans une conversation v1 (SOC-07), ni sous un blocage.
    private var reactionsAllowed: Bool { !blockState.isActive && (!isE2EE || (usesV2 && v2ReactionsAvailable)) }
    /// Sous un blocage, on retire encore sa propre réaction (règle du serveur, #2153) ; chiffré, ce
    /// retrait est un envoi, donc refusé.
    private func canToggleReaction(mine: Bool) -> Bool {
        reactionsAllowed || (mine && blockState.isActive && !isE2EE)
    }
    /// Une conversation encore v1 s'écrit aussi sans sa clé : le premier envoi la fait
    /// passer au nouveau chiffrement (E2EE-AUTO §7.2, §8).
    private var canSend: Bool { !noLongerMember && !blockState.isActive }
    /// Les médias d'une conversation sont privés même si leur URL ressemble à
    /// une URL CDN ordinaire. La session est capturée avant chaque rendu afin
    /// qu'un résultat tardif ne traverse jamais un changement de compte.
    private var privateImageCacheScope: ImageCacheScope? {
        guard case .authenticated(let user) = session.state,
              let localSession = LocalAccountScope.sessionSnapshot(),
              localSession.ownerScopeId == "user:\(user.id)" else { return nil }
        return .privateAccount(localSession)
    }
    /// Suggestions de mention, seulement dans un groupe non chiffré.
    private var mentionSuggestionProvider: ((String) async -> [MentionCandidate])? {
        guard conversation.isGroup, !isE2EE else { return nil }
        return { prefix in await mentionCandidates(for: prefix) }
    }

    /// Amis membres du groupe dont le nom ou le pseudo commence par `prefix`
    /// (plan 3, vague 2) : le serveur ne notifie une mention qu'à eux, et ne
    /// lit pas le texte d'une conversation chiffrée.
    private func mentionCandidates(for prefix: String) async -> [MentionCandidate] {
        let members = Set(conversation.participants.map(\.userId)).subtracting([currentUserId].compactMap { $0 })
        let found = (try? await service.mentionSuggestions(prefix: prefix)) ?? []
        return found.filter { members.contains($0.id) }
    }

    /// L'utilisateur peut-il épingler/désépingler (owner/admin) — le backend
    /// renvoie 403 sinon, on masque donc l'action quand le rôle ne le permet pas.
    private var canPin: Bool {
        guard let uid = currentUserId else { return false }
        guard conversation.isGroup else { return true }
        let role = conversation.participants.first { $0.userId == uid }?.role
        return role == "owner" || role == "admin"
    }

    /// Le corps est coupé en deux : la chaîne de modificateurs entière dépassait ce que le
    /// compilateur type-check en un temps raisonnable.
    /// Le fil, ses bannières et la saisie, sans navigation ni présentation.
    ///
    /// POURQUOI TROIS `AnyView`. La 1.0 (174) plantait à l'ouverture de toute
    /// conversation sur iPhone (EXC_BAD_ACCESS dans `conversationBase.getter`) : le
    /// type opaque de l'écran, ce `VStack` sous une trentaine de modificateurs, était
    /// si imbriqué que le runtime Swift épuisait la pile en le décodant. Le fil, ses
    /// dialogues et ses feuilles sont donc des étages séparés par `AnyView`, qui
    /// remet cette profondeur à zéro ; le type de chaque étage ne change jamais, la
    /// vue garde son identité.
    private var conversationLayout: AnyView {
        AnyView(VStack(spacing: 0) {
            topBar

            if !networkPath.isOnline {
                MessagesOfflineBanner()
            }

            if requestState?.remindsSender == true, !blockState.isActive {
                requestReminder
            }

            if EncryptedConversationSurfaces.showsLegacyUnlockBanner(
                isEncrypted: isE2EE, v2Resolved: v2Resolved, isV2: conversationIsV2, legacyUnlocked: isE2EEUnlocked
            ) {
                // Carte au-dessus des messages : bouclier, une phrase, et le
                // bouton qui ouvre la feuille de déverrouillage.
                VStack(spacing: SQSpace.sm) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(SQColor.success)
                        .frame(width: 44, height: 44)
                        .background(SQColor.successSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityHidden(true)
                    Text("Conversation chiffrée")
                        .font(SQType.body(.semibold))
                        .foregroundStyle(SQColor.label)
                    Text("Déverrouille l’ancien chiffrement pour lire les messages précédents. Tu peux déjà écrire : tes messages partent avec le nouveau chiffrement.")
                        .font(SQType.subhead(.regular))
                        .foregroundStyle(SQColor.labelSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    GradientButton("Déverrouiller", systemImage: "lock.open") { showUnlockSheet = true }
                        // Plus grande taille de texte : passe à la ligne plutôt que de sortir de l'écran.
                        .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
                        .accessibilityIdentifier("conversation.unlock")
                }
                .frame(maxWidth: .infinity)
                .padding(SQSpace.lg)
                .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
                .padding(.horizontal, SQSpace.md)
                .padding(.top, SQSpace.sm)
            } else if needsKeyResync {
                // E2EE-UX-04 : la clé a tourné côté autre plateforme.
                Button {
                    Haptics.medium()
                    Task { await resyncKey() }
                } label: {
                    Label(
                        isResyncingKey ? "Resynchronisation…" : "Clé mise à jour — appuie pour resynchroniser",
                        systemImage: isResyncingKey ? "arrow.triangle.2.circlepath" : "key.viewfinder"
                    )
                    .font(SQType.subhead(.semibold))
                    .padding(SQSpace.md)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(SQColor.warningSoft, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
                    .foregroundStyle(SQColor.label)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, SQSpace.md)
                .padding(.top, SQSpace.sm)
                .disabled(isResyncingKey)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            if isE2EE, v2Resolved, !conversationIsV2 {
                v2UpgradeNotice
            }

            missingMessagesBar

            pinnedBar

            ScrollViewReader { proxy in
                ScrollView {
                    // Espacement géré par message (groupes 2/10 pt + horodatages
                    // de section) — le spacing uniforme est donc à 0.
                    LazyVStack(spacing: 0) {
                        // MSG-FLUIDITY-02 — Sentinelle de pagination en tête de liste :
                        // se déclenche quand le haut de l'historique devient visible.
                        // Plus fiable que l'onAppear du premier message (qui se
                        // redéclenchait à chaque insertion). Le garde isLoadingOlder
                        // + olderCursor (dans loadOlder) évite les appels en doublon.
                        if olderLoadFailed {
                            olderRetryRow
                        } else if olderCursor != nil || v2HasOlder {
                            Color.clear
                                .frame(height: 1)
                                .onAppear { Task { await loadOlder() } }
                        } else if v2HistoryTrimmed {
                            Text("Les messages plus anciens ne sont plus gardés sur cet appareil.")
                                .font(SQType.caption)
                                .foregroundStyle(SQColor.labelSecondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, SQSpace.sm)
                                .padding(.horizontal, SQSpace.md)
                        }
                        if isLoadingOlder {
                            SQSpinner()
                                .tint(SQColor.brandRed)
                                .padding(.vertical, SQSpace.sm)
                        }
                        // « Les appareils de X ont changé » se place à sa date dans le fil ; les
                        // autres avis restent en tête (vidéo du 17/11 : il précédait un message plus ancien).
                        let noticePlacement = DatedNoticePlacement.make(
                            messages: messages, notices: v2Notices, deviceChangeTimesMs: v2DeviceChangeTimesMs
                        )
                        let membershipPlacement = E2EEV2MembershipEventPlacement.make(messages: messages, events: v2MembershipEvents)
                        ForEach(Array(noticePlacement.leading.enumerated()), id: \.offset) { _, notice in
                            if case .logMismatch(let userId, _) = notice {
                                E2EEAutoAccountAlertReportRow(notice: notice, userId: userId)
                            } else {
                                v2NoticeLabel(notice, detail: nil)
                                    .accessibilityIdentifier("conversation.v2Notice")
                            }
                        }
                        if messages.isEmpty, !v2Unavailable {
                            if !hasLoadedOnce {
                                if errorMessage == nil {
                                    SQSpinner()
                                        .tint(SQColor.brandRed)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, SQSpace.xl)
                                }
                            } else if errorMessage == nil, v2Notices.allSatisfy(\.isMissingMessages) {
                                if EncryptedConversationSurfaces.showsEarlierMessagesUnreadable(conversation, readableCount: messages.count) {
                                    EmptyStateView(
                                        title: "Messages d’avant cet appareil",
                                        message: "Les messages envoyés avant la connexion de cet appareil ne peuvent pas être lus ici. Les nouveaux s’afficheront normalement.",
                                        systemImage: "lock.rotation"
                                    )
                                    .accessibilityIdentifier("conversation.earlierUnreadable")
                                } else {
                                    EmptyStateView(
                                        title: "Aucun message pour l’instant",
                                        message: "Les messages de cette conversation apparaîtront ici.",
                                        systemImage: "bubble.left.and.bubble.right"
                                    )
                                    .accessibilityIdentifier("conversation.empty")
                                }
                            }
                        }
                        // PERF-MSG-04 — Itère directement sur `messages` (identité
                        // stable `\.id`, comme l'ancien `id: \.element.id`) au lieu
                        // de `Array(messages.enumerated())`, qui matérialisait un
                        // tableau de tuples à CHAQUE évaluation du body (frappe,
                        // sendStatus, surbrillance…). L'index — nécessaire à l'accès
                        // aux voisins — vient d'une table O(1) mémoïsée, reconstruite
                        // seulement quand la structure de la liste change.
                        // Le pied « Lu / Vu par » suit MON dernier message, pas le bas de la liste.
                        let receiptMessageId = messages.last { $0.senderId == currentUserId && !$0.id.hasPrefix("local-") }?.id
                        // Appels placés par date : devant le premier message plus récent, ou à la suite.
                        let callPlacement = CallThreadPlacement.make(messages: messages, events: callsUnavailable ? [] : callEvents)
                        ForEach(messages) { message in
                            let index = renderCache.index(of: message, in: messages)
                            let previous = index > 0 ? messages[index - 1] : nil
                            let next = index + 1 < messages.count ? messages[index + 1] : nil
                            let callsBefore = callPlacement.before[message.id] ?? []
                            // Après des appels, la date se lit par rapport au dernier d'entre eux.
                            let stamp: String? = if let lastCall = callsBefore.last {
                                message.createdAt.flatMap { stampText(for: $0, after: lastCall.startedAt) }
                            } else {
                                sectionStamp(for: message, previous: previous)
                            }
                            let nextHasCalls = next.map { callPlacement.before[$0.id]?.isEmpty == false } ?? false
                            let membershipBefore = membershipPlacement.before[message.id] ?? []
                            let nextHasMembership = next.map { membershipPlacement.before[$0.id]?.isEmpty == false } ?? false
                            VStack(spacing: 0) {
                                ForEach(Array((noticePlacement.before[message.id] ?? []).enumerated()), id: \.offset) { _, notice in
                                    v2NoticeLabel(notice, detail: nil)
                                        .accessibilityIdentifier("conversation.v2Notice")
                                }
                                // Les appels portent leur jour comme les messages : une série
                                // d'appels sur plusieurs jours n'est plus lue comme une seule journée.
                                ForEach(Array(callsBefore.enumerated()), id: \.element.id) { offset, event in
                                    let previousDate = offset > 0 ? callsBefore[offset - 1].startedAt : previous?.createdAt
                                    if let callStamp = stampText(for: event.startedAt, after: previousDate) {
                                        stampLabel(callStamp)
                                    }
                                    callRow(event)
                                }
                                if let stamp {
                                    stampLabel(stamp)
                                }
                                ForEach(membershipBefore) { event in
                                    E2EEV2MembershipLine(event: event)
                                }
                                if v2Imports[message.id]?.startsBlock == true {
                                    E2EEAutoImportedHistoryHeader()
                                }
                                if let unreadDivider, unreadDivider.messageId == message.id {
                                    unreadDividerRow(unreadDivider)
                                }
                                messageBubble(
                                    message,
                                    isGroupStart: stamp != nil || previous == nil || previous?.senderId != message.senderId
                                        || unreadDivider?.messageId == message.id || !callsBefore.isEmpty || !membershipBefore.isEmpty,
                                    isGroupEnd: isGroupEnd(message, next: next) || nextHasCalls || nextHasMembership,
                                    showsTime: showsTime(message, next: next) || nextHasCalls || nextHasMembership
                                )
                                // Mentions d'import et d'ancien message : une fois, sous la dernière
                                // bulle d'une série qui partage la même mention.
                                if let label = v2Imports[message.id] {
                                    let caption = E2EEAutoImportCaption(
                                        label: label, isMine: message.senderId == currentUserId,
                                        showsImporter: next.flatMap { v2Imports[$0.id]?.importedBy } != label.importedBy
                                    )
                                    if !caption.isEmpty { caption }
                                }
                                if let caption = v2LegacyCaptions[message.id],
                                   next.flatMap({ v2LegacyCaptions[$0.id] }) != caption {
                                    E2EEAutoLegacyCaption(text: caption, isMine: message.senderId == currentUserId)
                                }
                                if message.id == receiptMessageId {
                                    readReceiptFooter(for: message)
                                }
                            }
                            // Groupes de messages : même auteur = 3 pt, changement
                            // d'auteur = 10 pt (l'horodatage de section gère le sien).
                            .padding(.top, stamp != nil ? SQSpace.xs : (previous == nil ? 0 : (previous?.senderId == message.senderId ? 3 : 10)))
                            .id(message.id)
                            // Entrée d'une bulle (seulement quand l'ajout est animé : envoi,
                            // réception en bas) : elle monte depuis le bas, côté de son auteur.
                            .transition(rowTransition(mine: message.senderId == currentUserId || message.id.hasPrefix("local-")))
                            .background(
                                RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous)
                                    .fill(SQColor.brandRed.opacity(highlightedMessageId == message.id ? 0.14 : 0))
                            )
                            .sqAnimation(SQMotion.standard, value: highlightedMessageId)
                        }
                        ForEach(Array(callPlacement.trailing.enumerated()), id: \.element.id) { offset, event in
                            let previousDate = offset > 0 ? callPlacement.trailing[offset - 1].startedAt : messages.last?.createdAt
                            if let callStamp = stampText(for: event.startedAt, after: previousDate) {
                                stampLabel(callStamp)
                            }
                            callRow(event)
                        }
                        // Groupées : la liste paresseuse ne prend que dix éléments à ce niveau.
                        Group {
                            ForEach(Array(membershipPlacement.trailing.enumerated()), id: \.element.id) { offset, event in
                                let previousDate = offset > 0
                                    ? Date(timeIntervalSince1970: TimeInterval(membershipPlacement.trailing[offset - 1].atMs) / 1_000)
                                    : messages.last?.createdAt
                                if let stamp = stampText(
                                    for: Date(timeIntervalSince1970: TimeInterval(event.atMs) / 1_000), after: previousDate
                                ) {
                                    stampLabel(stamp)
                                }
                                E2EEV2MembershipLine(event: event)
                            }
                            ForEach(Array(noticePlacement.trailing.enumerated()), id: \.offset) { _, notice in
                                v2NoticeLabel(notice, detail: nil)
                                    .accessibilityIdentifier("conversation.v2Notice")
                            }
                        }
                        // Avant le repère de fin (IOS-103, réserve de l'audit) : le fil se cale sur
                        // ce repère à l'ouverture et après chaque envoi ; placée dessous, la carte
                        // qui explique les bulles « En attente » restait hors de l'écran.
                        if noLongerMember {
                            noLongerMemberCard
                                .padding(.horizontal)
                        } else if let errorMessage {
                            ErrorStateView(title: "Messages indisponibles", message: errorMessage) {
                                Task { usesV2 ? await loadV2() : await load() }
                            }
                            .padding(.horizontal)
                        }
                        // Frappe : dernier élément de la liste, pour qu'elle pousse le contenu
                        // au lieu de rétrécir la zone visible (parité Android).
                        typingIndicator
                            .id(Self.typingRowId)
                        // Repère de fin : le bas de l'écran s'y cale, avec un peu d'air
                        // sous le « Lu » et après les lignes d'appel (retour du 09/11).
                        Color.clear
                            .frame(height: SQSpace.md)
                            .id(Self.bottomRowId)
                            // Avant iOS 18 : le repère dit si l'on est en bas. Ensuite, la géométrie
                            // du défilement, plus sûre (`NearBottomWatcher`).
                            .onAppear {
                                guard !NearBottomWatcher.isAvailable else { return }
                                isNearBottom = true; hasUnseenMessages = false
                                reachedBottom()
                            }
                            .onDisappear {
                                guard !NearBottomWatcher.isAvailable else { return }
                                isNearBottom = false
                            }
                    }
                    .padding()
                    // iPad : bulles dans une colonne lisible (SOC-27).
                    .sqReadableWidth()
                    // Placée hors de la vue, puis montrée d'un coup (retour du 09/11).
                    .opacity(isPlacingOpening ? 0 : 1)
                }
                .modifier(BottomAnchoredScroll(pinsToBottom: isNearBottom))
                .modifier(ScrollInteractionWatcher(motion: threadMotion) { userScrolledSinceOpening = true })
                .modifier(NearBottomWatcher(motion: threadMotion, isNear: isNearBottom) { near in
                    if near != isNearBottom { isNearBottom = near }
                    if near, hasUnseenMessages { hasUnseenMessages = false }
                    if near { reachedBottom() }
                } onOverflow: {
                    // L'ouverture sur un message précis ou sur le repère des non-lus garde sa place.
                    guard focusMessageId == nil, (unreadDivider?.count ?? 0) < UnreadDivider.scrollsToDividerFrom else {
                        isNearBottom = false
                        return
                    }
                    Task { @MainActor in
                        var transaction = Transaction(animation: nil)
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { proxy.scrollTo(Self.bottomRowId, anchor: .bottom) }
                    }
                } onGrowth: {
                    followBottom(proxy, SQMotion.snappy)
                })
                // On suit le DERNIER id (pas le count) : prepender d'anciens messages
                // ne doit pas refaire défiler vers le bas.
                .onChangeCompat(of: messages.last?.id) { old, _ in
                    guard let last = messages.last else { return }
                    let mine = last.id.hasPrefix("local-") || last.senderId == currentUserId
                    if isNearBottom || mine {
                        // Ouverture (rien avant) ou bulle locale remplacée par la réponse
                        // serveur : se placer sans glisser depuis le haut de la liste.
                        let replacesLocal = old?.hasPrefix("local-") == true && !last.id.hasPrefix("local-")
                        if old == nil || replacesLocal {
                            var transaction = Transaction(animation: nil)
                            transaction.disablesAnimations = true
                            // Beaucoup de nouveautés : l'ouverture se place sur le repère, pas en bas.
                            let target: (id: String, anchor: UnitPoint) =
                                if old == nil, let divider = unreadDivider, divider.count >= UnreadDivider.scrollsToDividerFrom {
                                    (divider.messageId, .top)
                                } else {
                                    (Self.bottomRowId, .bottom)
                                }
                            withTransaction(transaction) { proxy.scrollTo(target.id, anchor: target.anchor) }
                            // Lignes d'appel, images et cartes arrivent après : elles
                            // repoussaient le dernier message hors de l'écran, et la
                            // conversation s'ouvrait au milieu (retour du 09/11).
                            // On se recale pendant ce premier chargement.
                            // La liste reste cachée pendant les premiers recalages :
                            // on ne voit plus le saut du milieu vers le bas.
                            // iOS 18+ : l'ancre de taille garde le bas, aucun recalage minuté.
                            if old == nil, !(BottomAnchoredScroll.keepsBottomOnResize && target.id == Self.bottomRowId) {
                                // iOS 17+ : la liste s'ancre déjà en bas dès sa première mise
                                // en page (`defaultScrollAnchor`), rien à cacher.
                                if #available(iOS 17.0, *), target.id == Self.bottomRowId {} else {
                                    isPlacingOpening = true
                                }
                                userScrolledSinceOpening = false
                                Task { @MainActor in
                                    for delay in [60, 120, 150, 570] as [UInt64] {
                                        try? await Task.sleep(nanoseconds: delay * 1_000_000)
                                        // Le doigt a pris la liste (iOS 18+) : on ne la lui reprend pas.
                                        if userScrolledSinceOpening {
                                            if isPlacingOpening { isPlacingOpening = false }
                                            break
                                        }
                                        withTransaction(transaction) { proxy.scrollTo(target.id, anchor: target.anchor) }
                                        if isPlacingOpening, delay == 120 {
                                            withAnimation(SQMotion.resolve(.easeOut(duration: 0.15), reduceMotion)) { isPlacingOpening = false }
                                        }
                                    }
                                }
                            }
                        } else if !(openedFromStore && (unreadDivider?.count ?? 0) >= UnreadDivider.scrollsToDividerFrom) {
                            // Même ressort que l'entrée de la bulle : la liste et la bulle montent ensemble.
                            followBottom(proxy, SQMotion.snappy)
                        }
                    } else {
                        hasUnseenMessages = true
                    }
                }
                // Ouverture depuis le magasin sans non-lu gardé : le repère arrive avec la
                // relève ; s'il y en a beaucoup, on s'y place une fois. Celui calculé sur le
                // magasin (relève pas encore répondue) est déjà placé par l'ouverture.
                .onChangeCompat(of: unreadDivider?.messageId) { _, id in
                    guard openedFromStore, hasLoadedOnce, let id, let divider = unreadDivider,
                          divider.count >= UnreadDivider.scrollsToDividerFrom else { return }
                    openedFromStore = false
                    threadMotion.jumps()
                    withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) { proxy.scrollTo(id, anchor: .top) }
                }
                // Anciens messages (v1) ajoutés en tête après l'ouverture : on reste en bas
                // si on y était ; le chargement d'une page plus ancienne, lui, part du haut.
                .onChangeCompat(of: messages.first?.id) { old, _ in
                    guard old != nil, isNearBottom, !isLoadingOlder else { return }
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { proxy.scrollTo(Self.bottomRowId, anchor: .bottom) }
                }
                // Un appel qui se termine ajoute une ligne en bas : on y reste si on y était.
                .onChangeCompat(of: callEvents.first?.callId) { _, _ in
                    guard isNearBottom, let last = messages.last, let newest = callEvents.first,
                          let lastDate = last.createdAt, newest.startedAt > lastDate else { return }
                    followBottom(proxy, SQMotion.standard)
                }
                // La frappe ou le « Lu » ajoutent une ligne en bas : on y reste si on y était.
                .onChangeCompat(of: typingUntil != nil) { _, visible in
                    guard visible, isNearBottom else { return }
                    followBottom(proxy, SQMotion.standard)
                }
                .onChangeCompat(of: receiptFooterKey) { _, key in
                    guard key != nil, isNearBottom, !messages.isEmpty else { return }
                    followBottom(proxy, nil)
                }
                // Le clavier s'ouvre : le dernier message reste toujours visible,
                // même lu plus haut (retour du 09/11).
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                    guard !messages.isEmpty else { return }
                    withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) { proxy.scrollTo(Self.bottomRowId, anchor: .bottom) }
                }
                .scrollDismissesKeyboard(.interactively)
                .overlay(alignment: .bottom) {
                    if hasUnseenMessages {
                        Button {
                            Haptics.selection()
                            hasUnseenMessages = false
                            if !messages.isEmpty { withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) { proxy.scrollTo(Self.bottomRowId, anchor: .bottom) } }
                        } label: {
                            Label("Nouveaux messages", systemImage: "arrow.down")
                                .font(SQType.subhead(.semibold))
                                .foregroundStyle(SQColor.onAccent)
                                .padding(.horizontal, SQSpace.md)
                                .padding(.vertical, SQSpace.sm)
                                .background(SQColor.brandRed, in: Capsule(style: .continuous))
                                .sqShadowSoft()
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, SQSpace.sm)
                        .transition(.opacity)
                        .accessibilityIdentifier("conversation.newMessages")
                    }
                }
                // MSG-FLUIDITY-01 — Réancre sur le message qui était en tête avant
                // le prepend, SANS animation, pour que charger d'anciens messages ne
                // fasse pas « sauter » la position de lecture.
                .onChangeCompat(of: prependAnchorId) { _, anchor in
                    guard let anchor else { return }
                    proxy.scrollTo(anchor, anchor: .top)
                    prependAnchorId = nil
                }
                .onChangeCompat(of: scrollTargetId) { _, target in
                    guard let target else { return }
                    threadMotion.jumps()
                    withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) { proxy.scrollTo(target, anchor: .center) }
                    scrollTargetId = nil
                }
            }

            if EncryptedConversationSurfaces.allowsLiveShare(isE2EE: isE2EE, isV2: conversationIsV2), let currentUserId {
                LiveShareConversationBar(
                    coordinator: services.liveShare,
                    conversation: conversation,
                    currentUserId: currentUserId,
                    isPlain: EncryptedConversationSurfaces.isKnownPlain(conversation, isV2: conversationIsV2),
                    onManage: { showLiveShare = true }
                )
                .padding(.horizontal)
                .padding(.bottom, SQSpace.xs)
                .sqReadableWidth()
            }
            if v2Unavailable {
                // §12 : une conversation v2 ne repasse jamais par la clé v1.
                Label(String(localized: "Cette conversation chiffrée n’est pas disponible dans cette version de SignalQuest."),
                      systemImage: "lock.trianglebadge.exclamationmark")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.vertical, SQSpace.sm)
                    .accessibilityIdentifier("conversation.v2Unavailable")
                    .sqReadableWidth()
            } else if blockState.isActive {
                ConversationBlockBar(block: blockState, isBusy: isUnblocking) { confirmsUnblock = true }
                    .sqReadableWidth()
            } else if isPreviewingRequest {
                requestDecisionBar
                    .sqReadableWidth()
            } else if requestState?.locksSenderComposer == true {
                requestSentBar
                    .sqReadableWidth()
            } else if !noLongerMember {
                composer
                    .sqReadableWidth()
            }
        })
    }

    /// Pages de la conversation, poussées sur iPhone, en feuille dans la colonne de l'iPad.
    private var conversationPages: [SQPush] {
        [
            .page("search", isPresented: $showSearch) {
                MessageSearchView(
                    conversation: conversation, service: service, e2ee: e2ee,
                    localCorpus: isE2EE
                        ? messages.compactMap { message in
                            (isReadableV2(message) ? message.content : decryptedMessages[message.id])
                                .map { (message: message, text: $0) }
                        }
                        : nil,
                    subtitle: conversationTitle
                ) { messageId in
                    handleSearchSelection(messageId)
                }
            },
            .page("media", isPresented: $showMedia) {
                ConversationMediaView(conversation: conversation, service: service, subtitle: conversationTitle)
            },
            .page("peerProfile", isPresented: $showPeerProfile) {
                if let peerId = otherParticipantId {
                    UserProfileView(userId: peerId, service: services.feed)
                }
            },
            .page("scheduled", isPresented: $showScheduled) {
                ScheduledMessagesView(conversation: conversation, service: service, e2ee: e2ee, subtitle: conversationTitle, usesV2: usesV2)
            },
            .page("reminders", isPresented: $showReminders) {
                RemindersView(
                    conversation: conversation, service: service, e2ee: e2ee, subtitle: conversationTitle,
                    deviceText: conversationIsV2 ? { id in
                        messages.first { $0.id == id }.map { quotePreview(for: $0) }
                    } : nil
                )
            }
        ]
    }

    /// Premier étage : navigation et dialogues de confirmation du fil.
    private var conversationDialogs: AnyView {
        AnyView(conversationLayout
        // Barre masquée pour l'en-tête maison ; le balayage retour, que UIKit
        // coupe avec la barre, est rétabli (SOC-30).
        .toolbar(.hidden, for: .navigationBar)
        .sqKeepsSwipeBack()
        .onAppear { OpenConversationTracker.opened(conversation.id) }
        .onDisappear { OpenConversationTracker.closed(conversation.id) }
        // La colonne de conversation de l'iPad n'a pas de pile : ses pages s'ouvrent en feuille.
        .sqPushes(inSplitDetail ? [] : conversationPages)
        .sqPushesInSheet(inSplitDetail ? conversationPages : [], in: .messages)
        // « Message » touché dans le profil ouvert d'ici : cette conversation est déjà dessous.
        .onChangeCompat(of: router.openConversationId) { _, id in
            if id == conversation.id { SQPush.close(conversationPages) }
        }
        .sqPresent(item: $threadTarget) { target in
            ThreadView(parentMessage: target, conversation: conversation, service: service, e2ee: e2ee,
                       refreshToken: threadRefreshToken, block: blockState)
        }
        // SOC-22 : supprimer ou bloquer ne partent plus d'un seul toucher.
        .sqConfirmation(
            pendingDeletion?.forEveryone == true ? "Supprimer ce message pour tout le monde ?" : "Supprimer ce message pour toi ?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { pending in
            SQAction(pending.forEveryone ? "Supprimer pour tous" : "Supprimer pour moi", role: .destructive) {
                Task { await delete(message: pending.message, forEveryone: pending.forEveryone) }
            }
        } message: { pending in
            Text(pending.forEveryone
                 ? "Le message disparaîtra aussi chez les autres membres."
                 : "Le message disparaîtra de ton côté seulement.")
        }
        .sqConfirmation("Bloquer \(conversationTitle) ?", isPresented: $confirmBlockOther) {
            SQAction("Bloquer", role: .destructive) { Task { await blockOther() } }
        } message: {
            Text("Tu ne recevras plus ses messages.")
        }
        // Même confirmation que dans Amis.
        .sqConfirmation("Débloquer cette personne ?", isPresented: $confirmsUnblock) {
            SQAction("Débloquer") { Task { await unblockOther() } }
        } message: {
            Text("\(conversationTitle) pourra de nouveau voir ton profil et te contacter.")
        }
        .sqConfirmation(
            "Bloquer cet expéditeur ?",
            isPresented: Binding(get: { pendingBlockSenderId != nil }, set: { if !$0 { pendingBlockSenderId = nil } }),
            presenting: pendingBlockSenderId
        ) { senderId in
            SQAction("Bloquer", role: .destructive) { Task { await blockSender(userId: senderId) } }
        } message: { _ in
            Text("Tu ne recevras plus ses messages, dans ce groupe comme ailleurs.")
        }
        .sqConfirmation(
            "Envoyer ta position ?",
            isPresented: $confirmsLocationShare
        ) {
            SQAction("Envoyer ma position") { Task { await sendCurrentLocation() } }
        } message: {
            Text("Ta position exacte et l’adresse la plus proche seront envoyées dans \(conversationTitle).")
        })
    }

    /// Second étage : les feuilles du fil.
    private var conversationBase: some View {
        conversationDialogs
        .sqPresent(item: $scheduleSeed) { seed in
            ScheduleMessageSheet(
                conversation: conversation,
                service: service,
                initialText: seed.text,
                replyToId: seed.replyToId,
                subtitle: conversation.isGroup ? sheetSubtitle : String(localized: "À \(conversationTitle)"),
                usesV2: usesV2
            ) {
                Haptics.success()
                // Il s'annule depuis « Messages programmés », même si la programmation se ferme entre-temps.
                hasScheduledMessages = true
                // Le texte programmé restait dans le champ et le brouillon : un appui
                // sur Envoyer le doublait aussitôt (AF-MSG-12).
                clearComposer()
                draftAutosaver?.discard()
                if seed.replyToId != nil { replyTarget = nil }
                inAppNotifications.show(SQInAppNotificationItem(
                    body: String(localized: "Message programmé."),
                    variant: .success
                ))
            }
        }
        .sqPresent(isPresented: $showNewPoll) {
            NewPollView(
                conversation: conversation, service: service, subtitle: sheetSubtitle,
                encryptedCreate: usesV2 ? { question, labels, multiSelect, endsAt in
                    await createE2EEPoll(question: question, labels: labels, multiSelect: multiSelect, endsAt: endsAt)
                } : nil
            ) { message, poll in
                // Seed direct du sondage (textes d'options déjà résolus) pour un
                // affichage immédiat, sans dépendre du parsing/déchiffrement du
                // message optimiste.
                pollsByMessageId[message.id] = poll
                messages = Self.normalized(messages + [message])
            }
        }
        .sqPresent(isPresented: $showLiveShare) {
            if let currentUserId {
                LiveShareManagementSheet(
                    coordinator: services.liveShare,
                    conversation: conversation,
                    currentUserId: currentUserId,
                    subtitle: String(localized: "Ta position et ton réseau, en continu, dans \(conversationTitle)."),
                    isV2: conversationIsV2,
                    isBlocked: blockState.isActive,
                    sendText: { await sendLiveShareText($0) }
                )
            }
        }
        .sqPresent(item: $emojiPickerTarget) { target in
            EmojiReactionSheet(
                chosen: Set(target.reactions.filter { $0.userId == currentUserId }.map(\.emoji))
            ) { emoji in
                Task { await toggleReaction(message: target, emoji: emoji) }
            }
        }
        .sqPresent(item: $forwardTarget) { payload in
            ForwardMessageSheet(
                text: payload.text,
                sourceIsEncrypted: payload.sourceIsEncrypted,
                media: payload.media,
                service: service,
                currentUserId: currentUserId,
                excludedConversationId: conversation.id
            ) {
                Haptics.success()
                inAppNotifications.show(SQInAppNotificationItem(
                    body: String(localized: "Message transféré."),
                    variant: .success
                ))
            }
        }
        .sqPresent(item: $selectableText) { item in
            SelectableTextSheet(text: item.text)
        }
        .sqPresent(item: $reminderTarget) { target in
            AddReminderSheet(conversation: conversation, message: target, service: service, subtitle: sheetSubtitle,
                             staysOnDevice: conversationIsV2) {
                Haptics.success()
            }
        }
        .sqPresent(isPresented: $showReportUser) {
            if let id = otherParticipantId {
                ReportSheet(target: .profile(id), service: services.reports)
            }
        }
        .sqPresent(item: $safetyCodePeer) { peer in
            NavigationStack {
                E2EEAutoSafetyCodeView(
                    api: services.api, peerUserId: peer.userId,
                    peerName: peer.name ?? String(localized: "Ce membre"),
                    onClose: { safetyCodePeer = nil }
                )
            }
        }
        .sqPresent(item: $reportTarget) { message in
            ReportSheet(
                reasons: usesV2 ? E2EEV2MessageReport.reasons : ReportReason.messageReasons,
                notice: usesV2
                    ? E2EEV2MessageReport.notice
                    : isE2EE
                    ? String(localized: "Conversation chiffrée : si l’équipe de modération dispose d’une clé de vérification, la clé de cette conversation lui est transmise, chiffrée pour elle seule. Elle pourra alors en lire les messages.")
                    : nil,
                // §11, D.10 : le rapport v2 ne porte que son motif en clair.
                allowsComment: !usesV2
            ) { reason, comment in
                try await report(message, reason: reason, comment: comment)
            }
        }
        .sqPresent(item: $messageInfoTarget) { message in
            MessageInfoSheet(info: messageReadInfo(for: message), sentAt: message.createdAt)
        }
    }

    var body: some View {
        AnyView(conversationBase)
        .modifier(ConversationInputModifier(
            acceptsDrops: canSend && editTarget == nil && !showsProtectionVeil,
            pendingShareId: router.pendingShare?.id,
            onProviders: { providers in Task { await importProviders(providers) } },
            onPendingShare: { await consumePendingShare() }
        ))
        .accessibilityHidden(showsProtectionVeil)
        .overlay { AnyView(messageFocusLayer) }
        .overlay {
            if showsProtectionVeil { protectionVeil }
        }
        .sqPresent(isPresented: $showProtection) {
            ProtectedConversationSheet(
                conversationId: conversation.id,
                subtitle: sheetSubtitle,
                service: service,
                initial: secretPolicy ?? ConversationSecretPolicy()
            ) { updated, authenticated in
                applySecretPolicy(updated)
                if authenticated { protectionUnlocked = true }
            }
        }
        .sqPresent(isPresented: $showGroupSettings, onDismiss: { if leftGroup { closeConversation() } }) {
            GroupSettingsView(conversation: conversation, service: service, e2ee: e2ee,
                              onRenamed: { title in changeGroup(title: title, participants: conversation.participants) },
                              onMembersChanged: { members in
                                  changeGroup(title: conversation.title, participants: members)
                                  // La ligne grise du changement paraît sans attendre la prochaine relève.
                                  if usesV2 { Task { await loadV2() } }
                              }) {
                // Groupe quitté : rester sur la conversation n'aurait plus de sens.
                leftGroup = true
            }
        }
        .sqPresent(isPresented: $showSaved) {
            SavedMessagesView(
                service: service, currentUserId: currentUserId, e2ee: e2ee, currentConversationId: conversation.id,
                onSelectMessage: { handleSearchSelection($0) }
            )
        }
        // Photo de la conversation en plein écran (zoom + glisser pour fermer).
        .sqCover(item: $imageViewer) { session in
            MessageImageViewer(targets: session.targets, initialIndex: session.initialIndex)
        }
        // Commentaires d'une publication partagée — même sheet que le feed ;
        // au retour, l'embed est rafraîchi (compteur de commentaires).
        .sqPresent(item: $sharedPostComments, onDismiss: { refreshSharedPostAfterSheet() }) { target in
            CommentsSheet(service: services.comments, postId: target.backendPostId,
                          profileService: services.feed, reports: services.reports)
        }
        // Publication complète (réutilise PostDetailView du feed par composition).
        .sqPresent(item: $sharedPostDetail, onDismiss: { refreshSharedPostAfterSheet() }) { target in
            NavigationStack {
                PostDetailView(
                    item: target.item,
                    feedService: services.feed,
                    messagesService: services.messages,
                    commentsService: services.comments,
                    reportsService: services.reports,
                    onItemChanged: { sharedPosts.acceptDetailItem($0, for: target.id) }
                )
            }
        }
        .signalQuestBackground()
        // Le sélecteur d'apps ne masque que ce que le membre a demandé de protéger,
        // comme sur Android (choix d'Alexandre du 23/12) : chiffrée ne suffit pas.
        .background {
            if secretPolicy?.isProtectedFromOutsideApp == true {
                AppSensitiveContentMarker()
            }
        }
        // Clavier de l'iPad : ⌘F cherche dans la conversation, Échap ferme (citation, modification, puis l'écran).
        .background { keyboardShortcutButtons }
        // Les notes vocales se suivent : le lecteur connaît celles du fil ouvert (M15).
        .onChangeCompat(of: messages.count) { _, _ in registerVoiceSequence() }
        .onChangeCompat(of: messages.last?.id) { _, _ in registerVoiceSequence() }
        .onAppear {
            // Le dock flottant global est masqué le temps de la conversation.
            router.isDockHidden = !inSplitDetail
            isOnScreen = true
        }
        // Rappel depuis les Récents de Téléphone : mêmes contrôles qu'un appui
        // sur le bouton d'appel.
        .task(id: hasLoadedOnce) {
            guard hasLoadedOnce, !focusHandled, let target = focusMessageId else { return }
            focusHandled = true
            // Laisse le défilement initial vers le bas se terminer avant d'aller au message.
            try? await Task.sleep(for: .milliseconds(350))
            handleSearchSelection(target)
        }
        // Alerte d'un message programmé qui n'est pas parti : jamais par-dessus le voile de Face ID.
        .task(id: opensScheduledMessages) {
            guard opensScheduledMessages else { return }
            router.openScheduledMessagesIn = nil
            showScheduled = true
        }
        // Historique d'appels une fois le premier chargement répondu.
        .task(id: hasLoadedOnce) {
            guard hasLoadedOnce else { return }
            await syncCallHistory()
        }
        .task(id: conversation.id) { await refreshSecretPolicy() }
        // Face ID à l'ouverture, et au retour au premier plan.
        .task(id: shouldPromptUnlock) {
            guard shouldPromptUnlock else { return }
            // L'invite rend l'app « inactive » : demandée par cette tâche, elle s'annulait elle-même
            // et revenait en boucle, sans jamais laisser entrer.
            Task { await unlockProtection() }
        }
        .onAppear { isScreenCaptured = ScreenCaptureState.isCaptured }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            isScreenCaptured = ScreenCaptureState.isCaptured
        }
        // Capture d'écran faite sur cet appareil : bannière dans la conversation.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            guard isOnScreen, secretPolicy?.blockScreenshots == true, !holdsProtection else { return }
            inAppNotifications.show(SQInAppNotificationItem(
                body: String(localized: "Capture d’écran détectée dans cette conversation."),
                variant: .warning,
                duration: .seconds(5)
            ))
        }
        .task(id: router.pendingCall) {
            guard let pending = router.pendingCall, pending.conversationId == conversation.id else { return }
            router.pendingCall = nil
            guard pending.isFresh, SQFeatures.callsEnabled else { return }
            startCall(mode: pending.video ? "video" : "audio")
        }
        .task {
            conversationIsV2 = EncryptedConversationSurfaces.isV2(conversation)
            showStoredV2IfAny()
            // §14.2 : une conversation chiffrée v1 passe en v2 à son ouverture,
            // si tous ses membres lisent le v2 (règle commune, v0.4.17). Après la
            // bascule, une conversation v1 ou en clair y passe sans attendre (E2EE-AUTO §8).
            if !conversationIsV2, conversation.e2eeEnabled == true || E2EEV2ServerGate.autoActive {
                let holdsV1Key = conversation.e2eeEnabled == true ? await (e2ee ?? services.e2ee).isUnlocked() : false
                switch await services.e2eeV2Messaging.migrateIfReady(conversation, trigger: .opening(holdsV1Key: holdsV1Key)) {
                case .v2: conversationIsV2 = true
                case .membersNotActivated(let ids): membersNotActivated = ids
                case .v1: break
                }
            }
            // L'état de déverrouillage v1 est connu avant de lever `v2Resolved` :
            // sans cela, la carte « Conversation chiffrée » s'affichait une
            // fraction de seconde à chaque ouverture, le temps du chargement.
            if !conversationIsV2 { await refreshE2EEState() }
            v2Resolved = true
            await refreshSenderRequestState()
            await restoreDraftIfNeeded()
            if usesV2 {
                // Le fil chiffré d'abord : l'ancien historique (jusqu'à 10 pages lues l'une après
                // l'autre) retardait chaque ouverture. Il est lu une fois par écran, puis le fil
                // est relu avec lui s'il en a.
                await loadV2()
                guard !Task.isCancelled else { return }
                if !legacyHistoryLoaded {
                    await loadLegacyHistory()
                    guard !Task.isCancelled else { return }
                    legacyHistoryLoaded = true
                    if !v2Legacy.isEmpty { await loadV2() }
                }
                guard !Task.isCancelled else { return }
                askImportPasswordIfNeeded()
                Task { await importLegacyHistoryIfNeeded() }
                await refreshReceipts()
                await markRead()
                // Relève en direct (événements du serveur, relevé périodique) et
                // présence à l'écran, comme en v1 : le serveur ne pousse rien à
                // l'appareil qui regarde la conversation (A7).
                guard !Task.isCancelled, isOnScreen else { return }
                startSync()
                startActivePing()
                return
            }
            // SwiftUI annule cette tâche quand on quitte l'écran, mais les appels
            // en cours finissent quand même : sans ces gardes, une sortie rapide
            // démarrait ensuite la synchro et la présence que plus rien n'arrêtait
            // (flux, relevé toutes les 12 s, ping toutes les 30 s) et envoyait un
            // faux « Vu » à l'autre personne (SOC-03).
            await load()
            guard !Task.isCancelled else { return }
            await markRead()
            guard !Task.isCancelled else { return }
            await shareKeyIfNeeded()
            await loadPinned()
            // Ne sert qu'au libellé d'un menu : la synchro et la présence n'attendent pas.
            Task { await loadSavedMessageIds() }
            if let currentUserId, EncryptedConversationSurfaces.allowsLiveShare(isE2EE: isE2EE, isV2: conversationIsV2) {
                await services.liveShare.load(
                    conversationId: conversation.id,
                    currentUserId: currentUserId
                )
            }
            guard !Task.isCancelled, isOnScreen else { return }
            startSync()
            startActivePing()
        }
        .onReceive(NotificationCenter.default.publisher(for: MessageRequestEvents.didChange)) { note in
            if let request = MessageRequestEvents.request(in: note, conversationId: conversation.id) { requestState = request }
        }
        .onChangeCompat(of: conversation.request) { _, request in requestState = request }
        .onChangeCompat(of: conversation.block) { _, block in blockState = block }
        // Bloqué depuis son profil, ouvert par-dessus la conversation.
        .onReceive(NotificationCenter.default.publisher(for: .sqMemberBlocked)) { note in
            guard let userId = note.userInfo?["userId"] as? String, userId == blockPeerId else { return }
            blockState.byMe = true
        }
        .onReceive(NotificationCenter.default.publisher(for: E2EEV2PendingSendScheduler.didResolve)) { note in
            guard let resolution = note.object as? E2EEV2PendingSendScheduler.Resolution,
                  resolution.conversationId == conversation.id else { return }
            Task { await applyV2SendResolution(resolution) }
        }
        .onReceive(NotificationCenter.default.publisher(for: PushNotificationService.e2eeV2EnvelopeReceived)) { _ in
            guard usesV2, isOnScreen else { return }
            Task {
                await loadV2()
                await markRead()
            }
        }
        .onDisappear {
            isOnScreen = false
            if !inSplitDetail { router.isDockHidden = false }
            // Une note en lecture s'arrête avec la conversation, sauf si une de ses pages
            // (recherche, médias, profil…) s'ouvre par-dessus.
            VoiceNotePlayer.shared.conversationDidDisappear(
                keepsPlaying: showSearch || showMedia || showPeerProfile || showScheduled || showReminders
            )
            stopSync()
            stopActivePing(sendLeave: true)
            if let draftAutosaver { Task { await draftAutosaver.flush() } }
        }
        .onChangeCompat(of: scenePhase) { _, phase in
            // Le flux SSE ne survit pas à la mise en arrière-plan : on le coupe
            // proprement et on resynchronise au retour — seulement si la
            // conversation est encore à l'écran.
            if phase == .active {
                guard isOnScreen else { return }
                startSync()
                startActivePing()
                // Face ID activé sur un autre appareil pendant l'absence : l'événement est passé sans nous.
                Task { await refreshSecretPolicy() }
                Task {
                    if usesV2 { await loadV2() } else { await refreshDelta() }
                    await markReadIfLastIncoming()
                    await sendOwedRead()
                    // Les accusés reçus en arrière-plan ne reviennent pas par le flux.
                    await refreshReceipts()
                }
            } else {
                stopSync()
                stopActivePing(sendLeave: true)
                if let draftAutosaver { Task { await draftAutosaver.flush() } }
                if phase == .background, secretPolicy?.requireBiometric == true {
                    protectionUnlocked = false
                    unlockDeclined = false
                    dismissContentPresentations()
                }
            }
        }
        .sqPresent(isPresented: $showImportUnlock) {
            if case .authenticated(let user) = session.state {
                E2EEUnlockSheet(userId: user.id, service: e2ee ?? services.e2ee, importsHistory: true) {
                    Task {
                        v2LegacyReadings = await legacyReadings(of: v2Legacy)
                        await loadV2()
                        await importLegacyHistoryIfNeeded()
                    }
                }
            }
        }
        .sqPresent(isPresented: $showUnlockSheet) {
            if case .authenticated(let user) = session.state {
                E2EEUnlockSheet(userId: user.id, service: e2ee ?? services.e2ee) {
                    Task {
                        // Après la bascule, la clé v1 tout juste déverrouillée pose la
                        // genèse auto, puis l'historique s'importe (E2EE-AUTO §8).
                        if await adoptAutoEncryptionAfterUnlock() { return }
                        await load()
                        await shareKeyIfNeeded()
                        await loadPinned()
                    }
                }
            }
        }
    }

    // MARK: Barre haute

    /// Barre haute custom (glass) : retour 38 pt, avatar 42, nom + « en ligne »,
    /// appel + menu d'options — remplace la barre de navigation système.
    /// Barre du haut Halo : retour rond, avatar et nom avec le statut, puis
    /// Appeler et ⋯ en boutons ronds, sur le fond de page avec un filet.
    private var topBar: some View {
        HStack(spacing: SQSpace.sm2) {
            if inSplitDetail {
                SQIconButton("xmark", label: "Fermer la conversation", identifier: "conversation.close") { closeConversation() }
            } else {
                SQIconButton("chevron.left", label: "Retour", identifier: "conversation.back") { dismiss() }
            }

            // Avatar, nom et statut forment un seul élément VoiceOver : seule,
            // l'initiale masquée de l'avatar restait un texte non exposé. En
            // conversation chiffrée, l'explication reste dans le menu ⋯ et en
            // action VoiceOver.
            HStack(spacing: SQSpace.sm2) {
                ConversationAvatar(conversation: conversation, currentUserId: currentUserId, size: 38)
                    .overlay(alignment: .bottomTrailing) {
                        if let otherPresence {
                            Circle()
                                .fill(otherPresence.dotColor)
                                .frame(width: 12, height: 12)
                                .overlay { Circle().stroke(SQColor.bg, lineWidth: 2.5) }
                                .offset(x: 2, y: 2)
                        }
                    }
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        // Deux lignes, puis réduction : en très grand texte, le nom
                        // était coupé.
                        Text(conversationTitle)
                            .font(SQType.body(.semibold))
                            .foregroundStyle(SQColor.label)
                            .lineLimit(2)
                            .minimumScaleFactor(0.6)
                            .accessibilityIdentifier("conversation.title")
                        SQUserBadges(
                            badges: conversation.otherParticipantBadges(excluding: currentUserId),
                            size: 12
                        )
                    }
                    if otherPresence != nil || conversation.isGroup || otherLastSeenLabel != nil {
                        if let otherPresence {
                            Text(verbatim: otherPresence.label.lowercased())
                                .font(SQType.micro)
                                .foregroundStyle(otherPresence.inkColor)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                                .accessibilityIdentifier("conversation.status")
                        } else if !conversation.isGroup, let lastSeen = otherLastSeenLabel {
                            Text(verbatim: lastSeen)
                                .font(SQType.micro(.regular))
                                .foregroundStyle(SQColor.labelSecondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                                .accessibilityIdentifier("conversation.lastSeen")
                        } else {
                            Text("\(conversation.participants.count) membres")
                                .font(SQType.micro(.regular))
                                .foregroundStyle(SQColor.labelSecondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                                .accessibilityIdentifier("conversation.members")
                        }
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .modifier(PeerProfileAction(isEnabled: otherParticipantId != nil) { showPeerProfile = true })
            .modifier(EncryptionInfoAction(isEnabled: isE2EE) { showEncryptionInfo = true })
            .sqPresent(isPresented: $showEncryptionInfo) { SQGlossarySheet(term: .endToEndEncryption) }

            Spacer(minLength: SQSpace.sm)

            // CALL-SCOPE-17 : kill-switch de repli — masque toute initiation
            // d'appel quand SQFeatures.callsEnabled est false.
            // Une demande en aperçu ne sonne pas chez l'expéditeur (DM-REQ-1) : pas d'appel avant l'acceptation.
            if SQFeatures.callsEnabled && !isPreviewingRequest {
                SQMenu("Appeler") {
                    SQActionSection {
                        SQAction("Appel audio", systemImage: "phone.fill") { startCall(mode: "audio") }
                        SQAction("Appel vidéo", systemImage: "video.fill") { startCall(mode: "video") }
                    }
                } label: {
                    Image(systemName: "phone")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(canCall ? SQColor.label : SQColor.labelTertiary)
                        .frame(width: 44, height: 44)
                        .sqSurface(SQColor.chip, in: Circle())
                        .contentShape(Circle())
                }
                // CALL-OFFLINE-21 : grisé + désactivé hors-ligne (un appel
                // lancé sans réseau échouerait et ferait flasher l'écran). Bloqué
                // aussi : la barre du bas dit pourquoi.
                .disabled(!canCall)
                .accessibilityLabel("Appeler")
                .alert(
                    "Appel non chiffré de bout en bout",
                    isPresented: Binding(
                        get: { pendingTransportOnlyCall != nil },
                        set: { if !$0 { pendingTransportOnlyCall = nil } }
                    )
                ) {
                    Button("Appeler quand même") {
                        if let mode = pendingTransportOnlyCall { launchCall(mode: mode, endToEnd: false) }
                        pendingTransportOnlyCall = nil
                    }
                    Button("Annuler", role: .cancel) { pendingTransportOnlyCall = nil }
                } message: {
                    Text("Les messages de cette conversation restent chiffrés de bout en bout. L’appel, lui, ne l’est pas encore : il est protégé pendant le transport et passe par nos serveurs.")
                }
            }

            SQMenu(Text(verbatim: conversationTitle)) {
                SQActionSection {
                    if otherParticipantId != nil {
                        SQAction("Voir le profil", systemImage: "person.crop.circle") { showPeerProfile = true }
                    }
                    SQAction("Rechercher", systemImage: "magnifyingglass") { showSearch = true }
                    if !conversationIsV2 {
                        SQAction("Médias et fichiers", systemImage: "photo.on.rectangle") { showMedia = true }
                    }
                    if EncryptedConversationSurfaces.showsScheduledMessages(isV2: conversationIsV2, hasScheduled: hasScheduledMessages) {
                        SQAction("Messages programmés", systemImage: "clock") { showScheduled = true }
                    }
                    SQAction("Rappels", systemImage: "bell") { showReminders = true }
                    if !conversationIsV2 {
                        SQAction("Messages enregistrés", systemImage: "bookmark") { showSaved = true }
                    }
                }
                SQActionSection {
                    if isE2EE {
                        SQAction("Chiffrement", systemImage: "lock") { showEncryptionInfo = true }
                            .accessibilityIdentifier("conversation.encryption.info")
                    }
                    if SQFeatures.e2eeAutoLogEnabled, usesV2, let id = otherParticipantId {
                        SQAction("Code de sécurité", systemImage: "checkmark.shield") {
                            safetyCodePeer = SafetyNumberPeer(
                                userId: id, name: conversation.participants.first { $0.userId == id }?.user.name
                            )
                        }
                        .accessibilityIdentifier("conversation.safetyCode")
                    }
                    SQAction("Conversation protégée", systemImage: "lock.shield") { showProtection = true }
                        .accessibilityIdentifier("conversation.protection")
                }
                if conversation.isGroup || otherParticipantId != nil {
                    SQActionSection {
                        if conversation.isGroup {
                            SQAction("Réglages du groupe", systemImage: "person.3") { showGroupSettings = true }
                        }
                        if otherParticipantId != nil {
                            SQAction("Signaler le profil", systemImage: "flag", role: .destructive) { showReportUser = true }
                            if blockState.byMe {
                                SQAction("Débloquer", systemImage: "hand.raised.slash") { confirmsUnblock = true }
                            } else {
                                SQAction("Bloquer", systemImage: "hand.raised", role: .destructive) { confirmBlockOther = true }
                            }
                        }
                    }
                }
            } label: {
                SQIconButtonLabel(systemImage: "ellipsis")
            }
            .accessibilityLabel("Plus d’options")
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.sm)
        .sqClearsWindowCorner()
        .background {
            SQPageBarFill()
                .overlay(alignment: .bottom) { Rectangle().fill(SQColor.separator).frame(height: 1) }
                .ignoresSafeArea(edges: .top)
        }
    }

    /// Avatar de l'autre participant (1:1) pour la barre haute.
    private var typingParticipant: ConversationParticipant? {
        guard let typingUserId else { return nil }
        return conversation.participants.first { $0.userId == typingUserId }
    }

    /// Prénom de celui qui écrit, pour « Léa écrit… » en groupe.
    private var typingFirstName: String? {
        guard let name = typingParticipant?.user.displayName,
              let first = name.split(separator: " ").first.map(String.init), !first.isEmpty else { return nil }
        return first
    }

    private var otherParticipantAvatarURL: URL? {
        guard !conversation.isGroup else { return nil }
        // Sans repli sur le premier participant : ce peut être nous.
        return conversation.participants.first { $0.userId != currentUserId }?.user.avatarUrl
    }

    /// Présence de l'autre participant (1:1). `conversation` est figée à l'ouverture ; une fois la
    /// présence en direct connue, elle prend le relais, au statut que l'autre a réglé.
    private var otherPresence: SocialPresenceStatus? {
        guard !conversation.isGroup else { return nil }
        guard viewersKnown else { return conversation.otherPresence(excluding: currentUserId) }
        guard otherIsViewing else { return nil }
        let served = conversation.participants.first { $0.userId != currentUserId }?.presence?.status
        return [.away, .dnd].first { $0.rawValue == served?.lowercased() } ?? .online
    }

    /// « vu à 14:32 », « vu hier à 14:32 » ou « vu le 12 oct. » (1:1). Le serveur
    /// ne donne `lastSeenAt` que si l'autre l'autorise : nil, rien n'est affiché.
    private var otherLastSeenLabel: String? {
        guard !conversation.isGroup,
              let date = conversation.participants
                .first(where: { $0.userId != currentUserId })?.presence?.lastSeenAt,
              date <= Date().addingTimeInterval(60)
        else { return nil }
        let time = date.sqFormatted(date: .none)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return String(localized: "vu à \(time)") }
        if calendar.isDateInYesterday(date) { return String(localized: "vu hier à \(time)") }
        let day = date.sqFirstOfMonth(date.formatted(.dateTime.day().month(.abbreviated)))
        return String(localized: "vu le \(day)")
    }

    // MARK: Composer

    private var composer: some View {
        VStack(spacing: 0) {
            if let replyTarget {
                quoteBar(
                    title: replyTitle(for: replyTarget),
                    text: quotePreview(for: replyTarget)
                ) { self.replyTarget = nil }
            }
            if let editTarget {
                quoteBar(title: "Modifier le message", text: displayedContent(for: editTarget)) {
                    self.editTarget = nil
                    restoreComposerAfterEdit()
                }
            }
            if ephemeralEnabled {
                HStack(spacing: SQSpace.xs) {
                    Image(systemName: "timer").font(.system(size: 11)).accessibilityHidden(true)
                    Text(ephemeralTTL == 86_400
                         ? String(localized: "Messages éphémères · disparaissent après 24 h")
                         : String(localized: "Messages éphémères · disparaissent après \(ProtectedConversationSheet.durationLabel(ephemeralTTL))"))
                        .font(SQType.micro)
                        .foregroundStyle(SQColor.accentInk)
                    Spacer(minLength: SQSpace.sm)
                    Button { ephemeralEnabled = false } label: {
                        Text("Désactiver")
                            .font(SQType.micro.weight(.semibold))
                            .foregroundStyle(SQColor.accentInk)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .foregroundStyle(SQColor.brandRed)
                .padding(.horizontal)
                .padding(.top, SQSpace.sm)
                .transition(.opacity)
            }
            if !stagedAttachments.isEmpty, editTarget == nil {
                StagedAttachmentsTray(items: stagedAttachments) { id in
                    withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) {
                        stagedAttachments.removeAll { $0.id == id }
                    }
                }
            }
            MessageComposerBar(
                canSend: canSend,
                isSending: isSending,
                isSharingLocation: isSharingLocation,
                isE2EE: isE2EE,
                canSchedule: EncryptedConversationSurfaces.allowsScheduling(isV2: conversationIsV2),
                canLiveShare: EncryptedConversationSurfaces.allowsLiveShare(isE2EE: isE2EE, isV2: conversationIsV2),
                isEditing: editTarget != nil,
                hasStagedAttachments: !stagedAttachments.isEmpty && editTarget == nil,
                encryptedMedia: usesV2,
                seedText: composerSeed,
                seedToken: composerSeedToken,
                focusToken: composerFocusToken,
                ephemeralEnabled: $ephemeralEnabled,
                ephemeralSeconds: ephemeralSeconds,
                onTyping: { newValue in
                    // Le texte d'un message qu'on modifie n'est pas un brouillon.
                    if editTarget == nil { draftAutosaver?.textChanged(newValue) }
                    guard !newValue.isEmpty, canSend else { return }
                    signalTypingIfNeeded()
                },
                onSend: { text in Task { await send(text) } },
                onPoll: { showNewPoll = true },
                onSchedule: { text in
                    // Un envoi programmé ne porte qu'un texte (et sa citation) : une pièce en attente
                    // resterait dans le plateau, hors de l'envoi. On le dit avant, tout reste en place.
                    guard stagedAttachments.isEmpty else {
                        showActionError(String(localized: "Une pièce jointe en attente ne peut pas être programmée. Retire-la pour programmer le texte."))
                        Haptics.error()
                        return
                    }
                    scheduleSeed = ScheduleSeed(text: text, replyToId: replyTarget?.id)
                },
                // Coordonnées précises et adresse : un mauvais choix dans le menu
                // suffisait à les envoyer (AF-MSG-09).
                onShareLocation: { confirmsLocationShare = true },
                onLiveShare: { showLiveShare = true },
                onPickPhotos: { items, caption in Task { await sendPhotos(items, caption: caption) } },
                onPickFile: { url, caption in Task { await sendFile(at: url, caption: caption) } },
                onFilesUnavailable: { showFilesUnavailable() },
                onPaste: { Task { await pasteFromClipboard() } },
                onEditLast: { beginEditOfLastOwnMessage() },
                onCapturePhoto: { data, caption in Task { await sendCapturedPhoto(data, caption: caption) } },
                onVoiceNote: { url, duration in Task { await sendVoiceNote(url: url, duration: duration) } },
                mentionSuggestions: mentionSuggestionProvider,
                conversationID: conversation.id, split: inSplitDetail
            )
            .onChangeCompat(of: stagedAttachments) { _, items in continuity?.stagedAttachments = items }
        }
        .background {
            SQPageBarFill()
                .overlay(alignment: .top) { Rectangle().fill(SQColor.separator).frame(height: 1) }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    /// « N nouveaux messages » au-dessus du premier message reçu depuis la dernière lecture (M05).
    @ViewBuilder
    private func unreadDividerRow(_ divider: UnreadDivider) -> some View {
        // Les traits prennent ce que le texte laisse : à parts égales, il passait à la ligne.
        HStack(spacing: SQSpace.sm) {
            Rectangle().fill(SQColor.accentInk.opacity(0.35)).frame(height: 1).layoutPriority(-1)
            if divider.count == 1 {
                Text("1 nouveau message")
                    .font(SQType.micro.weight(.semibold))
                    .foregroundStyle(SQColor.accentInk)
            } else {
                Text("\(divider.count) nouveaux messages")
                    .font(SQType.micro.weight(.semibold))
                    .foregroundStyle(SQColor.accentInk)
            }
            Rectangle().fill(SQColor.accentInk.opacity(0.35)).frame(height: 1).layoutPriority(-1)
        }
        .padding(.vertical, SQSpace.sm)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("conversation.unreadDivider")
    }

    /// Boutons invisibles qui portent les raccourcis du clavier de l'iPad. Le raccourci ⌘N
    /// (nouveau message) est global et déjà en place.
    private var keyboardShortcutButtons: some View {
        ZStack {
            Button("") { showSearch = true }
                .keyboardShortcut("f", modifiers: .command)
            Button("") { handleEscape() }
                .keyboardShortcut(.cancelAction)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Échap : ferme d'abord la citation ou la modification en cours, puis la conversation.
    private func handleEscape() {
        if editTarget != nil {
            editTarget = nil
            restoreComposerAfterEdit()
        } else if replyTarget != nil {
            replyTarget = nil
        } else {
            closeConversation()
        }
    }

    /// ↑ dans un champ vide : modifie le dernier message envoyé (texte seulement).
    private func beginEditOfLastOwnMessage() {
        guard let currentUserId, editTarget == nil,
              !isE2EE || usesV2, canSend,
              let last = messages.last(where: { $0.senderId == currentUserId && textOnlyContent(for: $0) != nil }),
              EncryptedConversationSurfaces.allowsAuthorMutation(createdAt: last.createdAt, isV2: usesV2),
              let text = textOnlyContent(for: last) else { return }
        replyTarget = nil
        editTarget = last
        seedComposer(text)
        composerFocusToken &+= 1
    }

    /// Les notes vocales du fil, dans l'ordre, pour enchaîner la suivante (M15).
    private func registerVoiceSequence() {
        guard let currentUserId else { return }
        var items: [VoiceNotePlayer.SequenceItem] = []
        var previousWasVoice = false
        for message in messages {
            if let attachment = message.attachments.first(where: { isAudioAttachment($0) && $0.url != nil }),
               let url = attachment.url, let key = attachment.id {
                items.append(.init(
                    key: key, remoteURL: url,
                    incoming: message.senderId != currentUserId, followsPrevious: previousWasVoice
                ))
                previousWasVoice = true
            } else {
                previousWasVoice = false
            }
        }
        VoiceNotePlayer.shared.sequence = items
    }

    /// Texte seul d'un message envoyé ou reçu (ni carte, ni position, ni sondage, ni pièce jointe),
    /// lisible par cet appareil. `nil` pour tout le reste, y compris le cadenas d'un message
    /// chiffré pas encore déchiffré.
    private func textOnlyContent(for message: MessageItem) -> String? {
        guard message.deletedAt == nil, !message.id.hasPrefix("local-"),
              message.attachments.isEmpty,
              shareCard(for: message) == nil,
              location(for: message) == nil,
              pollsByMessageId[message.id] == nil else { return nil }
        if message.isEncrypted && !isReadableV2(message) && decryptedMessages[message.id] == nil { return nil }
        let text = displayedContent(for: message)
        return text.isEmpty ? nil : text
    }

    private func forwardableMedia(for message: MessageItem) -> E2EEAutoContentR17.Body? {
        guard usesV2, message.deletedAt == nil, !message.id.hasPrefix("local-"), v2Cards[message.id] == nil else { return nil }
        let caption = displayedContent(for: message)
        return E2EEAutoMediaRef.forwardBody(of: message.attachments, caption: caption, media: v2Media)
    }

    /// Fichiers et vidéos : pas encore dans une conversation chiffrée (la route des pièces jointes ne les chiffre pas).
    private func showFilesUnavailable() {
        showActionError(String(localized: "Les fichiers et les vidéos ne sont pas encore disponibles dans une conversation chiffrée : seul le texte l’est."))
        Haptics.error()
    }

    /// Clé « Répondre à %@ » : le titre construit en `String` cherchait
    /// « Répondre à Alice » dans le catalogue et restait en français.
    private func replyTitle(for message: MessageItem) -> LocalizedStringKey {
        if let name = message.sender?.displayName { return "Répondre à \(name)" }
        return "Répondre au message"
    }

    /// Citation au-dessus du champ (réponse ou modification) : carte avec un
    /// liseré carmin et une croix ronde.
    private func quoteBar(title: LocalizedStringKey, text: String, onClose: @escaping () -> Void) -> some View {
        HStack(spacing: SQSpace.sm2) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(SQColor.brandRed)
                .frame(width: 3, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(SQType.micro)
                    .foregroundStyle(SQColor.accentInk)
                Text(text)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .sqSingleLine()
            }
            Spacer(minLength: SQSpace.sm)
            Button { onClose() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(SQColor.label)
                    .frame(width: 28, height: 28)
                    .sqGlassFill(SQColor.chip, in: Circle(), interactive: false)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fermer")
        }
        .padding(.leading, SQSpace.sm2)
        .padding(.vertical, 2)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        .padding(.horizontal, SQSpace.md)
        .padding(.top, SQSpace.sm)
    }

    // MARK: Bulles

    private func messageBubble(_ message: MessageItem, isGroupStart: Bool = true, isGroupEnd: Bool = true, showsTime: Bool = true) -> some View {
        let mine = (message.senderId == currentUserId)
        let reactions = reactionSummaries(for: message)
        let photoOnly = isPhotoOnlyMessage(message)
        return HStack(alignment: .bottom, spacing: SQSpace.sm) {
            if mine { Spacer(minLength: 72) }
            // Avatar de l'expéditeur : uniquement sur le DERNIER message d'une
            // série entrante ; les autres bulles réservent la largeur pour
            // l'alignement.
            if !mine {
                if isGroupEnd {
                    SQAvatar(url: message.sender?.avatarUrl, name: message.sender?.displayName ?? "?", size: 26)
                        .accessibilityHidden(true)
                } else {
                    Color.clear.frame(width: 26, height: 1)
                }
            }
            VStack(alignment: mine ? .trailing : .leading, spacing: SQSpace.xs) {
                bubbleBody(for: message, mine: mine, isGroupStart: isGroupStart, showsTime: showsTime, photoOnly: photoOnly, reactions: reactions)
                if sendStatus[message.id] == .failed {
                    failedRetryRow(for: message)
                } else if queuedSends.contains(message.id) {
                    discardUnsentButton(for: message)
                }
                threadReplyBadge(for: message)
            }
            if !mine { Spacer(minLength: 72) }
        }
        // Glisser la rangée vers la droite répond au message (seulement s'il existe côté serveur).
        .modifier(SwipeToReply(isEnabled: !message.id.hasPrefix("local-") && message.deletedAt == nil) {
            beginReply(to: message)
        })
    }

    /// Corps de bulle : contenu classique (texte/carte/sondage/fichier), photo
    /// seule (la photo EST la bulle) ou publication partagée seule (la carte
    /// EST la bulle — pas de cadre brique/surface autour), avec les réactions
    /// posées dans une capsule sur le coin haut de la bulle.
    private func bubbleBody(for message: MessageItem, mine: Bool, isGroupStart: Bool, showsTime: Bool, photoOnly: Bool, reactions: [MessageReactionSummary]) -> some View {
        let isLocal = message.id.hasPrefix("local-")
        return bubbleContent(for: message, mine: mine, isGroupStart: isGroupStart, showsTime: showsTime, photoOnly: photoOnly)
        // Double tap : ❤️, ou le retire s'il est déjà de moi. Simultané pour ne pas retarder
        // les appuis simples des liens, photos et sondages ; en conversation chiffrée,
        // seulement si les réactions y sont chiffrées (SOC-07, D.16).
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                Haptics.light()
                Task { await toggleReaction(message: message, emoji: "❤️") }
            },
            including: reactionsAllowed && message.deletedAt == nil && !isLocal ? .all : .subviews
        )
        .overlay(alignment: mine ? .topLeading : .topTrailing) {
            reactionChips(for: message, summaries: reactions)
        }
        // Appui long : présentation façon iMessage (bulle soulevée, réactions, actions)
        // à la place du menu contextuel système (choix d'Alexandre, 09/11).
        .modifier(MessageLongPress(isEnabled: true) {
            openFocus(message, mine: mine, isGroupStart: isGroupStart, showsTime: showsTime, photoOnly: photoOnly)
        })
        // Cadre global de la bulle, lu seulement à l'appui long (registre non observé) ;
        // mesuré hors de l'enfoncement pour garder la taille réelle.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { [bubbleFrames] frame in
            bubbleFrames.frames[message.id] = frame
        }
        // Pendant la présentation, la copie soulevée remplace la bulle ; désactivée,
        // la bulle n'actionne pas au relâcher le bouton sous le doigt (publication, photo).
        .opacity(focusedMessage?.id == message.id ? 0 : 1)
        .disabled(focusedMessage?.id == message.id)
        .accessibilityActions {
            ForEach(messageActions(for: message, mine: mine)) { action in
                Button(action: action.perform) { action.title }
            }
        }
        .padding(.top, reactions.isEmpty ? 0 : 16)
    }

    /// Contenu seul de la bulle : partagé par la liste et par la copie soulevée de l'appui long.
    @ViewBuilder
    private func bubbleContent(for message: MessageItem, mine: Bool, isGroupStart: Bool, showsTime: Bool, photoOnly: Bool) -> some View {
        Group {
            // L'ombre reste sur la photo et la carte seules ; une bulle de texte n'en a plus
            // (un calque d'ombre par bulle coûtait cher au défilement).
            if photoOnly {
                attachmentsView(for: message, mine: mine, standalone: true)
                    .sqShadowSoft()
            } else if let embed = sharedPostEmbedTarget(for: message) {
                standaloneSharedPostEmbed(message: message, card: embed.card, postId: embed.postId, mine: mine, isGroupStart: isGroupStart, showsTime: showsTime)
                    .sqShadowSoft()
            } else if let emoji = jumboEmoji(for: message) {
                jumboEmojiBubble(emoji, message: message, mine: mine, isGroupStart: isGroupStart, showsTime: showsTime)
            } else {
                classicBubble(for: message, mine: mine, isGroupStart: isGroupStart, showsTime: showsTime)
            }
        }
        .opacity(sendStatus[message.id] == .sending ? 0.7 : 1)
        .sqAnimation(SQMotion.fast, value: sendStatus[message.id])
    }

    /// Message qui n'est QU'un partage de publication (embed interactif) :
    /// rendu sans fond de bulle — la carte est la bulle. On garde le chemin
    /// classique pour les messages supprimés, sans id de post ou en mode démo.
    private func sharedPostEmbedTarget(for message: MessageItem) -> (card: ShareCardData, postId: String)? {
        guard message.deletedAt == nil,
              !AppEnvironment.usesDemoData,
              let card = shareCard(for: message),
              let postId = card.socialPostId else { return nil }
        return (card, postId)
    }

    private func standaloneSharedPostEmbed(
        message: MessageItem,
        card: ShareCardData,
        postId: String,
        mine: Bool,
        isGroupStart: Bool,
        showsTime: Bool
    ) -> some View {
        VStack(alignment: mine ? .trailing : .leading, spacing: SQSpace.xs) {
            if !mine, conversation.isGroup, isGroupStart, let name = message.sender?.displayName {
                Text(name)
                    .font(SQType.micro)
                    .foregroundStyle(SQColor.labelSecondary)
            }
            SharedPostEmbedBubble(
                card: card,
                postId: postId,
                mine: mine,
                standalone: true,
                service: services.feed,
                store: sharedPosts,
                onComment: { item in
                    lastSharedPostKey = postId
                    sharedPostComments = SharedPostCommentsTarget(id: postId, backendPostId: item.backendPostId)
                },
                onOpen: { item in
                    lastSharedPostKey = postId
                    sharedPostDetail = SharedPostDetailTarget(id: postId, item: item)
                }
            )
            // Heure discrète sous la carte (la carte n'a pas de zone méta).
            HStack(spacing: SQSpace.xs) {
                if showsTime, let created = message.createdAt {
                    Text(created, format: .dateTime.hour().minute())
                }
                if message.editedAt != nil { Text("modifié") }
            }
            .font(SQType.micro(.regular))
            .foregroundStyle(SQColor.labelSecondary)
            .accessibilityIdentifier("message.time")
        }
    }

    /// Message fait de 1 à 3 emojis seulement, sans citation, pièce jointe ni carte :
    /// il s'affiche en grand, sans fond de bulle, comme dans Messages.
    private func jumboEmoji(for message: MessageItem) -> EmojiOnlyText? {
        guard message.deletedAt == nil,
              message.replyToId == nil,
              message.attachments.isEmpty,
              pendingAttachmentSends[message.id] == nil,
              transcriptions[message.id]?.isEmpty ?? true,
              pollsByMessageId[message.id] == nil,
              shareCard(for: message) == nil,
              location(for: message) == nil else { return nil }
        return EmojiOnlyText(displayedContent(for: message))
    }

    private func jumboEmojiBubble(_ emoji: EmojiOnlyText, message: MessageItem, mine: Bool, isGroupStart: Bool, showsTime: Bool) -> some View {
        VStack(alignment: mine ? .trailing : .leading, spacing: SQSpace.xs) {
            if !mine, conversation.isGroup, isGroupStart, let name = message.sender?.displayName {
                Text(name)
                    .font(SQType.micro)
                    .foregroundStyle(SQColor.labelSecondary)
            }
            JumboEmojiText(emoji: emoji)
                .accessibilityIdentifier("message.text")
            // Heure discrète sous les emojis, comme sous une carte : pas de bulle pour la porter.
            let showsMeta = (showsTime && message.createdAt != nil)
                || message.expiresAt != nil || message.editedAt != nil
                || sendStatus[message.id] == .sending
            if showsMeta {
                HStack(spacing: SQSpace.xs) {
                    if showsTime, let created = message.createdAt {
                        Text(created, format: .dateTime.hour().minute())
                            .accessibilityIdentifier("message.time")
                    }
                    if message.expiresAt != nil {
                        Image(systemName: "timer")
                            .font(.system(size: 11))
                            .accessibilityLabel("Message éphémère")
                    }
                    if message.editedAt != nil {
                        Text("modifié")
                            .accessibilityIdentifier("message.time.edited")
                    }
                    sendStatusIndicator(for: message)
                }
                .font(SQType.micro(.regular))
                .foregroundStyle(SQColor.labelSecondary)
            }
        }
        .padding(.horizontal, SQSpace.xs2)
        .modifier(SpokenBubble(summary: spokenTextSummary(for: message, mine: mine, card: nil), interactive: false))
    }

    private func classicBubble(for message: MessageItem, mine: Bool, isGroupStart: Bool, showsTime: Bool) -> some View {
            let card = shareCard(for: message)
            let site = siteShare(for: message, hasCard: card != nil)
            let speedtestV1 = site == nil ? speedtestShareV1(for: message, hasCard: card != nil) : nil
            // Contenu interactif dans la bulle (embed de publication, photo
            // tappable) : on garde les éléments d'accessibilité séparés
            // (.contain) pour que VoiceOver atteigne les boutons ; sinon la
            // bulle reste UN élément combiné, comme avant.
            let hasInteractiveContent =
                (card?.socialPostId != nil && !AppEnvironment.usesDemoData)
                || message.attachments.contains { $0.url != nil && isImageAttachment($0) }
                // Aperçu d'un lien : VoiceOver doit pouvoir l'ouvrir.
                || (!isE2EE && message.deletedAt == nil && displayedContent(for: message).contains("http"))
                // Citation de repli « Message d’origine » : un bouton.
                || (message.replyToId != nil && message.deletedAt == nil && quotedMessage(for: message) == nil)
                // Site partagé : la carte entière est un bouton, qui porte son propre libellé.
                || site != nil
            let spokenSummary = spokenTextSummary(for: message, mine: mine, card: card)
            return VStack(alignment: mine ? .trailing : .leading, spacing: SQSpace.xs + 1) {
                if !mine, conversation.isGroup, isGroupStart, let name = message.sender?.displayName {
                    Text(name)
                        .font(SQType.micro)
                        .foregroundStyle(SQColor.labelSecondary)
                }
                if let quoted = quotedMessage(for: message) {
                    // Tap sur la citation → saut animé + surbrillance du message d'origine.
                    Button {
                        jumpToQuoted(quoted)
                    } label: {
                        BubbleQuote(mine: mine) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(quoted.sender?.displayName ?? String(localized: "Message"))
                                    .font(SQType.micro)
                                Text(quotePreview(for: quoted))
                                    .font(SQType.caption)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                } else if let replyToId = message.replyToId, message.deletedAt == nil {
                    // Message d'origine plus ancien que les pages chargées : la citation
                    // charge l'historique jusqu'à lui au toucher.
                    Button {
                        Haptics.selection()
                        handleSearchSelection(replyToId)
                    } label: {
                        BubbleQuote(mine: mine, minHeight: 44) {
                            Text("Message d’origine")
                                .font(SQType.micro)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Charge le message d’origine")
                }
                attachmentsView(for: message, mine: mine)
                if let pendingAttachment = pendingAttachmentSends[message.id] {
                    pendingAttachmentRow(pendingAttachment, mine: mine, localId: message.id)
                }
                if message.deletedAt != nil {
                    Text("Message supprimé")
                        .font(SQType.caption.italic())
                        .foregroundStyle(mine ? SQColor.onInk : SQColor.labelSecondary)
                } else if let shareCard = card {
                    // Partage envoyé par Android (publication / signal / speedtest / session…).
                    // La publication (`social_post`) est testée EN PREMIER car elle peut
                    // aussi porter une mesure : elle se rend en publication réelle
                    // interactive (embed) quand l'id du post est connu, sinon en
                    // carte compacte statique.
                    if let postId = shareCard.socialPostId, !AppEnvironment.usesDemoData {
                        SharedPostEmbedBubble(
                            card: shareCard,
                            postId: postId,
                            mine: mine,
                            service: services.feed,
                            store: sharedPosts,
                            onComment: { item in
                                lastSharedPostKey = postId
                                sharedPostComments = SharedPostCommentsTarget(id: postId, backendPostId: item.backendPostId)
                            },
                            onOpen: { item in
                                lastSharedPostKey = postId
                                sharedPostDetail = SharedPostDetailTarget(id: postId, item: item)
                            }
                        )
                    } else if shareCard.kind.lowercased() == "social_post" {
                        SharedPostCardBubble(
                            card: shareCard, mine: mine,
                            onOpenPost: v2Cards[message.id].map { card in { openEncryptedCardPost(card.postId) } }
                        )
                    } else if let signal = shareCard.signal {
                        SignalCardBubble(card: shareCard, signal: signal, mine: mine)
                    } else {
                        ShareCardBubble(card: shareCard, mine: mine)
                    }
                } else if let location = location(for: message) {
                    LocationBubble(location: location, mine: mine)
                } else if let poll = pollsByMessageId[message.id] {
                    PollBubble(
                        poll: poll,
                        mine: mine,
                        canClose: pollCanClose(poll),
                        allowsClearingVote: usesV2,
                        onVote: { ids in Task { await vote(messageId: message.id, pollId: poll.pollId, optionIds: ids) } },
                        onClose: { Task { await closePoll(messageId: message.id, pollId: poll.pollId) } }
                    )
                } else if let speedtestV1 {
                    // Speedtest partagé en share-text v1 (« SQ speedtest 1 »), clair ou
                    // déchiffré : le texte brut reste copiable par le menu contextuel.
                    SpeedtestShareTextBubble(card: speedtestV1, mine: mine)
                } else if let site {
                    // Site partagé en texte (P2-47), clair ou déchiffré : le texte brut
                    // reste copiable par le menu contextuel.
                    SiteShareCardBubble(card: site, mine: mine) { siteId, market in
                        router.route(toSite: siteId, market: market)
                    }
                } else {
                    let text = displayedContent(for: message)
                    if !text.isEmpty {
                        bubbleText(text, id: message.id, mine: mine)
                        // Aperçu lu par le serveur : jamais dans une conversation chiffrée.
                        if !isE2EE, message.deletedAt == nil, text.contains("http") {
                            MessageLinkPreview(text: text, mine: mine)
                        }
                    }
                    if let transcription = transcriptions[message.id], !transcription.isEmpty {
                        transcriptionView(transcription, mine: mine)
                    }
                }
                // Heure en 12 pt et encre pleine : à 10,5 pt et 60 % d'opacité,
                // elle passait sous le contraste AA (SOC-31, TRX-12).
                // Dans une série, l'heure ne figure que sur le dernier message ; un pied
                // vide garderait l'espacement de la pile sous la bulle.
                let hasMeta = (showsTime && message.createdAt != nil)
                    || (message.deletedAt == nil && (message.expiresAt != nil || message.editedAt != nil))
                    || sendStatus[message.id] == .sending
                if hasMeta {
                    HStack(spacing: SQSpace.xs) {
                        if showsTime, let created = message.createdAt {
                            Text(created, format: .dateTime.hour().minute())
                                .font(SQType.micro(.regular))
                                .foregroundStyle(mine ? SQColor.onInk : SQColor.labelSecondary)
                                .accessibilityIdentifier("message.time")
                        }
                        if message.expiresAt != nil && message.deletedAt == nil {
                            Image(systemName: "timer")
                                .font(.system(size: 11))
                                .foregroundStyle(mine ? SQColor.onInk : SQColor.labelSecondary)
                                .accessibilityLabel("Message éphémère")
                        }
                        if message.editedAt != nil && message.deletedAt == nil {
                            Text("modifié")
                                .font(SQType.micro(.regular))
                                .foregroundStyle(mine ? SQColor.onInk : SQColor.labelSecondary)
                                .accessibilityIdentifier("message.time.edited")
                        }
                        sendStatusIndicator(for: message)
                    }
                }
            }
            .padding(.vertical, MessageBubbleMetrics.verticalPadding)
            .padding(.horizontal, MessageBubbleMetrics.horizontalPadding)
            .background(mine ? SQColor.label : SQColor.surface, in: bubbleShape(mine: mine, first: isGroupStart))
            // En OLED, bulle reçue et fond sont noirs : le liseré des cartes
            // la détache (SOC-26). Transparent hors OLED.
            .overlay {
                if !mine { bubbleShape(mine: false, first: isGroupStart).stroke(SQOledPalette.cardStroke, lineWidth: 1) }
            }
            .modifier(SpokenBubble(summary: spokenSummary, interactive: hasInteractiveContent))
    }

    /// Texte d'une bulle ; les liens y sont cliquables. La sélection libre n'est pas activée
    /// sur le texte : elle prendrait l'appui long au menu contextuel (« Sélectionner le texte »).
    @ViewBuilder
    private func bubbleText(_ text: String, id: String, mine: Bool) -> some View {
        if let linked = renderCache.linkedText(text, id: id) {
            Text(linked)
                .font(SQType.body)
                .foregroundStyle(mine ? SQColor.onInk : SQColor.label)
                .tint(mine ? SQColor.onInk : SQColor.accentInk)
                .accessibilityIdentifier("message.text")
        } else {
            Text(text)
                .font(SQType.body)
                .foregroundStyle(mine ? SQColor.onInk : SQColor.label)
                .accessibilityIdentifier("message.text")
        }
    }

    /// Photo, fichier ou note vocale pas encore partie : miniature de la photo (avec un voile
    /// et un indicateur pendant l'envoi), sinon la bulle dit ce qu'elle porte ; la légende suit.
    @ViewBuilder
    private func pendingAttachmentRow(_ attachment: PendingAttachmentSend, mine: Bool, localId: String) -> some View {
        let kind = attachment.kind.uppercased()
        if kind == "IMAGE", let data = attachment.data, let thumbnail = PendingThumbnailCache.image(for: localId, data: data) {
            Image(uiImage: thumbnail)
                .resizable()
                .scaledToFill()
                .frame(width: 140, height: 140)
                .clipShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                .overlay {
                    if sendStatus[localId] == .sending {
                        RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous)
                            .fill(SQColor.label.opacity(0.35))
                            .overlay { SQSpinner().tint(SQColor.onInk) }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(sendStatus[localId] == .sending ? "Photo en cours d’envoi" : "Photo non envoyée")
                .accessibilityIdentifier("message.pendingAttachment")
        } else {
            Label {
                switch kind {
                case "AUDIO": Text("Note vocale")
                case "FILE": Text(verbatim: attachment.filename)
                default: Text("Photo")
                }
            } icon: {
                Image(systemName: kind == "AUDIO" ? "waveform" : (kind == "FILE" ? "doc" : "photo"))
            }
            .font(SQType.subhead(.semibold))
            .foregroundStyle(mine ? SQColor.onInk : SQColor.label)
            .frame(minWidth: 120, alignment: .leading)
            .accessibilityIdentifier("message.pendingAttachment")
        }
    }

    /// Ce que VoiceOver lit pour une bulle de texte : qui a écrit, le texte,
    /// puis l'heure. En conversation à deux, l'expéditeur n'était jamais
    /// annoncé (SOC-31). `nil` pour les contenus riches (carte, sondage,
    /// citation, pièce jointe), qui gardent leurs propres éléments.
    private func spokenTextSummary(for message: MessageItem, mine: Bool, card: ShareCardData?) -> String? {
        guard card == nil,
              message.attachments.isEmpty,
              quotedMessage(for: message) == nil,
              location(for: message) == nil,
              pollsByMessageId[message.id] == nil else { return nil }
        let sender = mine ? String(localized: "Toi") : (message.sender?.displayName ?? MemberIdentity.someone)
        let body = message.deletedAt != nil ? String(localized: "Message supprimé") : displayedContent(for: message)
        var parts = [String(localized: "\(sender) : \(body)")]
        if let transcription = transcriptions[message.id], !transcription.isEmpty { parts.append(transcription) }
        if let created = message.createdAt { parts.append(created.formatted(.dateTime.hour().minute())) }
        if message.deletedAt == nil {
            if message.editedAt != nil { parts.append(String(localized: "modifié")) }
            if message.expiresAt != nil { parts.append(String(localized: "Message éphémère")) }
        }
        if sendStatus[message.id] == .sending {
            parts.append(queuedSends.contains(message.id) ? String(localized: "En attente") : String(localized: "Envoi en cours"))
        }
        return parts.joined(separator: ", ")
    }

    /// Capsules de réactions posées, regroupées par emoji, chevauchant le bas de
    /// la bulle. Tap = toggle de MA réaction. Ma réaction = capsule teintée accent.
    @ViewBuilder
    /// Réactions façon iMessage (choix d'Alexandre, 09/11) : une seule petite bulle
    /// posée sur le coin HAUT de la bulle, côté opposé à l'auteur, découpée par un
    /// liseré couleur du fond. Chaque emoji reste touchable (ajouter ou retirer) ;
    /// le mien est posé sur un rond teinté, le total s'affiche si quelqu'un d'autre
    /// a réagi pareil.
    private func reactionChips(for message: MessageItem, summaries: [MessageReactionSummary]) -> some View {
        if !summaries.isEmpty {
            let fromMe = message.senderId == currentUserId
            let total = summaries.reduce(0) { $0 + $1.count }
            HStack(spacing: 0) {
                ForEach(summaries) { reaction in
                    let canToggle = canToggleReaction(mine: reaction.mine)
                    Button {
                        Haptics.selection()
                        Task { await toggleReaction(message: message, emoji: reaction.emoji) }
                    } label: {
                        AnimatedReactionEmoji(
                            emoji: reaction.emoji, size: 15,
                            burst: reactionBursts["\(message.id)|\(reaction.emoji)"],
                            count: reaction.count
                        )
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(reaction.mine ? SQColor.brandRed.opacity(0.16) : .clear))
                            // Zone tactile de 44 pt sans grossir la bulle de réaction.
                            .padding(9)
                            .contentShape(Rectangle())
                            .padding(-9)
                    }
                    .buttonStyle(.plain)
                    // Pas de `.disabled` : il grisait la réaction (pâle en conversation
                    // chiffrée, 09/11). Sans réaction possible, la pastille se lit sans se toucher.
                    .allowsHitTesting(canToggle)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.2).combined(with: .opacity))
                    .accessibilityLabel(reaction.mine
                        ? String(localized: "Réaction \(reaction.emoji) : \(reaction.count), dont la tienne")
                        : String(localized: "Réaction \(reaction.emoji) : \(reaction.count)"))
                    .accessibilityHint(!canToggle ? Text(verbatim: "")
                        : reaction.mine ? Text("Toucher pour retirer ta réaction") : Text("Toucher pour réagir aussi"))
                    .accessibilityRemoveTraits(canToggle ? [] : .isButton)
                }
                if total > summaries.count {
                    Text("\(total)")
                        .font(SQType.micro)
                        .foregroundStyle(SQColor.labelSecondary)
                        .monospacedDigit()
                        .padding(.horizontal, 3)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
            .background {
                Capsule(style: .continuous)
                    .fill(SQColor.surface)
                    .overlay(Capsule(style: .continuous).strokeBorder(SQColor.bg, lineWidth: 2))
            }
            .sqShadowSoft()
            // À cheval sur le coin haut, débordant vers l'extérieur.
            .offset(x: fromMe ? -14 : 14, y: -18)
            // Entrée d'un petit rebond depuis le coin (ressort `bouncy` de l'appel).
            .transition(reduceMotion ? .opacity : .scale(scale: 0.2, anchor: fromMe ? .topLeading : .topTrailing).combined(with: .opacity))
        }
    }

    /// Entrée d'une bulle : elle monte un peu, grandit depuis son coin et apparaît
    /// (Reduce Motion : simple fondu). Le retrait reste un fondu.
    private func rowTransition(mine: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .offset(y: 18)
                .combined(with: .scale(scale: 0.92, anchor: mine ? .bottomTrailing : .bottomLeading))
                .combined(with: .opacity),
            removal: .opacity
        )
    }

    /// Garde le bas du fil à l'écran, une fois sa nouvelle hauteur posée : demandé dans la foulée du
    /// changement, le défilement visait le bas d'avant et coupait le message arrivé (25/12).
    private func followBottom(_ proxy: ScrollViewProxy, _ animation: Animation?) {
        Task { @MainActor in
            withAnimation(animation.flatMap { SQMotion.resolve($0, reduceMotion) }) { proxy.scrollTo(Self.bottomRowId, anchor: .bottom) }
        }
    }

    /// Des messages reçus ajoutés en bas, sans rien retirer ni ajouter en tête :
    /// ils entrent animés. Tout autre changement (ouverture, bulle locale remplacée
    /// par celle du serveur, page plus ancienne) reste immédiat, sans doublon visible.
    private func setMessagesAnimatingArrivals(_ next: [MessageItem]) {
        let previous = messages
        let newIds = Set(next.map(\.id))
        let arrivals = !previous.isEmpty && previous.first?.id == next.first?.id
            && previous.last?.id != next.last?.id
            && previous.allSatisfy { newIds.contains($0.id) }
            && next.last.map { $0.senderId != currentUserId && !$0.id.hasPrefix("local-") } == true
        if arrivals {
            withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { messages = next }
        } else {
            messages = next
        }
    }

    /// Statut d'envoi optimiste dans la ligne méta (MSG-API-01). En cours :
    /// spinner discret (la bulle passe aussi à 0.7 d'opacité). L'échec est porté
    /// par `failedRetryRow`, SOUS la bulle (le danger sur fond encre serait illisible).
    @ViewBuilder
    private func sendStatusIndicator(for message: MessageItem) -> some View {
        if sendStatus[message.id] == .sending {
            if networkPath.isOnline, queuedSends.contains(message.id) {
                // La reprise le renverra seule (QA-066) : pas un spinner qui tourne des minutes.
                Label("En attente", systemImage: "clock")
                    .font(SQType.micro(.regular))
                    .foregroundStyle(SQColor.onInk)
                    .accessibilityIdentifier("message.queued")
            } else if networkPath.isOnline {
                SQSpinner()
                    .controlSize(.mini)
                    .tint(SQColor.onInk.opacity(0.8))
                    .accessibilityLabel("Envoi en cours")
            } else {
                // Hors connexion, l'envoi attend le réseau : pas un spinner qui tourne sans fin (U02).
                Label("En attente de connexion", systemImage: "wifi.slash")
                    .font(SQType.micro(.regular))
                    .foregroundStyle(SQColor.onInk)
                    .accessibilityIdentifier("message.waitingForNetwork")
            }
        }
    }

    /// Échec d'envoi : capsule dangerSoft sous la bulle, tappable pour rejouer
    /// l'envoi (même Idempotency-Key, donc sans doublon serveur).
    private func failedRetryRow(for message: MessageItem) -> some View {
        let cause = pendingSends[message.id]?.failureReason ?? pendingAttachmentSends[message.id]?.failureReason
        return VStack(alignment: .trailing, spacing: 0) {
            failedRetryButtons(for: message)
            if let cause, !cause.isEmpty {
                Text(verbatim: cause)
                    .font(SQType.micro(.regular))
                    .foregroundStyle(SQColor.labelSecondary)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(3)
                    .accessibilityIdentifier("message.failureReason")
            }
        }
    }

    private func failedRetryButtons(for message: MessageItem) -> some View {
        HStack(spacing: SQSpace.xs) {
            Button {
                Haptics.medium()
                Task { await performSend(localId: message.id) }
            } label: {
                HStack(spacing: SQSpace.xs) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Non envoyé · Renvoyer")
                        .font(SQType.micro.weight(.semibold))
                }
                .foregroundStyle(SQColor.dangerInk)
                .padding(.horizontal, SQSpace.sm2)
                .padding(.vertical, 5)
                .background(SQColor.dangerSoft, in: Capsule(style: .continuous))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Message non envoyé. Renvoyer.")
            // Un message qui ne partira plus (exclu du groupe, conversation
            // supprimée) doit pouvoir s'effacer (SOC-04).
            discardUnsentButton(for: message)
        }
    }

    /// « Supprimer » d'un message non envoyé, ou en attente de la reprise (QA-066).
    private func discardUnsentButton(for message: MessageItem) -> some View {
        Button {
            Haptics.selection()
            Task { await discardFailed(localId: message.id) }
        } label: {
            Text("Supprimer")
                .font(SQType.micro.weight(.semibold))
                .foregroundStyle(SQColor.labelSecondary)
                .padding(.horizontal, SQSpace.sm)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Supprimer le message non envoyé")
    }

    /// Indicateur « N réponses » affiché sous une bulle qui a des réponses de
    /// thread. Tappable : ouvre le fil.
    @ViewBuilder
    private func threadReplyBadge(for message: MessageItem) -> some View {
        if let count = message.threadReplyCount, count > 0 {
            Button {
                threadTarget = message
            } label: {
                HStack(spacing: SQSpace.xs) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 12, weight: .semibold))
                        .accessibilityHidden(true)
                    Text("\(count) réponse")
                        .font(SQType.micro)
                }
                .foregroundStyle(SQColor.accentInk)
                .padding(.horizontal, SQSpace.xs)
                .padding(.vertical, 4)
                // Zone tactile de 44 pt sans changer la hauteur du badge.
                .padding(.vertical, 11)
                .contentShape(Rectangle())
                .padding(.vertical, -11)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func transcriptionView(_ text: String, mine: Bool) -> some View {
        HStack(alignment: .top, spacing: SQSpace.xs2) {
            Image(systemName: "waveform")
                .font(.system(size: 11))
                .foregroundStyle(mine ? SQColor.onInk.opacity(0.75) : SQColor.labelSecondary)
                .accessibilityHidden(true)
            Text(text)
                .font(SQType.caption.italic())
                .foregroundStyle(mine ? SQColor.onInk : SQColor.labelSecondary)
        }
        .padding(.top, SQSpace.xs)
    }

    /// Coins asymétriques DA : le coin bas côté émetteur est plus petit,
    /// comme une « pointe » de bulle. Dans une série du même auteur, les coins
    /// côté émetteur se resserrent entre deux bulles.
    /// Coins côté expéditeur à 8 pt (jonctions et pointe, comme le web) ; seul le haut
    /// du premier message d'une série reste arrondi.
    private func bubbleShape(mine: Bool, first: Bool = true) -> UnevenRoundedRectangle {
        let top: CGFloat = first ? SQRadius.xl : 8
        let bottom: CGFloat = 8
        return UnevenRoundedRectangle(
            topLeadingRadius: mine ? SQRadius.xl : top,
            bottomLeadingRadius: mine ? SQRadius.xl : bottom,
            bottomTrailingRadius: mine ? bottom : SQRadius.xl,
            topTrailingRadius: mine ? top : SQRadius.xl,
            style: .continuous
        )
    }

    /// Actions de l'appui long (et de VoiceOver), groupées comme dans iMessage.
    /// Bulle encore locale (envoi en cours ou en échec) : le serveur ne la connaît
    /// pas, ses boutons « Renvoyer » et « Supprimer » suffisent.
    private func messageActions(for message: MessageItem, mine: Bool) -> [MessageMenuAction] {
        let isLocal = message.id.hasPrefix("local-")
        let alive = message.deletedAt == nil
        let serverActions = EncryptedConversationSurfaces.allowsServerActions(messageId: message.id, isV2: conversationIsV2)
        var primary: [MessageMenuAction] = []
        var secondary: [MessageMenuAction] = []
        var destructive: [MessageMenuAction] = []
        var moderation: [MessageMenuAction] = []

        if !isLocal, canSend {
            primary.append(MessageMenuAction(id: "reply", title: Text("Répondre"), systemImage: "arrowshape.turn.up.left") {
                beginReply(to: message)
            })
        }
        if alive, serverActions, canSend {
            primary.append(MessageMenuAction(id: "thread", title: Text("Répondre dans un fil"), systemImage: "bubble.left.and.bubble.right") {
                threadTarget = message
            })
        }
        if alive, !displayedContent(for: message).isEmpty {
            primary.append(MessageMenuAction(id: "copy", title: Text("Copier"), systemImage: "doc.on.doc") {
                let text = displayedContent(for: message)
                if isE2EE {
                    // MSG-PASTEBOARD-02 : texte déchiffré d'un message E2EE → copie
                    // bornée (pas de synchro Universal Clipboard, purge auto 1 min).
                    UIPasteboard.general.setItems(
                        [[UTType.utf8PlainText.identifier: text]],
                        options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)]
                    )
                } else {
                    UIPasteboard.general.string = text
                }
            })
            // Pas en conversation chiffrée : la sélection système contournerait la copie bornée ci-dessus.
            if !isE2EE {
                primary.append(MessageMenuAction(id: "select", title: Text("Sélectionner le texte"), systemImage: "text.cursor") {
                    selectableText = SelectableText(text: displayedContent(for: message))
                })
            }
        }
        // Transférer : le texte seul, vers une conversation chiffrée si la source l'est (jamais l'inverse).
        if let forwardable = textOnlyContent(for: message) {
            primary.append(MessageMenuAction(id: "forward", title: Text("Transférer"), systemImage: "arrowshape.turn.up.right") {
                forwardTarget = ForwardPayload(text: forwardable, sourceIsEncrypted: isE2EE)
            })
        } else if let media = forwardableMedia(for: message) {
            // Pièces chiffrées : le transfert cite les mêmes blobs (§7.8 G), vers une conversation v2 seulement.
            primary.append(MessageMenuAction(id: "forward", title: Text("Transférer"), systemImage: "arrowshape.turn.up.right") {
                forwardTarget = ForwardPayload(text: displayedContent(for: message), sourceIsEncrypted: true, media: media)
            })
        }
        if alive, EncryptedConversationSurfaces.allowsReminder(messageId: message.id) {
            secondary.append(MessageMenuAction(id: "remind", title: Text("Me le rappeler"), systemImage: "bell") {
                reminderTarget = message
            })
        }
        if alive, serverActions {
            if savedMessageIds.contains(message.id) {
                secondary.append(MessageMenuAction(id: "unsave", title: Text("Retirer des enregistrés"), systemImage: "bookmark.slash") {
                    Task { await unsaveMessage(message) }
                })
            } else {
                secondary.append(MessageMenuAction(id: "save", title: Text("Enregistrer"), systemImage: "bookmark") {
                    Task { await saveMessage(message) }
                })
            }
            if canPin {
                if isPinned(message) {
                    secondary.append(MessageMenuAction(id: "unpin", title: Text("Désépingler"), systemImage: "pin.slash") {
                        Task { await unpin(message: message) }
                    })
                } else if !blockState.isActive {
                    secondary.append(MessageMenuAction(id: "pin", title: Text("Épingler"), systemImage: "pin") {
                        Task { await pin(message: message) }
                    })
                }
            }
            // Pas de transcription dans une conversation chiffrée : elle suppose
            // que le serveur écoute l'audio (spec E2EE §13, refusée côté serveur
            // aussi). Un vocal peut y arriver en clair depuis une ancienne app.
            if message.hasVoiceNote, !isE2EE, transcriptions[message.id] == nil {
                secondary.append(MessageMenuAction(id: "transcribe", title: Text("Afficher la transcription"), systemImage: "waveform") {
                    Task { await requestTranscription(message: message) }
                })
            }
        }
        if mine && alive && !isLocal {
            // Qui l'a lu ou reçu : les accusés ne sont pas du contenu, aussi en conversation chiffrée.
            secondary.append(MessageMenuAction(id: "info", title: Text("Infos"), systemImage: "info.circle") {
                messageInfoTarget = message
                Task { await refreshReceipts() }
            })
            // Le serveur refuse « Modifier » et « Supprimer pour tous » passé 10 minutes (hors v2).
            let withinWindow = EncryptedConversationSurfaces.allowsAuthorMutation(createdAt: message.createdAt, isV2: usesV2)
            let editsText = EncryptedConversationSurfaces.allowsTextEdit(
                hasPoll: pollsByMessageId[message.id] != nil, hasLocation: location(for: message) != nil,
                hasCard: shareCard(for: message) != nil, hasVoiceNote: message.hasVoiceNote
            )
            // Un message v1 ne se modifie plus : le serveur refuse toute écriture v1 (E2EE-AUTO §7.2).
            if !isE2EE || usesV2, canSend, withinWindow, editsText {
                secondary.append(MessageMenuAction(id: "edit", title: Text("Modifier"), systemImage: "pencil") {
                    replyTarget = nil
                    editTarget = message
                    seedComposer(displayedContent(for: message))
                    composerFocusToken &+= 1
                })
            }
            if withinWindow {
                destructive.append(MessageMenuAction(id: "delete-all", title: Text("Supprimer pour tous"), systemImage: "trash", destructive: true) {
                    pendingDeletion = PendingMessageDeletion(message: message, forEveryone: true)
                })
            }
        }
        if !isLocal {
            destructive.append(MessageMenuAction(id: "delete-me", title: Text("Supprimer pour moi"), systemImage: "trash.slash", destructive: true) {
                pendingDeletion = PendingMessageDeletion(message: message, forEveryone: false)
            })
        }
        // Signaler un message, en 1:1 comme en groupe (Guideline 1.2, SOC-12).
        if !mine, alive, !isLocal {
            moderation.append(MessageMenuAction(id: "report", title: Text("Signaler le message"), systemImage: "flag", destructive: true) {
                reportTarget = message
            })
        }
        // Blocage par expéditeur dans les groupes (Guideline 1.2) — en 1:1 le
        // blocage est déjà accessible depuis la barre d'outils.
        if !mine, conversation.isGroup, let senderId = message.senderId {
            moderation.append(MessageMenuAction(id: "block", title: Text("Bloquer l’expéditeur"), systemImage: "hand.raised", destructive: true) {
                pendingBlockSenderId = senderId
            })
        }
        var all: [MessageMenuAction] = []
        for var group in [primary, secondary, destructive, moderation] where !group.isEmpty {
            if !all.isEmpty { group[0].startsSection = true }
            all += group
        }
        return all
    }

    /// Ouvre la présentation façon iMessage sur la bulle touchée longuement.
    private func openFocus(_ message: MessageItem, mine: Bool, isGroupStart: Bool, showsTime: Bool, photoOnly: Bool) {
        guard focusedMessage == nil, let frame = bubbleFrames.frames[message.id], frame.width > 0 else { return }
        // Le clavier se range, comme dans Messages : la présentation prend tout l'écran.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        focusedMessage = FocusedMessage(
            message: message, mine: mine, frame: frame,
            isGroupStart: isGroupStart, showsTime: showsTime, photoOnly: photoOnly
        )
    }

    /// Couche de l'appui long, posée au-dessus de toute la conversation.
    @ViewBuilder
    private var messageFocusLayer: some View {
        if let focus = focusedMessage {
            let message = focus.message
            let canReact = reactionsAllowed && !message.id.hasPrefix("local-") && message.deletedAt == nil
            let reactions = reactionSummaries(for: message)
            MessageFocusOverlay(
                focus: focus,
                bubble: bubbleContent(for: message, mine: focus.mine, isGroupStart: focus.isGroupStart, showsTime: focus.showsTime, photoOnly: focus.photoOnly)
                    .overlay(alignment: focus.mine ? .topLeading : .topTrailing) {
                        reactionChips(for: message, summaries: reactions)
                    },
                quickReactions: canReact ? ["❤️", "🔥", "👏", "🚀", "⚡", "📡"] : [],
                myReactions: Set(reactions.filter(\.mine).map(\.emoji)),
                actions: messageActions(for: message, mine: focus.mine),
                chipsOverhang: reactions.isEmpty ? 0 : 18,
                onReact: { emoji in Task { await toggleReaction(message: message, emoji: emoji) } },
                onMoreReactions: { emojiPickerTarget = message },
                onDismissed: { focusedMessage = nil }
            )
            .id(focus.id)
        }
    }

    /// Répondre à un message (menu contextuel ou glissement de la bulle). Quitter une
    /// modification pour répondre : le texte du message modifié ne devient pas la
    /// réponse, le brouillon revient.
    private func beginReply(to message: MessageItem) {
        guard canSend else { return }
        if editTarget != nil {
            editTarget = nil
            restoreComposerAfterEdit()
        }
        replyTarget = message
        composerFocusToken &+= 1
    }

    @ViewBuilder
    private func attachmentsView(for message: MessageItem, mine: Bool, standalone: Bool = false) -> some View {
        ForEach(message.attachments.filter { $0.url != nil }) { attachment in
            if let url = attachment.url, url.scheme == E2EEAutoMediaRef.scheme || url.isFileURL, isAudioAttachment(attachment) {
                // Vocal chiffré (E2EE-AUTO §7.7, `AUDIO`).
                E2EEAutoVoiceBubble(attachment: attachment, media: attachment.id.flatMap { v2Media[$0] }, mine: mine, load: loadEncryptedMedia)
            } else if let url = attachment.url, url.scheme == E2EEAutoMediaRef.scheme || url.isFileURL {
                // Pièce chiffrée (E2EE-AUTO §7.7), ou en cours d'envoi depuis cet appareil.
                E2EEAutoAttachmentView(
                    attachment: attachment, media: attachment.id.flatMap { v2Media[$0] }, mine: mine,
                    standalone: standalone, load: loadEncryptedMedia
                )
            } else if isImageAttachment(attachment) {
                attachmentImage(attachment, message: message, mine: mine, standalone: standalone)
            } else if isAudioAttachment(attachment), let url = attachment.url {
                // Lue dans l'app : elle s'ouvrait comme un fichier hors de l'app (SOC-06).
                RemoteVoiceNoteBubble(attachment: attachment, remoteURL: url, mine: mine)
                    .padding(.horizontal, SQSpace.sm)
                    .padding(.vertical, SQSpace.xs)
            } else if let url = attachment.url {
                attachmentFileRow(attachment, url: url, mine: mine)
            }
        }
    }

    private func isImageAttachment(_ attachment: MessageAttachment) -> Bool {
        attachment.kind.uppercased() == "IMAGE" || (attachment.contentType?.hasPrefix("image/") ?? false)
    }

    private func isAudioAttachment(_ attachment: MessageAttachment) -> Bool {
        attachment.kind.uppercased() == "AUDIO" || (attachment.contentType?.hasPrefix("audio/") ?? false)
    }

    /// Vrai quand le message se réduit à UNE photo (sans légende ni carte de
    /// partage/sondage) : la photo est alors rendue comme bulle à part entière.
    private func isPhotoOnlyMessage(_ message: MessageItem) -> Bool {
        let visible = message.attachments.filter { $0.url != nil }
        // Une carte chiffrée (§7.7) porte son aperçu en pièce jointe : c'est une carte, pas une photo.
        guard visible.count == 1, isImageAttachment(visible[0]),
              message.deletedAt == nil,
              message.metadata == nil, v2Cards[message.id] == nil,
              displayedContent(for: message).isEmpty else { return false }
        return true
    }

    /// Photo envoyée : shimmer pendant le chargement, ratio préservé (max ~240 pt).
    /// Dans une bulle avec légende : coin 14. En « photo seule » : la photo
    /// remplit la bulle (coins de bulle) avec l'heure en surimpression.
    /// Tap : ouvre la photo en plein écran (MessageImageViewer).
    private func attachmentImage(_ attachment: MessageAttachment, message: MessageItem, mine: Bool, standalone: Bool) -> some View {
        let size = imageDisplaySize(for: attachment)
        let shape: AnyShape = standalone
            ? AnyShape(bubbleShape(mine: mine))
            : AnyShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        return Button {
            guard let url = attachment.url,
                  case .privateAccount(let accountSession) = privateImageCacheScope else { return }
            Haptics.selection()
            openImageViewer(tappedId: attachment.id ?? url.absoluteString, accountSession: accountSession)
        } label: {
            Group {
                if let privateImageCacheScope {
                    RemoteImage(
                        url: attachment.url,
                        maxDimension: 240,
                        contentMode: .fill,
                        cacheScope: privateImageCacheScope,
                        // Sans état d'échec, le reflet tournait indéfiniment.
                        showsFailureUI: true,
                        animates: true
                    ) {
                        Rectangle().fill(SQColor.surfaceMuted).sqShimmer()
                    }
                } else {
                    Rectangle().fill(SQColor.surfaceMuted)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .overlay(alignment: .bottomTrailing) {
                if standalone { photoTimeOverlay(for: message) }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        // « Photo envoyée » se disait aussi des photos reçues (SOC-31).
        .accessibilityLabel(mine
            ? String(localized: "Ta photo")
            : SQElision.apply(String(localized: "Photo de \(message.sender?.displayName ?? MemberIdentity.someone)"), name: message.sender?.displayName ?? MemberIdentity.someone))
        .accessibilityHint("Toucher pour afficher en plein écran")
    }

    /// Visionneuse sur toutes les photos de la conversation, ouverte à celle qu'on a touchée :
    /// on y passe de l'une à l'autre en balayant.
    private func openImageViewer(tappedId: String, accountSession: LocalAccountSession) {
        var targets: [MessageImageTarget] = []
        var initialIndex = 0
        for message in messages where message.deletedAt == nil {
            for attachment in message.attachments where isImageAttachment(attachment) {
                // Une pièce chiffrée s'ouvre dans son propre aperçu, jamais par une URL.
                guard let url = attachment.url, url.scheme?.hasPrefix("http") == true else { continue }
                let target = MessageImageTarget(
                    id: attachment.id ?? url.absoluteString,
                    url: url,
                    accountSession: accountSession
                )
                if target.id == tappedId { initialIndex = targets.count }
                targets.append(target)
            }
        }
        guard !targets.isEmpty else { return }
        imageViewer = ImageViewerSession(targets: targets, initialIndex: initialIndex)
    }

    /// Taille d'affichage d'une photo : ratio préservé, plus grand côté ≤ 240 pt,
    /// plus petit côté ≥ 96 pt (repli carré 240 sans dimensions serveur).
    private func imageDisplaySize(for attachment: MessageAttachment) -> CGSize {
        guard let w = attachment.width, let h = attachment.height, w > 0, h > 0 else {
            return CGSize(width: 240, height: 240)
        }
        let scale = min(240 / CGFloat(max(w, h)), 1)
        return CGSize(
            width: max(96, CGFloat(w) * scale),
            height: max(96, CGFloat(h) * scale)
        )
    }

    /// Heure (+ éphémère) en surimpression bas-droit d'une photo seule, sur
    /// scrim léger. Noir/blanc volontaires : superposés à la photo, ils sont
    /// indépendants du thème (pas des couleurs d'UI).
    @ViewBuilder
    private func photoTimeOverlay(for message: MessageItem) -> some View {
        if let created = message.createdAt {
            HStack(spacing: SQSpace.xs) {
                if message.expiresAt != nil && message.deletedAt == nil {
                    Image(systemName: "timer")
                        .font(.system(size: 9))
                        .accessibilityLabel("Message éphémère")
                }
                Text(created, format: .dateTime.hour().minute())
                    .font(SQType.micro(.medium))
            }
            .foregroundStyle(Color.white.opacity(0.95))
            .padding(.horizontal, SQSpace.sm)
            .padding(.vertical, 3)
            .background(Color.black.opacity(0.32), in: Capsule(style: .continuous))
            .padding(SQSpace.sm)
        }
    }

    /// Pièce jointe non-image : rangée icône doc en pastille 36, nom + taille,
    /// bouton d'ouverture — tuile coin 14 dans la bulle.
    private func attachmentFileRow(_ attachment: MessageAttachment, url: URL, mine: Bool) -> some View {
        Link(destination: url) {
            HStack(spacing: SQSpace.sm) {
                Image(systemName: "doc.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(mine ? SQColor.onInk : SQColor.brandRed)
                    .frame(width: 36, height: 36)
                    .background(mine ? SQColor.onInk.opacity(0.16) : SQColor.accentSoft, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(attachment.fileName ?? String(localized: "Pièce jointe"))
                        .font(SQType.subhead(.semibold))
                        .foregroundStyle(mine ? SQColor.onInk : SQColor.label)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(fileMetaLine(attachment))
                        .font(SQType.micro)
                        .foregroundStyle(mine ? SQColor.onInk : SQColor.labelSecondary)
                        .lineLimit(2)
                }
                Spacer(minLength: SQSpace.sm)
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(mine ? SQColor.onInk.opacity(0.9) : SQColor.brandRed)
                    .accessibilityHidden(true)
            }
            .padding(SQSpace.sm)
            .frame(minWidth: 200, alignment: .leading)
            .background(mine ? SQColor.onInk.opacity(0.10) : SQColor.surfaceMuted,
                        in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(attachment.fileName.map { String(localized: "Pièce jointe \($0), \(fileMetaLine(attachment))") }
            ?? String(localized: "Pièce jointe, \(fileMetaLine(attachment))"))
        .accessibilityHint("Toucher pour ouvrir")
    }

    /// « 1,2 Mo · PDF » — taille + extension lisibles sous le nom du fichier.
    private func fileMetaLine(_ attachment: MessageAttachment) -> String {
        var parts: [String] = []
        if let size = attachment.size, size > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
        }
        if let ext = attachment.fileName?.split(separator: ".").last.map(String.init),
           ext.count <= 5, !ext.isEmpty, attachment.fileName?.contains(".") == true {
            parts.append(ext.uppercased())
        }
        return parts.isEmpty ? String(localized: "Fichier") : parts.joined(separator: " · ")
    }

    // MARK: Nouveau chiffrement

    /// Conversation restée sur l'ancien chiffrement : une ligne nomme les
    /// membres qui n'ont pas encore le nouveau. Cet appareil, lui, s'inscrit
    /// seul (E2EE-AUTO §4.1).
    @ViewBuilder
    private var v2UpgradeNotice: some View {
        if let text = notActivatedText {
            Label(text, systemImage: "hourglass")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, SQSpace.lg)
                .padding(.top, SQSpace.sm)
                .accessibilityIdentifier("conversation.v2-waiting")
        }
    }

    private var notActivatedText: String? {
        guard let first = membersNotActivated.first else { return nil }
        if membersNotActivated.count == 1,
           let name = conversation.participants.first(where: { $0.userId == first })?.user.displayName {
            return String(localized: "\(name) n’a pas encore activé le nouveau chiffrement. La conversation y passera d’elle-même.")
        }
        return String(localized: "\(membersNotActivated.count) membres n’ont pas encore activé le nouveau chiffrement. La conversation y passera d’elle-même.")
    }

    // MARK: Messages perdus

    /// « Des messages envoyés par X n'ont pas été reçus » sous l'en-tête, toujours visible, comme sur Android
    /// (choix d'Alexandre du 25/12) : en tête du fil, personne ne remontait jusqu'à lui.
    @ViewBuilder
    private var missingMessagesBar: some View {
        if let text = DatedNoticePlacement.missingText(v2Notices) {
            Label(text, systemImage: "lock.trianglebadge.exclamationmark")
                .font(SQType.subhead(.semibold))
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .padding(SQSpace.md)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(SQColor.warningSoft, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
                .padding(.horizontal, SQSpace.md)
                .padding(.top, SQSpace.sm)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("conversation.missingMessages")
        }
    }

    // MARK: Barre d'épinglés

    @ViewBuilder
    private var pinnedBar: some View {
        if !pinnedMessages.isEmpty {
            let pinned = pinnedMessages[min(pinnedIndex, pinnedMessages.count - 1)]
            Button {
                Haptics.selection()
                // Aussi pour un message plus ancien que les pages chargées, que le défilement seul n'atteint pas.
                handleSearchSelection(pinned.messageId)
                pinnedIndex = (min(pinnedIndex, pinnedMessages.count - 1) + 1) % pinnedMessages.count
            } label: {
                HStack(spacing: SQSpace.sm2) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SQColor.brandRed)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(pinnedMessages.count > 1 ? "\(pinnedMessages.count) messages épinglés" : "Message épinglé")
                            .font(SQType.micro)
                            .foregroundStyle(SQColor.accentInk)
                        Text(pinnedSnippet(pinned))
                            .font(SQType.subhead(.regular))
                            .foregroundStyle(SQColor.label)
                            .sqSingleLine()
                    }
                    Spacer(minLength: SQSpace.sm)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SQColor.labelTertiary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, SQSpace.md)
                .padding(.vertical, SQSpace.sm2)
                .frame(maxWidth: .infinity, minHeight: 44)
                .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, SQSpace.md)
            .padding(.top, SQSpace.sm)
            .accessibilityIdentifier("conversation.pinned")
        }
    }

    private func pinnedSnippet(_ pinned: PinnedMessage) -> String {
        guard let message = pinned.message else { return String(localized: "Message") }
        if message.isEncrypted && !isReadableV2(message) {
            return decryptedMessages[message.id] ?? String(localized: "🔒 Message chiffré")
        }
        let value = message.content ?? ""
        return value.isEmpty ? String(localized: "Pièce jointe") : value
    }

    private static let typingRowId = "typing-indicator"
    private static let bottomRowId = "conversation-bottom"

    /// Statut de `message` (mon dernier message) : Envoyé, Distribué ou Lu. Tant que `/receipts`
    /// n'a pas répondu, seul le « Lu » existant s'affiche ; derrière une bulle locale encore en
    /// file, « Envoyé » et « Distribué » seraient trompeurs et restent masqués.
    private func receiptStatus(for message: MessageItem) -> OwnMessageReceiptStatus? {
        guard let date = message.createdAt else { return nil }
        let status = OwnMessageReceiptStatus.resolve(
            messageDate: date,
            isGroup: conversation.isGroup,
            currentUserId: currentUserId,
            participantIds: conversation.participants.map(\.userId),
            readReceipts: readReceipts,
            deliveryReceipts: deliveryReceipts
        )
        guard status == .sent || status == .delivered else { return status }
        if !receiptsKnown { return nil }
        let pendingMineAfter = messages.last(where: { $0.senderId == currentUserId })?.id.hasPrefix("local-") == true
        return pendingMineAfter ? nil : status
    }

    /// Lecteurs et destinataires de mon message, pour la feuille « Infos ».
    private func messageReadInfo(for message: MessageItem) -> MessageReadInfo {
        MessageReadInfo.resolve(
            messageDate: message.createdAt ?? .distantFuture,
            currentUserId: currentUserId,
            participants: conversation.participants.map { (id: $0.userId, name: $0.user.knownName) },
            readReceipts: readReceipts,
            deliveryReceipts: deliveryReceipts
        )
    }

    /// Change quand le pied « Envoyé / Distribué / Lu » apparaît ou se modifie : sert à rester en bas de la liste.
    private var receiptFooterKey: String? {
        guard let last = messages.last(where: { $0.senderId == currentUserId && !$0.id.hasPrefix("local-") }),
              let status = displayedReceiptStatus(for: last) else { return nil }
        return "\(last.id)|\(status)"
    }

    /// Statut affiché : le calcul, sinon le « Lu » déjà montré pour ce même message.
    private func displayedReceiptStatus(for lastMine: MessageItem) -> OwnMessageReceiptStatus? {
        let status = receiptStatus(for: lastMine)
        switch status {
        case .read?, .seenBy?: return status
        default:
            if let shownRead, shownRead.messageId == lastMine.id { return shownRead.status }
            return status
        }
    }

    @ViewBuilder
    private func readReceiptFooter(for lastMine: MessageItem) -> some View {
        if let status = displayedReceiptStatus(for: lastMine) {
            // Une coche pour « Envoyé », deux pour « Distribué » et « Lu » (accentuée) ;
            // en groupe, un lu partiel dit qui a vu. La seconde coche garde sa place
            // à « Envoyé » : le pied ne change pas de largeur.
            Group {
                if case .seenBy(let names) = status {
                    Text("Vu par \(names.joined(separator: ", "))")
                } else {
                    HStack(spacing: 4) {
                        ZStack(alignment: .leading) {
                            Image(systemName: "checkmark")
                            Image(systemName: "checkmark").offset(x: 5).opacity(status == .sent ? 0 : 1)
                        }
                        .font(.system(size: 10, weight: .bold))
                        .padding(.trailing, 5)
                        .accessibilityHidden(true)
                        switch status {
                        case .delivered: Text("Distribué")
                        case .read: Text("Lu")
                        default: Text("Envoyé")
                        }
                    }
                }
            }
            .font(SQType.micro)
            .foregroundStyle(status == .read ? SQColor.label : SQColor.labelSecondary)
            // « Envoyé » → « Distribué » → « Lu » : la seconde coche et le mot changent en douceur.
            .sqAnimation(SQMotion.snappy, value: status)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.top, SQSpace.xs)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(receiptAccessibilityLabel(status))
            .accessibilityIdentifier("conversation.readReceipt")
            .onAppear { rememberRead(status, for: lastMine) }
            .onChangeCompat(of: status) { _, new in rememberRead(new, for: lastMine) }
        } else {
            // Place gardée tant que le statut n'est pas connu : son arrivée ne fait plus
            // monter puis redescendre la conversation.
            Text("Lu")
                .font(SQType.micro)
                .padding(.top, SQSpace.xs)
                .hidden()
                .accessibilityHidden(true)
        }
    }

    private func rememberRead(_ status: OwnMessageReceiptStatus, for message: MessageItem) {
        switch status {
        case .read, .seenBy:
            if shownRead?.messageId != message.id || shownRead?.status != status { shownRead = (message.id, status) }
        default:
            break
        }
    }

    private func receiptAccessibilityLabel(_ status: OwnMessageReceiptStatus) -> String {
        switch status {
        case .sent: return String(localized: "Message envoyé")
        case .delivered: return String(localized: "Message distribué")
        case .read: return String(localized: "Message lu")
        case .seenBy(let names): return String(localized: "Vu par \(names.joined(separator: ", "))")
        }
    }

    /// Relit les accusés des autres membres (`/receipts`, v1 et v2). Faux si la route répond
    /// une erreur : les accusés déjà là restent, rien ne casse.
    @discardableResult
    private func refreshReceipts() async -> Bool {
        guard !AppEnvironment.usesDemoData,
              let fresh = try? await service.receipts(conversationId: conversation.id) else { return false }
        if fresh.readReceipts != readReceipts { readReceipts = fresh.readReceipts }
        if fresh.deliveryReceipts != deliveryReceipts { deliveryReceipts = fresh.deliveryReceipts }
        receiptsKnown = true
        return true
    }

    /// Un accusé d'un autre membre est arrivé par le flux : on relit `/receipts` après
    /// 400 ms (les événements se suivent par rafales), sans relire les messages. Si la
    /// route échoue, une conversation v1 relit la dernière page, comme avant.
    private func scheduleReceiptsRefresh() {
        receiptsTask?.cancel()
        receiptsTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            if await refreshReceipts() { return }
            if !usesV2 { await refreshLatestPageState() }
        }
    }

    /// Accuse réception du plus récent message d'autrui ; une seule fois par message, échec
    /// silencieux. En v1 l'identifiant est celui du message, en v2 celui de son enveloppe.
    private func acknowledgeDelivery() async {
        // Aperçu d'une demande : l'expéditeur ne doit pas apprendre que le message est arrivé (DM-REQ-1).
        guard !AppEnvironment.usesDemoData, !isPreviewingRequest, let currentUserId else { return }
        if usesV2 {
            guard let envelopeId = v2LastIncomingEnvelopeId else { return }
            await services.deliveryAcks.acknowledge(conversationId: conversation.id, messageId: envelopeId, using: service)
            return
        }
        guard let last = messages.last(where: { !$0.id.hasPrefix("local-") && $0.senderId != currentUserId }) else { return }
        await services.deliveryAcks.acknowledge(conversationId: conversation.id, messageId: last.id, using: service)
    }

    @ViewBuilder
    private var typingIndicator: some View {
        if let typingUntil, typingUntil > Date() {
            HStack(alignment: .bottom, spacing: SQSpace.sm) {
                SQAvatar(
                    url: typingParticipant?.user.avatarUrl ?? conversation.groupPhotoUrl ?? otherParticipantAvatarURL,
                    name: typingParticipant?.user.displayName ?? conversationTitle,
                    size: 24
                )
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    // En groupe, dire qui écrit (prénom seulement, pour rester court).
                    if conversation.isGroup, let name = typingFirstName {
                        Text("\(name) écrit…")
                            .font(SQType.micro(.regular))
                            .foregroundStyle(SQColor.labelSecondary)
                            .lineLimit(1)
                    }
                    TypingDotsView()
                        .padding(.horizontal, SQSpace.md)
                        .padding(.vertical, SQSpace.sm2)
                        .background(SQColor.surface, in: bubbleShape(mine: false))
                }
                Spacer(minLength: 0)
            }
            .padding(.top, SQSpace.sm)
            .padding(.bottom, SQSpace.xs)
            .transition(
                reduceMotion
                    ? .opacity
                    : .asymmetric(
                        insertion: .scale(scale: 0.85, anchor: .bottomLeading).combined(with: .opacity),
                        removal: .opacity
                    )
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(conversation.isGroup && typingFirstName != nil
                ? String(localized: "\(typingFirstName ?? "") est en train d’écrire")
                : String(localized: "En train d’écrire"))
            // Disparition en douceur à l'échéance : sans ce timer, la condition
            // `typingUntil > Date()` n'était réévaluée qu'au prochain re-render.
            .task(id: typingUntil) {
                let remaining = typingUntil.timeIntervalSinceNow
                guard remaining > 0 else { return }
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                guard !Task.isCancelled else { return }
                withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) {
                    self.typingUntil = nil
                }
            }
        }
    }

    private func quotedMessage(for message: MessageItem) -> MessageItem? {
        guard let replyToId = message.replyToId else { return nil }
        return renderCache.message(withId: replyToId, in: messages)
    }

    /// Horodatage de section centré (« Aujourd’hui 14:32 ») : affiché en tête de
    /// conversation, au changement de jour, ou après plus d'une heure de silence.
    private func sectionStamp(for message: MessageItem, previous: MessageItem?) -> String? {
        renderCache.stamp(for: message, previous: previous) { computeSectionStamp(for: message, previous: previous) }
    }

    private func computeSectionStamp(for message: MessageItem, previous: MessageItem?) -> String? {
        guard let date = message.createdAt else { return nil }
        return stampText(for: date, after: previous?.createdAt)
    }

    /// Repère de date d'un élément du fil (message ou appel) : au premier, à chaque
    /// changement de jour, ou après plus d'une heure de silence.
    private func stampText(for date: Date, after previousDate: Date?) -> String? {
        if let previousDate {
            let sameDay = Calendar.current.isDate(date, inSameDayAs: previousDate)
            guard !sameDay || date.timeIntervalSince(previousDate) > 3600 else { return nil }
        }
        // Même format que l'heure des bulles (« 00:04 », pas « 0:04 »).
        let time = date.formatted(.dateTime.hour().minute())
        // Traduits : l'app anglaise affichait « Aujourd’hui » et « Hier » (SOC-28).
        if Calendar.current.isDateInToday(date) { return String(localized: "Aujourd’hui \(time)") }
        if Calendar.current.isDateInYesterday(date) { return String(localized: "Hier \(time)") }
        return "\(date.sqFirstOfMonth(date.formatted(.dateTime.weekday(.wide).day().month(.wide)))) \(time)"
    }

    private func stampLabel(_ text: String) -> some View {
        Text(text)
            .font(SQType.micro)
            .foregroundStyle(SQColor.chipInk)
            .padding(.horizontal, SQSpace.sm2)
            .padding(.vertical, 4)
            .sqGlassFill(SQColor.chip, in: Capsule(style: .continuous), interactive: false)
            .frame(maxWidth: .infinity)
            .padding(.vertical, SQSpace.sm)
            .accessibilityIdentifier("conversation.stamp")
    }

    /// Dernier message d'un groupe du même auteur (porte l'avatar en groupe entrant).
    /// Heure affichée sur le dernier message d'une série, ou quand le suivant arrive plus de
    /// 5 min après : l'heure répétée à chaque bulle chargeait la conversation.
    private func showsTime(_ message: MessageItem, next: MessageItem?) -> Bool {
        if isGroupEnd(message, next: next) { return true }
        guard let at = message.createdAt, let nextAt = next?.createdAt else { return true }
        return nextAt.timeIntervalSince(at) > 5 * 60
    }

    private func isGroupEnd(_ message: MessageItem, next: MessageItem?) -> Bool {
        guard let next else { return true }
        if next.senderId != message.senderId { return true }
        return sectionStamp(for: next, previous: message) != nil
    }

    /// Saut vers le message cité : défilement animé + surbrillance transitoire.
    private func jumpToQuoted(_ message: MessageItem) {
        Haptics.selection()
        scrollTargetId = message.id
        highlightMessage(message.id)
    }

    private func highlightMessage(_ id: String) {
        withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { highlightedMessageId = id }
        Task {
            try? await Task.sleep(nanoseconds: 850_000_000)
            await MainActor.run {
                if highlightedMessageId == id {
                    withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) { highlightedMessageId = nil }
                }
            }
        }
    }

    private func reactionSummaries(for message: MessageItem) -> [MessageReactionSummary] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        var mine: Set<String> = []
        for reaction in message.reactions {
            if counts[reaction.emoji] == nil {
                order.append(reaction.emoji)
            }
            counts[reaction.emoji, default: 0] += 1
            if reaction.userId == currentUserId { mine.insert(reaction.emoji) }
        }
        return order.map {
            MessageReactionSummary(emoji: $0, count: counts[$0, default: 0], mine: mine.contains($0))
        }
    }

    private func displayedContent(for message: MessageItem) -> String {
        EncryptedConversationSurfaces.displayedText(for: message, usesV2: usesV2, decrypted: decryptedMessages)
    }

    /// Citation d'un message : son texte, sinon « Photo », « Note vocale », « Sondage »…
    private func quotePreview(for message: MessageItem) -> String {
        EncryptedConversationSurfaces.quotePreview(
            for: message, text: displayedContent(for: message),
            hasPoll: pollsByMessageId[message.id] != nil,
            hasLocation: location(for: message) != nil,
            hasCard: shareCard(for: message) != nil
        )
    }

    private func isReadableV2(_ message: MessageItem) -> Bool {
        EncryptedConversationSurfaces.isReadableV2(message, usesV2: usesV2)
    }

    /// Carte de partage (signal/speedtest/session/social) portée par le metadata —
    /// envoyée par Android. Le metadata des cartes est en clair même en E2EE. La
    /// garde `metadata != nil` évite tout parsing JSON sur les messages texte.
    /// PERF-MSG-03 — le parsing (JSONSerialization + tri) est mémoïsé par message
    /// dans `renderCache` : appelé jusqu'à deux fois par bulle porteuse dans le
    /// chemin de rendu, il ne s'exécute désormais qu'une fois par message.
    private func shareCard(for message: MessageItem) -> ShareCardData? {
        // Carte chiffrée (§7.7) : un instantané sans URL, jamais rechargé du serveur.
        if message.deletedAt == nil, let card = v2Cards[message.id] { return E2EEAutoPostShare.shareCardData(card) }
        guard message.deletedAt == nil, message.metadata != nil else { return nil }
        return renderCache.shareCard(for: message)
    }

    /// Site partagé en texte (P2-47) : « Antenne … » du format commun, relu en carte. Il
    /// faut l'en-tête ET une ligne de donnée connue, sans quoi le texte reste un texte.
    /// Le texte clair ou déchiffré est lu ; mémoïsé par message dans `renderCache`.
    private func siteShare(for message: MessageItem, hasCard: Bool) -> SiteShareCard? {
        guard !hasCard, message.deletedAt == nil,
              location(for: message) == nil, pollsByMessageId[message.id] == nil else { return nil }
        let text = displayedContent(for: message)
        guard text.range(of: "antenne", options: .caseInsensitive) != nil else { return nil }
        return renderCache.siteShare(text, id: message.id)
    }

    /// Speedtest partagé en share-text v1 : l'en-tête « SQ speedtest 1 » exact, relu en carte ;
    /// mémoïsé par message dans `renderCache`. Les autres types v1 restent en texte.
    private func speedtestShareV1(for message: MessageItem, hasCard: Bool) -> SpeedtestShareTextCard? {
        guard !hasCard, message.deletedAt == nil,
              location(for: message) == nil, pollsByMessageId[message.id] == nil else { return nil }
        let text = displayedContent(for: message)
        guard text.hasPrefix("SQ speedtest 1") else { return nil }
        return renderCache.shareTextV1(text, id: message.id).flatMap(SpeedtestShareTextCard.init)
    }

    /// Localisation partagée (kind LOCATION) portée par le metadata. PERF-MSG-03 —
    /// parsing mémoïsé par message (cf. `shareCard(for:)`).
    private func location(for message: MessageItem) -> MessageLocationData? {
        guard message.deletedAt == nil, message.metadata != nil else { return nil }
        return renderCache.location(for: message)
    }

    /// Carte chiffrée (§7.7) : la publication s'ouvre ici, comme l'embed d'une
    /// carte en clair ; changer d'onglet laissait la conversation au premier plan.
    private func openEncryptedCardPost(_ postId: String) {
        Task {
            if let item = try? await services.feed.post(id: postId) {
                lastSharedPostKey = postId
                sharedPostDetail = SharedPostDetailTarget(id: postId, item: item)
            } else {
                showActionError(String(localized: "Publication introuvable ou supprimée."))
            }
        }
    }

    /// Au retour d'un sheet (commentaires / publication complète), rafraîchit
    /// silencieusement l'embed pour resynchroniser les compteurs.
    private func refreshSharedPostAfterSheet() {
        guard let key = lastSharedPostKey else { return }
        lastSharedPostKey = nil
        sharedPosts.refresh(key)
    }

    private var currentUserId: String? {
        if case .authenticated(let user) = session.state { return user.id }
        return nil
    }

    // MARK: Chargement / sync

    /// Conversation v2 lue et écrite par la messagerie v2 (verrous ouverts).
    private var usesV2: Bool { conversationIsV2 && services.e2eeV2Messaging.readsEnabled }
    /// Conversation v2 que cette version n'ouvre pas (verrous fermés) : rien
    /// n'y part, et surtout pas sous l'ancienne clé v1 (§12).
    private var v2Unavailable: Bool { conversationIsV2 && !usesV2 }

    private struct SafetyNumberPeer: Identifiable {
        let userId: String
        let name: String?
        var id: String { userId }
    }

    private func v2NoticeLabel(_ notice: E2EEV2ThreadPresentation.Notice, detail: String?) -> some View {
        E2EEV2NoticeLabel(notice: notice, detail: detail)
    }

    /// Relève v2 : chaîne, époques, liste vérifiée, puis le fil présenté. Les
    /// bulles locales en cours d'envoi restent jusqu'à leur accusé.
    private func loadV2() async {
        // Push, flux, relevé et retour au premier plan se recouvrent : une
        // seule relève à la fois, refaite une fois si une autre a été demandée,
        // pour qu'un résultat plus ancien n'écrase jamais un plus récent.
        guard !v2LoadInFlight else { v2LoadAgain = true; return }
        v2LoadInFlight = true
        defer { v2LoadInFlight = false }
        repeat {
            v2LoadAgain = false
            await loadV2Once()
        } while v2LoadAgain && !Task.isCancelled
        await reencryptScheduledOnce()
    }

    /// Une fois par ouverture : ses programmés chiffrés en attente de rechiffrement
    /// passent sous l'époque courante (E2EE-AUTO §7.8 F, point 3).
    private func reencryptScheduledOnce() async {
        guard !scheduledReencryptionChecked, conversation.firstAutoEpochNumber != nil, !AppEnvironment.usesDemoData else { return }
        // Lecture ratée (hors ligne) : la relève suivante réessaie, sinon « Messages programmés » resterait
        // caché et un envoi encore prévu ne pourrait plus être annulé.
        guard let items = try? await service.scheduledMessages(conversationId: conversation.id) else { return }
        scheduledReencryptionChecked = true
        hasScheduledMessages = !items.isEmpty
        await ScheduledReencryption.run(items, conversation: conversation, runtime: services.e2eeV2Messaging)
    }

    /// Anciens messages d'une conversation passée en auto, lus une fois par la
    /// route v1 (E2EE-AUTO §8) : au plus 10 pages, du plus récent au plus ancien.
    private func loadLegacyHistory() async {
        guard E2EEV2ServerGate.autoActive, !AppEnvironment.usesDemoData else { return }
        var loaded: [MessageItem] = []
        var cursor: String?
        for _ in 0..<10 {
            guard let page = try? await service.messages(conversationId: conversation.id, cursor: cursor) else { break }
            loaded = page.messages + loaded
            guard page.hasMore ?? (page.nextCursor != nil), let next = page.nextCursor else { break }
            cursor = next
        }
        v2Legacy = loaded
        v2LegacyReadings = await legacyReadings(of: loaded)
    }

    /// Texte des messages v1 que cet appareil sait encore lire : clé de
    /// conversation gardée ou session v1 ouverte (E2EE-AUTO §8). Un message sans
    /// texte chiffré (pièce seule envoyée par le site) se lit par son `content`
    /// servi, comme chez Android, une fois la clé détenue.
    private func legacyReadings(of legacy: [MessageItem]) async -> [String: String] {
        let live = legacy.filter { $0.deletedAt == nil }
        guard live.contains(where: E2EEAutoHistoryImporter.requiresV1Key), let e2ee,
              await e2ee.isConversationUnlocked(conversationId: conversation.id) else { return [:] }
        var readings: [String: String] = [:]
        for item in live {
            if item.e2eeIvB64?.isEmpty == false, item.e2eeCiphertextB64?.isEmpty == false {
                if let text = try? await e2ee.decryptText(conversationId: conversation.id, message: item) { readings[item.id] = text }
            } else {
                readings[item.id] = item.content ?? ""
            }
        }
        return readings
    }

    /// Des messages v1 attendent un import et cet appareil ne les lit pas : le
    /// mot de passe v1 est demandé, une seule fois pour le compte (E2EE-AUTO §8).
    private func askImportPasswordIfNeeded() {
        guard E2EEV2ServerGate.autoActive, usesV2, v2LegacyReadings.isEmpty,
              v2Legacy.contains(where: { E2EEAutoHistoryImporter.requiresV1Key($0) && $0.deletedAt == nil && !v2ImportedV1Ids.contains($0.id) }),
              let scope = LocalAccountScope.sessionSnapshot()?.ownerScopeId else { return }
        let key = "e2ee.auto.importPasswordAsked.\(scope)"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        showImportUnlock = true
    }

    /// Importe en v2 les messages v1 lus ici qu'aucun import vérifié ne cite
    /// encore (E2EE-AUTO §8), par lots de 5, puis relit le fil.
    private func importLegacyHistoryIfNeeded() async {
        guard !v2ImportRunning, usesV2, E2EEV2ServerGate.autoActive else { return }
        let candidates = v2Legacy.compactMap { item -> E2EEAutoHistoryImporter.Candidate? in
            // Seul un texte v1 déchiffré s'importe, avec ses pièces (§8) : une pièce seule reste « non importée ».
            guard item.isEncrypted, !v2ImportedV1Ids.contains(item.id), !v2ImportSettled.contains(item.id),
                  let text = v2LegacyReadings[item.id],
                  let source = E2EEAutoHistoryImporter.source(item, text: text, conversationId: conversation.id) else { return nil }
            var candidate = E2EEAutoHistoryImporter.candidate(source)
            candidate?.pieces = E2EEAutoHistoryImporter.pieces(of: item)
            return candidate
        }
        guard !candidates.isEmpty else { return }
        v2ImportRunning = true
        defer { v2ImportRunning = false }
        let messaging = services.e2eeV2Messaging
        let (conversationId, isGroup) = (conversation.id, conversation.isGroup)
        let participantIds = conversation.participants.map(\.userId)
        let e2ee = self.e2ee
        let blobs = messaging.blobClient()
        let work = E2EEAutoHistoryImporter.workDirectory()
        let report = await E2EEAutoHistoryImporter.run(candidates) { candidate in
            var body = candidate.body
            if !candidate.pieces.isEmpty {
                // Pièces v1 (révision 16) : relues, déchiffrées, renvoyées en blobs neufs ; une attente garde le message.
                guard let e2ee, let (client, _) = blobs,
                      let prepared = await E2EEAutoHistoryImporter.prepareAttachments(
                          candidate, workDirectory: work,
                          read: { piece in
                              await E2EEAutoHistoryImporter.read(piece, in: work) { iv, ciphertext in
                                  try await e2ee.decryptLegacyAttachment(conversationId: conversationId, iv: iv, ciphertext: ciphertext)
                              }
                          },
                          upload: { file in await Self.uploadImportedPiece(file, client: client, in: work) }
                      ) else { return .waiting }
                body = prepared
            }
            return E2EEAutoHistoryImporter.outcome(await messaging.send(
                .init(body: .historyImport(body), replyToRef: nil, mentions: [], ttlSeconds: candidate.ttlSeconds),
                clientRequestId: candidate.clientRequestId, conversationId: conversationId, isGroup: isGroup,
                participantIds: participantIds, retained: true
            ))
        }
        if !report.stopped {
            await messaging.declareAfterImport(conversationId: conversationId, isGroup: isGroup, participantIds: participantIds)
        }
        v2ImportSettled.formUnion(report.outcomes.filter { $0.value != .retry && $0.value != .waiting }.keys)
        await loadV2()
    }

    /// Chiffre une pièce v1 relue sous une nouvelle clé de média et l'envoie en
    /// blob (§7.4) ; un `blobId` refusé ou périmé repart une fois sous un neuf.
    private nonisolated static func uploadImportedPiece(
        _ file: URL, client: E2EEAutoBlobClient, in work: URL
    ) async -> E2EEV2BlobEncryptionManifest? {
        for _ in 0..<2 {
            let ciphertext = work.appendingPathComponent(UUID().uuidString + ".blob")
            defer { try? FileManager.default.removeItem(at: ciphertext) }
            guard let prepared = try? E2EEV2BlobFileEncryptor.encryptFile(
                sourceURL: file, ciphertextURL: ciphertext, blobId: E2EEAutoMediaPreparation.newBlobId()
            ) else { return nil }
            switch await client.upload(prepared) {
            case .complete: return prepared.manifest
            case .restart: continue
            case .failure: return nil
            }
        }
        return nil
    }

    /// Les messages déjà déchiffrés et gardés sur l'appareil, affichés tout de
    /// suite (retour du 09/11 : un chargement à chaque ouverture) ; la relève
    /// réseau complète ensuite. Ni accusé ni repère « non lus » ici.
    private func showStoredV2IfAny() {
        guard usesV2, messages.isEmpty, !AppEnvironment.usesDemoData,
              let presentation = services.e2eeV2Messaging.storedThread(
                  conversationId: conversation.id, isGroup: conversation.isGroup,
                  participants: conversation.participants, limit: v2Limit
              ) else { return }
        let hidden = E2EEV2HiddenMessagesStore.hiddenRefs(conversationId: conversation.id)
        let thread = Self.normalized(presentation.messages.filter { !hidden.contains($0.id) })
        guard !thread.isEmpty else { return }
        openedFromStore = true
        v2HasOlder = presentation.hasOlder
        v2HistoryTrimmed = presentation.historyTrimmed
        v2Imports = presentation.imports
        v2Media = presentation.media
        v2Cards = presentation.cards
        pollsByMessageId.merge(presentation.polls) { _, new in new }
        v2BlobEnvelopes = presentation.blobEnvelopes
        v2LegacyCaptions = presentation.legacyCaptions
        refreshMembershipEvents(thread: thread)
        // Le repère « non lus » se calcule dès ces messages : l'ouverture s'y place d'emblée,
        // au lieu d'y remonter une à trois secondes plus tard, à la relève. Celle-ci le
        // recalcule (même message, compte à jour), ou le pose si aucun non-lu n'est gardé ici.
        unreadDivider = UnreadDivider.make(
            messages: thread, lastReadAt: conversation.lastReadAt, currentUserId: currentUserId,
            imports: Set(presentation.imports.keys)
        )
        messages = thread
    }

    /// Les lignes grises du fil, relues de la chaîne gardée quand le fil est relevé, jamais à chaque image.
    private func refreshMembershipEvents(thread: [MessageItem]) {
        var events: [E2EEV2MembershipEvent] = []
        let names = conversation.participants.reduce(into: memberNames) { $0[$1.userId] = $1.user }
        if names != memberNames { memberNames = names }
        if let own = currentUserId, !AppEnvironment.usesDemoData,
           let input = services.e2eeV2Messaging.membershipInput(conversationId: conversation.id) {
            func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1_000).rounded(.down)) }
            events = E2EEV2MembershipEvents.thread(
                input, isGroup: conversation.isGroup, ownUserId: own,
                members: names,
                firstMessageMs: thread.compactMap(\.createdAt).min().map(milliseconds),
                reachedStart: !v2HasOlder && !v2HistoryTrimmed,
                conversationCreatedAtMs: conversation.createdAt.map(milliseconds)
            )
        }
        guard events != v2MembershipEvents else { return }
        // Un membre ajouté ou retiré ailleurs pendant que le fil est ouvert : titre et nombre suivent.
        if hasLoadedOnce, conversation.isGroup, events.last != v2MembershipEvents.last { Task { await refreshMembers() } }
        v2MembershipEvents = events
    }

    private func changeGroup(title: String?, participants: [ConversationParticipant]) {
        groupChange = ConversationGroupChange(from: listedConversation, title: title, participants: participants)
    }

    private func refreshMembers() async {
        let before = groupChange
        guard let fresh = try? await service.conversation(id: conversation.id), !fresh.participants.isEmpty,
              // Un changement fait ici pendant la lecture est plus frais qu'elle.
              groupChange == before else { return }
        changeGroup(title: fresh.title, participants: fresh.participants)
    }

    private func loadV2Once() async {
        defer { hasLoadedOnce = true }
        switch await services.e2eeV2Messaging.thread(
            conversationId: conversation.id, isGroup: conversation.isGroup, participants: conversation.participants,
            limit: v2Limit, legacy: v2Legacy, legacyReadings: v2LegacyReadings
        ) {
        case .thread(let presentation):
            v2HasOlder = presentation.hasOlder
            v2HistoryTrimmed = presentation.historyTrimmed
            v2ReactionsAvailable = presentation.reactionsAvailable
            // Un texte local que le serveur a déjà accepté (renvoyé par la reprise en arrière-plan,
            // ou passé juste avant la coupure) n'a plus à rester « non envoyé » (B02).
            let accepted = presentation.clientRequestIds
            for (localId, pending) in pendingSends where accepted.contains(pending.idempotencyKey) {
                pendingSends[localId] = nil
                sendStatus[localId] = nil
                queuedSends.remove(localId)
            }
            let localPending = messages.filter {
                pendingSends[$0.id] != nil || pendingAttachmentSends[$0.id] != nil || pendingE2EEMedia[$0.id] != nil
            }
            let restored = await restoredV2Messages(accepted: accepted) + restoredMediaMessages(accepted: accepted)
            let hidden = E2EEV2HiddenMessagesStore.hiddenRefs(conversationId: conversation.id)
            let knownIds = Set(messages.map(\.id))
            let thread = presentation.messages.filter { !hidden.contains($0.id) }
            let merged = Self.normalized(thread + localPending + restored)
            // Le message envoyé peut arriver par le flux avant l'accusé : sa bulle locale s'efface alors.
            let confirmed = localIdsConfirmed(by: thread.filter { !knownIds.contains($0.id) })
            let next = confirmed.isEmpty ? merged : merged.filter { !confirmed.contains($0.id) }
            if next != messages { setMessagesAnimatingArrivals(next) }
            refreshMembershipEvents(thread: next)
            v2Notices = presentation.notices
            if v2DeviceChangeTimesMs != presentation.deviceChangeTimesMs { v2DeviceChangeTimesMs = presentation.deviceChangeTimesMs }
            if v2Imports != presentation.imports { v2Imports = presentation.imports }
            if v2Media != presentation.media { v2Media = presentation.media }
            if v2Cards != presentation.cards { v2Cards = presentation.cards }
            for (messageId, poll) in presentation.polls where pollsByMessageId[messageId] != poll {
                pollsByMessageId[messageId] = poll
            }
            v2BlobEnvelopes = presentation.blobEnvelopes
            if v2LegacyCaptions != presentation.legacyCaptions { v2LegacyCaptions = presentation.legacyCaptions }
            v2ImportedV1Ids = presentation.importedV1Ids
            v2LastIncomingEnvelopeId = presentation.lastIncomingEnvelopeId
            v2LastIncomingSequence = presentation.lastIncomingSequence
            computeUnreadDividerIfNeeded()
            Task { await acknowledgeDelivery() }
            errorMessage = nil
            noLongerMember = false
        case .failure(let failure) where failure.statusCode == 404 && failure.code == "E2EE_CONVERSATION_NOT_FOUND":
            errorMessage = nil
            noLongerMember = true
            // Effacement automatique SEULEMENT si la chaîne signée gardée prouve le
            // départ : le 404 seul peut être une erreur du serveur, et un
            // effacement ne se rattrape pas (choix d'Alexandre du 09/11). Sinon la
            // carte garde « Effacer de cet iPhone ».
            if services.e2eeV2Messaging.storedChainProvesDeparture(
                conversationId: conversation.id, isGroup: conversation.isGroup
            ) {
                await eraseLocalCopy(thenClose: false)
            }
        case .failure(let failure):
            errorMessage = failure.kind == .retryable
                ? EncryptedConversationSurfaces.threadRetryableText(failure)
                : String(localized: "Cette conversation chiffrée n’a pas pu être lue pour l’instant.")
            // IOS-103 (a) : les textes et médias gardés sur l'appareil restent à l'écran même quand
            // le fil ne se lit pas ; la prochaine lecture réussie les échange contre ceux du serveur.
            let restored = await restoredV2Messages(accepted: []) + restoredMediaMessages(accepted: [])
            if !restored.isEmpty {
                let next = Self.normalized(messages + restored)
                if next != messages { setMessagesAnimatingArrivals(next) }
            }
        }
    }

    /// Envoi v2 d'un texte, d'une édition ou d'une suppression, sous le même
    /// identifiant à chaque essai : jamais deux signatures pour un message.
    private func sendV2(
        _ body: E2EEV2ContentPayloadV2.Body, replyToId: String?, ttlSeconds: Int, clientRequestId: String,
        notifyUserId: String = ""
    ) async -> Bool {
        let result = await services.e2eeV2Messaging.send(
            .init(body: body, replyToRef: replyToId, mentions: [], ttlSeconds: ttlSeconds, notifyUserId: notifyUserId),
            clientRequestId: clientRequestId, conversationId: conversation.id, isGroup: conversation.isGroup,
            participantIds: conversation.participants.map(\.userId)
        )
        if case .sent(let receipt, _) = result, let block = receipt.request {
            // DM-REQ-1 : le premier message d'une demande est parti ; la suite attend l'acceptation.
            requestState = block.messageRequest
        }
        if case .failure(let failure) = result, MessageRequestLimitError.isPending(failure) {
            await markRequestRefusal(clientRequestId: clientRequestId)
        }
        await refreshBlockState(after: result)
        if let failure = EncryptedConversationSurfaces.v2SendFailureMessage(result) {
            showActionError(failure)
            return false
        }
        await loadV2()
        return true
    }

    // MARK: Envois v2 gardés (B02)

    /// Garde le texte dans la file durable avant l'envoi : s'il échoue, il survit à la sortie de
    /// l'écran, et la reprise en arrière-plan le rejoue sous le même identifiant.
    private func stageV2Send(_ pending: PendingSend) async {
        guard let scope = LocalAccountScope.sessionSnapshot()?.ownerScopeId else { return }
        try? await MessageDraftStore.shared.stageV2Send(
            .init(
                clientRequestId: pending.idempotencyKey, conversationId: conversation.id, isGroup: conversation.isGroup,
                participantIds: conversation.participants.map(\.userId), text: pending.text, replyToRef: pending.replyToId,
                ttlSeconds: pending.ttlSeconds, createdAtMs: Int64(Date().timeIntervalSince1970 * 1_000)
            ),
            ownerScopeId: scope
        )
    }

    private func removeV2Send(clientRequestId: String) async {
        guard let scope = LocalAccountScope.sessionSnapshot()?.ownerScopeId else { return }
        await MessageDraftStore.shared.removeV2Send(clientRequestId: clientRequestId, ownerScopeId: scope)
    }

    /// Texte chiffré v2, gardé sur l'appareil avant l'envoi (B02) puis sous le même clientRequestId
    /// à chaque essai : l'enveloppe gardée repart à l'octet. Issues (QA-066, règle d'Android) :
    /// remis, la bulle attend la relève ; panne passagère, elle reste « En attente » et la reprise
    /// le renvoie seule ; refusé au premier envoi, elle part et le texte revient dans le champ ;
    /// refusé à un renvoi, ou mise à jour attendue, elle reste « Non envoyé » avec la cause.
    private func performV2TextSend(localId: String, pending: PendingSend, firstAttempt: Bool) async {
        let retry = services.v2SendRetry
        // La reprise l'envoie déjà : son issue mettra la bulle à jour.
        guard retry.reserve(pending.idempotencyKey) else { return }
        await stageV2Send(pending)
        let result = await services.e2eeV2Messaging.send(
            .init(body: .text(pending.text), replyToRef: pending.replyToId, mentions: [], ttlSeconds: pending.ttlSeconds),
            clientRequestId: pending.idempotencyKey, conversationId: conversation.id, isGroup: conversation.isGroup,
            participantIds: conversation.participants.map(\.userId), retained: true
        )
        retry.release(pending.idempotencyKey)
        if case .sent(let receipt, _) = result, let block = receipt.request {
            // DM-REQ-1 : le premier message d'une demande est parti ; la suite attend l'acceptation.
            requestState = block.messageRequest
        }
        if case .failure(let failure) = result, MessageRequestLimitError.isPending(failure) {
            requestState = .senderSent
        }
        await refreshBlockState(after: result)
        let disposition = E2EEV2PendingSendDisposition(result)
        let reason = disposition == .awaitingUpdate
            ? EncryptedConversationSurfaces.v2AwaitingUpdateReason(result)
            : EncryptedConversationSurfaces.v2SendFailureMessage(result) ?? String(localized: "Ce message chiffré n’a pas pu être envoyé.")
        switch disposition {
        case .delivered:
            // La bulle locale reste jusqu'à ce que la relève apporte celle du serveur
            // (même clientRequestId) : `loadV2Once` les échange dans la même mise à
            // jour. La retirer ici la faisait disparaître puis revenir (09/11).
            queuedSends.remove(localId)
            withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { sendStatus[localId] = nil }
            await removeV2Send(clientRequestId: pending.idempotencyKey)
            await loadV2()
            // Comme l'envoi en clair : premier message remis, on propose d'être prévenu
            // des réponses (TRX-01), une seule fois par appareil (IOS-014).
            Task { await services.notificationPriming.considerPriming(after: .messageSent) }
        case .transient:
            queuedSends.insert(localId)
            pendingSends[localId]?.failureReason = nil
            sendStatus[localId] = .sending
            retry.scheduleRetry()
            if firstAttempt {
                // Époque encore à synchroniser : l'avis d'Android, pas « Service indisponible ».
                let body: String
                if case .failure(let failure) = result {
                    body = EncryptedConversationSurfaces.queuedSendNotice(failure, isOnline: networkPath.isOnline)
                } else {
                    body = String(localized: "En attente de la clé de cette conversation chiffrée.")
                }
                inAppNotifications.show(SQInAppNotificationItem(body: body, variant: .info))
            }
        case .refused where firstAttempt:
            queuedSends.remove(localId)
            await removeV2Send(clientRequestId: pending.idempotencyKey)
            services.e2eeV2Messaging.abandon(clientRequestId: pending.idempotencyKey, conversationId: conversation.id)
            pendingSends[localId] = nil
            sendStatus[localId] = nil
            withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { messages.removeAll { $0.id == localId } }
            returnToComposer(pending.text)
            showActionError(reason)
            Haptics.error()
        case .refused, .awaitingUpdate:
            // Plus rejoué par la reprise : « Renvoyer » le garde de nouveau.
            queuedSends.remove(localId)
            if let scope = LocalAccountScope.sessionSnapshot()?.ownerScopeId {
                await MessageDraftStore.shared.markV2SendFailed(
                    clientRequestId: pending.idempotencyKey, reason: reason, ownerScopeId: scope
                )
            }
            pendingSends[localId]?.failureReason = reason
            withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { sendStatus[localId] = .failed }
            if firstAttempt { showActionError(reason) }
            Haptics.error()
        }
    }

    /// Issue d'un renvoi fait par la reprise en arrière-plan (QA-066).
    private func applyV2SendResolution(_ resolution: E2EEV2PendingSendScheduler.Resolution) async {
        let localId = pendingSends.first { $0.value.idempotencyKey == resolution.clientRequestId }?.key
        if let localId { queuedSends.remove(localId) }
        switch resolution.outcome {
        case .delivered:
            if let localId { withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { sendStatus[localId] = nil } }
            await loadV2()
        case .awaitingUpdate(let reason):
            guard let localId else { return }
            pendingSends[localId]?.failureReason = reason
            withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { sendStatus[localId] = .failed }
        case .refused(let reason):
            if let localId {
                pendingSends[localId] = nil
                sendStatus[localId] = nil
                withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { messages.removeAll { $0.id == localId } }
            }
            returnToComposer(resolution.text)
            showActionError(reason)
        }
    }

    /// Texte refusé (QA-066) : il revient dans le champ, avant ce qui y a été écrit depuis.
    private func returnToComposer(_ text: String) {
        let merged = MessageDraftStore.merged(text, before: draftAutosaver?.text ?? "")
        draftAutosaver?.textChanged(merged)
        if editTarget == nil { seedComposer(merged) }
    }

    /// Textes v2 restés dans la file durable (appli quittée, panne passagère) : ils reviennent en bulles
    /// « En attente », renvoyées tout de suite par la reprise (QA-066) ; ceux qu'elle ne rejoue plus
    /// reviennent « Non envoyé » avec Renvoyer / Supprimer. Ceux que le serveur a déjà acceptés quittent la file.
    private func restoredV2Messages(accepted: Set<String>) async -> [MessageItem] {
        guard let scope = LocalAccountScope.sessionSnapshot()?.ownerScopeId else { return [] }
        let known = Set(pendingSends.values.map(\.idempotencyKey))
        var restored: [MessageItem] = []
        for record in await MessageDraftStore.shared.pendingV2Sends(ownerScopeId: scope, conversationId: conversation.id) {
            if accepted.contains(record.clientRequestId) {
                await MessageDraftStore.shared.removeV2Send(clientRequestId: record.clientRequestId, ownerScopeId: scope)
                continue
            }
            guard !known.contains(record.clientRequestId) else { continue }
            let localId = "local-\(record.clientRequestId)"
            pendingSends[localId] = PendingSend(
                text: record.text, replyToId: record.replyToRef, idempotencyKey: record.clientRequestId,
                ttlSeconds: record.ttlSeconds, restored: true, failureReason: record.failureReason
            )
            if record.failureReason == nil {
                sendStatus[localId] = .sending
                queuedSends.insert(localId)
            } else {
                sendStatus[localId] = .failed
            }
            restored.append(makeOptimisticMessage(
                id: localId, text: record.text, replyToId: record.replyToRef,
                createdAt: Date(timeIntervalSince1970: Double(record.createdAtMs) / 1_000)
            ))
        }
        if restored.contains(where: { queuedSends.contains($0.id) }) {
            let retry = services.v2SendRetry
            Task { await retry.runNow() }
        }
        return restored
    }

    /// Calculé une fois, à la première lecture : les messages qui arrivent ensuite ne déplacent pas le repère.
    private func computeUnreadDividerIfNeeded() {
        guard !unreadDividerComputed, messages.contains(where: { !$0.id.hasPrefix("local-") }) else { return }
        unreadDividerComputed = true
        unreadDivider = UnreadDivider.make(
            messages: messages, lastReadAt: conversation.lastReadAt, currentUserId: currentUserId, imports: Set(v2Imports.keys)
        )
    }

    private func load() async {
        defer { hasLoadedOnce = true }
        if AppEnvironment.usesDemoData {
            // Le fil de démo de la conversation s'il existe (cartes de site P2-47 comprises).
            let thread = MessageItem.demo.filter { $0.conversationId == conversation.id }
            messages = thread.isEmpty ? (conversation.lastMessage.map { [$0] } ?? MessageItem.demo) : Self.normalized(thread)
            errorMessage = nil
            return
        }
        // La reprise ne doit jamais retarder l'ouverture de la conversation. Le backend
        // deduplique par clientRequestId si deux ouvertures reveillent la meme ligne.
        // Les pièces jointes en file ne repartent plus en silence ici : elles reviennent
        // en bulles « Non envoyé » (Renvoyer / Supprimer), voir `restoredPendingAttachments`.
        Task { await service.retryPendingTextMessages() }
        do {
            let page = try await service.messages(conversationId: conversation.id, cursor: nil)
            // Les bulles locales encore en cours d'envoi (ou en échec, rejouables)
            // ne sont pas encore sur le serveur : un rechargement ne doit pas les
            // faire disparaître.
            let localPending = messages.filter {
                pendingSends[$0.id] != nil || pendingAttachmentSends[$0.id] != nil || pendingE2EEMedia[$0.id] != nil
            }
            messages = Self.normalized(page.messages + localPending + (await restoredFailedMessages()) + (await restoredPendingAttachments()))
            computeUnreadDividerIfNeeded()
            olderCursor = (page.hasMore ?? (page.nextCursor != nil)) ? page.nextCursor : nil
            // Une page sans accusés ne vide pas ceux déjà lus (« Lu » qui clignotait).
            if !receiptsKnown, let receipts = page.readReceipts, receipts != readReceipts { readReceipts = receipts }
            errorMessage = nil
            if membershipLoss != nil { membershipLoss = nil; noLongerMember = false }
            advanceLastSync(with: page.messages)
            await refreshE2EEState()
            await decryptLoadedMessages()
            refreshPolls()
            await acknowledgeDelivery()
            await refreshReceipts()
            await sendOwedRead()
        } catch let error where ConversationMembershipLoss(error: error) != nil {
            membershipLoss = ConversationMembershipLoss(error: error)
            errorMessage = nil
            noLongerMember = true
        } catch {
            errorMessage = error.userFacingMessage
        }
    }

    /// Bulles locales « en cours d'envoi » dont le message serveur vient d'arriver par le flux
    /// avant la réponse HTTP : sans ça, le texte s'affichait deux fois un instant. Chaque message
    /// serveur n'en confirme qu'une (deux « ok » d'affilée), et seuls les messages nouveaux comptent.
    private func localIdsConfirmed(by arrived: [MessageItem]) -> Set<String> {
        var free = arrived.filter { $0.senderId == currentUserId && !$0.id.hasPrefix("local-") }
        guard !free.isEmpty else { return [] }
        var confirmed = Set<String>()
        for local in messages where sendStatus[local.id] == .sending {
            if let pending = pendingSends[local.id] {
                guard let hit = free.firstIndex(where: {
                    $0.replyToId == pending.replyToId && displayedContent(for: $0) == pending.text
                }) else { continue }
                free.remove(at: hit)
                confirmed.insert(local.id)
            } else if let attachment = pendingAttachmentSends[local.id], attachment.clientRequestId == nil {
                let kind = attachment.kind.uppercased()
                guard let hit = free.firstIndex(where: { item in
                    item.replyToId == attachment.replyToId
                        && displayedContent(for: item) == attachment.caption
                        && item.attachments.contains { $0.kind.uppercased() == kind }
                }) else { continue }
                free.remove(at: hit)
                confirmed.insert(local.id)
            }
        }
        return confirmed
    }

    /// Erreur d'une action (envoi, réaction, appel…) : bandeau passager. Seul
    /// l'échec du chargement affiche « Messages indisponibles », dont le bouton
    /// recharge la conversation ; une erreur d'appel s'y retrouvait (SOC-14).
    private func showActionError(_ message: String) {
        inAppNotifications.showError(message)
    }

    /// Signalement d'un message (SOC-12). En conversation chiffrée, la clé de
    /// la conversation part chiffrée pour la seule modération, comme sur le
    /// web ; la feuille le dit avant l'envoi.
    private func report(_ message: MessageItem, reason: ReportReason, comment: String?) async throws {
        if usesV2 {
            // §11 : rapport scellé pour la seule clé de modération, sans clé de conversation.
            try await services.e2eeV2Messaging.report(refs: [message.id], reason: reason, conversationId: conversation.id)
            inAppNotifications.show(SQInAppNotificationItem(
                body: String(localized: "Signalement envoyé. Merci, l’équipe de modération va l’examiner."),
                variant: .success
            ))
            return
        }
        var wrappedKey: String?
        if isE2EE {
            guard let e2ee else { throw E2EEError.locked }
            wrappedKey = try await e2ee.moderationWrappedConversationKey(conversationId: conversation.id)
        }
        try await service.reportMessages(
            messageIds: [message.id],
            reason: reason.rawValue,
            details: comment,
            moderationWrappedKeyB64: wrappedKey
        )
        // Sans clé de modération côté serveur, le signalement part quand même,
        // mais le message chiffré restera illisible pour l'équipe : on le dit.
        let readable = !isE2EE || wrappedKey != nil
        inAppNotifications.show(SQInAppNotificationItem(
            body: readable
                ? String(localized: "Signalement envoyé. Merci, l’équipe de modération va l’examiner.")
                : String(localized: "Signalement envoyé. Ce message étant chiffré, l’équipe de modération ne pourra pas en lire le contenu."),
            variant: .success
        ))
    }

    /// Pagination ascendante : charge la page de messages plus anciens et la
    /// préfixe à la liste (cf. audit COMPLETENESS-04). En cas d'absence de
    /// curseur (début de l'historique atteint), ne fait rien.
    private func loadOlder() async {
        if usesV2 {
            await loadOlderV2()
            return
        }
        guard !AppEnvironment.usesDemoData, !isLoadingOlder, let cursor = olderCursor else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        do {
            let page = try await service.messages(conversationId: conversation.id, cursor: cursor)
            let known = Set(messages.map(\.id))
            let older = Self.normalized(page.messages).filter { !known.contains($0.id) }
            olderLoadFailed = false
            guard !older.isEmpty else { olderCursor = nil; return }
            let anchorId = messages.first?.id              // tête AVANT insertion
            messages.insert(contentsOf: older, at: 0)
            olderCursor = (page.hasMore ?? (page.nextCursor != nil)) ? page.nextCursor : nil
            prependAnchorId = anchorId                      // réancre le scroll (MSG-FLUIDITY-01)
            await decryptLoadedMessages()
            refreshPolls()
            await syncCallHistory()
        } catch {
            // L'historique déjà chargé reste utilisable ; « Réessayer » relance la page.
            if !error.isCancellation { olderLoadFailed = true }
        }
    }

    /// Les anciens messages n'ont pas pu être lus : la sentinelle ne se redéclenche pas
    /// d'elle-même, le bouton relance la page.
    private var olderRetryRow: some View {
        VStack(spacing: SQSpace.xs) {
            Text("Impossible de charger la suite")
                .font(SQType.callout)
                .foregroundStyle(SQColor.labelSecondary)
                .sqAnnounce("Impossible de charger la suite")
            Button {
                olderLoadFailed = false
                Task { await loadOlder() }
            } label: {
                Text("Réessayer")
                    .font(SQType.callout(.semibold))
                    .foregroundStyle(SQColor.accentInk)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityIdentifier("conversation.loadOlder.retry")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, SQSpace.sm)
    }

    /// Fil v2 : la page précédente vient du magasin local, sans réseau.
    private func loadOlderV2() async {
        guard v2HasOlder, !isLoadingOlder else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        let anchorId = messages.first?.id
        v2Limit += E2EEV2ThreadWindow.pageSize
        // Une relève déjà en cours (relevé, flux, notification, ouverture) fait revenir
        // `loadV2` tout de suite : on attend qu'elle ait relu la fenêtre agrandie. Sans cela,
        // l'écran se recalait sur l'ancien premier message avant l'arrivée des plus anciens,
        // puis sautait une seconde fois à leur insertion. Un second essai couvre une relève
        // annulée avant de refaire son passage.
        for _ in 0..<2 {
            await loadV2()
            while v2LoadInFlight, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if messages.first?.id != anchorId { break }
        }
        if messages.first?.id != anchorId { prependAnchorId = anchorId }
        await syncCallHistory()
    }

    private func advanceLastSync(with items: [MessageItem]) {
        // La borne suit uniquement les dates SERVEUR des messages reçus. Partir de
        // l'horloge du téléphone faisait sauter, à un appareil en avance, les
        // messages arrivés entre l'heure serveur et la sienne (SOC-40). Sans
        // message, elle reste à `.distantPast` et le prochain rafraîchissement
        // recharge la page, ce qui est sans coût pour une conversation vide.
        var bound = lastSync
        for item in items {
            for date in [item.createdAt, item.editedAt, item.deletedAt].compactMap({ $0 }) where date > bound {
                bound = date
            }
        }
        lastSync = bound
    }

    private func startSync() {
        guard !AppEnvironment.usesDemoData else { return }
        stopSync()
        let engine = MessageSyncEngine(sse: services.sse)
        let conversationId = conversation.id
        MessageSyncLog.logger.debug("startSync \(conversationId, privacy: .public)")
        syncTask = Task {
            for await trigger in engine.refreshEvents(conversationId: conversationId) {
                if Task.isCancelled { return }
                MessageSyncLog.logger.debug("trigger \(String(describing: trigger), privacy: .public)")
                switch trigger {
                case .typingEvent(let userIds):
                    await MainActor.run {
                        // Le serveur renvoie aussi notre propre frappe : seule celle des autres compte.
                        let others = userIds.filter { $0 != currentUserId }
                        guard let typer = others.first else { return }
                        typingUserId = typer
                        withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { typingUntil = Date().addingTimeInterval(5) }
                    }
                case .viewingEvent:
                    await refreshViewers()
                case .callEvent(let event):
                    await MainActor.run { acceptCallEvent(event) }
                case .secretPolicyEvent:
                    await refreshSecretPolicy()
                case .receiptsEvent(let userId):
                    // Notre propre « lu » ou « distribué » revient aussi par le flux : sans objet.
                    if let userId, userId == currentUserId { continue }
                    scheduleReceiptsRefresh()
                case .stateEvent:
                    await MainActor.run { if threadTarget != nil { threadRefreshToken &+= 1 } }
                    // Les événements d'état que provoque notre propre « lu » reviennent dans la seconde :
                    // on laisse passer ce délai plutôt que de relire 80 messages pour rien.
                    let sinceOwnRead = Date().timeIntervalSince(readGate.lastMarkReadAt)
                    if sinceOwnRead < 1 { try? await Task.sleep(nanoseconds: UInt64((1 - sinceOwnRead) * 1_000_000_000)) }
                    // Une conversation v2 ne se relit jamais par la page v1.
                    if usesV2 { await loadV2() } else { await refreshLatestPageState() }
                case .serverEvent, .polling:
                    await MainActor.run { if threadTarget != nil { threadRefreshToken &+= 1 } }
                    // Le flux ne rejoue pas les appels terminés pendant une coupure : on relit les plus récents.
                    if trigger.catchesUpMissedEvents {
                        await refreshRecentCalls()
                        await refreshSenderRequestState()
                        // Ni « distribué » ni « lu » ne sont rejoués : sans cette relecture,
                        // le dernier message restait « Envoyé » jusqu'à la réouverture.
                        await refreshReceipts()
                    }
                    if usesV2 {
                        await loadV2()
                        await markReadIfLastIncoming()
                    } else {
                        await refreshDelta()
                    }
                    await sendOwedRead()
                }
            }
            MessageSyncLog.logger.debug("sync stream ended \(conversationId, privacy: .public)")
        }
    }

    private func stopSync() {
        syncTask?.cancel()
        syncTask = nil
        receiptsTask?.cancel()
        receiptsTask = nil
    }

    /// Présence « actif sur la conversation » (parité Android) : on signale au
    /// backend qu'on regarde la conv (ping 30 s) ; il diffuse l'event `viewing`
    /// aux autres participants. Coupé en arrière-plan / à la fermeture.
    private func startActivePing() {
        guard !AppEnvironment.usesDemoData else { return }
        activePingTask?.cancel()
        let conversationId = conversation.id
        activePingTask = Task {
            var refused = false
            while !Task.isCancelled {
                // Sous le voile de Face ID, personne ne lit ; une demande en aperçu n'annonce rien.
                if !holdsProtection, !isPreviewingRequest, !noLongerMember {
                    let accepted = await service.setConversationActive(conversationId: conversationId, active: true)
                    // Retiré du groupe pendant que le fil est ouvert : rien d'autre ne le disait avant le
                    // prochain message (24/12). Une relecture par refus : un blocage est refusé aussi.
                    if !accepted, !refused, !Task.isCancelled {
                        if usesV2 { await loadV2() } else { await load() }
                    }
                    refused = !accepted
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func stopActivePing(sendLeave: Bool) {
        activePingTask?.cancel()
        activePingTask = nil
        if sendLeave {
            let conversationId = conversation.id
            Task { await service.setConversationActive(conversationId: conversationId, active: false) }
        }
    }

    private func refreshViewers() async {
        let viewers = await service.conversationViewers(conversationId: conversation.id)
        await MainActor.run {
            viewersKnown = true
            withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { conversationViewers = viewers }
        }
    }

    /// Vrai quand l'autre participant (1:1) regarde actuellement la conversation.
    private var otherIsViewing: Bool {
        guard !conversation.isGroup, let uid = currentUserId else { return false }
        guard let otherId = conversation.participants.first(where: { $0.userId != uid })?.userId else { return false }
        return conversationViewers.contains(otherId)
    }

    private func refreshDelta() async {
        guard lastSync != .distantPast else {
            await load()
            return
        }
        // Petit recouvrement pour absorber les horloges décalées ; la
        // normalisation dédoublonne par id.
        let since = lastSync.addingTimeInterval(-2)
        do {
            let delta = try await service.messagesDelta(conversationId: conversation.id, since: since)
            guard !delta.isEmpty else { return }
            // Ne réagir qu'aux changements réellement nouveaux : le recouvrement
            // re-renvoie toujours les derniers messages, et markRead déclenche un
            // événement SSE read_state — sans ce garde on boucle indéfiniment.
            let knownIds = Set(messages.map(\.id))
            let known = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            let fresh = delta.filter { $0.isNewerDelta(than: known[$0.id]) }
            guard !fresh.isEmpty else { return }
            MessageSyncLog.logger.debug("delta since=\(since.ISO8601Format(), privacy: .public) -> \(fresh.count) nouveau(x)")
            await MainActor.run {
                setMessagesAnimatingArrivals(Self.normalized(messages + fresh))
                advanceLastSync(with: delta)
            }
            await decryptLoadedMessages()
            let confirmed = localIdsConfirmed(by: fresh.filter { !knownIds.contains($0.id) })
            if !confirmed.isEmpty { messages.removeAll { confirmed.contains($0.id) } }
            refreshPolls()
            await loadPinned()
            await acknowledgeDelivery()
            if readGate.bottom.allowsReading(isNearBottom: isNearBottom) { await markRead() }
        } catch {
            MessageSyncLog.logger.error("delta erreur: \(error.localizedDescription, privacy: .public)")
            SQDiagnostics.record(error, area: .messageSync)
        }
    }

    // MARK: Appels dans le fil

    /// Rangée centrée d'un appel terminé : toucher rappelle, dans le même mode. Sans rappel possible
    /// (blocage, hors connexion), elle reste une ligne d'historique lisible, plus un bouton pâli.
    private func callRow(_ event: CallThreadEvent) -> some View {
        let missed = event.isMissedForReader(currentUserId: currentUserId)
        let summary = event.summary(currentUserId: currentUserId)
        let time = event.startedAt.sqFormatted(date: .none)
        let canRecall = SQFeatures.callsEnabled && canCall
        let pill = HStack(spacing: SQSpace.xs) {
            Image(systemName: event.systemImage)
                .font(.system(size: 11, weight: .semibold))
                .accessibilityHidden(true)
            Text(verbatim: summary)
                .font(SQType.micro)
            Text(verbatim: time)
                .font(SQType.micro(.regular))
                .monospacedDigit()
        }
        .foregroundStyle(missed ? SQColor.dangerInk : SQColor.chipInk)
        .padding(.horizontal, SQSpace.sm2)
        .padding(.vertical, 4)
        .background(missed ? SQColor.dangerSoft : SQColor.chip, in: Capsule(style: .continuous))
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        return Group {
            if canRecall {
                Button {
                    Haptics.selection()
                    startCall(mode: event.mode == .video ? "video" : "audio")
                } label: { pill }
                .buttonStyle(.plain)
            } else {
                pill
            }
        }
        .frame(maxWidth: .infinity)
        .id("call-\(event.callId)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(summary), \(time)"))
        .accessibilityHint(canRecall ? Text("Rappeler") : Text(verbatim: ""))
        .accessibilityAddTraits(canRecall ? .isButton : .isStaticText)
        .accessibilityIdentifier("conversation.callRow")
    }

    /// Route absente ou refusée : le fil reste sans appels, sans message d'erreur.
    private func callsAreUnavailable(_ error: Error) -> Bool {
        guard case APIError.http(let status, _, _, _, _) = error else { return false }
        return [403, 404, 405, 501].contains(status)
    }

    /// Charge l'historique d'appels jusqu'à couvrir la plage de dates des messages
    /// chargés ; tout l'historique quand il n'y a plus de messages plus anciens.
    private func syncCallHistory() async {
        guard !callsUnavailable, !callsLoading, !callsExhausted else { return }
        callsLoading = true
        defer { callsLoading = false }
        let hasOlderMessages = usesV2 ? v2HasOlder : olderCursor != nil
        let coverFrom: Date? = hasOlderMessages ? messages.compactMap(\.createdAt).min() : nil
        for _ in 0..<5 {
            if let coverFrom, callsFetchedOnce, let oldest = callEvents.last?.startedAt, oldest <= coverFrom { break }
            do {
                let page = try await service.callThreadHistory(conversationId: conversation.id, before: callsNextBefore, limit: 50)
                guard !Task.isCancelled else { return }
                callEvents = CallThreadPlacement.merge(callEvents, with: page.events)
                callsFetchedOnce = true
                callsNextBefore = page.nextBefore
                if page.nextBefore == nil || page.events.isEmpty {
                    callsExhausted = true
                    break
                }
            } catch {
                if callsAreUnavailable(error) {
                    callsUnavailable = true
                    callEvents = []
                }
                break
            }
        }
    }

    /// Relit la page la plus récente : après une coupure du flux, ou un appel dont le corps n'a pas pu être lu.
    private func refreshRecentCalls() async {
        guard !callsUnavailable, !AppEnvironment.usesDemoData,
              Date().timeIntervalSince(lastCallRefresh) > 30 else { return }
        lastCallRefresh = Date()
        do {
            let page = try await service.callThreadHistory(conversationId: conversation.id, before: nil, limit: 20)
            callEvents = CallThreadPlacement.merge(callEvents, with: page.events)
        } catch {
            if callsAreUnavailable(error) {
                callsUnavailable = true
                callEvents = []
            }
        }
    }

    /// Appel annoncé par le flux : inséré, sans doublon avec l'historique déjà chargé.
    private func acceptCallEvent(_ event: CallThreadEvent?) {
        guard !callsUnavailable else { return }
        guard let event else {
            lastCallRefresh = .distantPast
            Task { await refreshRecentCalls() }
            return
        }
        callEvents = CallThreadPlacement.merge(callEvents, with: [event])
    }

    // MARK: Conversation protégée

    /// Face ID n'est exigé que si l'appareil sait authentifier son propriétaire.
    private var protectionRequiresUnlock: Bool {
        secretPolicy?.requireBiometric == true && BiometricAuth.canAuthenticateDeviceOwner
    }

    /// Réglage jamais lu sur cet appareil : le fil reste masqué le temps de le lire.
    private var policyIsUnresolved: Bool {
        secretPolicy == nil && !policyFetchGaveUp && !AppEnvironment.usesDemoData
    }

    /// Pas avant que la route vers la conversation soit consommée : elle referme les pages du fil déjà ouvert.
    private var opensScheduledMessages: Bool {
        router.openScheduledMessagesIn == conversation.id && router.openConversationId == nil
            && hasLoadedOnce && !holdsProtection
    }

    /// Le fil ne doit être ni lu ni marqué comme lu.
    private var holdsProtection: Bool {
        policyIsUnresolved || (protectionRequiresUnlock && !protectionUnlocked)
    }

    private var showsProtectionVeil: Bool {
        holdsProtection
            || (protectionRequiresUnlock && scenePhase != .active)
            || (secretPolicy?.blockScreenshots == true && isScreenCaptured)
    }

    private var shouldPromptUnlock: Bool {
        protectionRequiresUnlock && !protectionUnlocked && !unlockDeclined && scenePhase == .active && !policyIsUnresolved
    }

    private var protectionVeil: some View {
        let recording = secretPolicy?.blockScreenshots == true && isScreenCaptured && !holdsProtection
        return ZStack {
            SQColor.bg.ignoresSafeArea()
            if policyIsUnresolved {
                SQSpinner().tint(SQColor.brandRed)
                    .accessibilityLabel("Chargement")
            } else if recording {
                protectionMessage(
                    systemImage: "record.circle",
                    title: "Enregistrement d’écran en cours",
                    detail: String(localized: "Le fil est masqué tant que l’écran est enregistré ou diffusé."),
                    unlockable: false
                )
            } else if protectionRequiresUnlock && !protectionUnlocked {
                protectionMessage(
                    systemImage: BiometricAuth.kind.systemImage,
                    title: "Conversation protégée",
                    detail: String(localized: "Déverrouille avec \(BiometricAuth.kind.label) pour lire ce fil."),
                    unlockable: scenePhase == .active
                )
            } else {
                Image(systemName: "lock.shield")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(SQColor.labelTertiary)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .topLeading) {
            Group {
                SQIconButton(inSplitDetail ? "xmark" : "chevron.left",
                             label: inSplitDetail ? "Fermer la conversation" : "Retour",
                             identifier: "conversation.veil.back") { closeConversation() }
                    .padding(SQSpace.lg)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation.veil")
    }

    private func protectionMessage(systemImage: String, title: LocalizedStringKey, detail: String, unlockable: Bool) -> some View {
        VStack(spacing: SQSpace.md) {
            Image(systemName: systemImage)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(SQColor.label)
                .frame(width: 64, height: 64)
                .background(SQColor.chip, in: RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
                .accessibilityHidden(true)
            Text(title)
                .font(SQType.stateTitle)
                .foregroundStyle(SQColor.label)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: detail)
                .font(SQType.callout)
                .foregroundStyle(SQColor.labelSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if unlockable {
                GradientButton("Déverrouiller", systemImage: BiometricAuth.kind.systemImage, isBusy: isAuthenticating) {
                    Task { await unlockProtection() }
                }
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
                .accessibilityIdentifier("conversation.veil.unlock")
            }
        }
        .padding(SQSpace.xl)
        .frame(maxWidth: 420)
    }

    private func unlockProtection() async {
        guard !isAuthenticating, protectionRequiresUnlock else { return }
        isAuthenticating = true
        defer { isAuthenticating = false }
        let granted = await BiometricAuth.authenticate(
            reason: String(localized: "Déverrouille cette conversation protégée."),
            allowPasscode: true
        )
        unlockDeclined = !granted
        guard granted else { return }
        protectionUnlocked = true
        await resumeRetainedReading()
    }

    /// Le fil devient lisible : la lecture et l'accusé reprennent là où ils étaient retenus.
    private func resumeRetainedReading() async {
        await acknowledgeDelivery()
        guard isOnScreen else { return }
        startActivePing()
        await markRead()
    }

    /// Lit le réglage du serveur et garde-le pour la prochaine ouverture.
    private func refreshSecretPolicy() async {
        guard !AppEnvironment.usesDemoData else { return }
        let wasHeld = holdsProtection
        if let known = secretPolicy { applySecretPolicy(known) }
        do {
            let fresh = try await service.secretPolicy(conversationId: conversation.id)
            ConversationSecretPolicyCache.store(fresh, conversationId: conversation.id)
            applySecretPolicy(fresh)
        } catch {
            // Sans réglage connu ni réseau, le fil s'ouvre : rien ne dit qu'il est protégé.
            if secretPolicy == nil { policyFetchGaveUp = true }
        }
        // Le fil était déjà chargé sous le voile : avant, sa lecture partait avec la page.
        if wasHeld, !holdsProtection, hasLoadedOnce { await resumeRetainedReading() }
    }

    private func applySecretPolicy(_ policy: ConversationSecretPolicy) {
        secretPolicy = policy
        ConversationSecretPolicyCache.store(policy, conversationId: conversation.id)
        if policy.ephemeralDefault, !ephemeralDefaultApplied {
            ephemeralDefaultApplied = true
            ephemeralEnabled = true
        }
    }

    /// Fenêtres qui montrent du contenu du fil : refermées quand le fil se reverrouille.
    private func dismissContentPresentations() {
        threadTarget = nil
        selectableText = nil
        forwardTarget = nil
        imageViewer = nil
        sharedPostComments = nil
        sharedPostDetail = nil
        showSearch = false
        showMedia = false
        showScheduled = false
        showReminders = false
        showSaved = false
    }

    private func signalTypingIfNeeded() {
        // Throttle 3 s, comme le composer web.
        guard Date().timeIntervalSince(lastTypingSignal) > 3, !isPreviewingRequest else { return }
        lastTypingSignal = Date()
        Task { await service.setTyping(conversationId: conversation.id) }
    }

    // MARK: Messagerie avancée — actions

    private func handleSearchSelection(_ messageId: String) {
        if messages.contains(where: { $0.id == messageId }) {
            revealMessage(messageId)
            return
        }
        // Message plus ancien que les pages chargées : on remonte l'historique
        // jusqu'à lui (de quoi couvrir ce que la recherche voit), puis on y défile.
        // Recharger la première page ne menait à rien (SOC-21).
        let pageLimit = EncryptedConversationSurfaces.searchPageLimit(usesV2: usesV2)
        Task {
            var pages = 0
            olderLoadFailed = false
            while !messages.contains(where: { $0.id == messageId }), olderCursor != nil || v2HasOlder, pages < pageLimit, !olderLoadFailed {
                while isLoadingOlder { try? await Task.sleep(for: .milliseconds(100)) }
                await loadOlder()
                pages += 1
            }
            guard messages.contains(where: { $0.id == messageId }) else {
                // Un réseau tombé n'est pas un message « trop ancien ».
                showActionError(olderLoadFailed
                    ? String(localized: "Impossible de charger la suite")
                    : String(localized: "Ce message est trop ancien pour être affiché ici."))
                return
            }
            // Laisse le réancrage de l'historique inséré se faire avant de défiler.
            try? await Task.sleep(for: .milliseconds(150))
            revealMessage(messageId)
        }
    }

    private func revealMessage(_ id: String) {
        scrollTargetId = id
        highlightMessage(id)
    }

    private func loadPinned() async {
        guard !AppEnvironment.usesDemoData else { return }
        do {
            pinnedMessages = try await service.pinnedMessages(conversationId: conversation.id)
            await decryptPinnedIfNeeded()
        } catch {
            MessageSyncLog.logger.error("pinned erreur: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func decryptPinnedIfNeeded() async {
        guard isE2EE, isE2EEUnlocked, let e2ee else { return }
        for pinned in pinnedMessages {
            guard let message = pinned.message, message.isEncrypted, decryptedMessages[message.id] == nil else { continue }
            decryptedMessages[message.id] = try? await e2ee.decryptText(conversationId: conversation.id, message: message)
        }
    }

    private func isPinned(_ message: MessageItem) -> Bool {
        pinnedMessages.contains { $0.messageId == message.id }
    }

    private func pin(message: MessageItem) async {
        do {
            try await service.pin(conversationId: conversation.id, messageId: message.id)
            await loadPinned()
            Haptics.success()
        } catch {
            showActionError(error.userFacingMessage)
            Haptics.error()
        }
    }

    private func unpin(message: MessageItem) async {
        do {
            try await service.unpin(conversationId: conversation.id, messageId: message.id)
            pinnedMessages.removeAll { $0.messageId == message.id }
            Haptics.success()
        } catch {
            showActionError(error.userFacingMessage)
            Haptics.error()
        }
    }

    private func requestTranscription(message: MessageItem) async {
        guard !transcriptionRequested.contains(message.id) else { return }
        transcriptionRequested.insert(message.id)
        do {
            if let transcription = try await service.transcription(messageId: message.id),
               let text = transcription.text, !text.isEmpty {
                transcriptions[message.id] = text
            } else {
                showActionError(String(localized: "Aucune transcription disponible pour ce message."))
            }
        } catch {
            showActionError(error.userFacingMessage)
        }
    }

    // MARK: Sondages

    /// Construit l'état des sondages à partir du metadata des messages chargés.
    /// Les votes/clôtures effectués via l'API écrasent ensuite cette base. Pour
    /// les conversations chiffrées, fusionne la question/les textes d'options
    /// déchiffrés (le metadata en clair ne porte que les identifiants).
    private func refreshPolls() {
        for message in messages {
            if let existing = pollsByMessageId[message.id] {
                // Un état issu d'un vote/clôture existe déjà : on garde ses
                // compteurs et on réinjecte simplement les textes déchiffrés (E2EE).
                if isE2EE, let decrypted = decryptedMessages[message.id] {
                    pollsByMessageId[message.id] = existing.mergingDecryptedTexts(decrypted)
                }
                continue
            }
            guard let metadata = PollMetadata.parse(fromMetadataJSON: message.metadata) else { continue }
            var poll = metadata.toPoll(currentUserId: currentUserId)
            if isE2EE, let decrypted = decryptedMessages[message.id] {
                poll = poll.mergingDecryptedTexts(decrypted)
            }
            pollsByMessageId[message.id] = poll
        }
    }

    private func pollCanClose(_ poll: MessagePoll) -> Bool {
        guard let uid = currentUserId else { return false }
        if poll.createdById == uid { return true }
        // Chiffré : les administrateurs d'après la chaîne signée, jamais le rôle servi.
        if usesV2 {
            return conversation.isGroup && services.e2eeV2Messaging.groupAdmins(conversationId: conversation.id)?.contains(uid) == true
        }
        // Owner/admin de groupe peuvent aussi clôturer (cf. route close).
        guard conversation.isGroup else { return false }
        let role = conversation.participants.first { $0.userId == uid }?.role
        return role == "owner" || role == "admin"
    }

    private func vote(messageId: String, pollId: String, optionIds: [String]) async {
        if usesV2 {
            // Vote chiffré (§7.7) : une annotation sur le sondage ; le décompte se refait à la relecture.
            // Le vote s'affiche tout de suite et revient en arrière si l'envoi échoue.
            let before = pollsByMessageId[messageId]
            let shown = before?.applyingMyVote(optionIds)
            if let shown { pollsByMessageId[messageId] = shown }
            Haptics.selection()
            if await sendV2(.r17(.pollVote(targetRef: messageId, optionIds: optionIds)), replyToId: nil,
                            ttlSeconds: ephemeralTTL, clientRequestId: UUID().uuidString) {
                return
            }
            if let before, pollsByMessageId[messageId] == shown { pollsByMessageId[messageId] = before }
            Haptics.error()
            return
        }
        do {
            let updated = try await service.votePoll(
                pollId: pollId,
                optionIds: optionIds,
                in: conversation
            )
            pollsByMessageId[messageId] = mergePollTexts(updated, messageId: messageId)
            Haptics.selection()
        } catch {
            showActionError(error.userFacingMessage)
            Haptics.error()
        }
    }

    private func closePoll(messageId: String, pollId: String) async {
        if usesV2 {
            if await sendV2(.r17(.pollClose(targetRef: messageId)), replyToId: nil,
                            ttlSeconds: ephemeralTTL, clientRequestId: UUID().uuidString) {
                Haptics.success()
            }
            return
        }
        do {
            let updated = try await service.closePoll(pollId: pollId, in: conversation)
            pollsByMessageId[messageId] = mergePollTexts(updated, messageId: messageId)
            Haptics.success()
        } catch {
            showActionError(error.userFacingMessage)
            Haptics.error()
        }
    }

    /// Sondage chiffré (E2EE-AUTO §7.7) ; renvoie le message d'erreur du formulaire.
    private func createE2EEPoll(question: String, labels: [String], multiSelect: Bool, endsAt: Date?) async -> String? {
        guard let body = E2EEAutoContentR17.newPoll(question: question, labels: labels, multipleChoice: multiSelect, closesAt: endsAt) else {
            return String(localized: "Ce sondage est trop long.")
        }
        let sent = await sendV2(.r17(body), replyToId: nil, ttlSeconds: ephemeralTTL, clientRequestId: UUID().uuidString)
        return sent ? nil : String(localized: "Le sondage n’a pas pu être envoyé. Réessaie.")
    }

    /// Réinjecte les textes déchiffrés (question/options) dans une réponse de
    /// vote/clôture pour les conversations chiffrées, où le serveur ne renvoie
    /// que les identifiants d'options.
    private func mergePollTexts(_ poll: MessagePoll, messageId: String) -> MessagePoll {
        guard isE2EE, let decrypted = decryptedMessages[messageId] else { return poll }
        return poll.mergingDecryptedTexts(decrypted)
    }

    // MARK: Actions

    /// Vide le champ de saisie de la sous-vue composer (PERF-MSG-01) via le canal seed.
    private func clearComposer() {
        composerSeed = ""
        composerSeedToken &+= 1
    }

    /// Pré-remplit le champ de saisie de la sous-vue composer (édition d'un message).
    private func seedComposer(_ value: String) {
        composerSeed = value
        composerSeedToken &+= 1
    }

    /// Remet le brouillon de la conversation dans le champ, à l'ouverture.
    private func restoreDraftIfNeeded() async {
        guard draftAutosaver == nil else { return }
        let autosaver = continuity?.draft(for: conversation.id) ?? MessageDraftAutosaver(conversationId: conversation.id)
        draftAutosaver = autosaver
        if stagedAttachments.isEmpty, let kept = continuity?.stagedAttachments, !kept.isEmpty { stagedAttachments = kept }
        if !autosaver.text.isEmpty, editTarget == nil {
            seedComposer(autosaver.text)
        } else if let draft = await autosaver.load(), editTarget == nil {
            seedComposer(draft)
        }
    }

    /// Fin d'une modification : le brouillon d'avant revient dans le champ.
    private func restoreComposerAfterEdit() {
        seedComposer(draftAutosaver?.text ?? "")
    }

    /// Texte d'une demande de partage en conversation v2 : un message v2 à part,
    /// envoyé après la demande (E2EE-AUTO §7.6), sans toucher au champ de saisie.
    private func sendLiveShareText(_ text: String) async {
        let localId = "local-\(UUID().uuidString)"
        let ttl = ephemeralTTL
        pendingSends[localId] = PendingSend(text: text, replyToId: nil, idempotencyKey: UUID().uuidString, ttlSeconds: ttl)
        sendStatus[localId] = .sending
        messages = Self.normalized(messages + [makeOptimisticMessage(id: localId, text: text, replyToId: nil, ttlSeconds: ttl)])
        await performSend(localId: localId)
    }

    private func send(_ rawText: String) async {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Des pièces jointes attendent : elles partent, le texte en légende.
        if editTarget == nil, !stagedAttachments.isEmpty {
            await sendStaged(caption: text)
            return
        }
        guard !text.isEmpty else { return }

        // L'édition n'est pas optimiste : on attend la confirmation serveur
        // avant de remplacer le texte affiché (recharge pour réordonner).
        if let editTarget, usesV2 {
            isSending = true
            defer { isSending = false }
            if await sendV2(.edit(targetRef: editTarget.id, text: text), replyToId: nil, ttlSeconds: 0,
                            clientRequestId: UUID().uuidString) {
                self.editTarget = nil
                restoreComposerAfterEdit()
                Haptics.success()
            } else {
                Haptics.error()
            }
            return
        }
        if let editTarget {
            isSending = true
            defer { isSending = false }
            do {
                try await service.editMessage(messageId: editTarget.id, text: text, in: conversation)
                decryptedMessages[editTarget.id] = text
                let edited = editTarget
                self.editTarget = nil
                restoreComposerAfterEdit()
                // Mise à jour sur place : relire la première page effaçait l'historique déjà paginé.
                messages = messages.map { $0.id == edited.id ? Self.copy(of: $0, content: $0.isEncrypted ? nil : text, editedAt: Date()) : $0 }
                await refreshLatestPageState()
                Haptics.success()
            } catch {
                showActionError(error.userFacingMessage)
                Haptics.error()
            }
            return
        }

        // MSG-API-01 — Envoi optimiste : on insère une bulle locale (.sending)
        // IMMÉDIATEMENT et on vide le champ, sans attendre le réseau. L'appel
        // réel suit dans performSend, qui remplacera la bulle par la réponse
        // serveur ou la marquera .failed (rejouable au tap).
        let replyToId = replyTarget?.id
        let localId = "local-\(UUID().uuidString)"
        let ttl = ephemeralTTL
        let optimistic = makeOptimisticMessage(id: localId, text: text, replyToId: replyToId, ttlSeconds: ttl)
        pendingSends[localId] = PendingSend(text: text, replyToId: replyToId, idempotencyKey: UUID().uuidString, ttlSeconds: ttl)
        sendStatus[localId] = .sending
        withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) {
            messages = Self.normalized(messages + [optimistic])
        }
        draftAutosaver?.discard()
        clearComposer()
        replyTarget = nil
        Haptics.light()
        await performSend(localId: localId, firstAttempt: true)
    }

    /// Réalise (ou rejoue) l'envoi d'une bulle optimiste. Réutilise la même
    /// Idempotency-Key à chaque tentative pour qu'un rejeu après échec réseau ne
    /// crée jamais de doublon côté serveur.
    private func performSend(localId: String, firstAttempt: Bool = false) async {
        if pendingE2EEMedia[localId] != nil {
            await performE2EEMediaSend(localId: localId)
            return
        }
        if pendingAttachmentSends[localId] != nil {
            await performAttachmentSend(localId: localId)
            return
        }
        guard let pending = pendingSends[localId] else { return }
        guard !v2Unavailable else {
            sendStatus[localId] = .failed
            return
        }
        sendStatus[localId] = .sending
        if usesV2 {
            await performV2TextSend(localId: localId, pending: pending, firstAttempt: firstAttempt)
            return
        }
        do {
            let sent = pending.restored
                ? try await service.resendPendingText(clientRequestId: pending.idempotencyKey)
                : try await service.sendText(
                    pending.text,
                    in: conversation,
                    replyToId: pending.replyToId,
                    idempotencyKey: pending.idempotencyKey,
                    ttlSeconds: pending.ttlSeconds
                )
            // Remplace la bulle optimiste par la réponse serveur (id réel,
            // horodatage serveur, état chiffré). On garde le texte déchiffré en
            // cache pour un affichage immédiat sans aller-retour de décryptage.
            var next = messages.filter { $0.id != localId }
            next.append(sent)
            messages = Self.normalized(next)
            if sent.isEncrypted {
                decryptedMessages[sent.id] = pending.text
            }
            sendStatus[localId] = nil
            pendingSends[localId] = nil
            // Pas de second retour haptique ici : le léger de l'envoi suffit.
            // Premier message envoyé : le bon moment pour proposer d'être
            // prévenu des réponses (TRX-01), une seule fois par appareil.
            Task { await services.notificationPriming.considerPriming(after: .messageSent) }
        } catch {
            // Après la bascule, une écriture en clair ou v1 est refusée, par le
            // serveur ou dès l'appareil pour une conversation v1 : elle passe en
            // auto, puis le texte repart une fois en v2, sans la réponse, qui
            // citait un message v1 (E2EE-AUTO §7.2, §8).
            if error.isAutoEncryptionRequired, !pending.text.isEmpty, await adoptAutoEncryption() {
                await service.discardPendingText(clientRequestId: pending.idempotencyKey)
                pendingSends[localId] = PendingSend(
                    text: pending.text, replyToId: nil, idempotencyKey: pending.idempotencyKey, ttlSeconds: pending.ttlSeconds
                )
                await performSend(localId: localId, firstAttempt: firstAttempt)
                return
            }
            // On conserve la bulle et les données de rejeu : l'utilisateur peut
            // réessayer d'un tap. Pas de bannière d'erreur globale ici — le
            // feedback est porté par la bulle elle-même, avec la cause.
            pendingSends[localId]?.failureReason = error.userFacingMessage
            withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { sendStatus[localId] = .failed }
            Haptics.error()
            if case APIError.http(403, _, _, _, _) = error { await refreshBlockState() }
        }
    }

    /// Conversation chiffrée v1 ouverte avant de tenir sa clé : déverrouillée, elle
    /// passe en auto comme à une ouverture par le détenteur de la clé (§8).
    private func adoptAutoEncryptionAfterUnlock() async -> Bool {
        guard E2EEV2ServerGate.autoActive, !conversationIsV2, conversation.e2eeEnabled == true,
              await services.e2eeV2Messaging.migrateIfReady(conversation, trigger: .opening(holdsV1Key: true)) == .v2 else {
            return false
        }
        conversationIsV2 = true
        guard usesV2 else { return false }
        await loadLegacyHistory()
        await loadV2()
        v2LegacyReadings = await legacyReadings(of: v2Legacy)
        await importLegacyHistoryIfNeeded()
        return true
    }

    /// Genèse auto d'une conversation v1 ou en clair, demandée par le serveur :
    /// vrai quand la conversation est v2 ici, son fil chargé.
    private func adoptAutoEncryption() async -> Bool {
        E2EEV2ServerGate.recordAutoActive()
        guard await services.e2eeV2Messaging.migrateIfReady(conversation, trigger: .firstSend) == .v2 else { return false }
        conversationIsV2 = true
        guard usesV2 else { return false }
        await loadLegacyHistory()
        await loadV2()
        Task { await importLegacyHistoryIfNeeded() }
        return true
    }

    /// Construit une bulle locale en clair (jamais persistée) affichée le temps
    /// de l'aller-retour serveur. Non chiffrée : `displayedContent` lit
    /// directement `content`, ce qui évite tout décryptage pour la bulle locale.
    /// Messages refusés restés dans la file d'envoi durable : ils disparaissaient
    /// en quittant la conversation, alors que la file les gardait (SOC-04).
    private func restoredFailedMessages() async -> [MessageItem] {
        let known = Set(pendingSends.values.map(\.idempotencyKey))
        var restored: [MessageItem] = []
        for record in await service.pendingTextMessages(conversationId: conversation.id)
        where record.failureReason != nil && !known.contains(record.clientRequestId) {
            let localId = "local-\(record.clientRequestId)"
            let text = record.request.content ?? ""
            pendingSends[localId] = PendingSend(
                text: text, replyToId: record.request.replyToId, idempotencyKey: record.clientRequestId,
                ttlSeconds: record.request.ttlSeconds ?? 0, restored: true, failureReason: record.failureReason
            )
            sendStatus[localId] = .failed
            let shown = record.request.e2ee != nil ? String(localized: "Message chiffré non envoyé") : text
            restored.append(makeOptimisticMessage(id: localId, text: shown, replyToId: record.request.replyToId, createdAt: record.createdAt))
        }
        return restored
    }

    /// « Supprimer » sur un message non envoyé : il quitte aussi la file durable.
    private func discardFailed(localId: String) async {
        if let pending = pendingSends[localId] {
            await service.discardPendingText(clientRequestId: pending.idempotencyKey)
            // Un texte v2 abandonné ne doit plus repartir avec la reprise en arrière-plan, ni son
            // enveloppe avec le message suivant.
            await removeV2Send(clientRequestId: pending.idempotencyKey)
            services.e2eeV2Messaging.abandon(clientRequestId: pending.idempotencyKey, conversationId: conversation.id)
        }
        if let attachment = pendingAttachmentSends[localId] {
            await discardOutboxRecords(for: attachment)
        }
        if let key = pendingE2EEMedia[localId], let scope = LocalAccountScope.sessionSnapshot()?.ownerScopeId {
            for record in await E2EEAutoMediaOutbox.shared.remove(key, ownerScopeId: scope) {
                services.e2eeV2Messaging.abandon(clientRequestId: record.clientRequestId, conversationId: record.conversationId)
            }
        }
        pendingE2EEMedia[localId] = nil
        pendingSends[localId] = nil
        pendingAttachmentSends[localId] = nil
        sendStatus[localId] = nil
        queuedSends.remove(localId)
        withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { messages.removeAll { $0.id == localId } }
    }

    private func makeOptimisticMessage(id: String, text: String, replyToId: String?, ttlSeconds: Int = 0, createdAt: Date = Date(), attachments: [MessageAttachment] = []) -> MessageItem {
        MessageItem(
            id: id,
            conversationId: conversation.id,
            senderId: currentUserId,
            kind: "TEXT",
            content: text,
            e2eeVersion: nil,
            e2eeIvB64: nil,
            e2eeCiphertextB64: nil,
            e2eeAadB64: nil,
            metadata: nil,
            createdAt: createdAt,
            editedAt: nil,
            deletedAt: nil,
            expiresAt: ttlSeconds > 0 ? Date().addingTimeInterval(TimeInterval(ttlSeconds)) : nil,
            replyToId: replyToId,
            threadReplyCount: nil,
            sender: nil,
            attachments: attachments,
            reactions: []
        )
    }

    /// Envoie une note vocale.
    ///
    /// Même chemin que les autres pièces jointes : `uploadAttachment` accepte un
    /// `mimeType` arbitraire, et le backend reconnaît `audio/*` pour déclencher
    /// la transcription de son côté.
    ///
    /// Le fichier du recorder est supprimé dans tous les cas ; le service en copie d'abord le
    /// contenu dans son outbox protégée, donc un échec ou kill processus reste reprenable.
    private func sendVoiceNote(url: URL, duration: TimeInterval) async {
        defer { try? FileManager.default.removeItem(at: url) }
        let intent = sendIntent
        if usesV2 {
            await sendE2EEVoice(url, intent: intent)
            return
        }
        // Même limite que les images : le chiffrement des pièces jointes
        // n'est pas encore disponible partout. Le dire plutôt que d'envoyer
        // un audio en clair dans une conversation chiffrée.
        guard !isE2EE else {
            showActionError(String(localized: "Les pièces jointes chiffrées ne sont pas encore disponibles sur tous tes appareils."))
            Haptics.error()
            return
        }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return }
        await queueAttachment(
            PendingAttachmentSend(
                data: data, filename: url.lastPathComponent, mimeType: "audio/m4a", kind: "AUDIO",
                caption: "", width: nil, height: nil, replyToId: intent.replyToId, ttlSeconds: intent.ttlSeconds
            )
        )
        clearReply(sentWith: intent)
    }

    /// Plusieurs photos choisies d'un coup : envoyées l'une après l'autre, la légende sur la première.
    private func sendPhotos(_ items: [PhotosPickerItem], caption: String) async {
        var intent = sendIntent
        // Chiffré : un seul message avec toutes les pièces (20 au plus, §7.7).
        if usesV2 {
            await sendE2EEPicked(items, caption: caption, intent: intent)
            return
        }
        for (index, item) in items.enumerated() {
            await sendAttachment(item: item, caption: index == 0 ? caption : "", intent: intent)
            // La citation part avec la première photo envoyée.
            if replyTarget?.id != intent.replyToId { intent.replyToId = nil }
        }
    }

    private func sendAttachment(item: PhotosPickerItem, caption rawCaption: String, intent: SendIntent) async {
        do {
            // Conversation encore v1 : elle passe d'abord au nouveau chiffrement (E2EE-AUTO §7.2).
            guard !isE2EE || usesV2 else { throw E2EEError.autoEncryptionRequired }
            if usesV2 {
                await sendE2EEPicked([item], caption: rawCaption, intent: intent)
                return
            }
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                await sendVideo(item: item, caption: rawCaption, intent: intent)
                return
            }
            guard let raw = try await item.loadTransferable(type: Data.self) else {
                // Photo pas encore téléchargée d'iCloud, ou réseau coupé : le dire (B10).
                showActionError(String(localized: "Photo indisponible. Réessaie avec du réseau."))
                Haptics.error()
                return
            }
            await sendPhoto(rawData: raw, caption: rawCaption, intent: intent)
        } catch {
            showActionError(error.userFacingMessage)
            Haptics.error()
        }
    }

    /// Vidéo de la photothèque : copiée dans un fichier temporaire (jamais chargée entière en
    /// mémoire avant d'en connaître la taille), puis envoyée comme fichier.
    private func sendVideo(item: PhotosPickerItem, caption rawCaption: String, intent: SendIntent) async {
        guard let movie = try? await item.loadTransferable(type: PickedMovie.self) else {
            showActionError(String(localized: "Vidéo indisponible. Réessaie avec du réseau."))
            Haptics.error()
            return
        }
        defer { try? FileManager.default.removeItem(at: movie.url) }
        let size = (try? movie.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard MessageAttachmentOutboxStore.fits(size), let raw = try? Data(contentsOf: movie.url, options: .mappedIfSafe),
              MessageAttachmentOutboxStore.fits(raw.count) else {
            showActionError(size > 0
                ? String(localized: "Cette vidéo dépasse 10 Mo. Choisis-en une plus courte.")
                : String(localized: "Cette vidéo est illisible."))
            Haptics.error()
            return
        }
        // Sans le lieu de prise de vue (atomes QuickTime), pistes intactes.
        let data = await Task.detached(priority: .userInitiated) { MediaLocationStripper.strippedMovie(raw) }.value
        let ext = movie.url.pathExtension.isEmpty ? "mov" : movie.url.pathExtension
        await queueAttachment(
            PendingAttachmentSend(
                data: data, filename: "video.\(ext)",
                mimeType: UTType(filenameExtension: ext)?.preferredMIMEType ?? "video/quicktime", kind: "FILE",
                caption: rawCaption.trimmingCharacters(in: .whitespacesAndNewlines), width: nil, height: nil,
                replyToId: intent.replyToId, ttlSeconds: intent.ttlSeconds
            )
        )
        draftAutosaver?.discard()
        clearComposer()
        clearReply(sentWith: intent)
    }

    /// Document choisi dans Fichiers : part tel quel, en pièce jointe « fichier » (téléchargement
    /// forcé côté serveur), dans la limite de 10 Mo.
    private func sendFile(at url: URL, caption rawCaption: String) async {
        guard !isE2EE || usesV2 else {
            showFilesUnavailable()
            return
        }
        let intent = sendIntent
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        if usesV2 {
            // Chiffré : jusqu'à 100 Mio ; une image ou une vidéo y perd aussi son lieu (§7.7).
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size <= Int(E2EEAutoContentR17.maxFileBytes), let raw = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                showActionError(size > Int(E2EEAutoContentR17.maxFileBytes)
                    ? String(localized: "Ce fichier dépasse 100 Mo.")
                    : String(localized: "Ce fichier est illisible."))
                Haptics.error()
                return
            }
            let name = url.lastPathComponent
            let source = await Task.detached(priority: .userInitiated) { E2EEAutoMediaPreparation.file(raw, fileName: name) }.value
            await sendE2EEMedia([source], caption: rawCaption, intent: intent)
            return
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard MessageAttachmentOutboxStore.fits(size), let raw = try? Data(contentsOf: url),
              MessageAttachmentOutboxStore.fits(raw.count) else {
            showActionError(size > MessageAttachmentOutboxStore.maximumSourceBytes
                ? String(localized: "Ce fichier dépasse 10 Mo.")
                : String(localized: "Ce fichier est illisible."))
            Haptics.error()
            return
        }
        let data = await Self.locationFree(raw, type: UTType(filenameExtension: url.pathExtension))
        await queueAttachment(
            PendingAttachmentSend(
                data: data, filename: url.lastPathComponent,
                mimeType: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream",
                kind: "FILE", caption: rawCaption.trimmingCharacters(in: .whitespacesAndNewlines),
                width: nil, height: nil, replyToId: intent.replyToId, ttlSeconds: intent.ttlSeconds
            )
        )
        draftAutosaver?.discard()
        clearComposer()
        clearReply(sentWith: intent)
    }

    /// Fichier sans lieu de prise de vue : GPS et noms de lieu d'une image, atomes de lieu
    /// d'une vidéo, mis à zéro sans changer la taille. Tout autre fichier part tel quel.
    nonisolated private static func locationFree(_ data: Data, type: UTType?) async -> Data {
        guard type?.conforms(to: .movie) == true || type?.conforms(to: .image) == true else { return data }
        return await Task.detached(priority: .userInitiated) {
            type?.conforms(to: .movie) == true ? MediaLocationStripper.strippedMovie(data) : MediaLocationStripper.strippedImage(data)
        }.value
    }

    // MARK: Pièces jointes en attente (partage reçu, glisser-déposer, coller)

    private static let maxStagedAttachments = 10

    /// Envoie les pièces en attente par le chemin habituel, l'une après l'autre ;
    /// le texte tapé est la légende de la première (comme pour plusieurs photos).
    private func sendStaged(caption: String) async {
        let items = stagedAttachments
        var intent = sendIntent
        stagedAttachments = []
        if usesV2 {
            let sources = await Task.detached(priority: .userInitiated) {
                items.map { E2EEAutoMediaPreparation.file($0.data, fileName: $0.filename) }
            }.value
            await sendE2EEMedia(sources, caption: caption, intent: intent)
            return
        }
        guard !isE2EE else {
            // Conversation encore v1 : les pièces restent prêtes pour après le premier message.
            stagedAttachments = items
            showActionError(E2EEError.autoEncryptionRequired.userFacingMessage)
            Haptics.error()
            return
        }
        for (index, item) in items.enumerated() {
            await queueAttachment(
                PendingAttachmentSend(
                    data: item.data, filename: item.filename, mimeType: item.mimeType, kind: item.kind,
                    caption: index == 0 ? caption : "", width: item.width, height: item.height,
                    replyToId: intent.replyToId, ttlSeconds: intent.ttlSeconds
                )
            )
            draftAutosaver?.discard()
            clearComposer()
            clearReply(sentWith: intent)
            intent.replyToId = nil
        }
    }

    /// Met une photo, une vidéo ou un fichier en attente dans le compositeur, avec
    /// les mêmes règles et limites que les envois directs.
    /// Rend `false` si la pièce est refusée.
    @discardableResult
    private func stage(data: Data, fileName: String, uti: String) async -> Bool {
        let type = UTType(uti) ?? UTType(filenameExtension: (fileName as NSString).pathExtension)
        let isImage = type?.conforms(to: .image) == true
        guard !isE2EE || usesV2 else {
            if isImage {
                showActionError(E2EEError.autoEncryptionRequired.userFacingMessage)
            } else {
                showFilesUnavailable()
            }
            Haptics.error()
            return false
        }
        guard stagedAttachments.count < Self.maxStagedAttachments else {
            showActionError(String(localized: "Tu peux joindre 10 éléments au plus à la fois."))
            Haptics.error()
            return false
        }
        if isImage {
            guard let prepared = await Task.detached(priority: .userInitiated, operation: {
                Self.preparedImage(from: data)
            }).value, MessageAttachmentOutboxStore.fits(prepared.data.count) else {
                showActionError(String(localized: "Image illisible."))
                Haptics.error()
                return false
            }
            stagedAttachments.append(StagedAttachment(
                data: prepared.data, filename: prepared.filename, mimeType: prepared.mimeType, kind: "IMAGE",
                width: prepared.width, height: prepared.height
            ))
        } else {
            let isVideo = type?.conforms(to: .movie) == true
            guard EncryptedConversationSurfaces.fitsFile(data.count, usesV2: usesV2) else {
                showActionError(data.count > EncryptedConversationSurfaces.maxFileBytes(usesV2: usesV2)
                    ? ConversationInputImport.tooLargeMessage(isVideo: isVideo, usesV2: usesV2)
                    : String(localized: "Ce fichier est illisible."))
                Haptics.error()
                return false
            }
            guard EncryptedConversationSurfaces.fitsWithStaged(data.count, stagedBytes: stagedAttachments.reduce(0) { $0 + $1.data.count }) else {
                showActionError(String(localized: "Les pièces en attente dépassent 100 Mo en tout. Envoie d’abord celles qui attendent."))
                Haptics.error()
                return false
            }
            let ext = (fileName as NSString).pathExtension
            let clean = await Self.locationFree(data, type: type)
            stagedAttachments.append(StagedAttachment(
                data: clean,
                filename: isVideo ? "video.\(ext.isEmpty ? "mov" : ext)" : fileName,
                mimeType: type?.preferredMIMEType ?? "application/octet-stream", kind: "FILE",
                width: nil, height: nil
            ))
        }
        Haptics.light()
        return true
    }

    /// Texte glissé ou collé : ajouté à la suite de ce qui est tapé, sans écraser.
    private func insertIntoComposer(_ text: String) {
        guard editTarget == nil, !text.isEmpty else { return }
        let current = draftAutosaver?.text ?? ""
        let separator = current.isEmpty || current.last?.isWhitespace == true ? "" : "\n"
        let merged = current + separator + text
        seedComposer(merged)
        draftAutosaver?.textChanged(merged)
    }

    /// Ce qui est glissé sur la conversation, ou collé depuis le menu « + ».
    private func importProviders(_ providers: [NSItemProvider]) async {
        guard canSend, editTarget == nil else { return }
        var texts: [String] = []
        for item in await ConversationInputImport.items(from: providers, usesV2: usesV2) {
            switch item {
            case .text(let value):
                texts.append(value)
            case .file(let file):
                await stage(data: file.data, fileName: file.fileName, uti: file.uti)
            case .failure(let failure):
                showActionError(failure.message)
                Haptics.error()
            }
        }
        let text = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard text.count <= ShareInbox.maxTextCharacters else {
            showActionError(String(localized: "Ce texte est trop long : 4 000 caractères au plus."))
            Haptics.error()
            return
        }
        insertIntoComposer(text)
    }

    /// « Coller » : le presse-papiers n'est lu qu'à cet appui. Les tests de contenu
    /// (`hasStrings`…) ne le déclenchent pas.
    private func pasteFromClipboard() async {
        guard canSend, editTarget == nil else { return }
        let pasteboard = UIPasteboard.general
        guard pasteboard.hasStrings || pasteboard.hasImages || pasteboard.hasURLs else {
            showActionError(String(localized: "Le presse-papiers ne contient rien à coller."))
            Haptics.error()
            return
        }
        await importProviders(pasteboard.itemProviders)
    }

    /// Partage reçu : le texte (déjà dans le brouillon de la conversation) revient
    /// dans le champ, les pièces jointes passent en attente.
    private func consumePendingShare() async {
        guard let handoff = router.pendingShare, handoff.conversationId == conversation.id else { return }
        router.pendingShare = nil
        guard handoff.isFresh else { return }
        await restoreDraftIfNeeded()
        if editTarget == nil, let autosaver = draftAutosaver {
            let stored = await MessageDraftStore.shared.text(
                conversationId: conversation.id, ownerScopeId: LocalAccountScope.currentOwnerScopeId
            ) ?? ""
            if !stored.isEmpty, stored != autosaver.text {
                seedComposer(stored)
                autosaver.textChanged(stored)
            }
        }
        // L'écran peut ne pas avoir fini de s'ouvrir : la limite de taille dépend du chiffrement.
        if !conversationIsV2 { conversationIsV2 = EncryptedConversationSurfaces.isV2(conversation) }
        var staged = 0
        for attachment in handoff.attachments {
            if await stage(data: attachment.data, fileName: attachment.fileName, uti: attachment.uti) { staged += 1 }
        }
        // Tout a été refusé : le dépôt reste, et sera reproposé au prochain lancement.
        guard staged > 0 || handoff.attachments.isEmpty else { return }
        // Repris par la conversation : le dépôt peut quitter la boîte de partage.
        if let entryId = handoff.inboxEntryId { ShareInbox.appGroup()?.remove(id: entryId) }
    }

    /// Photo prise avec l'appareil : même chemin que celles de la photothèque.
    private func sendCapturedPhoto(_ data: Data, caption: String) async {
        guard !isE2EE || usesV2 else {
            showActionError(E2EEError.autoEncryptionRequired.userFacingMessage)
            Haptics.error()
            return
        }
        await sendPhoto(rawData: data, caption: caption, intent: sendIntent)
    }

    private func sendPhoto(rawData raw: Data, caption rawCaption: String, intent: SendIntent) async {
        if usesV2 {
            guard let source = await Task.detached(priority: .userInitiated, operation: { E2EEAutoMediaPreparation.photo(raw) }).value else {
                showActionError(String(localized: "Image illisible."))
                Haptics.error()
                return
            }
            await sendE2EEMedia([source], caption: rawCaption, intent: intent)
            return
        }
        // Décodage/redimensionnement/encodage hors du main thread pour ne pas
        // geler l'UI pendant l'envoi (image plein format).
        guard let prepared = await Task.detached(priority: .userInitiated, operation: {
            Self.preparedImage(from: raw)
        }).value else {
            showActionError(String(localized: "Image illisible."))
            Haptics.error()
            return
        }
        let caption = rawCaption.trimmingCharacters(in: .whitespacesAndNewlines)
        await queueAttachment(
            PendingAttachmentSend(
                data: prepared.data, filename: prepared.filename, mimeType: prepared.mimeType, kind: "IMAGE",
                caption: caption, width: prepared.width, height: prepared.height,
                replyToId: intent.replyToId, ttlSeconds: intent.ttlSeconds
            )
        )
        // La légende envoyée ne doit pas revenir comme brouillon.
        draftAutosaver?.discard()
        clearComposer()
        clearReply(sentWith: intent)
    }

    // MARK: Pièces jointes chiffrées (E2EE-AUTO §7.4, §7.7)

    /// Pièce chiffrée du fil, déchiffrée sur l'appareil (téléchargée au besoin).
    private func loadEncryptedMedia(_ manifest: E2EEAutoContentR17.Manifest) async -> E2EEAutoMediaCache.Result {
        guard let (client, ownerScopeId) = services.e2eeV2Messaging.blobClient() else { return .unavailable }
        return await E2EEAutoMediaCache.shared.file(for: manifest, ownerScopeId: ownerScopeId, client: client)
    }

    /// Photos et vidéos de la photothèque, en un seul message chiffré.
    private func sendE2EEPicked(_ items: [PhotosPickerItem], caption: String, intent: SendIntent) async {
        var sources: [E2EEAutoMediaSource] = []
        for item in items.prefix(E2EEAutoContentR17.maxBlobs / 2) {
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                guard let movie = try? await item.loadTransferable(type: PickedMovie.self) else {
                    showActionError(String(localized: "Vidéo indisponible. Réessaie avec du réseau."))
                    Haptics.error()
                    return
                }
                defer { try? FileManager.default.removeItem(at: movie.url) }
                let size = (try? movie.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                guard size <= Int(E2EEAutoContentR17.maxFileBytes),
                      // Le fichier temporaire du sélecteur porte un UUID : « video.<ext> », comme « photo.jpg ».
                      let source = await E2EEAutoMediaPreparation.video(at: movie.url, fileName: "video.\(movie.url.pathExtension)") else {
                    showActionError(size > Int(E2EEAutoContentR17.maxFileBytes)
                        ? String(localized: "Cette vidéo dépasse 100 Mo. Choisis-en une plus courte.")
                        : String(localized: "Cette vidéo est illisible."))
                    Haptics.error()
                    return
                }
                sources.append(source)
            } else {
                guard let raw = try? await item.loadTransferable(type: Data.self),
                      let source = await Task.detached(priority: .userInitiated, operation: { E2EEAutoMediaPreparation.photo(raw) }).value else {
                    showActionError(String(localized: "Photo indisponible. Réessaie avec du réseau."))
                    Haptics.error()
                    return
                }
                sources.append(source)
            }
        }
        await sendE2EEMedia(sources, caption: caption, intent: intent)
    }

    /// Vocal chiffré : la bulle part tout de suite, la transcription de l'émetteur (sur
    /// l'appareil seulement) est jointe avant l'envoi s'il y en a une.
    private func sendE2EEVoice(_ url: URL, intent: SendIntent) async {
        guard let prepared = await Task.detached(priority: .userInitiated, operation: { E2EEAutoVoice.source(at: url) }).value,
              let scope = LocalAccountScope.sessionSnapshot()?.ownerScopeId else {
            showActionError(String(localized: "Ce message vocal n’a pas pu être préparé."))
            Haptics.error()
            return
        }
        // Le fichier du recorder disparaît au retour : la transcription lit une copie.
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("transcribe-\(UUID().uuidString).m4a")
        try? prepared.source.data.write(to: copy, options: .completeFileProtection)
        defer { try? FileManager.default.removeItem(at: copy) }
        await sendE2EEMedia(
            [prepared.source], caption: "", intent: intent,
            voice: .init(waveformB64: prepared.waveformB64, transcriptionLanguage: nil, transcriptionText: nil)
        ) { record in
            if let transcription = await E2EEAutoVoiceTranscriber.transcribe(copy, askPermission: true) {
                await E2EEAutoMediaOutbox.shared.setTranscription(transcription, key: record.key, ownerScopeId: scope)
            }
        }
    }

    /// Garde l'envoi dans la file durable, pose sa bulle, puis chiffre et envoie.
    private func sendE2EEMedia(
        _ sources: [E2EEAutoMediaSource], caption rawCaption: String, intent: SendIntent,
        voice: E2EEAutoMediaOutbox.Voice? = nil, beforeSend: ((E2EEAutoMediaOutbox.Record) async -> Void)? = nil
    ) async {
        guard !sources.isEmpty, let scope = LocalAccountScope.sessionSnapshot()?.ownerScopeId else { return }
        let caption = rawCaption.trimmingCharacters(in: .whitespacesAndNewlines)
        let record: E2EEAutoMediaOutbox.Record
        do {
            record = try await E2EEAutoMediaOutbox.shared.stage(
                sources, voice: voice, caption: caption.isEmpty ? nil : caption, replyToRef: intent.replyToId, ttlSeconds: intent.ttlSeconds,
                conversationId: conversation.id, isGroup: conversation.isGroup,
                participantIds: conversation.participants.map(\.userId), ownerScopeId: scope
            )
        } catch {
            showActionError(String(localized: "Cette pièce jointe n’a pas pu être préparée."))
            Haptics.error()
            return
        }
        let localId = "local-\(record.key)"
        pendingE2EEMedia[localId] = record.key
        sendStatus[localId] = .sending
        messages = Self.normalized(messages + [await optimisticMediaMessage(localId: localId, record: record, ownerScopeId: scope)])
        draftAutosaver?.discard()
        clearComposer()
        clearReply(sentWith: intent)
        Haptics.light()
        await beforeSend?(record)
        await performE2EEMediaSend(localId: localId)
    }

    /// Bulle locale : les sources en clair de l'appareil, jamais retéléchargées.
    private func optimisticMediaMessage(localId: String, record: E2EEAutoMediaOutbox.Record, ownerScopeId: String) async -> MessageItem {
        var attachments: [MessageAttachment] = []
        for entry in record.entries {
            let blob = entry.file
            let url = await E2EEAutoMediaOutbox.shared.sourceURL(blob, clientRequestId: record.clientRequestId, ownerScopeId: ownerScopeId)
            let kind: String = if record.voice != nil { "AUDIO" } else {
                switch E2EEAutoContentR17.presentation(mimeType: blob.mimeType) {
                case .image: "IMAGE"
                case .video: "VIDEO"
                case .file: "FILE"
                }
            }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            attachments.append(MessageAttachment(
                id: blob.blobId, kind: kind, url: url, fileName: blob.fileName, contentType: blob.mimeType,
                size: size, width: blob.width, height: blob.height
            ))
        }
        return makeOptimisticMessage(
            id: localId, text: record.caption ?? "", replyToId: record.replyToRef, ttlSeconds: record.ttlSeconds,
            createdAt: Date(timeIntervalSince1970: Double(record.createdAtMs) / 1_000), attachments: attachments
        )
    }

    private func performE2EEMediaSend(localId: String) async {
        guard let key = pendingE2EEMedia[localId] else { return }
        withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { sendStatus[localId] = .sending }
        guard let (client, ownerScopeId) = services.e2eeV2Messaging.blobClient() else {
            withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { sendStatus[localId] = .failed }
            return
        }
        let messaging = services.e2eeV2Messaging
        let outcome = await E2EEAutoMediaOutbox.shared.process(
            clientRequestId: key, ownerScopeId: ownerScopeId, client: client, cache: .shared,
            abandon: { messaging.abandon(clientRequestId: $0.clientRequestId, conversationId: $0.conversationId) }
        ) { draft, record in
            await messaging.send(
                draft, clientRequestId: record.clientRequestId, conversationId: record.conversationId,
                isGroup: record.isGroup, participantIds: record.participantIds, retained: true
            )
        }
        switch outcome {
        case .sent:
            await loadV2()
            pendingE2EEMedia[localId] = nil
            sendStatus[localId] = nil
            withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { messages.removeAll { $0.id == localId } }
            Task { await services.notificationPriming.considerPriming(after: .messageSent) }
        case .retry, .throttled:
            withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { sendStatus[localId] = .failed }
            Haptics.error()
        case .failed(let reason):
            withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { sendStatus[localId] = .failed }
            showActionError(reason)
            Haptics.error()
        }
    }

    /// Envois de pièces chiffrées restés dans la file durable : bulles « Non envoyé ». Ceux que le
    /// serveur a déjà acceptés en sortent (leur message est dans le fil).
    private func restoredMediaMessages(accepted: Set<String>) async -> [MessageItem] {
        guard let scope = LocalAccountScope.sessionSnapshot()?.ownerScopeId else { return [] }
        var restored: [MessageItem] = []
        for record in await E2EEAutoMediaOutbox.shared.records(ownerScopeId: scope) where record.conversationId == conversation.id {
            if accepted.contains(record.clientRequestId) {
                await E2EEAutoMediaOutbox.shared.remove(record.clientRequestId, ownerScopeId: scope)
                continue
            }
            let localId = "local-\(record.key)"
            guard pendingE2EEMedia[localId] == nil else { continue }
            pendingE2EEMedia[localId] = record.key
            sendStatus[localId] = .failed
            restored.append(await optimisticMediaMessage(localId: localId, record: record, ownerScopeId: scope))
        }
        return restored
    }

    /// Pose tout de suite la bulle de la pièce jointe (en cours d'envoi), puis la téléverse.
    /// Le téléversement ne bloque plus la barre de saisie : on peut continuer à écrire.
    private func queueAttachment(_ attachment: PendingAttachmentSend) async {
        let localId = "local-att-\(UUID().uuidString)"
        pendingAttachmentSends[localId] = attachment
        sendStatus[localId] = .sending
        let optimistic = makeOptimisticMessage(
            id: localId, text: attachment.caption, replyToId: attachment.replyToId, ttlSeconds: attachment.ttlSeconds
        )
        withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) {
            messages = Self.normalized(messages + [optimistic])
        }
        Haptics.light()
        await performAttachmentSend(localId: localId)
    }

    /// Envoie (ou renvoie) une pièce jointe. Les mêmes octets repartent avec le même
    /// enregistrement de la file durable (même identifiant de requête côté service) : pas de doublon.
    private func performAttachmentSend(localId: String) async {
        guard let attachment = pendingAttachmentSends[localId] else { return }
        withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { sendStatus[localId] = .sending }
        guard let data = attachment.data else {
            // Venue de la file durable : le service sait la rejouer, pas cette vue. « Renvoyer » vise
            // cette pièce précisément, même si un refus définitif l'avait mise de côté (B03).
            if let requestId = attachment.clientRequestId {
                do {
                    _ = try await service.resendPendingAttachment(clientRequestId: requestId)
                } catch {
                    pendingAttachmentSends[localId]?.failureReason = error.userFacingMessage
                }
            } else {
                await service.retryPendingAttachments()
            }
            await pruneSettledRestoredAttachments()
            if pendingAttachmentSends[localId] != nil {
                withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { sendStatus[localId] = .failed }
                Haptics.error()
            } else {
                await refreshLatestPageState()
            }
            return
        }
        do {
            let sent = try await service.sendAttachmentData(
                data,
                filename: attachment.filename,
                mimeType: attachment.mimeType,
                kind: attachment.kind,
                caption: attachment.caption,
                width: attachment.width,
                height: attachment.height,
                in: conversation,
                replyToId: attachment.replyToId,
                ttlSeconds: attachment.ttlSeconds
            )
            var next = messages.filter { $0.id != localId }
            next.append(sent)
            messages = Self.normalized(next)
            if sent.isEncrypted, !attachment.caption.isEmpty {
                decryptedMessages[sent.id] = attachment.caption
            }
            sendStatus[localId] = nil
            pendingAttachmentSends[localId] = nil
        } catch {
            pendingAttachmentSends[localId]?.failureReason = error.userFacingMessage
            withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { sendStatus[localId] = .failed }
            showActionError(error.userFacingMessage)
            Haptics.error()
        }
    }

    /// Pièces jointes restées dans la file durable pour cette conversation : elles reviennent en
    /// bulles « Non envoyé ». Ignorées tant qu'un envoi de cette vue est en cours, car sa propre
    /// ligne de file ne se distingue pas d'une ligne restée d'une session précédente.
    private func restoredPendingAttachments() async -> [MessageItem] {
        guard !pendingAttachmentSends.values.contains(where: { $0.clientRequestId == nil }) else { return [] }
        let known = Set(pendingAttachmentSends.values.compactMap(\.clientRequestId))
        var restored: [MessageItem] = []
        for record in await service.pendingAttachments(conversationId: conversation.id)
        where !known.contains(record.clientRequestId) {
            let localId = "local-\(record.clientRequestId)"
            pendingAttachmentSends[localId] = PendingAttachmentSend(
                data: nil, filename: record.filename, mimeType: record.mimeType, kind: record.kind,
                caption: record.caption, width: record.width, height: record.height,
                replyToId: record.replyToId, ttlSeconds: record.ttlSeconds ?? 0,
                clientRequestId: record.clientRequestId, failureReason: record.failureReason
            )
            sendStatus[localId] = .failed
            restored.append(makeOptimisticMessage(
                id: localId, text: record.caption, replyToId: record.replyToId, createdAt: record.createdAt
            ))
        }
        return restored
    }

    /// Retire les bulles restaurées dont la pièce jointe a quitté la file (envoyée ailleurs, par
    /// la reprise en arrière-plan de l'app) : elles resteraient « Non envoyé » à tort.
    private func pruneSettledRestoredAttachments() async {
        let restored = pendingAttachmentSends.filter { $0.value.clientRequestId != nil }
        guard !restored.isEmpty else { return }
        let live = Set(await service.pendingAttachments(conversationId: conversation.id).map(\.clientRequestId))
        for (localId, attachment) in restored {
            guard let requestId = attachment.clientRequestId, !live.contains(requestId) else { continue }
            pendingAttachmentSends[localId] = nil
            sendStatus[localId] = nil
            messages.removeAll { $0.id == localId }
        }
    }

    /// « Supprimer » : l'enregistrement quitte aussi la file durable, sinon la reprise de l'app
    /// enverrait plus tard une photo que l'utilisateur a abandonnée.
    private func discardOutboxRecords(for attachment: PendingAttachmentSend) async {
        if let requestId = attachment.clientRequestId {
            await service.discardPendingAttachment(clientRequestId: requestId)
            return
        }
        guard let data = attachment.data else { return }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        for record in await service.pendingAttachments(conversationId: conversation.id)
        where record.contentSha256 == digest {
            await service.discardPendingAttachment(clientRequestId: record.clientRequestId)
        }
    }

    /// Image prête à l'envoi : un GIF ou un WebP animé part tel quel, sans lieu, pour garder
    /// son animation (s'il tient dans les 10 Mo) ; toute autre image part en JPEG.
    nonisolated private static func preparedImage(from data: Data) -> (data: Data, width: Int, height: Int, filename: String, mimeType: String)? {
        if let animated = MediaLocationStripper.animatedImage(data), MessageAttachmentOutboxStore.fits(animated.data.count) {
            let ext = animated.type.preferredFilenameExtension ?? "gif"
            return (animated.data, animated.width, animated.height, "image.\(ext)", animated.type.preferredMIMEType ?? "image/gif")
        }
        return preparedJPEG(from: data).map { ($0.data, $0.width, $0.height, "photo.jpg", "image/jpeg") }
    }

    /// Recompresse l'image en JPEG ≤ 1280 px qualité 0,85 (HEIC converti
    /// d'office) — même normalisation qu'Android avant upload.
    nonisolated private static func preparedJPEG(from data: Data) -> (data: Data, width: Int, height: Int)? {
        // Décodage réduit directement à 1 280 px. L'ancien chemin décodait la photo
        // en pleine taille puis la redessinait à l'échelle de l'écran (×3) : le
        // JPEG envoyé faisait environ 3 840 px pour 1 280 annoncés (SOC-36).
        guard let image = ImagePipeline.downsample(data: data, maxPixel: 1280),
              let cgImage = image.cgImage,
              let jpeg = image.jpegData(compressionQuality: 0.85) else { return nil }
        return (jpeg, cgImage.width, cgImage.height)
    }

    private func toggleReaction(message: MessageItem, emoji: String) async {
        let alreadyMine = message.reactions.contains { $0.emoji == emoji && $0.userId == currentUserId }
        guard canToggleReaction(mine: alreadyMine), !message.id.hasPrefix("local-") else { return }
        // La pastille joue le geste de l'emoji qu'on vient de poser.
        if !alreadyMine { reactionBursts["\(message.id)|\(emoji)"] = Date() }
        if usesV2 {
            await toggleV2Reaction(message: message, emoji: emoji, alreadyMine: alreadyMine)
            return
        }
        // Affichage immédiat : la réaction n'apparaissait qu'au rechargement
        // suivant, car le delta ne renvoie pas les réactions (SOC-05).
        if let uid = currentUserId {
            var updated = message
            if alreadyMine {
                updated.reactions.removeAll { $0.emoji == emoji && $0.userId == uid }
            } else {
                updated.reactions.append(MessageReaction(emoji: emoji, userId: uid))
            }
            withAnimation(SQMotion.resolve(SQMotion.bouncy, reduceMotion)) {
                messages = messages.map { $0.id == message.id ? updated : $0 }
            }
        }
        do {
            if alreadyMine {
                try await service.removeReaction(
                    messageId: message.id,
                    emoji: emoji,
                    in: conversation
                )
            } else {
                try await service.react(
                    messageId: message.id,
                    emoji: emoji,
                    in: conversation
                )
            }
            await refreshLatestPageState()
        } catch {
            // Échec : on remet l'état d'avant plutôt que d'afficher une
            // réaction que le serveur n'a pas enregistrée.
            withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) {
                messages = messages.map { $0.id == message.id ? message : $0 }
            }
            showActionError(error.userFacingMessage)
        }
    }

    /// Réaction chiffrée (D.16) : une annotation v3, jamais une bulle. Seul
    /// l'auteur d'un autre membre est notifié, et seulement pour un ajout.
    private func toggleV2Reaction(message: MessageItem, emoji: String, alreadyMine: Bool) async {
        guard let uid = currentUserId else { return }
        guard E2EEV2EmojiRGI.isValid(emoji) else {
            showActionError(String(localized: "Cet emoji ne peut pas être envoyé dans une conversation chiffrée."))
            return
        }
        let mine = Set(message.reactions.filter { $0.userId == uid }.map(\.emoji))
        // Les récepteurs ignorent un 21e emoji actif : l'émetteur ne le propose pas.
        guard alreadyMine || mine.count < E2EEV2MessageStoreV2.maxReactionsPerUser else { return }
        var updated = message
        if alreadyMine {
            updated.reactions.removeAll { $0.emoji == emoji && $0.userId == uid }
        } else {
            updated.reactions.append(MessageReaction(emoji: emoji, userId: uid))
        }
        withAnimation(SQMotion.resolve(SQMotion.bouncy, reduceMotion)) {
            messages = messages.map { $0.id == message.id ? updated : $0 }
        }
        let author = message.senderId ?? ""
        let sent = await sendV2(
            .reaction(targetRef: message.id, emoji: emoji, action: alreadyMine ? .remove : .add),
            replyToId: nil, ttlSeconds: 0, clientRequestId: UUID().uuidString,
            notifyUserId: !alreadyMine && author != uid ? author : ""
        )
        if !sent {
            withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) {
                messages = messages.map { $0.id == message.id ? message : $0 }
            }
        }
    }

    /// Réactions, votes et accusés de lecture ne passent pas par le delta, qui ne
    /// renvoie que les messages nouveaux ou modifiés : sur un événement d'état, on
    /// relit la dernière page et on met à jour les messages affichés, en gardant
    /// les bulles locales encore en attente (SOC-05).
    private func refreshLatestPageState() async {
        guard !AppEnvironment.usesDemoData else { return }
        do {
            let page = try await service.messages(conversationId: conversation.id, cursor: nil)
            let fresh = Self.normalized(page.messages)
            let knownIds = Set(messages.map(\.id))
            // N'assigner que si quelque chose a changé : une liste identique redessinait tout le fil.
            let merged = Self.normalized(messages + fresh)
            if merged != messages { messages = merged }
            if !receiptsKnown, let receipts = page.readReceipts, receipts != readReceipts { readReceipts = receipts }
            advanceLastSync(with: fresh)
            await decryptLoadedMessages()
            let confirmed = localIdsConfirmed(by: fresh.filter { !knownIds.contains($0.id) })
            if !confirmed.isEmpty { messages.removeAll { confirmed.contains($0.id) } }
            await pruneSettledRestoredAttachments()
            refreshPolls()
        } catch {
            MessageSyncLog.logger.error("état erreur: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func delete(message: MessageItem, forEveryone: Bool) async {
        if v2Unavailable && forEveryone { return }
        if usesV2 {
            // v2 : « pour tous » est une suppression signée (§5) ; « pour moi » reste local.
            if forEveryone {
                let deleted = await sendV2(.delete(targetRef: message.id), replyToId: nil, ttlSeconds: 0, clientRequestId: UUID().uuidString)
                // Ses blobs sont purgés après le `DELETE` accepté (§7.4, point 6), gardés en file sinon.
                if deleted, let envelopeId = v2BlobEnvelopes[message.id], let scope = LocalAccountScope.sessionSnapshot()?.ownerScopeId {
                    await E2EEAutoMediaOutbox.shared.enqueuePurge(envelopeId: envelopeId, ownerScopeId: scope)
                    if let (client, owner) = services.e2eeV2Messaging.blobClient(), owner == scope {
                        await E2EEAutoMediaOutbox.shared.drainPurges(ownerScopeId: owner, client: client)
                    }
                }
            } else {
                E2EEV2HiddenMessagesStore.hide(messageRef: message.id, conversationId: conversation.id)
                messages.removeAll { $0.id == message.id }
            }
            return
        }
        do {
            try await service.deleteMessage(messageId: message.id, forEveryone: forEveryone)
            if forEveryone {
                // Même raison que pour l'édition : pas de rechargement complet de la liste.
                messages = messages.map { $0.id == message.id ? Self.copy(of: $0, deletedAt: Date()) : $0 }
                await refreshLatestPageState()
            } else {
                messages.removeAll { $0.id == message.id }
            }
        } catch {
            showActionError(error.userFacingMessage)
        }
    }

    private func markRead() async {
        // Tant que le fil est masqué, il n'est pas lu : l'autre personne ne verrait pas « Vu » à tort.
        // Une demande en aperçu n'est pas lue non plus : pas de « Vu » avant l'acceptation (DM-REQ-1).
        readGate.owesRead = true
        guard !holdsProtection, !isPreviewingRequest else { return }
        // Une bulle encore locale n'existe pas côté serveur : on lit jusqu'au dernier vrai message.
        let lastServerId = messages.last { !$0.id.hasPrefix("local-") }?.id
        readGate.lastMarkReadAt = Date()
        readGate.lastMarkedMessageId = lastServerId
        readGate.lastMarkedSequence = v2LastIncomingSequence
        do {
            if usesV2 {
                // Lot serveur A7 : lecture jusqu'au dernier message, v1 et v2.
                try await service.markReadToLatest(conversationId: conversation.id)
            } else {
                guard let lastServerId else { return }
                try await service.markRead(conversationId: conversation.id, lastMessageId: lastServerId)
            }
        } catch {
            // Échec (réseau, 429, 5xx) : le message n'est pas lu, le prochain relevé ou
            // le retour au premier plan renvoie le « lu » au lieu de croire que c'est fait.
            // Un refus définitif (conversation supprimée, retirée) ne se rejoue pas.
            if error.isPermanentRequestFailure {
                readGate.owesRead = false
            } else {
                readGate.lastMarkedMessageId = nil
                readGate.lastMarkedSequence = nil
            }
            return
        }
        readGate.owesRead = false
        // Le badge restait allumé jusqu'au prochain rafraîchissement (SOC-23).
        await services.refreshInboxBadge(force: true)
    }

    /// Après un relevé (flux, relevé périodique, retour au premier plan) : un message reçu
    /// pendant que la conversation est à l'écran doit être marqué lu, une seule fois.
    private func markReadIfLastIncoming() async {
        guard isOnScreen, scenePhase == .active else { return }
        let last = messages.last { !$0.id.hasPrefix("local-") }
        let isNew = last.map { $0.senderId != currentUserId && $0.id != readGate.lastMarkedMessageId } == true
        // Une modification ou une suppression n'ajoute aucune bulle, mais le serveur la compte non lue.
        let isChange = v2LastIncomingSequence.map { $0 > readGate.lastMarkedSequence ?? 0 } == true
        guard isNew || isChange, readGate.bottom.allowsReading(isNearBottom: isNearBottom) else { return }
        await markRead()
    }

    /// La lecture restée due part dès que le fil est visible, en bas.
    private func sendOwedRead() async {
        guard readGate.owesRead, isOnScreen, scenePhase == .active,
              readGate.bottom.allowsReading(isNearBottom: isNearBottom) else { return }
        await markRead()
    }

    /// Le bas du fil revient à l'écran : ce qui était arrivé plus bas est vu, donc lu.
    private func reachedBottom() {
        guard readGate.bottom.reachedBottom() else { return }
        Task { await markRead() }
    }

    // MARK: - Demandes de message (DM-REQ-1)

    /// Demande reçue qui attend ma décision : le fil se lit, sans rien annoncer à l'expéditeur.
    private var isPreviewingRequest: Bool { requestState?.isIncomingPending == true }

    private var requestSenderName: String {
        requestState?.sender?.displayName ?? conversationTitle
    }

    /// « Compte récent · il y a 2 h » : le palier de l'expéditeur et le moment de sa demande.
    private var requestSenderDetail: String? {
        guard let request = requestState else { return nil }
        var parts: [String] = []
        if let tier = request.sender?.tier {
            parts.append(tier == .new ? String(localized: "Compte récent") : tier.label)
        }
        if let date = request.createdAt {
            parts.append(date.formatted(.relative(presentation: .named)))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Barre de décision : elle remplace le compositeur d'une demande reçue.
    private var requestDecisionBar: some View {
        VStack(spacing: SQSpace.sm) {
            VStack(spacing: 2) {
                Text("\(requestSenderName) veut t’écrire")
                    .font(SQType.body(.semibold))
                    .foregroundStyle(SQColor.label)
                    .multilineTextAlignment(.center)
                if let detail = requestSenderDetail {
                    Text(verbatim: detail)
                        .font(SQType.subhead)
                        .foregroundStyle(SQColor.labelSecondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            GradientButton("Accepter", systemImage: "checkmark", isBusy: isDecidingRequest) {
                Task { await decideRequest(accept: true) }
            }
            .accessibilityIdentifier("conversation.request.accept")
            HStack(spacing: SQSpace.sm) {
                GradientButton("Refuser", style: .secondary) {
                    Task { await decideRequest(accept: false) }
                }
                .accessibilityIdentifier("conversation.request.decline")
                GradientButton("Bloquer", style: .destructive) {
                    confirmBlockOther = true
                }
                .accessibilityIdentifier("conversation.request.block")
            }
            .disabled(isDecidingRequest)
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.md)
        .frame(maxWidth: .infinity)
        .background(SQColor.surface)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "\(requestSenderName) veut t’écrire"))
        .accessibilityIdentifier("conversation.request.bar")
    }

    /// Côté expéditeur, après le premier message : le compositeur est remplacé tant que la demande attend.
    private var requestSentBar: some View {
        VStack(spacing: 2) {
            Text("Demande envoyée")
                .font(SQType.body(.semibold))
                .foregroundStyle(SQColor.label)
            Text("Tu pourras écrire à nouveau quand \(conversationTitle) l’aura acceptée.")
                .font(SQType.subhead)
                .foregroundStyle(SQColor.labelSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.md)
        .frame(maxWidth: .infinity)
        .background(SQColor.surface)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("conversation.request.sent")
    }

    /// Côté expéditeur, avant le premier message : ce qui va se passer.
    private var requestReminder: some View {
        Text("Ton premier message arrivera comme une demande. Tu pourras en envoyer d’autres quand \(conversationTitle) l’aura acceptée.")
            .font(SQType.subhead)
            .foregroundStyle(SQColor.labelSecondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SQSpace.lg)
            .padding(.vertical, SQSpace.sm)
            .accessibilityIdentifier("conversation.request.reminder")
            .sqReadableWidth()
    }

    /// Accepter ou refuser. Accepter fait de la conversation une conversation ordinaire (lecture et
    /// accusés reprennent) ; refuser la ferme. 404 : la demande n'existe plus ; 409 : déjà acceptée.
    private func decideRequest(accept: Bool) async {
        guard isPreviewingRequest, !isDecidingRequest else { return }
        isDecidingRequest = true
        defer { isDecidingRequest = false }
        do {
            if accept {
                try await service.acceptMessageRequest(conversationId: conversation.id)
            } else {
                try await service.declineMessageRequest(conversationId: conversation.id)
            }
            Haptics.success()
            if accept { await continueAsOrdinaryConversation() } else { closeConversation() }
        } catch {
            if error.isCancellation { return }
            if case APIError.http(let status, let code, _, _, _) = error {
                if status == 409, code == "MESSAGE_REQUEST_ALREADY_ACCEPTED" {
                    await continueAsOrdinaryConversation()
                    return
                }
                if status == 404 {
                    showActionError(error.userFacingMessage)
                    closeConversation()
                    return
                }
            }
            showActionError(error.userFacingMessage)
            Haptics.error()
        }
    }

    private func continueAsOrdinaryConversation() async {
        withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { requestState = nil }
        await acknowledgeDelivery()
        await markRead()
        startActivePing()
    }

    /// Expéditeur : le serveur a pu accepter la demande depuis la dernière lecture. Rien à lire sans
    /// demande de ce côté-là, ni sans serveur qui les connaisse.
    private func refreshSenderRequestState() async {
        guard !AppEnvironment.usesDemoData, requestState?.role == .sender,
              let fresh = try? await service.conversation(id: conversation.id) else { return }
        if fresh.request != requestState {
            await MainActor.run { withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { requestState = fresh.request } }
        }
    }

    /// 403 `MESSAGE_REQUEST_PENDING` en v2 : la demande attend. Le texte reste affiché « Non envoyé » avec
    /// la raison, sans être rejoué par la reprise en arrière-plan ; le compositeur laisse place à « Demande envoyée ».
    private func markRequestRefusal(clientRequestId: String) async {
        let reason = String(localized: "Ta demande de message n’a pas encore été acceptée.")
        requestState = .senderSent
        if let scope = LocalAccountScope.sessionSnapshot()?.ownerScopeId {
            await MessageDraftStore.shared.markV2SendFailed(clientRequestId: clientRequestId, reason: reason, ownerScopeId: scope)
        }
        for (localId, pending) in pendingSends where pending.idempotencyKey == clientRequestId {
            pendingSends[localId]?.failureReason = reason
        }
    }

    // MARK: Partage de position (parité Android)

    private func sendCurrentLocation() async {
        guard !isSharingLocation else { return }
        isSharingLocation = true
        defer { isSharingLocation = false }
        guard let owner = LocalAccountScope.sessionSnapshot() else {
            showActionError(String(localized: "Position indisponible"))
            Haptics.error()
            return
        }
        let expectedSessionID = services.api.credentials.snapshot().sessionID
        let ttlSeconds = ephemeralTTL
        guard let location = await services.location.currentLocation(maxAge: 30) else {
            showActionError(String(localized: "Position indisponible — autorise la localisation dans les réglages."))
            Haptics.error()
            return
        }
        let place = await reverseGeocodedName(location)
        guard !Task.isCancelled, owner.isCurrent,
              services.api.credentials.snapshot().sessionID == expectedSessionID else { return }
        guard services.location.isUsable(location, maxAge: 30) else {
            showActionError(String(localized: "Position indisponible"))
            Haptics.error()
            return
        }
        do {
            let sent = try await service.sendLocation(
                latitude: location.coordinate.latitude,
                longitude: location.coordinate.longitude,
                place: place,
                accuracyMeters: location.horizontalAccuracy,
                observedAt: location.timestamp,
                in: conversation,
                expectedSessionID: expectedSessionID,
                ttlSeconds: ttlSeconds,
                validateBeforeSend: { [locationService = services.location] in
                    try Task.checkCancellation()
                    let usable = await locationService.isUsable(location, maxAge: 30)
                    guard owner.isCurrent, usable else { throw APIError.cancelled }
                }
            )
            messages = Self.normalized(messages + [sent])
            Haptics.success()
        } catch {
            guard owner.isCurrent, !error.isCancellation else { return }
            showActionError(error.userFacingMessage)
            Haptics.error()
        }
    }

    /// Géocodage inverse best-effort (« rue, ville ») pour libeller la position ;
    /// nil si indisponible — la carte affichera alors les coordonnées.
    private func reverseGeocodedName(_ location: CLLocation) async -> String? {
        await withCheckedContinuation { continuation in
            CLGeocoder().reverseGeocodeLocation(location) { placemarks, _ in
                let placemark = placemarks?.first
                let parts = [placemark?.thoroughfare, placemark?.locality].compactMap { $0 }
                continuation.resume(returning: parts.isEmpty ? placemark?.name : parts.joined(separator: ", "))
            }
        }
    }

    // MARK: Messages enregistrés (favoris)

    private func saveMessage(_ message: MessageItem) async {
        do {
            try await service.saveMessage(messageId: message.id)
            savedMessageIds.insert(message.id)
            Haptics.success()
            inAppNotifications.showUndo(
                body: String(localized: "Message enregistré"),
                actionLabel: String(localized: "Annuler")
            ) {
                Task { await unsaveMessage(message, announces: false) }
            }
        } catch {
            showActionError(error.userFacingMessage)
            Haptics.error()
        }
    }

    private func unsaveMessage(_ message: MessageItem, announces: Bool = true) async {
        do {
            try await service.unsaveMessage(messageId: message.id)
            savedMessageIds.remove(message.id)
            Haptics.success()
            if announces {
                inAppNotifications.show(SQInAppNotificationItem(body: String(localized: "Retiré des enregistrés"), variant: .success))
            }
        } catch {
            showActionError(error.userFacingMessage)
            Haptics.error()
        }
    }

    /// Les messages déjà enregistrés de cette conversation, pour que le menu propose de les retirer.
    private func loadSavedMessageIds() async {
        guard let saved = try? await service.savedMessages() else { return }
        savedMessageIds.formUnion(saved.map(\.message).filter { $0.conversationId == conversation.id }.map(\.id))
    }

    private func shareKeyIfNeeded() async {
        guard isE2EE, isE2EEUnlocked, !isPreviewingRequest, let e2ee else { return }
        await e2ee.shareConversationKeyIfNeeded(conversationId: conversation.id)
    }

    /// Titre de la conversation sans inclure l'utilisateur courant.
    /// « Dans Équipe terrain » (groupe) ou « Avec Léa Martin » sous le titre des feuilles.
    private var sheetSubtitle: String {
        conversation.isGroup
            ? String(localized: "Dans \(conversationTitle)")
            : String(localized: "Avec \(conversationTitle)")
    }

    private var conversationTitle: String {
        let title = conversation.displayTitle(excluding: currentUserId)
        return title.isEmpty ? String(localized: "Conversation") : title
    }

    /// Un appel peut partir d'ici : du réseau, aucun blocage, et toujours membre.
    private var canCall: Bool { networkPath.isOnline && !blockState.isActive && !noLongerMember }

    private func startCall(mode: String) {
        // Rappel depuis Récents ou l'historique : la conversation bloquée s'ouvre, l'appel ne part pas.
        guard !blockState.isActive else {
            showActionError(blockState.message)
            Haptics.error()
            return
        }
        let verifiedV2: Bool
        if isE2EE {
            verifiedV2 = services.callManager.canStartEncryptedCall(conversationId: conversation.id)
        } else {
            verifiedV2 = true
        }
        // Tête-à-tête dont l'autre a supprimé la conversation : il compte toujours comme second participant.
        let callParticipantCount = conversation.isGroup || otherParticipantId == nil
            ? conversation.participants.count : max(conversation.participants.count, 2)
        guard callParticipantCount >= 2 else {
            showActionError(String(localized: "Aucun autre participant n’est disponible pour cet appel."))
            Haptics.error()
            return
        }
        guard CallLifecyclePolicy.canStartCall(participantCount: callParticipantCount) else {
            showActionError(String(localized: "Les appels de groupe sont limités à 8 participants."))
            Haptics.error()
            return
        }
        switch CallLifecyclePolicy.outgoingCallMode(
            conversationE2EE: isE2EE, conversationV2: EncryptedConversationSurfaces.isV2(conversation), verifiedV2: verifiedV2
        ) {
        case .standard: launchCall(mode: mode, endToEnd: false)
        case .endToEnd: launchCall(mode: mode, endToEnd: true)
        case .confirmTransportOnly: pendingTransportOnlyCall = mode
        case .unavailable:
            showActionError(String(localized: "Cette conversation n’accepte que des appels chiffrés de bout en bout, et ils ne sont pas encore prêts sur cet appareil. Réessaie plus tard."))
            Haptics.error()
        }
    }

    private func launchCall(mode: String, endToEnd: Bool) {
        services.callManager.startOutgoingCall(
            conversationId: conversation.id,
            mode: mode,
            displayName: conversationTitle,
            requiresE2EE: endToEnd,
            isEncryptedConversation: isE2EE,
            isGroup: conversation.isGroup
        )
    }

    private var otherParticipantId: String? {
        guard !conversation.isGroup else { return nil }
        // Si l'autre a supprimé la conversation de son côté, il n'est plus listé : le serveur le garde en pair.
        return conversation.participants.map(\.userId).first { $0 != currentUserId }
            ?? conversation.directPeerUserId.flatMap { $0 == currentUserId ? nil : $0 }
    }

    /// L'autre membre d'un tête-à-tête, même s'il a archivé la conversation.
    private var blockPeerId: String? { conversation.isGroup ? nil : conversation.directPeerUserId ?? otherParticipantId }

    /// Lève mon blocage, puis relit l'état : l'autre a pu me bloquer aussi.
    private func unblockOther() async {
        guard let id = blockPeerId, !isUnblocking else { return }
        isUnblocking = true
        defer { isUnblocking = false }
        do {
            try await services.friends.unblock(userId: id)
            Haptics.success()
            withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { blockState.byMe = false }
            await refreshBlockState()
        } catch {
            showActionError(error.userFacingMessage)
            Haptics.error()
        }
    }

    /// Un 403 à l'envoi peut venir d'un blocage posé depuis l'ouverture : l'état est relu, et la
    /// barre remplace alors le compositeur.
    private func refreshBlockState() async {
        guard !AppEnvironment.usesDemoData, !conversation.isGroup,
              let fresh = try? await service.conversation(id: conversation.id), fresh.block != blockState else { return }
        withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { blockState = fresh.block }
    }

    private func refreshBlockState(after result: E2EEV2MessageSendResultV2) async {
        guard case .failure(let failure) = result, failure.statusCode == 403,
              !MessageRequestLimitError.isPending(failure) else { return }
        await refreshBlockState()
    }

    private func blockOther() async {
        guard let id = otherParticipantId else { return }
        do {
            try await services.friends.block(userId: id)
            Haptics.success()
            // Le blocage se faisait sans aucun retour (AF-MSG-07) : on le dit,
            // on indique où l'annuler, et on quitte une conversation devenue muette.
            inAppNotifications.show(SQInAppNotificationItem(
                body: String(localized: "\(conversationTitle) est bloqué. Tu peux le débloquer depuis Amis."),
                variant: .success
            ))
            closeConversation()
        } catch {
            showActionError(error.userFacingMessage)
            Haptics.error()
        }
    }

    /// Bloque l'expéditeur d'un message de groupe (Guideline 1.2).
    private func blockSender(userId: String) async {
        do {
            try await services.friends.block(userId: userId)
            Haptics.success()
            inAppNotifications.show(SQInAppNotificationItem(
                body: String(localized: "Expéditeur bloqué. Tu peux le débloquer depuis Amis."),
                variant: .success
            ))
        } catch {
            showActionError(error.userFacingMessage)
            Haptics.error()
        }
    }

    private func refreshE2EEState() async {
        guard isE2EE, let e2ee else {
            isE2EEUnlocked = !isE2EE
            return
        }
        isE2EEUnlocked = await e2ee.isConversationUnlocked(conversationId: conversation.id)
    }

    private func decryptLoadedMessages() async {
        guard isE2EE, isE2EEUnlocked, let e2ee else {
            MessageSyncLog.logger.debug("decrypt skip e2ee=\(isE2EE) unlocked=\(isE2EEUnlocked)")
            return
        }
        let pending = messages.filter { $0.isEncrypted && decryptedMessages[$0.id] == nil }
        guard !pending.isEmpty else { return }

        // MSG-PERF-01 — Le 1er message est déchiffré séquentiellement : il résout
        // (et met en cache) la clé de conversation, ce qui évite N fetchs réseau
        // concurrents. Cela permet aussi de détecter une rotation de clé (staleKey)
        // une seule fois avant de paralléliser le reste.
        var results: [String: String] = [:]
        let conversationId = conversation.id
        do {
            results[pending[0].id] = try await e2ee.decryptText(conversationId: conversationId, message: pending[0])
        } catch let error as E2EEError where error == .staleKey {
            // E2EE-UX-04 : clé tournée côté autre plateforme → bandeau de resync
            // au lieu de bulles muettes définitives.
            withAnimation(SQMotion.resolve(SQMotion.fast, reduceMotion)) { needsKeyResync = true }
            return
        } catch {
            // §13 : aucun identifiant de message en clair dans les journaux.
            MessageSyncLog.logger.error("decrypt \(pending[0].id, privacy: .private) erreur: \(error.localizedDescription, privacy: .private)")
        }

        // Le reste est déchiffré en parallèle (clé déjà en cache), puis appliqué
        // en UNE seule mutation pour ne provoquer qu'un re-render.
        let rest = Array(pending.dropFirst())
        if !rest.isEmpty {
            await withTaskGroup(of: (String, String?).self) { group in
                for message in rest {
                    group.addTask {
                        let text = try? await e2ee.decryptText(conversationId: conversationId, message: message)
                        return (message.id, text)
                    }
                }
                for await (id, text) in group {
                    if let text { results[id] = text }
                }
            }
        }
        guard !results.isEmpty else { return }
        needsKeyResync = false
        decryptedMessages.merge(results) { _, new in new }
    }

    /// E2EE-UX-04 — Resynchronise la clé de conversation après une rotation :
    /// re-partage best-effort (si on détient encore la clé) puis re-tente le
    /// décryptage. Le bandeau reste tant que les messages restent illisibles.
    private func resyncKey() async {
        guard let e2ee, !isResyncingKey else { return }
        isResyncingKey = true
        defer { isResyncingKey = false }
        await e2ee.shareConversationKeyIfNeeded(conversationId: conversation.id)
        await refreshE2EEState()
        await decryptLoadedMessages()
        await decryptPinnedIfNeeded()
        if !needsKeyResync { Haptics.success() }
    }

    /// Copie d'un message avec le texte, l'édition ou la suppression mis à jour sur place.
    private static func copy(of item: MessageItem, content: String? = nil, editedAt: Date? = nil, deletedAt: Date? = nil) -> MessageItem {
        MessageItem(
            id: item.id,
            conversationId: item.conversationId,
            senderId: item.senderId,
            kind: item.kind,
            content: content ?? item.content,
            e2eeVersion: item.e2eeVersion,
            e2eeIvB64: item.e2eeIvB64,
            e2eeCiphertextB64: item.e2eeCiphertextB64,
            e2eeAadB64: item.e2eeAadB64,
            metadata: item.metadata,
            createdAt: item.createdAt,
            editedAt: editedAt ?? item.editedAt,
            deletedAt: deletedAt ?? item.deletedAt,
            expiresAt: item.expiresAt,
            replyToId: item.replyToId,
            threadReplyCount: item.threadReplyCount,
            sender: item.sender,
            attachments: item.attachments,
            reactions: item.reactions
        )
    }

    /// De-duplicates messages by id (latest copy wins, original position kept for
    /// stable ordering) and sorts chronologically by createdAt. Prevents the
    /// delta sync and optimistic sends from creating duplicates or reordering.
    private static func normalized(_ items: [MessageItem]) -> [MessageItem] {
        var byId: [String: (order: Int, item: MessageItem)] = [:]
        var nextOrder = 0
        for item in items {
            if let existing = byId[item.id] {
                byId[item.id] = (existing.order, item)
            } else {
                byId[item.id] = (nextOrder, item)
                nextOrder += 1
            }
        }
        return byId.values
            .sorted { lhs, rhs in
                switch (lhs.item.createdAt, rhs.item.createdAt) {
                case let (l?, r?): return l == r ? lhs.order < rhs.order : l < r
                case (nil, .some): return false
                case (.some, nil): return true
                case (nil, nil): return lhs.order < rhs.order
                }
            }
            .map(\.item)
    }
}

// MARK: - Partage GPS/radio en direct

/// Barre d'une conversation bloquée, à la place du compositeur. « Débloquer » ne s'affiche que
/// pour mon propre blocage, et seulement si l'écran sait le lever.
struct ConversationBlockBar: View {
    let block: ConversationBlock
    var isBusy = false
    var onUnblock: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: SQSpace.sm) {
            VStack(spacing: 2) {
                Text(verbatim: block.title)
                    .font(SQType.body(.semibold))
                    .foregroundStyle(SQColor.label)
                Text(verbatim: block.detail)
                    .font(SQType.subhead)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("conversation.block.text")
            if block.byMe, let onUnblock {
                GradientButton("Débloquer", isBusy: isBusy, style: .secondary, action: onUnblock)
                    .accessibilityIdentifier("conversation.block.unblock")
            }
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.md)
        .frame(maxWidth: .infinity)
        .background(SQColor.surface)
    }
}

/// Résumé compact épinglé au-dessus du composer. Il ne montre que les trois
/// sessions les plus récentes pour ne pas écraser la conversation dans un groupe ;
/// la sheet de gestion conserve la liste complète.
private struct LiveShareConversationBar: View {
    @ObservedObject var coordinator: ConversationLiveShareCoordinator
    let conversation: MessageConversation
    let currentUserId: String
    /// Conversation connue et non chiffrée.
    let isPlain: Bool
    let onManage: () -> Void

    private var sessions: [LiveShareSession] {
        coordinator.sessions(for: conversation.id)
    }

    var body: some View {
        if !sessions.isEmpty || coordinator.errorMessage != nil || coordinator.hasLateStop(in: conversation.id) {
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                // Toute la ligne ouvre la gestion : une cible de 44 pt sans
                // agrandir le seul mot « Gérer » (34 × 16 pt en brique, SOC-31).
                Button(action: onManage) {
                    HStack(spacing: SQSpace.sm) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .foregroundStyle(SQColor.brandRed)
                            .accessibilityHidden(true)
                        Text("Partage en direct")
                            .font(SQType.caption.weight(.semibold))
                            .foregroundStyle(SQColor.label)
                            .fixedSize(horizontal: false, vertical: true)
                            .layoutPriority(1)
                            .accessibilityIdentifier("liveshare.title")
                        Spacer()
                        Text("Gérer")
                            .font(SQType.caption.weight(.semibold))
                            .foregroundStyle(SQColor.accentInk)
                            .fixedSize()
                            .accessibilityIdentifier("liveshare.manage.label")
                    }
                    // Cible de 44 pt, marge rendue ensuite à la mise en page :
                    // la barre garde sa hauteur.
                    .padding(.vertical, 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -14)
                .accessibilityLabel("Gérer le partage en direct")
                .accessibilityIdentifier("liveshare.manage")

                ForEach(sessions.prefix(3)) { session in
                    TimelineView(.periodic(from: .now, by: 5)) { timeline in
                        if coordinator.needsConfirmation(session, at: timeline.date) {
                            LiveShareConfirmation(coordinator: coordinator, session: session, conversation: conversation, isPlain: isPlain)
                        } else {
                            HStack(spacing: SQSpace.sm) {
                                Circle()
                                    .fill(session.status != "active" ? SQColor.brandRed :
                                          LiveShareLocationFreshness.isCurrent(
                                              coordinator.payload(for: session.id), at: timeline.date
                                          ) ? SQColor.success : SQColor.warning)
                                    .frame(width: 7, height: 7)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(summary(for: session))
                                        .font(SQType.caption)
                                        .foregroundStyle(SQColor.label)
                                        .lineLimit(2)
                                    if let detail = detail(for: session, at: timeline.date) {
                                        Text(detail)
                                            .font(SQType.micro)
                                            .foregroundStyle(SQColor.labelSecondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: SQSpace.xs)
                                action(for: session)
                            }
                        }
                    }
                }
                if sessions.count > 3 {
                    Text("+ \(sessions.count - 3) autre session")
                        .font(SQType.micro)
                        .foregroundStyle(SQColor.labelSecondary)
                }
                if coordinator.hasLateStop(in: conversation.id) {
                    Text("Partage arrêté sur cet appareil. Ta dernière position peut rester visible jusqu’au retour du réseau.")
                        .font(SQType.micro)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("liveshare.stop.pending")
                }
                if let error = coordinator.errorMessage {
                    Text(error)
                        .font(SQType.micro)
                        .foregroundStyle(SQColor.dangerInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("liveshare.error")
                }
            }
            .padding(SQSpace.sm2)
            .sqSurface(SQColor.surfaceMuted, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        }
    }

    @ViewBuilder
    private func action(for session: LiveShareSession) -> some View {
        if session.status == "pending", session.sharerId == currentUserId {
            GradientButton("Répondre", action: onManage)
                .controlSize(.small)
                .fixedSize()
        } else {
            Button {
                Task { await coordinator.stop(sessionId: session.id) }
            } label: {
                Image(systemName: "stop.circle")
            }
            .buttonStyle(.plain)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .foregroundStyle(SQColor.brandRed)
            // Arrêter ma position ne dépend d'aucune réponse du serveur.
            .disabled(coordinator.isBusy && !(session.status == "active" && session.sharerId == currentUserId))
            .accessibilityLabel(session.status == "pending" ? "Annuler la demande" : "Arrêter le partage")
        }
    }

    private func summary(for session: LiveShareSession) -> String {
        if session.status == "pending" {
            return session.sharerId == currentUserId
                ? String(localized: "\(name(for: session.requesterId)) demande ta position")
                : String(localized: "Demande envoyée à \(name(for: session.sharerId))")
        }
        // Tutoiement et traduction, comme le reste de l'app (SOC-28).
        return session.sharerId == currentUserId
            ? String(localized: "Tu partages avec \(name(for: session.requesterId))")
            : String(localized: "\(name(for: session.sharerId)) partage avec toi")
    }

    private func detail(for session: LiveShareSession, at now: Date) -> String? {
        guard session.status == "active" else { return String(localized: "En attente de réponse") }
        let payload = coordinator.payload(for: session.id)
        if payload?.location != nil,
           !LiveShareLocationFreshness.isCurrent(payload, at: now) {
            return String(localized: "Position indisponible")
        }
        if payload?.location == nil, payload?.radio != nil {
            return String(localized: "GPS indisponible, données réseau reçues.")
        }
        let radio = payload?.radio
        let parts = [
            radio?.displayOperatorName,
            radio?.technology ?? radio?.connectionType,
            radio?.band.map { SQUnits.band($0, technology: radio?.technology) },
            radio?.rsrp.map { "RSRP \($0) dBm" }
        ].compactMap { $0 }.filter { !$0.isEmpty }
        if !parts.isEmpty { return parts.joined(separator: " · ") }
        return payload?.location == nil
            ? String(localized: "En attente de la première position…")
            : String(localized: "Position partagée")
    }

    private func name(for userId: String) -> String {
        if userId == currentUserId { return String(localized: "toi") }
        if let name = conversation.participants.first(where: { $0.userId == userId })?.user.displayName,
           !name.isEmpty { return name }
        return String(localized: "un participant")
    }
}

/// Partage de ma position lancé ailleurs : cet appareil n'envoie rien avant ma réponse.
private struct LiveShareConfirmation: View {
    @ObservedObject var coordinator: ConversationLiveShareCoordinator
    let session: LiveShareSession
    let conversation: MessageConversation
    let isPlain: Bool

    private var title: String {
        // Le nom vient de la conversation, jamais du partage.
        guard let name = conversation.participants.first(where: { $0.userId == session.requesterId })?.user.displayName,
              !name.isEmpty else { return String(localized: "Partager ta position ?") }
        return String(localized: "Partager ta position avec \(name) ?")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text(title)
                .font(SQType.body.weight(.semibold))
                .foregroundStyle(SQColor.label)
            Text("Un partage de ta position est en cours dans cette conversation, mais tu ne l’as pas confirmé sur cet appareil. Rien n’est envoyé d’ici.")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
            HStack(spacing: SQSpace.sm) {
                GradientButton("Partager") { coordinator.confirm(sessionId: session.id, plain: isPlain) }
                    .accessibilityIdentifier("liveshare.confirm")
                GradientButton("Arrêter le partage", style: .secondary) {
                    Task { await coordinator.stop(sessionId: session.id) }
                }
                .accessibilityIdentifier("liveshare.confirm.stop")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct LiveShareManagementSheet: View {
    @ObservedObject var coordinator: ConversationLiveShareCoordinator
    let conversation: MessageConversation
    let currentUserId: String
    let subtitle: String
    /// Conversation v2 : la demande est signée et ne porte aucun texte ; il part en
    /// message v2 après elle (§7.6).
    let isV2: Bool
    /// Conversation bloquée : un partage en cours s'arrête encore d'ici, aucun ne commence.
    let isBlocked: Bool
    let sendText: (String) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var mode: String
    @State private var selectedTargetId: String
    @State private var selectedBroadcastIds: Set<String>

    init(
        coordinator: ConversationLiveShareCoordinator,
        conversation: MessageConversation,
        currentUserId: String,
        subtitle: String,
        isV2: Bool,
        isBlocked: Bool,
        sendText: @escaping (String) async -> Void
    ) {
        self.coordinator = coordinator
        self.conversation = conversation
        self.currentUserId = currentUserId
        self.subtitle = subtitle
        self.isV2 = isV2
        self.isBlocked = isBlocked
        self.sendText = sendText
        let targets = conversation.participants.filter { $0.userId != currentUserId }
        _mode = State(initialValue: conversation.isGroup ? "broadcast" : "targeted")
        _selectedTargetId = State(initialValue: targets.first?.userId ?? "")
        _selectedBroadcastIds = State(initialValue: Set(targets.map(\.userId)))
    }

    private var targets: [ConversationParticipant] {
        conversation.participants.filter { $0.userId != currentUserId }
    }

    private var sessions: [LiveShareSession] {
        coordinator.sessions(for: conversation.id)
    }

    private var isPlain: Bool { EncryptedConversationSurfaces.isKnownPlain(conversation, isV2: isV2) }

    private var canSubmit: Bool {
        guard !coordinator.isBusy, !isBlocked else { return false }
        guard conversation.isGroup else { return !targets.isEmpty }
        return mode == "targeted" ? !selectedTargetId.isEmpty : !selectedBroadcastIds.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                Text(verbatim: subtitle)
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)

                if !sessions.isEmpty {
                    VStack(alignment: .leading, spacing: SQSpace.sm) {
                        Text("Sessions en cours")
                            .sqKicker()
                            .padding(.leading, SQSpace.xs)
                        ForEach(sessions) { session in
                            LiveShareSessionCard(
                                coordinator: coordinator,
                                session: session,
                                conversation: conversation,
                                currentUserId: currentUserId,
                                isPlain: isPlain
                            )
                        }
                    }
                }

                VStack(alignment: .leading, spacing: SQSpace.sm) {
                    Text("Nouveau partage")
                        .sqKicker()
                        .padding(.leading, SQSpace.xs)

                    if conversation.isGroup {
                        SQSegmentedFilter(selection: $mode, options: [
                            (value: "targeted", label: "Une personne", icon: nil),
                            (value: "broadcast", label: "Plusieurs", icon: nil)
                        ])
                        .padding(.horizontal, -SQSpace.lg)
                        .accessibilityLabel("Destinataires")
                        targetsCard
                    }

                    TextField("Message facultatif", text: $message, axis: .vertical)
                        .lineLimit(1...3)
                        .sqHaloField()
                }

                if let error = coordinator.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.dangerInk)
                }

                HStack(spacing: SQSpace.sm) {
                    GradientButton("Partager", systemImage: "dot.radiowaves.left.and.right") {
                        create(offerShare: true)
                    }
                    GradientButton("Demander", style: .secondary) {
                        create(offerShare: false)
                    }
                }
                .disabled(!canSubmit)

                disclosure
            }
            .padding(SQSpace.lg)
        }
        .scrollDismissesKeyboard(.interactively)
        .sqSheetBar("Partage en direct", closeIdentifier: "liveshare.close", closeLabel: "Annuler")
        .sqSheet(background: SQColor.bg)
        .presentationDetents([.medium, .large])
    }

    /// Une personne : un seul choix (radio) ; plusieurs : une coche par membre.
    private var targetsCard: some View {
        VStack(spacing: 0) {
            ForEach(targets) { participant in
                if participant.id != targets.first?.id { Divider().padding(.leading, 64) }
                let isSelected = mode == "targeted"
                    ? selectedTargetId == participant.userId
                    : selectedBroadcastIds.contains(participant.userId)
                Button {
                    Haptics.selection()
                    if mode == "targeted" {
                        selectedTargetId = participant.userId
                    } else {
                        binding(for: participant.userId).wrappedValue.toggle()
                    }
                } label: {
                    HStack(spacing: SQSpace.md) {
                        SQAvatar(url: participant.user.avatarUrl, name: participant.user.displayName, size: 36)
                        Text(participant.user.displayName)
                            .font(SQType.body(.semibold))
                            .foregroundStyle(SQColor.label)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: mode == "targeted"
                              ? (isSelected ? "largecircle.fill.circle" : "circle")
                              : (isSelected ? "checkmark.circle.fill" : "circle"))
                            .font(.system(size: 22))
                            .foregroundStyle(isSelected ? SQColor.accentInk : SQColor.labelTertiary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, SQSpace.md)
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
    }

    /// Ce que le partage envoie et quand : en pied de feuille, sans encadré.
    private var disclosure: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            Label("Actif uniquement au premier plan", systemImage: "iphone.and.arrow.forward")
                .font(SQType.caption.weight(.semibold))
                .foregroundStyle(SQColor.labelSecondary)
            Text("Sur iPhone, l’envoi se met en pause si tu verrouilles l’écran ou quittes SignalQuest. Il reprend au retour tant que la session n’a pas été arrêtée.")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
            Text("iOS partage la position, la technologie et l’opérateur disponibles. Apple n’expose pas les niveaux RSRP/RSRQ à l’app.")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, SQSpace.xs)
    }

    private func binding(for userId: String) -> Binding<Bool> {
        Binding(
            get: { selectedBroadcastIds.contains(userId) },
            set: { selected in
                if selected { selectedBroadcastIds.insert(userId) }
                else { selectedBroadcastIds.remove(userId) }
            }
        )
    }

    private func create(offerShare: Bool) {
        let targetId = conversation.isGroup && mode == "targeted" ? selectedTargetId : nil
        let targetIds = conversation.isGroup && mode == "broadcast"
            ? Array(selectedBroadcastIds).sorted()
            : []
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let created = await coordinator.create(
                conversationId: conversation.id,
                e2eeEnabled: conversation.e2eeEnabled == true || isV2,
                currentUserId: currentUserId,
                offerShare: offerShare,
                message: isV2 ? nil : text,
                mode: conversation.isGroup ? mode : nil,
                targetUserId: targetId,
                targetUserIds: targetIds,
                recipients: conversation.isGroup ? Set([targetId].compactMap { $0 } + targetIds) : Set(targets.map(\.userId))
            )
            guard created else { return }
            message = ""
            if isV2, !text.isEmpty { await sendText(text) }
        }
    }
}

private struct LiveShareSessionCard: View {
    @ObservedObject var coordinator: ConversationLiveShareCoordinator
    let session: LiveShareSession
    let conversation: MessageConversation
    let currentUserId: String
    let isPlain: Bool

    private var payload: LiveSharePayload? { coordinator.payload(for: session.id) }
    private var isIncomingRequest: Bool {
        session.status == "pending" && session.sharerId == currentUserId
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { timeline in
            content(at: timeline.date)
        }
    }

    @ViewBuilder
    private func content(at now: Date) -> some View {
        if coordinator.needsConfirmation(session, at: now) {
            LiveShareConfirmation(coordinator: coordinator, session: session, conversation: conversation, isPlain: isPlain)
                .padding(SQSpace.md)
                .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
        } else {
            details(at: now)
        }
    }

    private func details(at now: Date) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(SQType.body.weight(.semibold))
                        .foregroundStyle(SQColor.label)
                    Text(statusText(at: now))
                        .font(SQType.micro.weight(.semibold))
                        .foregroundStyle(session.status == "active"
                                         && LiveShareLocationFreshness.isCurrent(payload, at: now)
                                         ? SQColor.success : SQColor.labelSecondary)
                }
                Spacer()
                if coordinator.isBusy { SQSpinner().controlSize(.small) }
            }

            if let message = session.message, !message.isEmpty {
                Text(message)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }

            if session.status == "active",
               LiveShareLocationFreshness.isCurrent(payload, at: now),
               let location = payload?.location {
                LiveShareMapPreview(location: location)
            } else if session.status == "active", payload?.location != nil {
                Text("Position indisponible")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            } else if session.status == "active" {
                Text(payload?.radio == nil
                     ? "En attente de la première position…"
                     : "GPS indisponible, données réseau reçues.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }

            if let radioLine {
                Label(radioLine, systemImage: "antenna.radiowaves.left.and.right")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
            }
            if let updated = LiveShareLocationFreshness.observedAt(payload) ?? session.lastUpdateAt,
               updated <= now {
                Text("Actualisé à \(updated.formatted(date: .omitted, time: .standard))")
                    .font(SQType.micro)
                    .foregroundStyle(SQColor.labelSecondary)
            }

            if isIncomingRequest {
                HStack(spacing: SQSpace.sm) {
                    GradientButton("Accepter") {
                        Task { await coordinator.accept(sessionId: session.id, plain: isPlain) }
                    }
                    GradientButton("Refuser", style: .secondary) {
                        Task { await coordinator.decline(sessionId: session.id) }
                    }
                }
                .disabled(coordinator.isBusy)
            } else {
                GradientButton(session.status == "pending" ? "Annuler la demande" : "Arrêter",
                               systemImage: "stop.circle", style: .destructive) {
                    Task { await coordinator.stop(sessionId: session.id) }
                }
                .disabled(coordinator.isBusy && !(session.status == "active" && session.sharerId == currentUserId))
            }
        }
        .padding(SQSpace.md)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
    }

    private func statusText(at now: Date) -> String {
        guard session.status == "active" else { return String(localized: "En attente") }
        guard payload != nil else { return String(localized: "En attente") }
        return LiveShareLocationFreshness.isCurrent(payload, at: now)
            ? String(localized: "En direct")
            : String(localized: "Position indisponible")
    }

    private var title: String {
        if session.status == "pending" {
            return isIncomingRequest
                ? String(localized: "\(name(for: session.requesterId)) demande ton partage")
                : String(localized: "Demande envoyée à \(name(for: session.sharerId))")
        }
        return session.sharerId == currentUserId
            ? String(localized: "Tu partages avec \(name(for: session.requesterId))")
            : String(localized: "\(name(for: session.sharerId)) partage avec toi")
    }

    private var radioLine: String? {
        guard let radio = payload?.radio else { return nil }
        let parts = [
            radio.displayOperatorName,
            radio.technology ?? radio.connectionType,
            radio.band.map { SQUnits.band($0, technology: radio.technology) },
            radio.rsrp.map { "RSRP \($0) dBm" },
            radio.rsrq.map { "RSRQ \($0) dB" },
            radio.snr.map { "SINR \($0) dB" }
        ].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func name(for userId: String) -> String {
        if userId == currentUserId { return String(localized: "toi") }
        return conversation.participants.first(where: { $0.userId == userId })?.user.displayName
            ?? (userId == session.requesterId ? session.requester?.name : session.sharer?.name)
            ?? String(localized: "un participant")
    }
}

private struct LiveShareMapPreview: View {
    let location: LiveShareLocation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var region: MKCoordinateRegion

    init(location: LiveShareLocation) {
        self.location = location
        _region = State(initialValue: Self.region(for: location))
    }

    var body: some View {
        Map(coordinateRegion: $region, annotationItems: [LiveShareMapPoint(location: location)]) { point in
            MapAnnotation(coordinate: point.coordinate) {
                Image(systemName: "location.circle.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(SQColor.brandRed, Color.white)
                    .shadow(radius: 3)
                    .accessibilityLabel("Position partagée")
            }
        }
        .frame(height: 180)
        .clipShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            Text(String(format: "%.5f, %.5f", location.latitude, location.longitude))
                .font(SQType.micro.monospacedDigit())
                .padding(.horizontal, SQSpace.sm)
                .padding(.vertical, SQSpace.xs)
                .sqSurface(in: Capsule())
                .padding(SQSpace.sm)
        }
        .onChangeCompat(of: location) { _, newValue in
            withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) {
                region = Self.region(for: newValue)
            }
        }
    }

    private static func region(for location: LiveShareLocation) -> MKCoordinateRegion {
        MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: location.latitude, longitude: location.longitude),
            span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
        )
    }
}

private struct LiveShareMapPoint: Identifiable {
    let id = "live-share"
    let coordinate: CLLocationCoordinate2D

    init(location: LiveShareLocation) {
        coordinate = CLLocationCoordinate2D(latitude: location.latitude, longitude: location.longitude)
    }
}

/// Suppression demandée depuis le menu d'un message, en attente de confirmation.
/// Action VoiceOver nommée de l'en-tête d'une conversation chiffrée : l'explication
/// du chiffrement, aussi disponible dans le menu ⋯.
/// IOS-021 (choix d'Alexandre du 24/11 : « En-tête + menu ») : dans une conversation
/// à deux, toucher l'avatar ou le nom ouvre le profil de l'autre personne ; VoiceOver
/// l'expose en action par défaut. Rien pour un groupe.
private struct PeerProfileAction: ViewModifier {
    let isEnabled: Bool
    let action: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content
                .contentShape(Rectangle())
                .onTapGesture(perform: action)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(Text("Ouvre son profil"))
                .accessibilityAction(.default, action)
        } else {
            content
        }
    }
}

private struct EncryptionInfoAction: ViewModifier {
    let isEnabled: Bool
    let action: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content.accessibilityAction(named: Text("Ce que protège le chiffrement"), action)
        } else {
            content
        }
    }
}

/// Texte fait seulement de 1 à 3 emojis (espaces ignorés). Un emoji dont la forme par
/// défaut est textuelle (✌, ❤, ☺…) reçoit le sélecteur U+FE0F : sans lui, il pouvait
/// se dessiner en glyphe monochrome teinté par la couleur du texte, d'où un ✌ délavé.
struct EmojiOnlyText: Equatable {
    let text: String
    let count: Int

    init?(_ raw: String) {
        let characters = raw.filter { !$0.isWhitespace }
        guard (1...3).contains(characters.count),
              characters.allSatisfy(Self.isEmoji) else { return nil }
        count = characters.count
        text = String(characters.map(Self.withEmojiPresentation).joined())
    }

    static func isEmoji(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        guard let first = scalars.first, first.properties.isEmoji else { return false }
        if first.properties.isEmojiPresentation || scalars.count > 1 { return true }
        // Chiffres, « # », « * », ©, ® ou ™ seuls ont la propriété Emoji mais restent du texte.
        return first.value >= 0x2194
    }

    static func withEmojiPresentation(_ character: Character) -> String {
        let scalars = character.unicodeScalars
        guard scalars.count == 1, let first = scalars.first,
              !first.properties.isEmojiPresentation else { return String(character) }
        return String(character) + "\u{FE0F}"
    }
}

/// Emojis seuls en grand : 48 pt pour un, 40 pour deux ou trois, à l'échelle du texte.
private struct JumboEmojiText: View {
    let emoji: EmojiOnlyText
    @ScaledMetric(relativeTo: .largeTitle) private var single: CGFloat = 48
    @ScaledMetric(relativeTo: .largeTitle) private var several: CGFloat = 40

    var body: some View {
        Text(verbatim: emoji.text)
            .font(.system(size: emoji.count == 1 ? single : several))
            .fixedSize()
    }
}

/// Bulle lue d'un seul tenant par VoiceOver quand un résumé existe ; sinon
/// ses éléments sont combinés, ou gardés séparés s'ils sont interactifs.
private struct SpokenBubble: ViewModifier {
    let summary: String?
    let interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if let summary, !interactive {
            content
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text(verbatim: summary))
        } else {
            content.accessibilityElement(children: interactive ? .contain : .combine)
        }
    }
}

private struct PendingMessageDeletion {
    let message: MessageItem
    let forEveryone: Bool
}

/// Repères de lecture posés par cet appareil. Type référence rangé dans un `@State` :
/// les muter ne redessine pas la conversation.
private final class OwnReadGate {
    /// Dernier envoi de « lu » : l'événement `read_state` qu'il provoque revient dans la seconde.
    var lastMarkReadAt: Date = .distantPast
    /// Dernier message déjà marqué lu, pour ne pas le renvoyer à chaque relevé.
    var lastMarkedMessageId: String?
    /// Même repère en conversation v2, où une modification ou une suppression compte aussi.
    var lastMarkedSequence: Int64?
    /// Une lecture demandée n'est pas partie (réseau coupé, fil masqué, demande en aperçu) : elle
    /// part à la prochaine occasion. Lire une page ne le fait plus à sa place (MSB-20).
    var owesRead = false
    /// Un message est arrivé pendant qu'on lisait plus haut : lu au retour en bas (choix du 22/12).
    var bottom = BottomReadGate()
}

private struct SelectableText: Identifiable {
    let id = UUID()
    let text: String
}

private struct ScheduleSeed: Identifiable {
    let id = UUID()
    let text: String
    var replyToId: String? = nil
}

/// Le texte d'un message, sélectionnable à la main (copier un passage, chercher un mot).
private struct SelectableTextSheet: View {
    let text: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                Text(verbatim: text)
                    .font(SQType.body)
                    .foregroundStyle(SQColor.label)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(SQSpace.lg)
        }
        .sqSheetBar("Sélectionner le texte", closeIdentifier: "message.select.close", closeLabel: "Annuler")
        .sqSheet(background: SQColor.bg)
        .presentationDetents([.medium, .large])
    }
}

/// « Infos » d'un de mes messages : qui l'a lu, qui l'a seulement reçu, qui ne l'a pas encore.
private struct MessageInfoSheet: View {
    let info: MessageReadInfo
    let sentAt: Date?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.xl) {
                if let sentAt {
                    Text(verbatim: String(localized: "Envoyé le \(sentAt.sqFormatted(date: .medium))"))
                        .font(SQType.callout)
                        .foregroundStyle(SQColor.labelSecondary)
                }
                group("Lu", members: info.read, systemImage: "checkmark.circle.fill", tint: SQColor.label)
                group("Distribué", members: info.delivered, systemImage: "checkmark.circle", tint: SQColor.labelSecondary)
                group("Pas encore reçu", members: info.pending, systemImage: "circle.dashed", tint: SQColor.labelSecondary)
                if !(info.read + info.delivered).isEmpty {
                    Text("L’heure est celle de la dernière lecture ou réception de la conversation par chaque membre.")
                        .font(SQType.micro)
                        .foregroundStyle(SQColor.labelSecondary)
                }
            }
            .padding(SQSpace.lg)
        }
        // Sur le contenu seulement : posé sur l'ensemble, il écraserait l'identifiant de la croix.
        .accessibilityIdentifier("message.info")
        .sqSheetBar("Infos", closeIdentifier: "message.info.close", closeLabel: "Annuler")
        .sqSheet(background: SQColor.bg)
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func group(_ title: LocalizedStringKey, members: [MessageReadInfo.Member], systemImage: String, tint: Color) -> some View {
        if !members.isEmpty {
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                Label(title, systemImage: systemImage)
                    .font(SQType.callout.weight(.semibold))
                    .foregroundStyle(tint)
                    .accessibilityAddTraits(.isHeader)
                ForEach(members) { member in
                    HStack(spacing: SQSpace.md) {
                        SQAvatar(url: nil, name: member.name ?? "?", size: 32)
                            .accessibilityHidden(true)
                        Text(verbatim: member.name ?? MemberIdentity.someone)
                            .font(SQType.body)
                            .foregroundStyle(SQColor.label)
                        Spacer(minLength: SQSpace.sm)
                        if let at = member.at {
                            Text(at.formatted(.relative(presentation: .named)))
                                .font(SQType.micro)
                                .foregroundStyle(SQColor.labelSecondary)
                        }
                    }
                    .frame(minHeight: 44)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// Tout ce qu'il faut pour renvoyer une photo ou une note vocale sans doublon : les mêmes octets
/// repartent avec le même enregistrement de la file durable. `data` est nil pour une pièce jointe
/// restaurée de cette file (`clientRequestId` renseigné) : le service sait alors la rejouer seul.
private struct PendingAttachmentSend {
    let data: Data?
    let filename: String
    let mimeType: String
    let kind: String
    let caption: String
    let width: Int?
    let height: Int?
    let replyToId: String?
    let ttlSeconds: Int
    var clientRequestId: String?
    /// Cause du dernier refus, montrée sous la bulle « Non envoyé » (U06).
    var failureReason: String? = nil
}

/// Pièce jointe en attente dans le compositeur : prête à partir telle quelle
/// (photo déjà ré-encodée, vidéo ou fichier dans la limite de 10 Mo).
struct StagedAttachment: Identifiable, Equatable {
    let id = UUID()
    let data: Data
    let filename: String
    let mimeType: String
    /// « IMAGE » ou « FILE », comme `PendingAttachmentSend.kind`.
    let kind: String
    let width: Int?
    let height: Int?

    static func == (lhs: StagedAttachment, rhs: StagedAttachment) -> Bool { lhs.id == rhs.id }
}

/// Plateau des pièces en attente, au-dessus du champ : une tuile par pièce, avec
/// de quoi la retirer avant l'envoi.
private struct StagedAttachmentsTray: View {
    let items: [StagedAttachment]
    let onRemove: (UUID) -> Void

    @ScaledMetric(relativeTo: .body) private var tile: CGFloat = 64

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: SQSpace.sm) {
                ForEach(items) { item in
                    content(of: item)
                        .frame(width: tile, height: tile)
                        .clipShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                        .padding(.top, 8)
                        .padding(.trailing, 8)
                        // Le bouton de 44 pt est posé par la mise en page (marges négatives) et non
                        // par un `.offset` : sa zone VoiceOver reste celle qu'on voit.
                        .overlay(alignment: .topTrailing) {
                            Button { onRemove(item.id) } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(SQColor.onInk)
                                    .frame(width: 22, height: 22)
                                    .sqGlassFill(SQColor.label, tint: SQColor.label, in: Circle(), interactive: false)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text("Retirer la pièce jointe"))
                            .padding(.top, -14)
                            .padding(.trailing, -14)
                        }
                        .accessibilityElement(children: .contain)
                }
            }
            .padding(.horizontal, SQSpace.md)
            .padding(.vertical, SQSpace.sm)
        }
        .accessibilityIdentifier("composer.staged")
    }

    @ViewBuilder
    private func content(of item: StagedAttachment) -> some View {
        if item.kind == "IMAGE", let image = PendingThumbnailCache.image(for: item.id.uuidString, data: item.data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .accessibilityLabel(Text("Photo jointe"))
        } else {
            VStack(spacing: 2) {
                Image(systemName: item.mimeType.hasPrefix("video/") ? "film" : "doc")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(SQColor.accentInk)
                Text(verbatim: item.filename)
                    .font(SQType.micro)
                    .foregroundStyle(SQColor.label)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
            }
            .padding(SQSpace.xs)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SQColor.chip)
            .accessibilityElement(children: .combine)
        }
    }
}

/// Glisser-déposer sur la conversation, et réception d'un partage : regroupés
/// dans un modificateur pour ne pas allonger la chaîne du corps de la vue.
private struct ConversationInputModifier: ViewModifier {
    let acceptsDrops: Bool
    let pendingShareId: UUID?
    let onProviders: ([NSItemProvider]) -> Void
    let onPendingShare: () async -> Void

    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .onDrop(of: ConversationInputImport.dropTypes, isTargeted: $isTargeted) { providers in
                guard acceptsDrops else { return false }
                onProviders(providers)
                return true
            }
            .overlay {
                if isTargeted && acceptsDrops {
                    RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous)
                        .strokeBorder(SQColor.brandRed, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                        .background(SQColor.accentSoft, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
                        .overlay {
                            Text("Dépose ici pour joindre à la conversation")
                                .font(SQType.body.weight(.semibold))
                                .foregroundStyle(SQColor.accentInk)
                                .multilineTextAlignment(.center)
                                .padding(SQSpace.lg)
                        }
                        .padding(SQSpace.sm)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .task(id: pendingShareId) { await onPendingShare() }
    }
}

/// Lecture de ce qui est glissé ou collé : texte, lien, image, vidéo, fichier.
/// Les fichiers sont lus en mémoire dans le rappel du système, qui seul les
/// garde le temps de la lecture ; leur taille est vérifiée avant.
enum ConversationInputImport {
    static let dropTypes: [UTType] = [.image, .movie, .fileURL, .url, .text, .data]

    struct File: Sendable {
        let data: Data
        let fileName: String
        let uti: String
    }

    struct Failure: Sendable {
        enum Reason: Sendable { case tooLarge, unreadable }
        let kind: ShareInbox.Kind
        let reason: Reason
        /// Conversation chiffrée v2 : fichiers et vidéos jusqu'à 100 Mo.
        var usesV2 = false

        var message: String {
            switch (kind, reason) {
            case (.image, .tooLarge): return String(localized: "Cette image dépasse 20 Mo.")
            case (.image, .unreadable): return String(localized: "Image illisible.")
            case (.video, .tooLarge): return ConversationInputImport.tooLargeMessage(isVideo: true, usesV2: usesV2)
            case (.file, .tooLarge): return ConversationInputImport.tooLargeMessage(isVideo: false, usesV2: usesV2)
            default: return String(localized: "Ce fichier est illisible.")
            }
        }
    }

    static func tooLargeMessage(isVideo: Bool, usesV2: Bool) -> String {
        switch (isVideo, usesV2) {
        case (true, true): return String(localized: "Cette vidéo dépasse 100 Mo. Choisis-en une plus courte.")
        case (true, false): return String(localized: "Cette vidéo dépasse 10 Mo. Choisis-en une plus courte.")
        case (false, true): return String(localized: "Ce fichier dépasse 100 Mo.")
        case (false, false): return String(localized: "Ce fichier dépasse 10 Mo.")
        }
    }

    enum Item: Sendable {
        case text(String)
        case file(File)
        case failure(Failure)
    }

    @MainActor
    static func items(from providers: [NSItemProvider], usesV2: Bool = false) async -> [Item] {
        var result: [Item] = []
        for provider in providers {
            let identifiers = provider.registeredTypeIdentifiers
            func first(conformingTo type: UTType) -> String? {
                identifiers.first { UTType($0)?.conforms(to: type) == true }
            }
            if let id = first(conformingTo: .image) {
                result.append(await loadFile(provider, identifier: id, kind: .image, usesV2: usesV2))
            } else if let id = first(conformingTo: .movie) {
                result.append(await loadFile(provider, identifier: id, kind: .video, usesV2: usesV2))
            } else if let id = identifiers.first(where: { id in
                guard let type = UTType(id) else { return false }
                return type.conforms(to: .data) && !type.conforms(to: .url) && !type.conforms(to: .text)
                    && !type.conforms(to: .propertyList)
            }) {
                result.append(await loadFile(provider, identifier: id, kind: .file, usesV2: usesV2))
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                if let value = await loadString(provider, identifier: UTType.url.identifier) { result.append(.text(value)) }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.text.identifier) {
                if let value = await loadString(provider, identifier: UTType.text.identifier) { result.append(.text(value)) }
            }
        }
        return result
    }

    private struct Loaded: @unchecked Sendable {
        let value: NSSecureCoding?
    }

    @MainActor
    private static func loadString(_ provider: NSItemProvider, identifier: String) async -> String? {
        let loaded: Loaded = await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: identifier, options: nil) { item, _ in
                continuation.resume(returning: Loaded(value: item))
            }
        }
        switch loaded.value {
        case let url as URL: return url.absoluteString
        case let string as String: return string
        case let attributed as NSAttributedString: return attributed.string
        case let data as Data: return String(data: data, encoding: .utf8)
        default: return nil
        }
    }

    @MainActor
    private static func loadFile(_ provider: NSItemProvider, identifier: String, kind: ShareInbox.Kind, usesV2: Bool) async -> Item {
        let limit = kind == .image ? ShareInbox.maxImageBytes : EncryptedConversationSurfaces.maxFileBytes(usesV2: usesV2)
        return await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, _ in
                guard let url, let size = try? ShareInbox.byteCount(of: url), size > 0 else {
                    continuation.resume(returning: .failure(Failure(kind: kind, reason: .unreadable)))
                    return
                }
                guard size <= limit else {
                    continuation.resume(returning: .failure(Failure(kind: kind, reason: .tooLarge, usesV2: usesV2)))
                    return
                }
                // Mappé : jusqu'à 100 Mo sans les recopier en mémoire. Le fichier du système est retiré
                // après le rappel, la projection reste valable jusqu'à la fin de la lecture.
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                    continuation.resume(returning: .failure(Failure(kind: kind, reason: .unreadable)))
                    return
                }
                continuation.resume(returning: .file(File(data: data, fileName: url.lastPathComponent, uti: identifier)))
            }
        }
    }
}

/// Miniature d'une photo en attente d'envoi, calculée une fois par bulle.
private enum PendingThumbnailCache {
    @MainActor private static let cache = NSCache<NSString, UIImage>()

    @MainActor static func image(for id: String, data: Data) -> UIImage? {
        if let cached = cache.object(forKey: id as NSString) { return cached }
        guard let image = ImagePipeline.downsample(data: data, maxPixel: 280) else { return nil }
        cache.setObject(image, forKey: id as NSString)
        return image
    }
}

/// Vidéo choisie dans la photothèque : copiée en fichier temporaire à l'import.
private struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(UUID().uuidString).\(received.file.pathExtension)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}

/// Glisser une rangée de message vers la droite pour y répondre. L'état du glissement vit dans ce
/// modificateur : seule la rangée touchée se redessine, pas toute la conversation. Le geste ne
/// démarre que sur un mouvement nettement horizontal, donc le défilement vertical et l'appui long
/// (menu contextuel) restent intacts. Depuis iOS 18, un `DragGesture` posé sur les bulles, même
/// simultané, empêchait la liste de défiler quand le doigt partait d'une bulle : seul le bord
/// droit, sans bulle, la faisait remonter (vidéo du 17/11). Il passe donc par un geste UIKit qui
/// refuse de commencer sur un mouvement vertical et laisse la liste défiler.
private struct SwipeToReply: ViewModifier {
    let isEnabled: Bool
    let onReply: () -> Void

    @State private var offset: CGFloat = 0
    @State private var armed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Distance à partir de laquelle le relâchement déclenche la réponse.
    private let threshold: CGFloat = 56

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .background(alignment: .leading) {
                Image(systemName: "arrowshape.turn.up.left.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(armed ? SQColor.onAccent : SQColor.labelSecondary)
                    .frame(width: 30, height: 30)
                    .background(armed ? SQColor.brandRed : SQColor.chip, in: Circle())
                    .opacity(Double(min(offset / threshold, 1)))
                    .accessibilityHidden(true)
            }
            .modifier(ReplySwipeGesture(isEnabled: isEnabled, drag: drag, onChanged: track, onEnded: finish))
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { value in
                let t = value.translation
                // Départ : vers la droite et nettement plus horizontal que vertical.
                guard offset > 0 || (t.width > 0 && t.width > abs(t.height) * 1.5) else { return }
                track(t.width)
            }
            .onEnded { _ in finish() }
    }

    private func track(_ width: CGFloat) {
        let raw = max(width, 0)
        // Résistance au-delà du seuil.
        offset = raw <= threshold ? raw : threshold + (raw - threshold) * 0.3
        let nowArmed = offset >= threshold
        if nowArmed != armed {
            armed = nowArmed
            if nowArmed { Haptics.light() }
        }
    }

    private func finish() {
        let shouldReply = armed
        armed = false
        if offset != 0 {
            withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { offset = 0 }
        }
        if shouldReply { onReply() }
    }
}

/// iOS 18+ : geste UIKit qui ne commence que vers la droite et nettement à l'horizontale, et
/// cohabite avec le défilement ; avant, le `DragGesture` simultané d'origine.
private struct ReplySwipeGesture<Drag: Gesture>: ViewModifier {
    let isEnabled: Bool
    let drag: Drag
    let onChanged: (CGFloat) -> Void
    let onEnded: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            if isEnabled {
                content.gesture(HorizontalReplyPan(onChanged: onChanged, onEnded: onEnded))
            } else {
                content
            }
        } else {
            content.simultaneousGesture(drag, including: isEnabled ? .all : .subviews)
        }
    }
}

@available(iOS 18.0, *)
private struct HorizontalReplyPan: UIGestureRecognizerRepresentable {
    let onChanged: (CGFloat) -> Void
    let onEnded: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .changed: onChanged(recognizer.translation(in: recognizer.view).x)
        case .ended, .cancelled, .failed: onEnded()
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// Vertical ou vers la gauche : le geste échoue aussitôt, la liste défile.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return velocity.x > 0 && velocity.x > abs(velocity.y) * 1.5
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

/// Photos de la conversation ouvertes dans la visionneuse, avec celle qu'on a touchée.
private struct ImageViewerSession: Identifiable {
    let id = UUID()
    let targets: [MessageImageTarget]
    let initialIndex: Int
}

private struct ForwardPayload: Identifiable {
    let id = UUID()
    let text: String
    /// Le message vient d'une conversation chiffrée : il ne peut aller que vers une autre conversation chiffrée.
    let sourceIsEncrypted: Bool
    /// Pièces chiffrées à transférer en citant leurs blobs (§7.8 G).
    var media: E2EEAutoContentR17.Body?
}

/// Emojis courants pour réagir à un message au-delà des six de la palette rapide. Pas de
/// sélecteur système : il n'existe pas en SwiftUI, et une grille fixe évite toute dépendance.
private struct EmojiReactionSheet: View {
    let chosen: Set<String>
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    private static let emojis = [
        "👍", "👎", "❤️", "😂", "😮", "😢", "🙏", "👏", "🔥", "🎉", "😍", "🥰",
        "😘", "😎", "🤩", "🤔", "😅", "😭", "😡", "🥳", "😴", "🙄", "🤯", "😱",
        "🙌", "👌", "✌️", "🤝", "💪", "👀", "🤞", "🫡", "😬", "🤗", "🥹", "😇",
        "🧡", "💛", "💚", "💙", "💜", "🖤", "💔", "💯", "✅", "❌", "⚡", "🚀",
        "📡", "📶", "📍", "🗼", "🛰️", "📱", "🔋", "💡", "⭐", "🏆", "🎯", "☕",
        "🍕", "🍻", "🌞", "🌧️"
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 48), spacing: SQSpace.xs)], spacing: SQSpace.xs) {
                    ForEach(Self.emojis, id: \.self) { emoji in
                        Button {
                            Haptics.light()
                            onPick(emoji)
                            dismiss()
                        } label: {
                            Text(emoji)
                                .font(.title2)
                                .frame(width: 48, height: 48)
                                .background(chosen.contains(emoji) ? SQColor.accentSoft : Color.clear, in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Réagir avec \(emoji)")
                    }
                }
            }
            .padding(SQSpace.lg)
        }
        .sqSheetBar("Choisir un emoji", closeIdentifier: "emoji.close", closeLabel: "Annuler")
        .sqSheet(background: SQColor.bg)
        .presentationDetents([.medium, .large])
    }
}

/// Transfert d'un texte vers une autre conversation. Une cible chiffrée est toujours permise (l'envoi
/// y chiffre) ; depuis une conversation chiffrée, seules les cibles chiffrées sont proposées, car un
/// texte déchiffré ne part jamais en clair. Chaque cible reçoit le texte par son propre chemin d'envoi :
/// ordinaire, ou messagerie v2, après la genèse auto pour une cible en clair ou v1 que le serveur refuse.
/// Rien ne passe par le presse-papiers.
private struct ForwardMessageSheet: View {
    let text: String
    let sourceIsEncrypted: Bool
    /// Pièces chiffrées : seules les conversations v2 peuvent citer leurs blobs.
    let media: E2EEAutoContentR17.Body?
    let service: MessagesServicing
    let currentUserId: String?
    let excludedConversationId: String
    let onSent: () -> Void

    @EnvironmentObject private var services: AppServices
    @Environment(\.dismiss) private var dismiss
    @State private var conversations: [MessageConversation] = []
    /// Chemin d'envoi de chaque cible, établi une fois au chargement (l'état v2 se lit sur disque).
    @State private var routes: [String: EncryptedConversationSurfaces.ForwardRoute] = [:]
    @State private var hasLoaded = false
    @State private var loadError: String?
    @State private var sendingId: String?
    @State private var sendError: String?

    private var targets: [MessageConversation] {
        conversations.filter {
            $0.id != excludedConversationId
                && EncryptedConversationSurfaces.allowsForward(fromEncrypted: sourceIsEncrypted, toEncrypted: $0.e2eeEnabled == true)
                && routes[$0.id] != .unavailable
                && (media == nil || routes[$0.id] == .v2)
        }
    }

    private func route(for target: MessageConversation) -> EncryptedConversationSurfaces.ForwardRoute {
        let encrypted = target.e2eeEnabled == true
        return EncryptedConversationSurfaces.forwardRoute(
            toEncrypted: encrypted,
            targetIsV2: encrypted && EncryptedConversationSurfaces.isV2(target),
            v2Enabled: services.e2eeV2Messaging.readsEnabled && services.e2eeV2Messaging.writesEnabled
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.lg) {
                Text(verbatim: text.isEmpty && media != nil
                        ? String(localized: "Pièce jointe chiffrée")
                        : String(text.prefix(80)))
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                content
            }
            .padding(SQSpace.lg)
        }
        .sqSheetBar("Transférer", closeIdentifier: "forward.close", closeLabel: "Annuler")
        .sqSheet(background: SQColor.bg)
        .presentationDetents([.medium, .large])
        .task { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if let loadError {
            ErrorStateView(title: "Conversations indisponibles", message: loadError) {
                Task { await load() }
            }
        } else if !hasLoaded {
            SQSpinner()
                .tint(SQColor.brandRed)
                .frame(maxWidth: .infinity)
                .padding(.vertical, SQSpace.xl)
        } else if targets.isEmpty {
            EmptyStateView(
                title: "Aucune conversation",
                message: media != nil
                    ? "Une pièce jointe chiffrée ne se transfère que vers une conversation chiffrée de bout en bout."
                    : sourceIsEncrypted
                    ? "Un message chiffré ne se transfère que vers une autre conversation chiffrée."
                    : "Tu n’as pas d’autre conversation où transférer ce message.",
                systemImage: "bubble.left.and.bubble.right"
            )
        } else {
            VStack(spacing: 0) {
                ForEach(targets) { target in
                    if target.id != targets.first?.id { Divider().padding(.leading, 64) }
                    Button {
                        Task { await send(to: target) }
                    } label: {
                        HStack(spacing: SQSpace.md) {
                            ConversationAvatar(conversation: target, currentUserId: currentUserId, size: 40)
                                .accessibilityHidden(true)
                            Text(verbatim: target.displayTitle(excluding: currentUserId))
                                .font(SQType.rowTitle)
                                .foregroundStyle(SQColor.label)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if sendingId == target.id {
                                SQSpinner().tint(SQColor.brandRed)
                            }
                        }
                        .padding(.horizontal, SQSpace.md)
                        .frame(minHeight: 56)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(sendingId != nil)
                }
            }
            .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
            if let sendError {
                Text(verbatim: sendError)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.dangerInk)
                    .accessibilityIdentifier("forward.error")
            }
        }
    }

    private func load() async {
        loadError = nil
        do {
            let loaded = try await service.conversations()
            conversations = loaded
            routes = Dictionary(loaded.map { ($0.id, route(for: $0)) }, uniquingKeysWith: { first, _ in first })
            hasLoaded = true
        } catch {
            loadError = error.userFacingMessage
        }
    }

    private func send(to target: MessageConversation) async {
        guard sendingId == nil else { return }
        sendingId = target.id
        sendError = nil
        // Une conversation éphémère garde sa durée, comme pour une photo partagée.
        let policy = await ConversationSecretPolicyCache.resolved(conversationId: target.id, service: service)
        let ttlSeconds = policy?.backgroundSendTTLSeconds ?? 0
        do {
            switch routes[target.id] ?? .plain {
            case .plain, .legacyEncrypted:
                // Après la bascule, une cible en clair ou v1 refuse le texte (409, ou dès l'appareil
                // pour une v1) : elle passe en auto, puis le texte part une fois en v2 (E2EE-AUTO §7.2, §8).
                let clientRequestId = UUID().uuidString
                do {
                    _ = try await service.sendText(
                        text, in: target, replyToId: nil, idempotencyKey: clientRequestId, ttlSeconds: ttlSeconds
                    )
                } catch where error.isAutoEncryptionRequired {
                    guard let result = await services.resendAfterAutoEncryption(
                        text, conversationId: target.id, ttlSeconds: ttlSeconds, clientRequestId: clientRequestId
                    ) else { throw E2EEError.autoEncryptionRequired }
                    if let failure = EncryptedConversationSurfaces.v2SendFailureMessage(result) {
                        throw ForwardFailure(message: failure)
                    }
                }
            case .v2:
                let result = await services.e2eeV2Messaging.send(
                    .init(body: media.map { .r17($0) } ?? .text(text), replyToRef: nil, mentions: [], ttlSeconds: ttlSeconds),
                    clientRequestId: UUID().uuidString, conversationId: target.id, isGroup: target.isGroup,
                    participantIds: target.participants.map(\.userId)
                )
                if media != nil, case .failure(let failure) = result, failure.code == "E2EE_BLOB_INVALID" {
                    throw ForwardFailure(message: String(localized: "Cette pièce jointe n’est plus disponible : elle ne peut pas être transférée."))
                }
                if let failure = EncryptedConversationSurfaces.v2SendFailureMessage(result, keptForRetry: false) {
                    throw ForwardFailure(message: failure)
                }
            case .unavailable:
                throw ForwardFailure(message: String(localized: "Cette conversation chiffrée n’est pas disponible dans cette version de SignalQuest."))
            }
            onSent()
            dismiss()
        } catch {
            sendError = (error as? ForwardFailure)?.message ?? error.userFacingMessage
            sendingId = nil
            Haptics.error()
        }
    }

    private struct ForwardFailure: Error {
        let message: String
    }
}


/// Écran enregistré ou diffusé (AirPlay compris), lu sur les scènes de l'app.
enum ScreenCaptureState {
    @MainActor static var isCaptured: Bool {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .contains { $0.screen.isCaptured }
    }
}

private struct SQMessagesCloseDetailKey: EnvironmentKey {
    static var defaultValue: (() -> Void)? { nil }
}

extension EnvironmentValues {
    /// Posé quand la conversation s'affiche à droite de la liste (iPad) : il lève la
    /// sélection, et la conversation n'a plus de bouton retour. `nil` sur iPhone.
    var sqMessagesCloseDetail: (() -> Void)? {
        get { self[SQMessagesCloseDetailKey.self] }
        set { self[SQMessagesCloseDetailKey.self] = newValue }
    }
}

/// Fil de messages ancré en bas dès sa première mise en page (iOS 17+) : la
/// conversation s'ouvre sur le dernier message sans saut (retour du 09/11).
/// iOS 18+ : tant qu'on est en bas, il y reste quand la taille du contenu ou de l'écran
/// change (photos décodées, « Lu », lignes d'appel, ancien historique, bandeaux). Les
/// recalages minutés de l'ouverture faisaient monter et descendre le fil (vidéo du 17/11).
/// En lisant plus haut, rien n'est ancré : ce qui arrive en bas ne déplace pas la lecture.
private struct BottomAnchoredScroll: ViewModifier {
    let pinsToBottom: Bool

    static var keepsBottomOnResize: Bool {
        if #available(iOS 18.0, *) { return true }
        return false
    }

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(pinsToBottom ? .bottom : nil, for: .sizeChanges)
        } else if #available(iOS 17.0, *) {
            content.defaultScrollAnchor(.bottom)
        } else {
            content
        }
    }
}

/// Avis du fil chiffré placés : un changement d'appareils daté va devant le premier message
/// plus récent, ou après le dernier ; les messages perdus ont leur bandeau sous l'en-tête ; les autres
/// avis restent en tête de la conversation.
struct DatedNoticePlacement {
    var leading: [E2EEV2ThreadPresentation.Notice] = []
    var before: [String: [E2EEV2ThreadPresentation.Notice]] = [:]
    var trailing: [E2EEV2ThreadPresentation.Notice] = []

    static func make(
        messages: [MessageItem], notices: [E2EEV2ThreadPresentation.Notice], deviceChangeTimesMs: [String: Int64]
    ) -> DatedNoticePlacement {
        var placement = DatedNoticePlacement()
        for notice in notices where !notice.isMissingMessages {
            guard case .devicesChanged(let userId, _) = notice, let atMs = deviceChangeTimesMs[userId] else {
                placement.leading.append(notice)
                continue
            }
            let date = Date(timeIntervalSince1970: TimeInterval(atMs) / 1_000)
            if let next = messages.first(where: { ($0.createdAt ?? .distantPast) > date }) {
                placement.before[next.id, default: []].append(notice)
            } else {
                placement.trailing.append(notice)
            }
        }
        return placement
    }

    /// Le texte du bandeau. Plusieurs membres concernés : une seule phrase, sans les citer un à un.
    static func missingText(_ notices: [E2EEV2ThreadPresentation.Notice]) -> String? {
        let missing = notices.filter(\.isMissingMessages)
        guard let first = missing.first else { return nil }
        return missing.count == 1 ? first.text : E2EEV2ThreadPresentation.Notice.missing(senderName: nil, count: 0).text
    }
}

/// Citation en tête de bulle : une barre, l'auteur et le début du message cité.
struct BubbleQuote<Content: View>: View {
    let mine: Bool
    var minHeight: CGFloat?
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: SQSpace.xs2) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                // 0,6 donnait 2,82:1 : sous le seuil de 3:1 que
                // WCAG 1.4.11 impose aux objets graphiques.
                .fill(mine ? SQColor.onInk.opacity(0.7) : SQColor.brandRed)
                .frame(width: 3)
            content
        }
        // Encre dite ici : un bouton ne reprend pas celle de la bulle, et la citation
        // s'écrivait sombre sur la bulle sombre (vu à l'essai croisé du 26/12).
        .foregroundStyle(mine ? SQColor.onInk : SQColor.label)
        .opacity(0.75)
        // La barre prend toute la hauteur offerte : laissée libre, la citation la partageait avec le
        // message, qui finissait par « … » dès trois lignes (26/12).
        .fixedSize(horizontal: false, vertical: true)
        .padding(SQSpace.xs2)
        .frame(minHeight: minHeight)
        .background((mine ? SQColor.onInk.opacity(0.14) : SQColor.surfaceMuted.opacity(0.6)), in: RoundedRectangle(cornerRadius: SQRadius.sm, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// Où en est le défilement du fil, et ce qui vient de le faire bouger.
struct ThreadPlace: Equatable {
    var top: CGFloat
    var visibleHeight: CGFloat
    var height: CGFloat

    var isNearBottom: Bool { top + visibleHeight >= height - 120 }
    /// Au repos, il reste sous la dernière ligne la marge du fil (16 points).
    var isAtBottom: Bool { top + visibleHeight >= height - 20 }
    var fits: Bool { height <= visibleHeight }

    enum Change { case reached, left, overflowed, grew }

    /// Seul un défilement fait quitter le bas : le doigt, ou un saut vers un autre message. Un fil qui
    /// s'allonge sous le lecteur, non : pris pour tel, le message arrivé restait sous l'écran (25/12).
    /// `isAnchored` : le lecteur a laissé le fil tout en bas. Le champ grandit par étapes : comparer à la
    /// mesure d'avant ne suivait que la première.
    /// `justResized` : la hauteur vient de changer. iOS replace alors la liste lui-même, parfois plus haut
    /// que le bas (« écrit… » qui apparaît) : ce n'est pas le lecteur non plus.
    static func change(
        from old: ThreadPlace, to new: ThreadPlace, wasNear: Bool, isAnchored: Bool, isScrolling: Bool, justResized: Bool
    ) -> Change? {
        if new.isNearBottom {
            guard wasNear else { return .reached }
            // Une bulle modifiée qui prend une ligne, un bandeau ou un champ qui grandit laissent « près du
            // bas » : sans suivre, « Lu » passait à moitié sous le champ (26/12).
            let slipped = !new.isAtBottom && (new.height > old.height || new.visibleHeight < old.visibleHeight)
            return slipped && isAnchored && !isScrolling ? .grew : nil
        }
        // Le fil tenait dans l'écran et vient de le dépasser : complété par ses anciens messages, il
        // restait tout en haut (24/12).
        if old.fits { return .overflowed }
        guard wasNear else { return nil }
        if isScrolling { return .left }
        if new.top < old.top - 1 { return justResized ? .grew : .left }
        return new.height > old.height || new.visibleHeight < old.visibleHeight ? .grew : nil
    }
}

/// Ce qui fait défiler le fil en ce moment. Lu et écrit sans redessiner la conversation.
@MainActor
final class ThreadMotion {
    /// Le doigt, ou l'élan qu'il a donné. Les défilements animés par l'app ne comptent pas : iOS n'annonce
    /// pas la fin de celui qui n'avait rien à parcourir (clavier ouvert alors qu'on est déjà en bas).
    var isTouched = false
    /// Saut demandé vers un message, le temps de son animation.
    var jumpsUntil = Date.distantPast
    /// Le lecteur a laissé le fil tout en bas ; seul un défilement l'en détache.
    var isAnchored = true
    private var resizedAt = Date.distantPast

    var isScrolling: Bool { isTouched || Date() < jumpsUntil }

    var justResized: Bool { Date().timeIntervalSince(resizedAt) < 0.3 }

    func jumps() { jumpsUntil = Date().addingTimeInterval(1) }
    func resized() { resizedAt = Date() }
}

/// En bas de la conversation ou non, lu dans la géométrie du défilement (iOS 18+). Le repère
/// de fin d'une liste paresseuse ne disait pas toujours qu'il avait quitté l'écran : la
/// conversation se croyait en bas et y revenait seule, par exemple en fermant une photo
/// (vidéo du 17/11).
private struct NearBottomWatcher: ViewModifier {
    let motion: ThreadMotion
    let isNear: Bool
    let onChange: (Bool) -> Void
    let onOverflow: () -> Void
    let onGrowth: () -> Void

    static var isAvailable: Bool {
        if #available(iOS 18.0, *) { return true }
        return false
    }

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: ThreadPlace.self) { geometry in
                ThreadPlace(
                    top: geometry.visibleRect.minY, visibleHeight: geometry.visibleRect.height, height: geometry.contentSize.height
                )
            } action: { old, new in
                if old.height != new.height || old.visibleHeight != new.visibleHeight { motion.resized() }
                if new.isAtBottom { motion.isAnchored = true } else if motion.isScrolling { motion.isAnchored = false }
                let change = ThreadPlace.change(
                    from: old, to: new, wasNear: isNear, isAnchored: motion.isAnchored, isScrolling: motion.isScrolling,
                    justResized: motion.justResized
                )
                switch change {
                case .reached?: onChange(true)
                case .left?:
                    motion.isAnchored = false
                    onChange(false)
                case .overflowed?: onOverflow()
                case .grew?: onGrowth()
                case nil: break
                }
            }
        } else {
            content
        }
    }
}

/// Le doigt prend la liste (iOS 18+, seule version qui dit la phase du défilement) : les
/// recalages de l'ouverture s'arrêtent au lieu de ramener en bas un défilement commencé.
private struct ScrollInteractionWatcher: ViewModifier {
    let motion: ThreadMotion
    let onInteraction: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, phase in
                motion.isTouched = phase != .idle && phase != .animating
                if phase == .interacting { onInteraction() }
            }
        } else {
            content
        }
    }
}

/// Pourquoi ce compte ne peut plus ouvrir une conversation (CONV-MEMBERSHIP r1) : la cause
/// d'un 403 « plus membre », ou le 404 d'une conversation qui n'existe plus. Textes d'Android,
/// choisis par Alexandre le 12/11. Les autres 403 (blocage, demande en attente) n'en sont pas.
enum ConversationMembershipLoss: Equatable {
    case left
    case removed
    case deletedForSelf(returnsOnNewMessage: Bool)
    case requestDeclined
    /// Cause absente de la liste, ou inconnue de cette version : texte générique.
    case notMember
    case gone

    init?(error: Error) {
        guard let api = error as? APIError, case .http(let status, let code, _, _, _) = api else { return nil }
        if status == 404, code == "NOT_FOUND" { self = .gone; return }
        let prefix = BackendErrorResponse.membershipPrefix
        guard status == 403, let code, code.hasPrefix(prefix) else { return nil }
        switch String(code.dropFirst(prefix.count)) {
        case "left": self = .left
        case "removed": self = .removed
        case "deleted_for_self" + BackendErrorResponse.membershipReturnsSuffix: self = .deletedForSelf(returnsOnNewMessage: true)
        case "deleted_for_self": self = .deletedForSelf(returnsOnNewMessage: false)
        case "request_declined": self = .requestDeclined
        default: self = .notMember
        }
    }

    var title: String {
        switch self {
        case .left: return String(localized: "Tu as quitté cette conversation")
        case .removed: return String(localized: "Tu ne fais plus partie de ce groupe")
        case .deletedForSelf: return String(localized: "Tu as supprimé cette conversation")
        case .requestDeclined: return String(localized: "Tu as refusé cette demande")
        case .notMember: return String(localized: "Tu ne fais plus partie de cette conversation")
        case .gone: return String(localized: "Cette conversation n’existe plus")
        }
    }

    /// nil : le titre suffit (conversation de groupe supprimée pour soi, qui ne revient pas).
    var message: String? {
        switch self {
        case .left, .requestDeclined, .notMember:
            return String(localized: "Tu ne peux plus lire ni envoyer de messages ici.")
        case .removed:
            return String(localized: "Ton accès a été retiré : tu ne peux plus lire ni envoyer de messages ici.")
        case .deletedForSelf(let returns):
            return returns ? String(localized: "Elle reviendra dans ta liste au prochain message.") : nil
        case .gone:
            return String(localized: "Elle a été supprimée et ne peut plus s’ouvrir.")
        }
    }
}

extension MessageItem {
    /// Le serveur peut conserver editedAt après une suppression. En cas
    /// d’égalité de précision, la suppression l’emporte sur l’édition.
    func isNewerDelta(than known: MessageItem?) -> Bool {
        guard let known else { return true }
        if (deletedAt != nil) != (known.deletedAt != nil) { return deletedAt != nil }
        return max(editedAt ?? .distantPast, deletedAt ?? .distantPast)
            > max(known.editedAt ?? .distantPast, known.deletedAt ?? .distantPast)
    }
}
