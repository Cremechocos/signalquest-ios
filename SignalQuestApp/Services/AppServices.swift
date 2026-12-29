import SwiftUI
import Combine
import CoreLocation
// `UIApplication.connectedScenes` : depuis que le manifeste autorise plusieurs
// scènes (CarPlay, fenêtres iPad), le cycle de vie ne peut plus se déduire du
// seul `scenePhase` d'une vue. Voir « Cycle de vie de la scène » plus bas.
import UIKit
import UserNotifications

/// État de présentation du badge Messages, borné à la session authentifiée qui
/// a lancé son rafraîchissement. Une réponse de A ne peut ainsi jamais publier
/// son compteur après un logout/login vers B, y compris pour le même compte
/// reconnecté avec un nouvel identifiant de session.
@MainActor
final class InboxBadgePresentationState {
    struct RefreshTicket: Equatable {
        let session: LocalAccountSession
        let generation: UInt
        /// Rang de la lecture : une réponse plus ancienne que la dernière publiée ne la remplace pas.
        let order: UInt
    }

    private let sessionSnapshot: () -> LocalAccountSession?
    private(set) var unreadCount = 0
    private var lastRefresh: Date = .distantPast
    private var generation: UInt = 0
    private var issued: UInt = 0
    private var published: UInt = 0

    init(sessionSnapshot: @escaping () -> LocalAccountSession? = LocalAccountScope.sessionSnapshot) {
        self.sessionSnapshot = sessionSnapshot
    }

    func beginRefresh(force: Bool, now: Date = Date()) -> RefreshTicket? {
        guard let session = sessionSnapshot() else { return nil }
        if !force, now.timeIntervalSince(lastRefresh) < 20 { return nil }
        issued &+= 1
        return RefreshTicket(session: session, generation: generation, order: issued)
    }

    @discardableResult
    func publish(unreadCount: Int, for ticket: RefreshTicket, now: Date = Date()) -> Bool {
        guard ticket.generation == generation, ticket.order >= published,
              sessionSnapshot() == ticket.session else { return false }
        published = ticket.order
        self.unreadCount = max(0, unreadCount)
        lastRefresh = now
        return true
    }

    /// Une mutation confirmée prime sur tout GET lancé avant elle.
    @discardableResult
    func replaceAfterMutation(unreadCount: Int, for session: LocalAccountSession, now: Date = Date()) -> Bool {
        guard sessionSnapshot() == session else { return false }
        generation &+= 1
        self.unreadCount = max(0, unreadCount)
        lastRefresh = now
        return true
    }

    func reset() {
        generation &+= 1
        unreadCount = 0
        lastRefresh = .distantPast
    }
}

/// Une lecture de badge lancée il y a moins de `window` et pas encore revenue : une demande
/// identique s'y joint au lieu de refaire le même GET. Au lancement, `.task` et le passage de
/// la scène à « active » demandaient chacun conversations et notifications à la même
/// milliseconde (IOS-058, iPhone du 24/11). Au-delà de la fenêtre, une demande repart.
@MainActor
final class RecentRefreshJoiner {
    private var running: (task: Task<Void, Never>, startedAt: Date)?
    private let window: TimeInterval

    init(window: TimeInterval = 1) {
        self.window = window
    }

    func recent(now: Date = Date()) -> Task<Void, Never>? {
        guard let running, now.timeIntervalSince(running.startedAt) < window else { return nil }
        return running.task
    }

    func start(now: Date = Date(), _ work: @escaping @MainActor () async -> Void) async {
        let task = Task { @MainActor in await work() }
        running = (task, now)
        await task.value
        if running?.task == task { running = nil }
    }
}

@MainActor
final class AppServices: ObservableObject {
    let api: APIClient
    let auth: AuthServicing
    let feed: SocialFeedServicing
    let feedSignals: FeedSignalsCollector
    let comments: CommentsServicing
    let siteComments: SiteCommentsServicing
    /// Salons publics (ROOM-1).
    let rooms: RoomsServicing
    let stories: StoriesServicing
    let reports: ReportsServicing
    let privacy: PrivacyServicing
    /// Audience par défaut des posts (PRIVACY-DPV v1), lue par le fil, le composer et les réglages.
    let defaultPostVisibility: DefaultPostVisibilityStore
    let map: MapSnapshotServicing
    let markets: MarketRegistryServicing
    let antennas: AntennasServicing
    /// Relief et bâti le long d'une ligne de visée — alimente le profil
    /// d'altitude de la fiche antenne.
    let terrain: TerrainServicing
    /// Signalements d'antenne (émission, suivi, discussion avec la modération).
    let antennaReports: AntennaReportsServicing
    /// Bugs et idées (`/api/bugs`), suivis aussi sur le web et Android.
    let bugReports: BugReportsServicing
    /// Espace Admin : tous les signalements, réservé aux administrateurs.
    let adminBugs: AdminBugsServicing
    /// Décisions de modération du compte et leurs recours (MOD-1, DSA art. 17 et 20).
    let moderationDecisions: ModerationDecisionsServicing
    /// Signalement communautaire de pannes — cf. `CommunityOutageService`.
    let communityOutages: CommunityOutageServicing
    /// Antennes suivies. Observable et UNIQUE : le contrat serveur remplace la liste entière,
    /// donc deux copies et la dernière à écrire effacerait les ajouts de l'autre.
    let favoriteAntennas: FavoriteAntennasService
    /// Création de sites pointés à la main (dont ceux déduits de cellules observées).
    let customSites: CustomSitesServicing
    let experienceTests: ExperienceTestsService
    let anfr: ANFRServicing
    let speedtest: SpeedtestService
    /// Même contrôle de session et de visibilité que pour l’ouverture du test.
    /// En économie de données ou hors connexion, garder le résumé déjà servi.
    private(set) lazy var feedSpeedTraces = FeedSpeedTraceReader { [speedtest, networkPath] id in
        if AppEnvironment.usesDemoData {
            #if DEBUG && targetEnvironment(simulator)
            return FeedHaloFixtures.measurementTrace(for: id)
            #else
            return nil
            #endif
        }
        guard networkPath.isOnline, !networkPath.status.isConstrained,
              LocalAccountScope.sessionSnapshot() != nil else { return nil }
        let detail = try await speedtest.details(id: id)
        return detail.id == id ? detail.measurementTrace : nil
    }
    /// Catalogue des POPs iPerf3 servi par l'API : permet de corriger un POP mort
    /// côté serveur sans release. Rafraîchi à l'ouverture de l'écran Speedtest.
    let iperfCatalog: IPerfCatalogService
    let networkOperator: NetworkOperatorServicing
    /// Verdict de qualité réseau communautaire (opérateur SIM) — pastille d'accueil.
    let nearbyQuality: NearbyNetworkQualityServicing
    let photos: PhotoServicing
    let messages: MessagesServicing
    /// Accusés « distribué » déjà envoyés, pour ne jamais renvoyer le même message.
    let deliveryAcks = DeliveryAcknowledger()
    /// Sessions de partage GPS/radio initiées depuis les conversations. Unique
    /// au niveau application pour que l'envoi continue quand on quitte l'écran
    /// de discussion, tout en restant strictement limité au premier plan.
    let liveShare: ConversationLiveShareCoordinator
    let leaderboards: LeaderboardServicing
    let sessions: SessionsServicing
    /// Récaps des trajets Drive Test vers « Mes trajets » (MES-14).
    let driveTripSummaries: DriveTripSummaryService
    let validations: ValidationsServicing
    let identify: IdentifyServicing
    /// Journal radio SYNCHRONISÉ du compte (capté sur Android, relu ici en
    /// lecture seule) — alimente la page « Logs antennes ».
    let radioLogs: RadioLogsServicing
    let e2ee: E2EEServicing
    let epochRotations: E2EEV2EpochRotationRuntime
    /// Messagerie v2 de la session (plan 3, IOS-A3), fermée par les verrous.
    let e2eeV2Messaging: E2EEV2MessagingRuntime
    let friends: FriendsServicing
    let gamification: GamificationServicing
    let gamificationV2: GamificationV2Servicing
    /// Bilan mensuel Premium (contrat Abonnements v1.20 §3).
    let monthlyRecap: MonthlyRecapServicing
    let notifications: NotificationsServicing
    let calls: CallsServicing
    let users: UserServicing
    let sentinelle: SentinelleServicing
    let entitlements: EntitlementsStore
    let push: PushNotificationService
    /// Explication des notifications au bon moment (TRX-01).
    let notificationPriming: NotificationPrimingCoordinator
    /// Routeurs des fenêtres (TRX-08).
    let routing: WindowRouting
    /// Routeur de la fenêtre au premier plan : cible des routes venues de
    /// l'extérieur (notification, Siri, Plans). Une vue lit plutôt celui de SA
    /// fenêtre, dans l'environnement.
    var router: AppRouter { routing.active }
    let callManager: CallManager
    let sse: SSEClient
    let location: LocationService
    let networkPath = NetworkPathMonitor()
    /// Émetteur de la position/présence live pour la carte des amis.
    let livePresence: LivePresenceService
    /// Kill-switch de version : permet de forcer une mise à jour sans revue
    /// App Store, et conditionne tout durcissement de contrat côté backend.
    let versionPolicy: VersionPolicyService

    /// Session du Drive Test, détenue ici et non par l'écran (MES-02). Détenue
    /// par la vue, une boucle de mesure survivait à la déconnexion ou à une mise
    /// à jour forcée, sans plus rien pour l'arrêter : GPS, tests, Live Activity
    /// et écran allumé continuaient.
    // La session CarPlay peut survivre au changement de compte ou à un arrêt imposé.
    // Émettre après le remplacement permet de se réabonner au bon moteur, quel que
    // soit l'ordre des notifications de session et de la mise à jour de la vue.
    let driveTestReplaced = PassthroughSubject<Void, Never>()
    lazy var driveTest = DriveTestViewModel(services: self) {
        didSet { driveTestReplaced.send() }
    }
    /// Session des tests d'expérience, détenue ici comme le Drive Test : un test lancé
    /// survit au changement d'onglet, l'arrière-plan et le changement de compte l'arrêtent.
    private(set) var experienceSessionIfCreated: ExperienceTestsModel?
    var experienceSession: ExperienceTestsModel {
        if let experienceSessionIfCreated { return experienceSessionIfCreated }
        let session = ExperienceTestsModel(environment: .live(services: self))
        session.bind(to: networkPath)
        experienceSessionIfCreated = session
        return session
    }
    /// Historique des tests d'expérience (téléphone + serveur) de la liste commune du Speedtest :
    /// gardé ici pour ne pas retirer la première page à chaque changement de mode.
    lazy var experienceHistory = ExperienceHistoryModel(environment: .live(experienceTests))
    /// Renvoi groupé des envois en attente, au retour du réseau et au premier plan.
    lazy var pendingQueues: PendingQueueFlusher = makePendingQueues()
    /// Reprise automatique des textes chiffrés v2 en panne passagère (QA-066).
    lazy var v2SendRetry: E2EEV2PendingSendScheduler = makeV2SendRetry()

    private func makeV2SendRetry() -> E2EEV2PendingSendScheduler {
        E2EEV2PendingSendScheduler { [weak self] scheduler in
            await self?.retryPendingV2Sends(reservingWith: scheduler) ?? false
        }
    }

    /// Construit dans une méthode : Swift 6 refuse des fermetures `@MainActor`
    /// asynchrones écrites directement dans l'initialiseur d'une `lazy var`.
    private func makePendingQueues() -> PendingQueueFlusher {
        PendingQueueFlusher(steps: pendingQueueSteps().map(\.run))
    }

    /// Nom de chaque file rejouée, dans l'ordre d'un passage : un test le compare aux files existantes.
    func pendingQueueNames() -> [String] { pendingQueueSteps().map(\.name) }

    private func pendingQueueSteps() -> [(name: String, run: PendingQueueFlusher.Step)] {
        [
            ("speedtests", { [weak self] in await self?.speedtest.retryPendingSaves() }),
            // Après les speedtests : le récap traduit leurs ids locaux en ids serveur.
            ("tripSummaries", { [weak self] in await self?.driveTripSummaries.flush() }),
            ("posts", { [weak self] in await self?.feed.retryPendingPosts() }),
            // Suppressions annoncées dont le délai « Annuler » a passé sans envoi (app tuée, COM-01).
            ("postDeletions", { [weak self] in
                guard let self else { return }
                await PendingPostDeletions.shared.flush(using: self.feed)
            }),
            ("texts", { [weak self] in await self?.retryPendingTextMessages() }),
            ("attachments", { [weak self] in await self?.messages.retryPendingAttachments() }),
            ("v2Texts", { [weak self] in await self?.v2SendRetry.runNow() }),
            ("media", { [weak self] in await self?.retryPendingMediaSends() }),
            ("sites", { [weak self] in await self?.customSites.retryPending() }),
            ("experiences", { [weak self] in await self?.experienceTests.retryPending() }),
            ("bugReports", { [weak self] in await self?.bugReports.retryPending() }),
        ]
    }

    /// Nombre de conversations non lues — alimente le badge de l'onglet Messages.
    @Published var unreadConversations = 0
    /// Les quatre conversations les plus récentes, pour l'appui long sur Messages dans la barre
    /// (lot 2 de la refonte). En mémoire seulement, jamais publiées : la barre les lit à l'appui,
    /// et chaque relecture du badge ne recalcule rien.
    private(set) var recentConversations: [RecentConversation] = []

    struct RecentConversation: Equatable, Sendable {
        let id: String
        let title: String
        let isGroup: Bool
    }

    /// Les plus récentes d'abord, par dernier message puis par mise à jour ; sans titre, écartées.
    nonisolated static func recentConversations(from conversations: [MessageConversation], currentUserId: String?,
                                                limit: Int = 4) -> [RecentConversation] {
        conversations
            .sorted { ($0.lastMessageAt ?? $0.updatedAt ?? .distantPast) > ($1.lastMessageAt ?? $1.updatedAt ?? .distantPast) }
            .compactMap { conversation -> RecentConversation? in
                let title = conversation.displayTitle(excluding: currentUserId)
                guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return RecentConversation(id: conversation.id, title: title, isGroup: conversation.isGroup)
            }
            .prefix(limit)
            .map { $0 }
    }
    private let inboxBadgeState = InboxBadgePresentationState()
    private let inboxBadgeJoiner = RecentRefreshJoiner()
    private var inboxReadIsComplete = true
    @Published private(set) var unreadNotifications = 0
    private let notificationBadgeState = InboxBadgePresentationState()
    private let notificationBadgeJoiner = RecentRefreshJoiner()

    init(config: AppConfig = .current, location: LocationService = LocationService()) {
        self.location = location
        let credentials = CredentialStore()
        let api = APIClient(config: config, credentials: credentials)
        self.api = api
        let windowRouting = WindowRouting(initial: AppRouter())
        routing = windowRouting
        let e2eeService = E2EEService(api: api)
        e2ee = e2eeService
        e2eeV2Messaging = E2EEV2MessagingRuntime(api: api, ignoresGates: E2EEV2MessagingQAGate.allows(config: config))
        epochRotations = E2EEV2EpochRotationRuntime(api: api, messaging: e2eeV2Messaging)
        let sseClient = SSEClient(api: api)
        sse = sseClient
        let accountDataEraser = AccountDataEraser()
        let authService = AuthService(api: api, e2ee: e2eeService, accountDataEraser: accountDataEraser)
        auth = authService
        feed = SocialFeedService(api: api)
        // Nourrit le classement « Pour toi ». Livrer l'onglet sans émettre ces
        // signaux donnerait un classement aveugle : les deux vont ensemble.
        feedSignals = FeedSignalsCollector(api: api)
        comments = CommentsService(api: api)
        siteComments = SiteCommentsService(api: api)
        rooms = RoomsService(api: api)
        stories = StoriesService(api: api)
        reports = ReportsService(api: api)
        let mapService = MapSnapshotService(api: api)
        map = mapService
        let defaultPostVisibilityStore = DefaultPostVisibilityStore()
        defaultPostVisibility = defaultPostVisibilityStore
        let privacyService = PrivacyService(api: api, invalidatePublicMap: { await mapService.invalidateTiles() },
            recordSettings: { settings, owner in await defaultPostVisibilityStore.record(settings, owner: owner) })
        privacy = privacyService
        livePresence = LivePresenceService(api: api, location: location, networkPath: networkPath, privacy: privacyService)
        versionPolicy = VersionPolicyService(api: api)
        let marketsService = MarketRegistryService(api: api)
        markets = marketsService
        antennas = AntennasService(api: api)
        terrain = TerrainService(api: api)
        antennaReports = AntennaReportsService(api: api)
        bugReports = BugReportsService(api: api)
        adminBugs = AdminBugsService(api: api)
        moderationDecisions = ModerationDecisionsService(api: api)
        communityOutages = CommunityOutageService(api: api)
        favoriteAntennas = FavoriteAntennasService(api: api)
        customSites = CustomSitesService(
            api: api,
            currentUserId: { authService.cachedUser()?.id }
        )
        experienceTests = ExperienceTestsService(api: api)
        anfr = ANFRService(api: api)
        let networkOperatorService = NetworkOperatorService(api: api)
        networkOperator = networkOperatorService
        nearbyQuality = NearbyNetworkQualityService(map: mapService, markets: marketsService, networkOperator: networkOperatorService)
        let speedtestService = SpeedtestService(
            api: api, markets: marketsService, networkOperator: networkOperatorService,
            invalidatePublicMap: { await mapService.invalidateTiles() }
        )
        speedtest = speedtestService
        let tripSummaries = DriveTripSummaryService(
            api: api, serverId: { await speedtestService.serverId(forClientId: $0) }
        )
        driveTripSummaries = tripSummaries
        let monthlyRecapService = MonthlyRecapService(api: api)
        monthlyRecap = monthlyRecapService
        accountDataEraser.install {
            await speedtestService.eraseLocalData(ownerScopeId: $0)
            await monthlyRecapService.eraseLocalData(ownerScopeId: $0)
        }
        photos = PhotoService(api: api)
        let messagesService = MessagesService(api: api, sse: sseClient)
        messages = messagesService
        let liveShareMessaging = e2eeV2Messaging
        liveShare = ConversationLiveShareCoordinator(
            service: messagesService,
            location: location,
            networkPath: networkPath,
            refreshE2eeEpoch: { await liveShareMessaging.refreshLiveShareEpoch(conversationId: $0, after: $1) },
            isEncrypted: { conversationId in
                // Dans le doute, chiffrée : aucune position n'y part en clair.
                (try? E2EEV2ConversationStateStore().isV2(
                    conversationId: conversationId, ownerNamespace: LocalAccountScope.storageNamespace
                )) ?? true
            }
        )
        leaderboards = LeaderboardService(api: api)
        let sessionsService = SessionsService(
            api: api, discardPendingTrip: { await tripSummaries.discardTrip(clientTripId: $0) }
        )
        sessions = sessionsService
        // Catalogue iPerf3 : on remonte d'abord le dernier connu DU DISQUE, sans
        // réseau — l'app dispose ainsi du bon catalogue dès le premier test, même
        // hors ligne. Le rafraîchissement réseau, lui, attend l'ouverture de l'écran
        // Speedtest : inutile de solliciter l'API au lancement pour un écran que
        // l'utilisateur n'ouvrira peut-être pas.
        let catalogService = IPerfCatalogService(api: api)
        iperfCatalog = catalogService
        Task { await catalogService.primeFromDisk() }
        validations = ValidationsService(api: api)
        let identifyService = IdentifyService(api: api)
        identify = identifyService
        radioLogs = RadioLogsService(api: api)
        friends = FriendsService(api: api)
        gamification = GamificationService(api: api)
        gamificationV2 = GamificationV2Service(api: api)
        notifications = NotificationsService(api: api)
        let callsService = CallsService(api: api)
        calls = callsService
        users = UserService(api: api)
        sentinelle = SentinelleService(api: api)
        // Synchroniseur Apple branché : livre les transactions StoreKit vérifiées
        // au backend et lit l'entitlement canonique. L'achat dépend en plus de
        // `SQFeatures.storeKitPurchasesEnabled` et
        // `storeKitServerVerificationEnabled`, ouverts sur toutes les
        // configurations : sa seule présence n'autorise aucun débit.
        entitlements = EntitlementsStore(
            api: api,
            synchronizer: AppStoreTransactionSynchronizer(api: api)
        )
        let pushService = PushNotificationService(api: api, routing: windowRouting)
        push = pushService
        notificationPriming = NotificationPrimingCoordinator(presentSheet: { reason in
            TopSheetPresenter.present { dismiss in
                NotificationPrimingSheet(
                    reason: reason,
                    onAllow: {
                        dismiss()
                        Task { await pushService.requestAuthorizationAndRegister() }
                    },
                    onSkip: dismiss
                )
            }
        })
        callManager = CallManager(callsService: callsService, api: api, callRuntime: E2EEV2CallRuntime(messaging: e2eeV2Messaging))
        callManager.networkSources = (networkPath, networkOperatorService)
        // Réveil en arrière-plan seulement si un envoi attend. Un trajet encore ouvert compte :
        // coupé en route, il part au réveil suivant.
        PendingQueueBackgroundTasks.pendingWorkProbe = { [weak self] in
            guard let self else { return true }
            guard LocalAccountScope.sessionSnapshot() != nil else {
                // Session pas encore rétablie (réveil, trousseau verrouillé) : dans le doute, le réveil reste.
                if self.api.credentials.accessToken() != nil || self.api.credentials.isUnreadable { return true }
                // Visiteur sans compte : ses speedtests attendent aussi.
                return await !self.speedtest.pendingClientIds().isEmpty
            }
            let items = await self.unsentItems()
            if items.canSendFirst || items.trips > 0 { return true }
            if await self.experienceTests.hasPending() { return true }
            return PendingPostDeletions.shared.hasEntries(ownerScopeId: LocalAccountScope.currentOwnerScopeId)
        }
    }

    /// Recalcule le nombre de conversations non lues (dernier message postérieur à
    /// la dernière lecture). Approximation côté client, sans appel dédié.
    /// `force` (retour foreground) contourne le throttle de 20 s.
    /// `joiningRecent` : seulement pour les relectures de routine (lancement, retour au premier
    /// plan, changement d'onglet). Après un geste (lu, quitté) ou un push, l'état du serveur vient
    /// de changer : une lecture partie juste avant ne le refléterait pas.
    func refreshInboxBadge(force: Bool = false, joiningRecent: Bool = false) async {
        // Une lecture courte ne remplace pas la lecture complète que demande la routine.
        if joiningRecent, inboxReadIsComplete, let recent = inboxBadgeJoiner.recent() { return await recent.value }
        guard let ticket = inboxBadgeState.beginRefresh(force: force) else { return }
        inboxReadIsComplete = joiningRecent
        await inboxBadgeJoiner.start { [weak self] in
            guard let self else { return }
            // Après un message lu ou reçu, une courte page suffit : le serveur y joint le nombre de
            // non lues de toute la liste. Les relectures de routine lisent tout, pour accuser
            // « Distribué » ce qui est arrivé pendant l'absence.
            if !joiningRecent {
                guard let page = try? await self.messages.conversationPage(cursor: nil, take: Self.badgePageSize) else { return }
                if !page.hasMore || page.unreadCount != nil {
                    return self.applyInbox(page.conversations, ticket: ticket, serverUnread: page.hasMore ? page.unreadCount : nil)
                }
            }
            guard let conversations = try? await self.messages.conversations() else { return }
            self.applyInbox(conversations, ticket: ticket)
        }
    }

    /// Les conversations les plus récentes, là où arrivent les messages à accuser.
    private static let badgePageSize = 30

    /// La liste des conversations vient de lire le serveur : le badge s'en déduit sans
    /// refaire le même appel (P02). Une liste incomplète (pages restantes) prend le nombre
    /// du serveur, lu avec elle ; sans lui, elle retombe sur une lecture.
    /// `ticket` : pris avant la lecture de la liste, pour qu'un geste fait entre-temps prime sur elle.
    func applyLoadedInbox(_ conversations: [MessageConversation], isComplete: Bool, serverUnread: Int?,
                          ticket: InboxBadgePresentationState.RefreshTicket?) async {
        guard isComplete || serverUnread != nil else { return await refreshInboxBadge(force: true) }
        guard let ticket else { return }
        applyInbox(conversations, ticket: ticket, serverUnread: isComplete ? nil : serverUnread)
    }

    /// À prendre avant de lire la liste, pour `applyLoadedInbox`.
    func inboxRefreshTicket() -> InboxBadgePresentationState.RefreshTicket? { inboxBadgeState.beginRefresh(force: true) }

    /// `serverUnread` : nombre du serveur quand `conversations` n'est pas toute la liste.
    private func applyInbox(_ conversations: [MessageConversation], ticket: InboxBadgePresentationState.RefreshTicket,
                            serverUnread: Int? = nil) {
        // Même règle que la liste : son propre dernier message ne compte pas.
        let userId = LocalAccountScope.currentUserId
        // Une demande reçue en attente ne compte pas au badge et n'est jamais accusée « Distribuée »
        // (DM-REQ-1) : l'expéditeur ne doit rien apprendre avant l'acceptation.
        let conversations = conversations.filter { $0.request?.isIncomingPending != true }
        let unread = serverUnread ?? conversations.filter { $0.isUnread(currentUserId: userId) }.count
        // Messages reçus : l'expéditeur les voit « Distribués » sans attendre l'ouverture de la conversation.
        Task { await deliveryAcks.acknowledgeLatest(of: conversations, currentUserId: userId, using: messages) }
        guard inboxBadgeState.publish(unreadCount: unread, for: ticket) else { return }
        // Après la garde du ticket : la réponse tardive d'un ancien compte ne s'y glisse pas.
        recentConversations = Self.recentConversations(from: conversations, currentUserId: userId)
        // Un @Published prévient ses observateurs même à valeur égale : chaque relecture
        // invalidait toutes les vues qui observent AppServices (audit perf, D2).
        if unreadConversations != inboxBadgeState.unreadCount { unreadConversations = inboxBadgeState.unreadCount }
        syncIconBadge()
    }

    /// Messages que le compte connecté n'a pas encore envoyés pour de bon : files
    /// texte et pièces jointes, textes chiffrés v2. Ils partent avec la session
    /// à la déconnexion, d'où l'avertissement qui précède.
    func unsentMessageCount() async -> Int {
        guard let session = LocalAccountScope.sessionSnapshot(), session.isCurrent else { return 0 }
        let v2 = await MessageDraftStore.shared.pendingV2Sends(ownerScopeId: session.ownerScopeId).count
        return await messages.pendingOutgoingCount() + v2
    }

    /// Tout ce que le compte connecté n'a pas encore envoyé et que la déconnexion
    /// supprimerait de l'iPhone : messages, publications, mesures, sites ajoutés,
    /// signalements, trajets et pièces jointes chiffrées.
    func unsentItems() async -> UnsentItems {
        guard let session = LocalAccountScope.sessionSnapshot(), session.isCurrent else { return UnsentItems() }
        let userId = session.ownerScopeId.hasPrefix("user:") ? String(session.ownerScopeId.dropFirst("user:".count)) : nil
        var items = UnsentItems()
        items.messages = await unsentMessageCount()
        items.posts = (try? await SocialPostOutboxStore().pending(session: session))?.count ?? 0
        items.speedtests = await speedtest.pendingClientIds().count
        if let userId {
            items.sites = (try? await CustomSiteOutboxStore().pending(userId: userId))?.count ?? 0
        }
        // Refusés ou laissés « Non envoyé », trajet encore en cours : ils partiraient aussi, mais
        // « Envoyer d'abord » n'y peut rien.
        let refusedReports = await bugReports.returnedReports().count
        items.reports = await bugReports.pendingCount() + refusedReports
        let runningTrips = await driveTripSummaries.runningCount(ownerScopeId: session.ownerScopeId)
        items.trips = await driveTripSummaries.pendingCount(ownerScopeId: session.ownerScopeId) + runningTrips
        let heldMessages = await MessageDraftStore.shared.pendingV2Sends(ownerScopeId: session.ownerScopeId)
            .filter { $0.failureReason != nil }.count
        items.waitingForMember = refusedReports + runningTrips + heldMessages
        items.media = await E2EEAutoMediaOutbox.shared.records(ownerScopeId: session.ownerScopeId).count
        return items
    }

    /// « Envoyer d'abord » : vide les files comme au retour du réseau, puis compte ce qui reste.
    func sendUnsentItemsFirst() async -> UnsentItems {
        await pendingQueues.flush().value
        return await unsentItems()
    }

    /// Au-delà, l'enveloppe signée gardée par la messagerie v2 a expiré : le texte n'est plus rejoué.
    nonisolated static let pendingV2MaxAgeMs: Int64 = 7 * 24 * 3_600 * 1_000

    /// Rejoue les textes chiffrés v2 restés dans la file durable (B02), sous leur identifiant
    /// d'origine : l'enveloppe déjà signée repart telle quelle, jamais deux signatures pour un
    /// message. Rend vrai sur une panne passagère : la reprise réessaie plus tard (QA-066).
    @discardableResult
    func retryPendingV2Sends(
        reservingWith scheduler: E2EEV2PendingSendScheduler? = nil,
        store: MessageDraftStore = .shared, now: Date = Date()
    ) async -> Bool {
        guard let session = LocalAccountScope.sessionSnapshot(), session.isCurrent,
              e2eeV2Messaging.writesEnabled else { return false }
        let messaging = e2eeV2Messaging
        return await Self.replayPendingV2Sends(
            store: store, ownerScopeId: session.ownerScopeId, now: now,
            reservations: scheduler ?? v2SendRetry, isCurrent: { session.isCurrent },
            abandon: { messaging.abandon(clientRequestId: $0.clientRequestId, conversationId: $0.conversationId) },
            letsNextPass: { messaging.letsNextPass(clientRequestId: $0.clientRequestId, conversationId: $0.conversationId) }
        ) { pending in
            await messaging.send(
                .init(body: .text(pending.text), replyToRef: pending.replyToRef, mentions: [], ttlSeconds: pending.ttlSeconds),
                clientRequestId: pending.clientRequestId, conversationId: pending.conversationId,
                isGroup: pending.isGroup, participantIds: pending.participantIds, retained: true
            )
        }
    }

    /// Un passage sur la file (QA-066, règle d'Android), dans l'ordre d'écriture : un texte remis
    /// la quitte ; une panne passagère arrête le passage, les suivants attendent l'essai suivant ; une
    /// erreur du serveur (5xx) n'arrête que sa conversation, et plus elle non plus quand la file d'envoi
    /// laisse passer la suite (`letsNextPass`, E2EE-AUTO §7.9) ;
    /// un refus (limite de demandes comprise) n'arrête rien, le texte quitte la file et revient en
    /// tête du brouillon de sa conversation. Un texte réservé par un écran qui l'envoie est sauté.
    static func replayPendingV2Sends(
        store: MessageDraftStore, ownerScopeId: String, now: Date,
        reservations: E2EEV2PendingSendScheduler, isCurrent: () -> Bool,
        abandon: (MessageDraftStore.PendingV2Send) -> Void = { _ in },
        letsNextPass: (MessageDraftStore.PendingV2Send) -> Bool = { _ in false },
        send: (MessageDraftStore.PendingV2Send) async -> E2EEV2MessageSendResultV2
    ) async -> Bool {
        let nowMs = Int64(now.timeIntervalSince1970 * 1_000)
        let expiredReason = String(localized: "Ce message est resté plus de 7 jours sans partir. Son texte est dans le brouillon de la conversation : relis-le, puis renvoie-le.")
        var announcedExpiry = false
        var retryLater = false
        var held = Set<String>()
        for pending in await store.pendingV2Sends(ownerScopeId: ownerScopeId) {
            guard isCurrent() else { return false }
            if nowMs - pending.createdAtMs > Self.pendingV2MaxAgeMs {
                // L'enveloppe signée a expiré : le texte revient dans le brouillon de sa conversation,
                // écrit avant de quitter la file, et le membre en est prévenu une fois par passage.
                do {
                    try await store.prependToDraft(pending.text, conversationId: pending.conversationId, ownerScopeId: ownerScopeId)
                } catch { continue }
                await store.removeV2Send(clientRequestId: pending.clientRequestId, ownerScopeId: ownerScopeId)
                abandon(pending)
                if !announcedExpiry {
                    announcedExpiry = true
                    SQReturnedSubmission.announce(title: String(localized: "Message non envoyé"), body: expiredReason)
                }
                NotificationCenter.default.post(
                    name: E2EEV2PendingSendScheduler.didResolve,
                    object: E2EEV2PendingSendScheduler.Resolution(
                        clientRequestId: pending.clientRequestId, conversationId: pending.conversationId,
                        text: pending.text, outcome: .refused(reason: expiredReason)
                    )
                )
                continue
            }
            // Laissé « Non envoyé » (mise à jour attendue, renvoi refusé) : jamais rejoué seul.
            if pending.failureReason != nil || held.contains(pending.conversationId) { continue }
            guard reservations.reserve(pending.clientRequestId) else { continue }
            let result = await send(pending)
            reservations.release(pending.clientRequestId)
            let outcome: E2EEV2PendingSendScheduler.Resolution.Outcome
            switch E2EEV2PendingSendDisposition(result) {
            case .transient:
                guard case .failure(let failure) = result, (500...599).contains(failure.statusCode ?? 0) else { return true }
                retryLater = true
                if !letsNextPass(pending) { held.insert(pending.conversationId) }
                continue
            case .delivered:
                await store.removeV2Send(clientRequestId: pending.clientRequestId, ownerScopeId: ownerScopeId)
                outcome = .delivered
            case .awaitingUpdate:
                let reason = EncryptedConversationSurfaces.v2AwaitingUpdateReason(result)
                await store.markV2SendFailed(clientRequestId: pending.clientRequestId, reason: reason, ownerScopeId: ownerScopeId)
                outcome = .awaitingUpdate(reason: reason)
            case .refused:
                await store.removeV2Send(clientRequestId: pending.clientRequestId, ownerScopeId: ownerScopeId)
                abandon(pending)
                try? await store.prependToDraft(pending.text, conversationId: pending.conversationId, ownerScopeId: ownerScopeId)
                outcome = .refused(reason: EncryptedConversationSurfaces.v2SendFailureMessage(result)
                    ?? String(localized: "Ce message chiffré n’a pas pu être envoyé."))
            }
            NotificationCenter.default.post(
                name: E2EEV2PendingSendScheduler.didResolve,
                object: E2EEV2PendingSendScheduler.Resolution(
                    clientRequestId: pending.clientRequestId, conversationId: pending.conversationId,
                    text: pending.text, outcome: outcome
                )
            )
        }
        return retryLater
    }

    /// Pièces jointes chiffrées restées dans leur file durable (E2EE-AUTO §7.4, §7.7), puis
    /// les purges de blobs à envoyer : même identifiant à chaque essai, jamais deux signatures.
    func retryPendingMediaSends(outbox: E2EEAutoMediaOutbox = .shared) async {
        guard e2eeV2Messaging.writesEnabled, let (client, ownerScopeId) = e2eeV2Messaging.blobClient() else { return }
        let messaging = e2eeV2Messaging
        await outbox.retryAll(
            ownerScopeId: ownerScopeId, client: client, cache: .shared,
            abandon: { messaging.abandon(clientRequestId: $0.clientRequestId, conversationId: $0.conversationId) }
        ) { draft, record in
            await messaging.send(
                draft, clientRequestId: record.clientRequestId, conversationId: record.conversationId,
                isGroup: record.isGroup, participantIds: record.participantIds, retained: true
            )
        }
        await outbox.drainPurges(ownerScopeId: ownerScopeId, client: client)
    }

    /// Texte chiffré v2 écrit hors du fil (réponse depuis une notification, Siri, réponse à une
    /// story) : gardé dans la file durable avant l'envoi, comme depuis le fil (B02). Une panne
    /// passagère repart seule avec la reprise (QA-066) ; un refus laisse le texte dans le brouillon
    /// de la conversation ; rien ne part jamais en clair. Un réessai qui garde son `clientRequestId`
    /// ne crée pas de second message.
    func sendV2TextOutsideThread(
        _ text: String, to conversation: MessageConversation, ttlSeconds: Int,
        clientRequestId: String = UUID().uuidString, store: MessageDraftStore = .shared
    ) async -> E2EEV2MessageSendResultV2 {
        guard let session = LocalAccountScope.sessionSnapshot(), session.isCurrent, e2eeV2Messaging.writesEnabled else {
            return .failure(E2EEV2TransportFailure(kind: .activationBlocked, message: "e2ee-v2-outside-thread-unavailable"))
        }
        let pending = MessageDraftStore.PendingV2Send(
            clientRequestId: clientRequestId, conversationId: conversation.id, isGroup: conversation.isGroup,
            participantIds: conversation.participants.map(\.userId), text: text, replyToRef: nil,
            ttlSeconds: ttlSeconds, createdAtMs: Int64(Date().timeIntervalSince1970 * 1_000)
        )
        try? await store.stageV2Send(pending, ownerScopeId: session.ownerScopeId)
        // Réservé pendant l'envoi : la reprise ne le rejoue pas en même temps.
        let reserved = v2SendRetry.reserve(pending.clientRequestId)
        let result = await e2eeV2Messaging.send(
            .init(body: .text(text), replyToRef: nil, mentions: [], ttlSeconds: ttlSeconds),
            clientRequestId: pending.clientRequestId, conversationId: conversation.id,
            isGroup: conversation.isGroup, participantIds: pending.participantIds, retained: true
        )
        if reserved { v2SendRetry.release(pending.clientRequestId) }
        switch E2EEV2PendingSendDisposition(result) {
        case .delivered:
            await store.removeV2Send(clientRequestId: pending.clientRequestId, ownerScopeId: session.ownerScopeId)
        case .transient:
            // QA-066 : il repartira seul, 15 s plus tard puis à délai croissant.
            v2SendRetry.scheduleRetry()
            PendingQueueBackgroundTasks.queueDidFill()
        case .awaitingUpdate:
            // Bulle « Non envoyé » dans la conversation, avec Renvoyer une fois la mise à jour faite.
            await store.markV2SendFailed(
                clientRequestId: pending.clientRequestId,
                reason: EncryptedConversationSurfaces.v2AwaitingUpdateReason(result), ownerScopeId: session.ownerScopeId
            )
        case .refused:
            // Comme un refus de la reprise : le texte attend dans le brouillon de la conversation.
            await store.removeV2Send(clientRequestId: pending.clientRequestId, ownerScopeId: session.ownerScopeId)
            e2eeV2Messaging.abandon(clientRequestId: pending.clientRequestId, conversationId: conversation.id)
            try? await store.prependToDraft(text, conversationId: conversation.id, ownerScopeId: session.ownerScopeId)
        }
        return result
    }

    /// File d'envoi des textes, puis ceux qu'elle a écrits en clair avant la bascule :
    /// refusés (409 E2EE_AUTO_REQUIRED), ils repartent en v2.
    func retryPendingTextMessages() async {
        for record in await messages.retryPendingTextMessages() where record.request.e2ee == nil {
            guard let text = record.request.content, !text.isEmpty else { continue }
            _ = await resendAfterAutoEncryption(
                text, conversationId: record.conversationId,
                ttlSeconds: record.request.ttlSeconds ?? 0, clientRequestId: record.clientRequestId
            )
        }
    }

    /// Texte en clair refusé après la bascule (409 E2EE_AUTO_REQUIRED), hors du fil :
    /// la conversation passe en auto, puis le texte repart en v2, sans la réponse qu'il
    /// citait, comme depuis le fil (E2EE-AUTO §7.2, §8). Dès que la v2 le garde, le texte
    /// en clair resté « non envoyé » dans la file est retiré. `nil` : la conversation n'a
    /// pas pu passer en v2, le texte reste « non envoyé » et le fil le renverra.
    func resendAfterAutoEncryption(
        _ text: String, conversationId: String, ttlSeconds: Int, clientRequestId: String
    ) async -> E2EEV2MessageSendResultV2? {
        E2EEV2ServerGate.recordAutoActive()
        guard e2eeV2Messaging.writesEnabled,
              let conversation = try? await messages.conversation(id: conversationId),
              await e2eeV2Messaging.migrateIfReady(conversation, trigger: .firstSend) == .v2 else { return nil }
        let result = await sendV2TextOutsideThread(text, to: conversation, ttlSeconds: ttlSeconds)
        await messages.discardPendingText(clientRequestId: clientRequestId)
        return result
    }

    /// Valeur du badge de l'icône : les conversations non lues du compte connecté,
    /// 0 sans session (M16).
    nonisolated static func iconBadgeCount(unreadConversations: Int, isSignedIn: Bool) -> Int {
        isSignedIn ? max(0, unreadConversations) : 0
    }

    /// Recale le badge de l'icône sur le nombre de conversations non lues connu, au
    /// lieu de le remettre à 0 à chaque activation (M16).
    func syncIconBadge() {
        UNUserNotificationCenter.current().setBadgeCountCompat(
            Self.iconBadgeCount(unreadConversations: unreadConversations, isSignedIn: LocalAccountScope.sessionSnapshot() != nil)
        )
    }

    /// Même jonction que le badge Messages, pour les mêmes seules relectures de routine.
    func refreshNotificationBadge(force: Bool = false, joiningRecent: Bool = false) async {
        if joiningRecent, let recent = notificationBadgeJoiner.recent() { return await recent.value }
        guard let ticket = notificationBadgeState.beginRefresh(force: force) else { return }
        await notificationBadgeJoiner.start { [weak self] in
            guard let self, let page = try? await self.notifications.list(cursor: nil) else { return }
            let count = page.unreadCount ?? page.notifications.filter { $0.read != true }.count
            self.publishNotificationBadge(unreadCount: count, for: ticket)
        }
    }

    func notificationBadgeRefreshTicket() -> InboxBadgePresentationState.RefreshTicket? {
        notificationBadgeState.beginRefresh(force: true)
    }

    func publishNotificationBadge(unreadCount: Int, for ticket: InboxBadgePresentationState.RefreshTicket) {
        guard notificationBadgeState.publish(unreadCount: unreadCount, for: ticket) else { return }
        if unreadNotifications != notificationBadgeState.unreadCount { unreadNotifications = notificationBadgeState.unreadCount }
    }

    func applyNotificationBadgeMutation(unreadCount: Int, for session: LocalAccountSession) {
        guard notificationBadgeState.replaceAfterMutation(unreadCount: unreadCount, for: session) else { return }
        if unreadNotifications != notificationBadgeState.unreadCount { unreadNotifications = notificationBadgeState.unreadCount }
    }

    /// Efface immédiatement tout état visuel privé de l'ancien compte. Le reset
    /// invalide aussi les requêtes déjà parties et rouvre le throttle pour que le
    /// nouveau compte puisse charger son propre badge sans attendre 20 secondes.
    func resetAccountPresentationState() {
        stopMeasurementSessions()
        inboxBadgeState.reset()
        Task { await deliveryAcks.reset() }
        Task { [feedSignals] in await feedSignals.reset() }
        unreadConversations = 0
        recentConversations = []
        notificationBadgeState.reset()
        unreadNotifications = 0
        favoriteRefreshTask?.cancel()
        favoriteRefreshTask = nil
        favoriteAntennas.resetForAccountChange()
        refreshFavoritesForCurrentAccount()
        SharedSessionMemory.shared.removeAll()
    }

    private var autoEnrollmentRunning = false
    /// Journal fermé (`503`, révision 8) : aucun passage avant `Retry-After`.
    private var autoEnrollmentNotBefore: Date?

    /// E2EE-AUTO §4.1 et §4.3 : inscription à la connexion, rotation de la clé
    /// d'accord au premier plan. Une seule à la fois.
    func enrollE2EEAutoDevice() async {
        guard SQFeatures.e2eeAutoLogEnabled, !autoEnrollmentRunning,
              autoEnrollmentNotBefore.map({ Date() >= $0 }) ?? true else { return }
        autoEnrollmentRunning = true
        defer { autoEnrollmentRunning = false }
        // Entrées v2 que plus rien ne lit (lot 10) : effacées une fois par compte.
        if let session = LocalAccountScope.sessionSnapshot() {
            E2EEV2RetiredStorage.purgeIfNeeded(ownerNamespace: session.ownerNamespace)
        }
        // Le compte jugé est celui du départ : un autre peut se connecter pendant l'appel.
        let enrolledScopeId = LocalAccountScope.sessionSnapshot()?.ownerScopeId
        guard let outcome = await E2EEAutoEnrollment.runLive(
            api: api, label: E2EEAutoEnrollmentContract.label(isPad: UIDevice.current.userInterfaceIdiom == .pad)
        ) else { return }
        if case .logClosed(let seconds) = outcome {
            autoEnrollmentNotBefore = Date().addingTimeInterval(TimeInterval(seconds))
        }
        if outcome.tracesAsFailure { E2EEV2MessagingRuntime.traceV2("auto-enrollment", outcome.traceStep) }
        // Appareil retiré à distance (§4.3) : l'identité est déjà effacée, le reste suit.
        if case .revoked = outcome, let enrolledScopeId {
            await eraseLocalVaultAfterRemoval(ownerScopeId: enrolledScopeId)
        }
        // Nouvel appareil inscrit (`ADD`, jamais `GENESIS`) : il fait lui-même
        // tourner chacune de ses conversations pour s'y ajouter (E2EE-AUTO §7).
        if case .registered(_, .active) = outcome, E2EEV2ServerGate.autoActive {
            await rotateConversationsForNewDevice()
        }
        // Appareil actif : HK créée par le premier, déclarée par les suivants (§5.1).
        // En attente (mode renforcé, §6) : la demande d'activation part aussitôt.
        switch outcome {
        case .active, .registered(_, .active):
            await runE2EEAutoHistoryKeySteps()
        case .pending, .registered(_, .pending):
            guard let session = LocalAccountScope.sessionSnapshot() else { return }
            NotificationCenter.default.post(
                name: E2EEAutoHistoryRequestCoordinator.historyKeyMissing, object: nil,
                userInfo: ["activate": true, "ownerNamespace": session.ownerNamespace]
            )
        default:
            return
        }
    }

    /// §4.3 : un appareil retiré purge ses clés locales. L'historique déchiffré, les clés
    /// d'époque, les messages masqués « pour moi » et les pièces jointes en attente partent
    /// avec l'identité : une nouvelle connexion repart d'un appareil neuf (§5.3). Sans danger
    /// à répéter : le marqueur de révocation rejoue ce passage à chaque ouverture.
    func eraseLocalVaultAfterRemoval(ownerScopeId: String) async {
        await e2ee.eraseLocalVault(ownerScopeId: ownerScopeId)
        E2EEV2HiddenMessagesStore.purge(ownerScopeId: ownerScopeId)
        E2EEV2NotificationContextEvents.revoke()
    }

    /// Rotation après un `REVOKE` d'abord (§5.6 : preuve, HK′, chaîne, transferts,
    /// réception), puis HK publiée ou déclarée (§5.1) ; détenue, les époques
    /// manquantes sont restaurées, y compris par les HK anciennes de la chaîne, puis
    /// celles reçues ici sauvegardées (§5.2). Absente de cet appareil, la demande
    /// « C'est moi » part après l'attente de la synchro (§5.3).
    func runE2EEAutoHistoryKeySteps() async {
        guard let session = LocalAccountScope.sessionSnapshot(),
              let publication = E2EEAutoHistoryKeyPublication.live(session: session, api: api) else { return }
        if let rotation = E2EEAutoHistoryRotation.live(session: session, api: api) {
            let report = await rotation.run()
            if report.tracesAsFailure { E2EEV2MessagingRuntime.traceV2("auto-history-rotation", report.traceStep) }
        }
        let historyKey = await publication.run()
        if historyKey.tracesAsFailure { E2EEV2MessagingRuntime.traceV2("auto-history-key", historyKey.traceStep) }
        // Alerte « Nouvelle clé d'historique » (§5.1 r23) : levée, tombée, ou gardée.
        E2EEAutoHistoryKeyAlertCoordinator.post(historyKey, ownerNamespace: session.ownerNamespace)
        if case .missing(let hkPubB64) = historyKey {
            NotificationCenter.default.post(
                name: E2EEAutoHistoryRequestCoordinator.historyKeyMissing, object: nil,
                userInfo: ["hkPubB64": hkPubB64, "ownerNamespace": session.ownerNamespace]
            )
        }
        // §5.2 S3 : sans la HK privée, l'appareil dépose quand même les époques qu'il a reçues ;
        // la restauration des autres, elle, exige la HK.
        let held: Bool
        switch historyKey {
        case .present: held = true
        case .missing: held = false
        default: return
        }
        guard let backup = E2EEAutoHistoryEpochBackup.live(session: session, api: api) else { return }
        if held { Self.traceBackupFailure("auto-history-restore", await backup.restore()) }
        Self.traceBackupFailure("auto-history-backfill", await backup.backfill())
    }

    /// IOS-003 : seuls les échecs de sauvegarde ou de restauration partent vers Crashlytics.
    private static func traceBackupFailure(_ operation: String, _ outcome: E2EEAutoHistoryEpochBackup.Outcome) {
        guard outcome.tracesAsFailure else { return }
        E2EEV2MessagingRuntime.traceV2(operation, outcome.traceStep)
    }

    private var historyBackfillTask: Task<Void, Never>?
    private var historyBackfillRunning = false
    private var historyBackfillPending = false

    /// Clé d'époque rangée ici (genèse, rotation, synchro) : sauvegardée vers HK
    /// sans attendre le prochain premier plan (§5.2). Sans ce passage, une époque
    /// créée en cours de session n'avait aucune enveloppe d'historique, et un
    /// appareil arrivé ensuite ne la lisait jamais (constaté en prod le 08/11).
    /// Regroupé sur 3 s : une rafale d'époques ne fait qu'un passage.
    func scheduleHistoryEpochBackfill(ownerNamespace: String) {
        guard SQFeatures.e2eeAutoLogEnabled, E2EEV2ServerGate.autoActive,
              LocalAccountScope.sessionSnapshot()?.ownerNamespace == ownerNamespace else { return }
        historyBackfillTask?.cancel()
        historyBackfillTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.runHistoryEpochBackfill(ownerNamespace: ownerNamespace)
        }
    }

    private func runHistoryEpochBackfill(ownerNamespace: String) async {
        guard !historyBackfillRunning else { historyBackfillPending = true; return }
        historyBackfillRunning = true
        defer { historyBackfillRunning = false }
        repeat {
            historyBackfillPending = false
            guard let session = LocalAccountScope.sessionSnapshot(), session.ownerNamespace == ownerNamespace,
                  let backup = E2EEAutoHistoryEpochBackup.live(session: session, api: api) else { return }
            Self.traceBackupFailure("auto-history-backfill", await backup.backfill())
        } while historyBackfillPending
    }

    private var mirrorRefreshRunning = false
    private var mirrorRefreshedAt: Date?
    static let mirrorRefreshInterval: TimeInterval = 600
    static let maxMirrorRefreshes = 30

    /// Notifications chiffrées en clair (choix d'Alexandre, 08/11) : l'extension
    /// ne lit que le miroir écrit par l'app après une relève, frais de moins de
    /// 24 h et avec l'époque courante, sinon elle montre un texte générique. Au
    /// premier plan, au plus toutes les 10 min, les conversations chiffrées les
    /// plus récentes sont relues l'une après l'autre : la relève reprend les
    /// nouvelles époques et réécrit leur entrée du miroir.
    func refreshEncryptedNotificationMirrors() async {
        guard e2eeV2Messaging.readsEnabled, !mirrorRefreshRunning, LocalAccountScope.sessionSnapshot() != nil,
              mirrorRefreshedAt.map({ Date().timeIntervalSince($0) >= Self.mirrorRefreshInterval }) ?? true else { return }
        mirrorRefreshRunning = true
        defer { mirrorRefreshRunning = false }
        guard let page = try? await messages.conversationPage(cursor: nil, take: Self.maxMirrorRefreshes) else { return }
        mirrorRefreshedAt = Date()
        for conversation in page.conversations where EncryptedConversationSurfaces.isV2(conversation) {
            guard !Task.isCancelled, LocalAccountScope.sessionSnapshot() != nil else { return }
            _ = await e2eeV2Messaging.refresh(
                conversationId: conversation.id, isGroup: conversation.isGroup,
                participantIds: conversation.participants.map(\.userId)
            )
        }
    }

    /// Push `e2ee_device_added` reçu, ou premier plan avec un `seq` encore attendu
    /// (révision 21) : son propre compte relu. L'appareil ajouté part de cette
    /// lecture (alerte « Nouvel appareil », rotations), jamais du push.
    func readOwnDevicesAfterAddedPush() async {
        let alerts = E2EEAutoNewDeviceAlerts()
        guard SQFeatures.e2eeAutoLogEnabled, let session = LocalAccountScope.sessionSnapshot(),
              session.ownerScopeId.hasPrefix("user:"), alerts.awaitedSeq(ownerNamespace: session.ownerNamespace) != nil,
              let reader = E2EEAutoLogReader.live(session: session, api: api) else { return }
        let userId = String(session.ownerScopeId.dropFirst("user:".count))
        guard case .verified(let account) = await E2EEAutoDeviceRevocation.ownAccount(reader: reader, userId: userId),
              session.isCurrent else { return }
        alerts.reached(account.lastSeq, ownerNamespace: session.ownerNamespace)
    }

    /// Appareils ajoutés vus dans le journal vérifié (E2EE-AUTO §3.5, §7) : la
    /// ligne locale « les appareils de X ont changé » dans les conversations
    /// communes, puis le filet de secours des rotations, une fois la bascule
    /// faite. Un appareil de son propre compte fait tourner tout de suite ; celui
    /// d'un contact après 0 à 30 s, ce que le nouvel appareil a souvent déjà fait.
    func handleAddedDevices(_ added: [String: Set<String>], session: LocalAccountSession) async {
        let ownUserId = String(session.ownerScopeId.dropFirst("user:".count))
        let ownDeviceId = (try? E2EEV2DeviceIdentityStore().load(ownerNamespace: session.ownerNamespace))?.deviceId
        let ownAdded = (added[ownUserId] ?? []).subtracting(ownDeviceId.map { [$0] } ?? [])
        let contacts = Set(added.keys).subtracting([ownUserId])
        // L'alerte « Nouvel appareil » ne dépend ni des conversations ni de la bascule.
        if !ownAdded.isEmpty, session.isCurrent {
            E2EEAutoNewDeviceAlerts().record(ownAdded, ownerNamespace: session.ownerNamespace)
            // Moment de la carte « Protège ton compte » (contrat 2FA r3.4, §6). Le lecteur ne signale
            // que les ADD postérieures à une lecture déjà faite, hors GENESIS : jamais les ADD passées.
            SecurityPromptCoordinator.arm(ownerScopeId: session.ownerScopeId)
        }
        guard !ownAdded.isEmpty || !contacts.isEmpty,
              let conversations = try? await messages.conversations(), session.isCurrent else { return }
        let encrypted = conversations.filter { $0.e2eeV2 != nil && $0.request?.isIncomingPending != true }
        let shared = encrypted.filter { !contacts.isDisjoint(with: $0.migrationMemberIds) }
        let stateStore = E2EEV2ConversationStateStore()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
        for conversation in shared {
            for userId in contacts.intersection(conversation.migrationMemberIds) {
                try? stateStore.recordDeviceChange(
                    .init(userId: userId, atMs: nowMs), conversationId: conversation.id, ownerNamespace: session.ownerNamespace
                )
            }
        }
        guard E2EEV2ServerGate.autoActive else { return }
        if !ownAdded.isEmpty {
            if !encrypted.isEmpty { E2EEV2RotationEvents.recordCommitted(session: session, conversations: encrypted.map(\.id)) }
            return
        }
        guard !shared.isEmpty else { return }
        try? await Task.sleep(nanoseconds: UInt64.random(in: 0...30_000_000_000))
        guard session.isCurrent, !Task.isCancelled else { return }
        E2EEV2RotationEvents.recordCommitted(session: session, conversations: shared.map(\.id))
    }

    /// Les conversations v2 du compte entrent dans la file durable des
    /// rotations ; une demande reçue en attente n'est pas touchée (DM-REQ-1).
    private func rotateConversationsForNewDevice() async {
        guard let session = LocalAccountScope.sessionSnapshot(),
              let conversations = try? await messages.conversations(), session.isCurrent else { return }
        let ids = conversations
            .filter { $0.e2eeV2 != nil && $0.request?.isIncomingPending != true }
            .map(\.id)
        guard !ids.isEmpty else { return }
        E2EEV2RotationEvents.recordCommitted(session: session, conversations: ids)
    }

    private var migrationSweepRunning = false

    /// §14.2 : les conversations chiffrées v1 passent en v2 au lancement et dès
    /// l'activation, sans attendre leur ouverture, quand tous leurs membres
    /// lisent le v2. Une à la fois, une seule tournée à la fois ; une demande
    /// reçue en attente n'est pas touchée (DM-REQ-1).
    func migrateReadyConversations() async {
        guard e2eeV2Messaging.writesEnabled, !migrationSweepRunning,
              let session = LocalAccountScope.sessionSnapshot(),
              !e2eeV2Messaging.lacksV2Readiness(session) else { return }
        migrationSweepRunning = true
        defer { migrationSweepRunning = false }
        guard let conversations = try? await messages.conversations() else { return }
        let holdsV1Key = await e2ee.isUnlocked()
        for conversation in conversations where conversation.e2eeEnabled == true
            && conversation.request?.isIncomingPending != true
            && !EncryptedConversationSurfaces.isV2(conversation) {
            guard LocalAccountScope.sessionSnapshot() == session, !Task.isCancelled else { return }
            _ = await e2eeV2Messaging.migrateIfReady(conversation, trigger: .opening(holdsV1Key: holdsV1Key))
        }
    }

    /// Arrête toute mesure en cours : changement de compte, mise à jour
    /// obligatoire. Un trajet appartient au compte qui l'a lancé ; le suivant
    /// repart d'un écran vierge, sans la trace ni le bilan du précédent.
    func stopMeasurementSessions() {
        driveTest.shutDown()
        driveTest = DriveTestViewModel(services: self)
        experienceSessionIfCreated?.discard()
    }

    // MARK: - Amorçage partagé

    private var bootstrapTask: Task<Void, Never>?
    private var favoriteRefreshTask: Task<Void, Never>?

    func refreshFavoritesForCurrentAccount() {
        favoriteRefreshTask?.cancel()
        guard let owner = LocalAccountScope.sessionSnapshot() else {
            favoriteRefreshTask = nil
            return
        }
        favoriteRefreshTask = Task { [favoriteAntennas] in
            guard owner.isCurrent, !Task.isCancelled else { return }
            await favoriteAntennas.load()
        }
    }

    /// Amorçage de session, appelable depuis TOUS les points d'entrée — la
    /// fenêtre SwiftUI comme la scène CarPlay. Idempotent et coalescé : les
    /// appelants concurrents attendent le même travail au lieu de le refaire.
    ///
    /// Il vivait auparavant dans le seul `.task` d'`AppRootView`, ce qui
    /// supposait qu'une fenêtre finisse toujours par apparaître. CarPlay casse
    /// cette hypothèse : au branchement du véhicule, iOS lance l'app en
    /// arrière-plan et peut ne connecter QUE la scène du véhicule. Sans ce
    /// point d'entrée, `session.state` resterait sur `.checking` et l'interface
    /// CarPlay s'ouvrirait sans utilisateur authentifié.
    ///
    /// Corollaire utile sur iPad : deux fenêtres ne lancent plus deux
    /// `bootstrap()` concurrents sur le même modèle de session.
    func bootstrapIfNeeded(session: AuthSessionViewModel) async {
        if let bootstrapTask { return await bootstrapTask.value }
        let task = Task { @MainActor in
            networkPath.start()
            await session.bootstrap()
            if case .authenticated(let user) = session.state {
                epochRotations.resume()
                refreshFavoritesForCurrentAccount()
                // Le namespace du compte est actif : les files ne peuvent plus être
                // rejouées avec l'identité d'un autre utilisateur.
                let saves = Task { await speedtest.retryPendingSaves() }
                if LaunchRefreshGate.shouldRun("live-share") {
                    await liveShare.bootstrap(currentUserId: user.id)
                }
                await saves.value
            }
        }
        bootstrapTask = task
        await task.value
        if case .authenticated = session.state {
            await customSites.retryPending()
        }
    }

    // MARK: - Multi-scènes

    /// Vrai tant qu'une scène CarPlay est connectée au véhicule.
    private(set) var isCarPlayConnected = false

    func setCarPlayConnected(_ connected: Bool) {
        isCarPlayConnected = connected
    }

    /// Reste-t-il une fenêtre visible ? (La scène CarPlay n'en est pas une :
    /// elle n'est pas une `UIWindowScene`, et son cas est traité par
    /// `isCarPlayConnected`.)
    ///
    /// `scenePhase` est par scène, alors que ce graphe, `AppLockController` et
    /// `livePresence` sont uniques au process. Depuis que plusieurs scènes
    /// coexistent, masquer une fenêtre iPad ne doit plus couper la présence de
    /// celle qui reste visible — ni la verrouiller.
    ///
    /// On lit l'état réel des scènes plutôt que de tenir un compteur : une scène
    /// détruite en arrière-plan ne décrémenterait rien, et le compteur finirait
    /// par empêcher toute coupure. UIKit met `activationState` à jour avant de
    /// notifier le passage en arrière-plan, donc la scène appelante est déjà
    /// comptée comme partie quand on interroge ici.
    var hasVisibleWindowScene: Bool {
        UIApplication.shared.connectedScenes.contains { scene in
            guard scene is UIWindowScene else { return false }
            return scene.activationState == .foregroundActive ||
                scene.activationState == .foregroundInactive
        }
    }

    // MARK: - Cycle de vie de la scène

    /// Passage en arrière-plan : coupe les boucles réseau qui n'ont plus de
    /// raison de tourner.
    ///
    /// Sans cela, la présence live continuait de publier toutes les 5 à 20 s,
    /// écran verrouillé et sans limite de durée — `mapDidDisappear()` n'est
    /// appelé que sur `.onDisappear` de la carte, qui ne se déclenche pas au
    /// backgrounding. En drive test c'est aggravé : le background mode
    /// `location` empêche iOS de suspendre le processus, donc la boucle tourne
    /// réellement au lieu d'être gelée.
    ///
    /// La garde est délibérée : un drive test ou un appel en cours signifie que
    /// l'utilisateur a explicitement demandé une activité de fond, et ses amis
    /// s'attendent à le voir bouger. On ne coupe rien dans ces cas.
    ///
    /// La messagerie n'est pas concernée : `ConversationDetailView` arrête déjà
    /// son flux SSE et son polling sur `scenePhase`.
    func enterBackground() {
        // Vidage AVANT le garde-fou : les signaux d'engagement doivent partir
        // même pendant un drive test ou un appel, sinon le dernier lot meurt
        // avec l'app. C'est un seul POST, sans incidence sur la batterie.
        Task { [feedSignals] in await feedSignals.flushNow() }
        // Méthode v3 : un test d'expérience ne se poursuit jamais en arrière-plan.
        experienceSessionIfCreated?.setForeground(false)
        // Envois restés en attente : iOS réveillera l'app pour les renvoyer.
        PendingQueueBackgroundTasks.schedule()
        // Le live-share de conversation est volontairement « premier plan » :
        // il doit relâcher son observateur GPS AVANT la garde `wantsTracking`,
        // sinon cet observateur serait pris à tort pour un Drive Test explicite
        // et maintiendrait lui-même l'application active écran verrouillé.
        liveShare.setAppActive(false)
        // Les écrans qui suivent la position relâchent le GPS ; seuls un trajet
        // lancé et CarPlay le gardent écran verrouillé (MES-01). Avant la garde
        // `wantsTracking`, qui doit refléter ce qui reste réellement actif.
        location.setAppActive(false)
        // « Carte ouverte seulement » s'arrête écran éteint, même si un trajet garde l'app active (APL-11).
        livePresence.setSceneForeground(false)
        // `isCarPlayConnected` rejoint la même logique que le drive test et
        // l'appel en cours : l'écran du véhicule affiche l'app, donc l'activité
        // de fond est voulue — couper la présence pendant que l'utilisateur
        // roule reviendrait à le faire disparaître de la carte de ses amis.
        guard !location.wantsTracking,
              callManager.activeCall == nil,
              !isCarPlayConnected else { return }
        livePresence.setAppActive(false)
    }

    /// Retour au premier plan : la diffusion reprend si les réglages de partage
    /// et le mode l'autorisent (`reevaluate()` tranche).
    func enterForeground() {
        experienceSessionIfCreated?.setForeground(true)
        if networkPath.isOnline {
            epochRotations.resume()
            pendingQueues.flush()
        }
        location.setAppActive(true)
        livePresence.setSceneForeground(true)
        livePresence.setAppActive(true)
        liveShare.setAppActive(true)
        refreshFavoritesForCurrentAccount()
    }
}

/// Partages de position acceptés ou arrêtés sur cet appareil. Sans accord gardé ici, l'app ne publie rien et pose
/// la question dans la conversation ; un partage arrêté ici ne repart plus, même si le serveur ne le sait pas encore.
struct LiveShareLedger: Codable, Equatable, Sendable {
    struct Consent: Codable, Equatable, Sendable {
        let conversationId: String
        /// À qui la position est montrée.
        let requesterId: String
        let grantedAt: Date
        /// Conversation connue et non chiffrée au moment de l'accord : seul cas d'un envoi en clair.
        let plain: Bool
    }

    struct Stop: Codable, Equatable, Sendable {
        let conversationId: String
        let stoppedAt: Date
        /// Vrai quand le serveur a reçu l'arrêt.
        var sent = false
        /// Vrai quand un premier envoi a échoué : l'app le dit.
        var isLate = false
    }

    /// Même plafond que le serveur.
    static let maxDuration: TimeInterval = 8 * 60 * 60
    static let clockSlack: TimeInterval = 5 * 60
    private static let stopRetention: TimeInterval = 7 * 24 * 60 * 60

    /// Connexion qui a donné les accords : une nouvelle connexion redemande.
    var loginId: String?
    private(set) var consents: [String: Consent] = [:]
    private(set) var stops: [String: Stop] = [:]

    mutating func grant(_ session: LiveShareSession, plain: Bool, at now: Date) {
        consents[session.id] = Consent(
            conversationId: session.conversationId, requesterId: session.requesterId, grantedAt: now, plain: plain
        )
    }

    mutating func revoke(_ sessionId: String) {
        consents[sessionId] = nil
    }

    mutating func stop(_ session: LiveShareSession, at now: Date) {
        revoke(session.id)
        stops[session.id] = Stop(conversationId: session.conversationId, stoppedAt: now)
    }

    mutating func markStop(_ sessionId: String, sent: Bool) {
        stops[sessionId]?.sent = sent
        stops[sessionId]?.isLate = !sent
    }

    /// L'accord encore valable pour ce partage précis.
    func consent(for session: LiveShareSession, at now: Date) -> Consent? {
        guard let consent = consents[session.id], consent.conversationId == session.conversationId,
              consent.requesterId == session.requesterId, !isExpired(session.id, at: now),
              // Horloge reculée : la durée de l'accord ne se mesure plus.
              now >= consent.grantedAt.addingTimeInterval(-Self.clockSlack) else { return nil }
        return consent
    }

    func isExpired(_ sessionId: String, at now: Date) -> Bool {
        consents[sessionId].map { now >= $0.grantedAt.addingTimeInterval(Self.maxDuration) } ?? false
    }

    var unsentStops: [String] {
        stops.filter { !$0.value.sent }.sorted { $0.value.stoppedAt < $1.value.stoppedAt }.map(\.key)
    }

    /// À la relecture : les accords d'une autre connexion et les arrêts trop anciens s'effacent.
    func current(loginId: String?, at now: Date) -> LiveShareLedger {
        var ledger = self
        if ledger.loginId != loginId || loginId == nil { ledger.consents = [:] }
        ledger.loginId = loginId
        ledger.stops = stops.filter { now.timeIntervalSince($0.value.stoppedAt) < Self.stopRetention }
        return ledger
    }
}

/// Un registre par compte ; séparé du moteur pour que les tests n'écrivent pas dans les préférences.
@MainActor
struct LiveShareLedgerStore {
    private static var key: String { "live_share_ledger.\(LocalAccountScope.storageNamespace)" }

    var loginId: () -> String? = { LocalAccountScope.currentSessionId }
    var load: () -> LiveShareLedger = {
        UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(LiveShareLedger.self, from: $0) } ?? LiveShareLedger()
    }
    var save: (LiveShareLedger) -> Void = {
        UserDefaults.standard.set(try? JSONEncoder().encode($0), forKey: key)
    }
}

/// Orchestrateur des sessions live des conversations.
///
/// Une instance unique vit dans `AppServices` : les flux SSE et la publication
/// ne dépendent donc pas de la présence de `ConversationDetailView` dans la pile
/// de navigation. En revanche, `setAppActive(false)` coupe systématiquement GPS,
/// SSE et requêtes lors du passage réel en arrière-plan. C'est la limite honnête
/// d'iOS sans demander une autorisation de localisation plus intrusive.
@MainActor
final class ConversationLiveShareCoordinator: ObservableObject {
    @Published private(set) var sessionsByID: [String: LiveShareSession] = [:]
    @Published private(set) var payloadsBySessionID: [String: LiveSharePayload] = [:]
    @Published private(set) var isBusy = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var ledger = LiveShareLedger()

    private let service: MessagesServicing
    private let location: LocationService
    private let networkPath: NetworkPathMonitor
    private let ledgerStore: LiveShareLedgerStore
    /// Relit ou fait tourner l'époque d'une conversation après un refus v2 ;
    /// vrai quand la position courante peut repartir une fois (§7.6).
    private let refreshE2eeEpoch: (_ conversationId: String, _ failure: E2EEV2TransportFailure) async -> Bool
    /// Vrai si cet appareil sait la conversation chiffrée : une position n'y part jamais en clair.
    private let isEncrypted: (_ conversationId: String) -> Bool

    private var currentUserId: String?
    private var accountGeneration = 0
    private var appIsActive = true
    private var streamTasks: [String: Task<Void, Never>] = [:]
    private var locationObserverToken: UUID?
    private var heartbeatTask: Task<Void, Never>?
    private var publishTask: Task<Void, Never>?
    private var publishRequested = false
    private var lastObservedLocation: CLLocation?
    private var lastPublishedLocation: CLLocation?
    private var lastPublishedAt: Date?
    /// Un refus contractuel (opérateur/session) ne doit pas marteler l'API toutes
    /// les 20 secondes. Un rechargement ou une nouvelle action le réessaiera.
    private var terminalPublishFailures: Set<String> = []
    private var stopsTask: Task<Void, Never>?
    /// Premier délai avant de redire un arrêt au serveur, doublé jusqu'à une minute.
    private let stopRetryDelay: TimeInterval

    init(
        service: MessagesServicing,
        location: LocationService,
        networkPath: NetworkPathMonitor,
        refreshE2eeEpoch: @escaping (_ conversationId: String, _ failure: E2EEV2TransportFailure) async -> Bool = { _, _ in false },
        isEncrypted: @escaping (_ conversationId: String) -> Bool = { _ in false },
        ledgerStore: LiveShareLedgerStore = LiveShareLedgerStore(),
        stopRetryDelay: TimeInterval = 5
    ) {
        self.service = service
        self.location = location
        self.networkPath = networkPath
        self.refreshE2eeEpoch = refreshE2eeEpoch
        self.isEncrypted = isEncrypted
        self.ledgerStore = ledgerStore
        self.stopRetryDelay = stopRetryDelay
    }

    func sessions(for conversationId: String) -> [LiveShareSession] {
        sessionsByID.values
            .filter { $0.conversationId == conversationId && $0.isOpen }
            .sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }

    func payload(for sessionId: String) -> LiveSharePayload? {
        payloadsBySessionID[sessionId]
    }

    /// Ma position est partagée dans cette conversation, mais je ne l'ai pas confirmé ici : rien ne part, l'app
    /// demande. Pas de question tant qu'un autre de mes appareils publie.
    func needsConfirmation(_ session: LiveShareSession, at now: Date = Date()) -> Bool {
        session.status == "active" && session.sharerId == currentUserId
            && !allowsPublishing(session, at: now) && !ledger.isExpired(session.id, at: now)
            && (session.lastUpdateAt.map { now.timeIntervalSince($0) > 60 } ?? true)
    }

    /// Partage arrêté ici dont le serveur n'a pas pu être prévenu.
    func hasLateStop(in conversationId: String) -> Bool {
        ledger.stops.values.contains { $0.isLate && $0.conversationId == conversationId }
    }

    /// « Partager » à la question. `plain` : conversation ouverte, connue et non chiffrée.
    func confirm(sessionId: String, plain: Bool) {
        guard let session = sessionsByID[sessionId], session.status == "active", session.sharerId == currentUserId else { return }
        updateLedger { $0.grant(session, plain: plain, at: Date()) }
        terminalPublishFailures.remove(sessionId)
        guard allowsPublishing(session, at: Date()) else {
            updateLedger { $0.revoke(sessionId) }
            errorMessage = String(localized: "Ce partage ne peut pas reprendre. Arrête-le, puis lances-en un nouveau.")
            return
        }
        errorMessage = nil
        Haptics.success()
        syncRuntime()
    }

    private func allowsPublishing(_ session: LiveShareSession, at now: Date) -> Bool {
        guard ledger.stops[session.id] == nil, let consent = ledger.consent(for: session, at: now) else { return false }
        return session.e2eeV2Required == true || (consent.plain && !isEncrypted(session.conversationId))
    }

    private func updateLedger(_ change: (inout LiveShareLedger) -> Void) {
        var next = ledger
        change(&next)
        guard next != ledger else { return }
        ledger = next
        ledgerStore.save(next)
    }

    func load(conversationId: String, currentUserId: String) async {
        // Démonstration : aucune session réelle à lire ; l'appel échouait et la
        // conversation affichait « Session expirée ».
        guard !AppEnvironment.usesDemoData else { errorMessage = nil; return }
        let generation = activateAccount(currentUserId)
        sendStops()
        do {
            let fetched = try await service.liveShareSessions(conversationId: conversationId)
            guard isCurrentAccount(currentUserId, generation: generation) else { return }
            terminalPublishFailures.subtract(fetched.map(\.id))
            replaceAuthoritative(fetched, conversationId: conversationId)
            errorMessage = nil
            syncRuntime()
        } catch {
            // Une lecture remplacée (conversation quittée, compte changé) n'est pas une panne.
            guard !error.isCancellation, isCurrentAccount(currentUserId, generation: generation) else { return }
            errorMessage = String(localized: "Partage en direct indisponible : \(error.userFacingMessage)")
        }
    }

    func bootstrap(currentUserId: String) async {
        guard !AppEnvironment.usesDemoData else { errorMessage = nil; return }
        let generation = activateAccount(currentUserId)
        sendStops()
        do {
            let fetched = try await service.activeLiveShareSessions()
            guard isCurrentAccount(currentUserId, generation: generation) else { return }
            terminalPublishFailures.subtract(fetched.map(\.id))
            replaceAuthoritative(fetched)
            errorMessage = nil
            syncRuntime()
        } catch {
            // Une lecture remplacée (conversation quittée, compte changé) n'est pas une panne.
            guard !error.isCancellation, isCurrentAccount(currentUserId, generation: generation) else { return }
            errorMessage = String(localized: "Partage en direct indisponible : \(error.userFacingMessage)")
        }
    }

    /// Vrai quand la demande est acceptée par le serveur. `recipients` : les membres choisis à l'écran, seuls
    /// destinataires qu'un partage proposé ici peut avoir.
    @discardableResult
    func create(
        conversationId: String,
        e2eeEnabled: Bool,
        currentUserId: String,
        offerShare: Bool,
        message: String?,
        mode: String?,
        targetUserId: String?,
        targetUserIds: [String],
        recipients: Set<String>
    ) async -> Bool {
        guard !isBusy else { return false }
        let generation = activateAccount(currentUserId)
        isBusy = true
        defer { isBusy = false }
        let plmn = networkPath.simPLMN()
        do {
            let response = try await service.createLiveShare(
                conversationId: conversationId,
                e2eeEnabled: e2eeEnabled,
                offerShare: offerShare,
                message: message,
                mode: mode,
                targetUserId: targetUserId,
                targetUserIds: targetUserIds,
                mobileCountryCode: plmn.mcc,
                mobileNetworkCode: plmn.mnc
            )
            guard isCurrentAccount(currentUserId, generation: generation) else { return false }
            terminalPublishFailures.subtract(response.sessions.map(\.id))
            if offerShare {
                for session in response.sessions where session.sharerId == currentUserId
                    && session.conversationId == conversationId && recipients.contains(session.requesterId) {
                    updateLedger { $0.grant(session, plain: !e2eeEnabled, at: Date()) }
                }
            }
            merge(response.sessions)
            errorMessage = nil
            syncRuntime()
            return true
        } catch {
            guard !error.isCancellation else { return false }
            errorMessage = error.userFacingMessage
            Haptics.error()
            return false
        }
    }

    func accept(sessionId: String, plain: Bool) async {
        guard !isBusy, let session = sessionsByID[sessionId], session.sharerId == currentUserId else { return }
        // Avant l'envoi : une réponse perdue ne redemande pas l'accord.
        updateLedger { $0.grant(session, plain: plain, at: Date()) }
        let failure = await mutate(sessionId: sessionId) {
            try await service.acceptLiveShare(
                sessionId: sessionId,
                e2eeV2Required: session.e2eeV2Required == true
            )
        }
        if let failure, Self.isTerminalPublishFailure(failure) { updateLedger { $0.revoke(sessionId) } }
    }

    func decline(sessionId: String) async {
        updateLedger { $0.revoke(sessionId) }
        await mutate(sessionId: sessionId) {
            try await service.declineLiveShare(sessionId: sessionId)
        }
    }

    func stop(sessionId: String) async {
        if let session = sessionsByID[sessionId], session.status == "active", session.sharerId == currentUserId {
            stopHere(session)
            errorMessage = nil
            Haptics.success()
            syncRuntime()
            return
        }
        guard !isBusy else { return }
        let generation = accountGeneration
        isBusy = true
        defer { isBusy = false }
        do {
            try await service.stopLiveShare(sessionId: sessionId)
            guard generation == accountGeneration, currentUserId != nil else { return }
            updateStatus(sessionId: sessionId, status: "stopped")
            errorMessage = nil
            Haptics.success()
            syncRuntime()
        } catch {
            guard !error.isCancellation else { return }
            errorMessage = error.userFacingMessage
            Haptics.error()
        }
    }

    /// Coupe d'abord ma position ici, sans condition, puis le dit au serveur, à nouveau s'il le faut.
    private func stopHere(_ session: LiveShareSession) {
        updateLedger { $0.stop(session, at: Date()) }
        updateStatus(sessionId: session.id, status: "stopped")
        sendStops()
    }

    private func sendStops() {
        guard stopsTask == nil, currentUserId != nil, !ledger.unsentStops.isEmpty else { return }
        let generation = accountGeneration
        stopsTask = Task { [weak self, service, stopRetryDelay] in
            var delay = stopRetryDelay
            while true {
                for id in self?.ledger.unsentStops ?? [] {
                    var isSent = true
                    do { try await service.stopLiveShare(sessionId: id) }
                    // Refus définitif : le partage est déjà terminé côté serveur.
                    catch { isSent = Self.isTerminalPublishFailure(error) }
                    guard let self, !Task.isCancelled, self.accountGeneration == generation else { return }
                    self.updateLedger { $0.markStop(id, sent: isSent) }
                }
                guard self?.ledger.unsentStops.isEmpty == false else { break }
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let self, !Task.isCancelled, self.accountGeneration == generation else { return }
                delay = min(delay * 2, 60)
            }
            self?.stopsTask = nil
        }
    }

    private func resetStopsTask() {
        stopsTask?.cancel()
        stopsTask = nil
    }

    func setAppActive(_ active: Bool) {
        guard appIsActive != active else { return }
        appIsActive = active
        syncRuntime()
        if active, let currentUserId {
            Task { [weak self] in await self?.bootstrap(currentUserId: currentUserId) }
        }
    }

    func stopForSignOut() {
        accountGeneration &+= 1
        stopRuntime()
        resetStopsTask()
        ledger = LiveShareLedger()
        sessionsByID = [:]
        payloadsBySessionID = [:]
        terminalPublishFailures = []
        currentUserId = nil
        errorMessage = nil
    }

    private func activateAccount(_ userId: String) -> Int {
        if currentUserId != userId {
            accountGeneration &+= 1
            stopRuntime()
            resetStopsTask()
            sessionsByID = [:]
            payloadsBySessionID = [:]
            terminalPublishFailures = []
            currentUserId = userId
            ledger = ledgerStore.load().current(loginId: ledgerStore.loginId(), at: Date())
        }
        return accountGeneration
    }

    private func isCurrentAccount(_ userId: String, generation: Int) -> Bool {
        currentUserId == userId && accountGeneration == generation
    }

    @discardableResult
    private func mutate(
        sessionId: String,
        operation: () async throws -> LiveShareSession
    ) async -> Error? {
        guard !isBusy else { return nil }
        let generation = accountGeneration
        isBusy = true
        defer { isBusy = false }
        do {
            let updated = try await operation()
            guard generation == accountGeneration, currentUserId != nil else { return nil }
            terminalPublishFailures.remove(sessionId)
            merge([updated])
            errorMessage = nil
            Haptics.success()
            syncRuntime()
            return nil
        } catch {
            guard !error.isCancellation else { return error }
            errorMessage = error.userFacingMessage
            Haptics.error()
            return error
        }
    }

    private func merge(_ incoming: [LiveShareSession]) {
        var next = sessionsByID
        var nextPayloads = payloadsBySessionID
        for var session in incoming {
            // Le serveur n'a pas encore reçu l'arrêt fait ici.
            if ledger.stops[session.id] != nil, session.isOpen { session.status = "stopped" }
            if let existing = next[session.id] {
                session.requester = session.requester ?? existing.requester
                session.sharer = session.sharer ?? existing.sharer
                session.lastPayload = session.lastPayload ?? existing.lastPayload
                session.lastLocation = session.lastLocation ?? existing.lastLocation
                session.lastUpdateAt = session.lastUpdateAt ?? existing.lastUpdateAt
            }
            next[session.id] = session
            if let payload = session.decodedPayload {
                nextPayloads[session.id] = payload
            }
        }
        sessionsByID = next
        payloadsBySessionID = nextPayloads
    }

    private func replaceAuthoritative(
        _ incoming: [LiveShareSession],
        conversationId: String? = nil
    ) {
        let retained = sessionsByID.filter { _, session in
            if let conversationId { return session.conversationId != conversationId }
            return false
        }
        sessionsByID = retained
        // Une session v2 ne porte jamais sa position côté serveur : celle déjà
        // déchiffrée ou envoyée reste, sinon le bandeau la perdait jusqu'au relevé suivant.
        let keptIDs = Set(retained.keys).union(incoming.filter { $0.e2eeV2Required == true }.map(\.id))
        payloadsBySessionID = payloadsBySessionID.filter { keptIDs.contains($0.key) }
        merge(incoming)
    }

    private func updateStatus(sessionId: String, status: String) {
        guard var session = sessionsByID[sessionId] else { return }
        session.status = status
        if !session.isOpen {
            session.endedAt = Date()
            updateLedger { $0.revoke(sessionId) }
        } else if ledger.stops[sessionId] != nil { return }
        sessionsByID[sessionId] = session
    }

    private func syncRuntime() {
        guard appIsActive, currentUserId != nil else {
            stopRuntime()
            return
        }
        syncStreams()
        syncPublisher()
    }

    private func syncStreams() {
        let desired = Set(sessionsByID.values.filter { session in
            session.isOpen && (
                session.e2eeV2Required != true || E2EEV2ServerGate.autoActive
            )
        }.map(\.id))
        for id in Array(streamTasks.keys) where !desired.contains(id) {
            streamTasks.removeValue(forKey: id)?.cancel()
        }
        for id in desired where streamTasks[id] == nil {
            let generation = accountGeneration
            streamTasks[id] = Task { [weak self, service = self.service] in
                defer {
                    if let self, self.accountGeneration == generation {
                        self.streamTasks[id] = nil
                        if self.sessionsByID[id]?.isOpen == true {
                            Task { [weak self] in
                                try? await Task.sleep(for: .seconds(2))
                                guard let self, self.accountGeneration == generation else { return }
                                self.syncStreams()
                            }
                        }
                    }
                }
                guard let initial = self?.sessionsByID[id] else { return }
                let events = initial.e2eeV2Required == true
                    ? service.e2eeLiveShareEvents(session: initial)
                    : service.liveShareEvents(sessionId: id)
                for await event in events {
                    guard !Task.isCancelled, let self,
                          self.accountGeneration == generation else { return }
                    self.consume(event, sessionId: id)
                }
            }
        }
    }

    private func consume(_ event: LiveShareStreamEvent, sessionId: String) {
        switch event {
        case .status(let status):
            updateStatus(sessionId: sessionId, status: status)
            syncRuntime()
        case .update(let status, let lastUpdateAt, let payload):
            if let status { updateStatus(sessionId: sessionId, status: status) }
            if var session = sessionsByID[sessionId] {
                session.lastUpdateAt = lastUpdateAt ?? session.lastUpdateAt
                sessionsByID[sessionId] = session
            }
            if let payload { payloadsBySessionID[sessionId] = payload }
        }
    }

    private func syncPublisher() {
        endExpiredShares()
        guard !publishableSessions.isEmpty else {
            stopPublisher()
            return
        }
        if locationObserverToken == nil {
            locationObserverToken = location.addLocationObserver { [weak self] value in
                self?.receiveLocation(value)
            }
        }
        guard heartbeatTask == nil else { return }
        heartbeatTask = Task { [weak self] in
            guard let self else { return }
            if let initial = await self.location.currentLocation(timeoutSeconds: 8, maxAge: 30) {
                self.receiveLocation(initial, force: true)
            } else {
                self.requestPublish(force: true)
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled, self.appIsActive else { break }
                self.syncPublisher()
                self.requestPublish(force: true)
            }
        }
    }

    /// Un accord vaut 8 heures : au bout, le partage s'arrête sans reposer la question.
    private func endExpiredShares() {
        let now = Date()
        for session in sessionsByID.values where session.status == "active" && session.sharerId == currentUserId
            && ledger.isExpired(session.id, at: now) {
            stopHere(session)
        }
    }

    private var publishableSessions: [LiveShareSession] {
        sessionsByID.values.filter(isPublishable)
    }

    func isPublishable(_ session: LiveShareSession) -> Bool {
        session.status == "active" &&
            session.sharerId == currentUserId &&
            (session.e2eeV2Required != true || E2EEV2ServerGate.autoActive) &&
            !terminalPublishFailures.contains(session.id) &&
            allowsPublishing(session, at: Date())
    }

    private func receiveLocation(_ value: CLLocation, force: Bool = false) {
        lastObservedLocation = value
        requestPublish(force: force)
    }

    private func requestPublish(force: Bool) {
        guard appIsActive, !publishableSessions.isEmpty else { return }
        let now = Date()
        if let lastPublishedAt {
            let elapsed = now.timeIntervalSince(lastPublishedAt)
            // Battement compris : le serveur v2 refuse deux positions à moins de 2 s (429).
            if elapsed < 2 { return }
            let distance = lastPublishedLocation.map { lastObservedLocation?.distance(from: $0) ?? 0 } ?? .greatestFiniteMagnitude
            if !force, elapsed < 5 || (distance < 8 && elapsed < 20) { return }
        }
        publishRequested = true
        guard publishTask == nil else { return }
        publishTask = Task { [weak self] in
            guard let self else { return }
            while self.publishRequested, !Task.isCancelled {
                self.publishRequested = false
                // Un relevé arrivé pendant l'envoi relance la boucle : elle attend les 2 s du serveur v2.
                if let lastPublishedAt = self.lastPublishedAt {
                    let wait = 2 - Date().timeIntervalSince(lastPublishedAt)
                    if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                }
                await self.publishSnapshot(location: self.lastObservedLocation ?? self.location.lastLocation)
            }
            self.publishTask = nil
        }
    }

    private func publishSnapshot(location observedLocation: CLLocation?) async {
        guard appIsActive else { return }
        var currentLocation = observedLocation
        // Immobile, le suivi (filtre de 8 m) ne livre plus de relevé : en redemander un frais
        // plutôt que de ne rien envoyer, ou de laisser croire à un GPS indisponible.
        if !publishableSessions.isEmpty,
           currentLocation.map({ !location.isUsable($0, maxAge: 30) }) ?? true,
           let fresh = await location.currentLocation(timeoutSeconds: 8, maxAge: 30) {
            lastObservedLocation = fresh
            currentLocation = fresh
        }
        networkPath.refreshNow()
        let status = networkPath.status
        let sim = networkPath.simPLMN()
        let activeSimPlmn = status.connection == .cellular ? (status.simPlmn ?? sim.plmn) : nil
        let radio = LiveShareRadio(
            connectionType: status.speedtestConnectionType,
            technology: status.cellularTechnology?.displayName,
            // CoreTelephony décrit la SIM, pas nécessairement le réseau
            // visité. Aucun PLMN servant n'est donc fabriqué en roaming.
            operatorName: nil,
            mcc: nil,
            mnc: nil,
            observedPlmn: nil,
            simPlmn: activeSimPlmn,
            simOperatorName: status.operatorName,
            networkIdentitySource: activeSimPlmn == nil ? nil : "SIM"
        )

        var sawSuccess = false
        var lastSentLocation: CLLocation?
        for session in publishableSessions {
            guard appIsActive, !Task.isCancelled else { break }
            // Arrêté pendant l'envoi précédent : rien de plus ne part.
            guard sessionsByID[session.id].map(isPublishable) == true else { continue }
            // Un callback GPS ancien peut survivre dans `lastObservedLocation`.
            // Revalider juste avant CHAQUE envoi, y compris après un await pour
            // une autre session : révocation/expiration => localisation absente.
            let admissibleLocation = currentLocation.flatMap {
                location.isUsable($0, maxAge: 30) ? $0 : nil
            }
            // Le contrat E2EE v2 exige une position chiffrée : sans fix admis,
            // attendre le prochain relevé plutôt que recycler une ancienne position.
            if session.e2eeV2Required == true, admissibleLocation == nil {
                errorMessage = String(localized: "Position indisponible")
                continue
            }
            let payload = LiveSharePayload(
                radio: radio,
                location: admissibleLocation.map {
                    LiveShareLocation(
                        latitude: $0.coordinate.latitude,
                        longitude: $0.coordinate.longitude,
                        accuracy: $0.horizontalAccuracy >= 0 ? $0.horizontalAccuracy : nil,
                        altitude: $0.verticalAccuracy >= 0 ? $0.altitude : nil,
                        speed: $0.speed >= 0 ? $0.speed : nil,
                        heading: $0.course >= 0 ? $0.course : nil
                    )
                },
                // `at` est l'heure d'observation du lieu, pas celle du heartbeat.
                // Sinon un fix encore admissible mais âgé paraît pris à l'instant.
                at: ISO8601DateFormatter().string(from: admissibleLocation?.timestamp ?? Date())
            )
            do {
                if session.e2eeV2Required == true {
                    do {
                        try await service.updateE2eeLiveShare(session: session, payload: payload)
                    } catch E2EEV2LiveShareRuntimeError.transport(let failure) {
                        // La position refusée n'est pas gardée : rechiffrée sous l'époque relue, un renvoi.
                        guard await refreshE2eeEpoch(session.conversationId, failure) else {
                            throw E2EEV2LiveShareRuntimeError.transport(failure)
                        }
                        guard sessionsByID[session.id].map(isPublishable) == true else { continue }
                        try await service.updateE2eeLiveShare(session: session, payload: payload)
                    }
                } else {
                    let updated = try await service.updateLiveShare(
                        sessionId: session.id,
                        payload: payload
                    )
                    merge([updated])
                }
                payloadsBySessionID[session.id] = payload
                sawSuccess = true
                lastSentLocation = admissibleLocation
            } catch {
                guard !error.isCancellation else { continue }
                errorMessage = String(localized: "Partage en direct interrompu : \(error.userFacingMessage)")
                if Self.isTerminalPublishFailure(error) {
                    terminalPublishFailures.insert(session.id)
                }
            }
        }
        if sawSuccess {
            lastPublishedAt = Date()
            lastPublishedLocation = lastSentLocation
            errorMessage = nil
        }
        if publishableSessions.isEmpty { stopPublisher() }
    }

    /// Refus que réessayer ne change pas. 409/426 : la conversation n'accepte plus
    /// de position en clair (passée en v2, ou chiffrement automatique allumé,
    /// E2EE-AUTO §7.2). En v2 le refus arrive en échec de transport, pas en `APIError`,
    /// et se juge à son code : une époque à relire ou à tourner se rattrape.
    nonisolated static func isTerminalPublishFailure(_ error: Error) -> Bool {
        let status: Int?
        switch error {
        case APIError.http(let code, _, _, _, _): status = code
        case E2EEV2LiveShareRuntimeError.transport(let failure):
            if ["E2EE_EPOCH_STALE", "E2EE_AUTO_REQUIRED", "E2EE_EPOCH_ENVELOPE_NOT_FOUND"].contains(failure.code ?? "") {
                return false
            }
            status = failure.statusCode
        default: status = nil
        }
        return status.map([400, 403, 404, 409, 410, 426].contains) ?? false
    }

    private func stopRuntime() {
        for task in streamTasks.values { task.cancel() }
        streamTasks = [:]
        stopPublisher()
    }

    private func stopPublisher() {
        if let locationObserverToken {
            location.removeLocationObserver(locationObserverToken)
            self.locationObserverToken = nil
        }
        heartbeatTask?.cancel()
        heartbeatTask = nil
        publishTask?.cancel()
        publishTask = nil
        publishRequested = false
        lastObservedLocation = nil
        lastPublishedLocation = nil
        lastPublishedAt = nil
    }
}

extension AppServices {
    /// Ouvre le tête-à-tête chiffré avec `userId` depuis un profil ou la carte,
    /// comme la messagerie : en v2 quand cet appareil et le serveur le permettent
    /// (clé tirée par l'appareil), sinon en v1. Le serveur renvoie l'existant,
    /// v1 ou v2, au lieu d'en créer un second (E2E-01).
    ///
    /// Quand la création est refusée (chiffrement encore en préparation après une
    /// installation, par exemple), une conversation déjà là s'ouvre quand même.
    func openDirectConversation(with userId: String) async throws -> String {
        do {
            return try await createDirectConversation(with: userId)
        } catch {
            guard !error.isCancellation,
                  let existing = try? await messages.conversations().first(where: { $0.isDirect(with: userId) })
            else { throw error }
            return existing.id
        }
    }

    /// Sans ce repli : pour « Nouvelle conversation », qui ne doit pas rouvrir l'ancienne.
    func createDirectConversation(with userId: String) async throws -> String {
        if e2eeV2Messaging.writesEnabled,
           let session = LocalAccountScope.sessionSnapshot(),
           !e2eeV2Messaging.lacksV2Readiness(session) {
            switch await e2eeV2Messaging.create(
                participantIds: [userId], isGroup: false, title: nil, excludesWeb: false
            ) {
            case .created(let conversationId, _):
                return conversationId
            // Une fois la bascule faite, jamais de repli v1 (E2EE-AUTO §7).
            case .failure(let failure) where !E2EEV2ServerGate.autoActive
                && (failure.message == "e2ee-v2-capability-missing" || failure.kind == .activationBlocked):
                E2EEV2MessagingRuntime.traceV2("creation", "fallback_v1", failure)
            case .failure(let failure) where failure.code == "E2EE_DIRECT_CONVERSATION_EXISTS":
                if case .string(let existing)? = failure.details?["conversationId"] { return existing }
                throw E2EEV2MessagingError(String(localized: "La conversation chiffrée n’a pas pu être créée."))
            case .failure(let failure) where MessageRequestLimitError.isLimit(failure):
                // DM-REQ-1 : plafond quotidien de demandes. Jamais rejoué seul ; l'appelant le dit.
                throw MessageRequestLimitError(failure: failure)
            case .failure(let failure):
                throw E2EEV2MessagingError(EncryptedConversationSurfaces.contactFailureText(
                    failure, otherwise: String(localized: "La conversation chiffrée n’a pas pu être créée.")
                ))
            }
        }
        // Après la bascule, le serveur refuse toute création v1 (E2EE-AUTO §7) : le dire
        // plutôt que d'essayer. L'appareil sans clé v2 la prépare à l'ouverture suivante.
        guard !E2EEV2ServerGate.autoActive else {
            throw E2EEV2MessagingError(String(localized: "La conversation chiffrée n’a pas pu être créée."))
        }
        return try await messages.createConversation(participantIds: [userId], title: nil, e2ee: true).conversationId
    }
}

/// Ce que la déconnexion supprimerait de l'iPhone faute d'avoir pu partir.
struct UnsentItems: Equatable, Sendable {
    var messages = 0
    var posts = 0
    var speedtests = 0
    var sites = 0
    var reports = 0
    var trips = 0
    var media = 0

    /// Parmi ceux-ci, ceux qu'aucune file n'enverra seule (refusés, trajet en cours).
    var waitingForMember = 0

    var total: Int { messages + posts + speedtests + sites + reports + trips + media }
    /// « Envoyer d'abord » n'est proposé que si quelque chose peut vraiment partir.
    var canSendFirst: Bool { total > waitingForMember }

    /// Phrase d'avertissement, une ligne par file non vide ; nil quand rien n'attend.
    var warning: String? {
        guard total > 0 else { return nil }
        var lines: [String] = []
        if messages > 0 { lines.append(String(localized: "Messages : \(messages)")) }
        if posts > 0 { lines.append(String(localized: "Publications : \(posts)")) }
        if speedtests > 0 { lines.append(String(localized: "Mesures de débit : \(speedtests)")) }
        if sites > 0 { lines.append(String(localized: "Sites ajoutés : \(sites)")) }
        if reports > 0 { lines.append(String(localized: "Signalements : \(reports)")) }
        if trips > 0 { lines.append(String(localized: "Trajets : \(trips)")) }
        if media > 0 { lines.append(String(localized: "Pièces jointes chiffrées : \(media)")) }
        let intro = String(localized: "Ces éléments ne sont pas encore partis. Ils seront supprimés de cet appareil si tu te déconnectes sans les envoyer.")
        return ([intro] + lines).joined(separator: "\n")
    }
}
