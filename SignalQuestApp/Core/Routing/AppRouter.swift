import Foundation
import Combine

/// Liens vers une publication : chemin web public ou schéma propre à l'app.
/// Le chemin web ne s'ouvre dans l'app que si l'AASA du site le revendique.
enum PostDeepLink {
    static func postID(from url: URL, appOrigin: URL, appScheme: String) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        let id: String
        if components.scheme?.lowercased() == "https",
           components.host?.lowercased() == appOrigin.host?.lowercased(),
           components.port == appOrigin.port,
           parts.count == 2, parts[0] == "posts" {
            id = parts[1]
        } else if components.scheme?.lowercased() == appScheme.lowercased(),
                  components.host?.lowercased() == "post",
                  parts.count == 1 {
            id = parts[0]
        } else {
            return nil
        }
        return isLinkID(id) ? id : nil
    }

    /// Identifiant sûr à reprendre d'un lien : ASCII, chiffres, lettres, `-` et `_`.
    static func isLinkID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 128 &&
            id.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) ||
                ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) ||
                $0 == 45 || $0 == 95 })
    }
}

/// Lien de partage d'une photo de la galerie (`/gallery/<id>`, GALLERY-FILTERS v1 §6).
/// Seul ce chemin est revendiqué par l'AASA : `/gallery` seul reste au navigateur.
enum PhotoDeepLink {
    static func photoID(from url: URL, appOrigin: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil,
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == appOrigin.host?.lowercased(),
              components.port == appOrigin.port else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count == 2, parts[0] == "gallery", PostDeepLink.isLinkID(parts[1]) else { return nil }
        return parts[1]
    }
}

/// Lien vers les statistiques des antennes (`/stats?tab=anfr&territoire=…`, ISED-ANNOUNCE v1 §3) :
/// relatif (ligne de cloche) ou absolu sur le site (lien universel). `territoire` vaut
/// `canada` ou `province:XX` pour le Canada ; l'écran n'a pas de vue par province, il
/// ouvre le Canada. Une autre valeur garde la France, comme le Web.
enum ANFRStatsLink {
    static func market(from link: String?, appOrigin: URL) -> ANFRStatsMarket? {
        guard let link, let components = URLComponents(string: link),
              components.user == nil, components.password == nil,
              components.path == "/stats" else { return nil }
        if components.scheme != nil || components.host != nil {
            guard components.scheme?.lowercased() == "https",
                  components.host?.lowercased() == appOrigin.host?.lowercased(),
                  components.port == appOrigin.port else { return nil }
        }
        let query = components.queryItems ?? []
        guard query.first(where: { $0.name == "tab" })?.value == "anfr" else { return nil }
        let territory = query.first(where: { $0.name == "territoire" })?.value?.lowercased() ?? ""
        return territory == "canada" || territory.hasPrefix("province:") ? .ca : .fr
    }
}

/// Un fichier d'un partage reçu, lu depuis la boîte de dépôt de l'App Group.
struct ShareHandoffAttachment: Equatable, Sendable {
    let data: Data
    let fileName: String
    let uti: String
    let kind: ShareInbox.Kind
}

/// Pièces jointes d'un partage remises à une conversation. Éphémère : à défaut
/// d'une conversation qui la prenne dans la minute, elle ne vaut plus.
struct ShareHandoff: Equatable, Identifiable {
    let id = UUID()
    let conversationId: String
    let attachments: [ShareHandoffAttachment]
    /// Dépôt de la boîte de partage dont vient la remise : la conversation le
    /// supprime une fois le partage repris, pas avant.
    var inboxEntryId: String? = nil
    let createdAt = Date()

    var isFresh: Bool { Date().timeIntervalSince(createdAt) < 60 }

    static func == (lhs: ShareHandoff, rhs: ShareHandoff) -> Bool { lhs.id == rhs.id }
}

/// App-wide navigation coordinator. Push notifications (and, later, universal
/// links) write an intent here; the SwiftUI tree observes it to switch tab and
/// open the relevant content. Keeping routing in one observable object means a
/// notification tap always lands somewhere sensible instead of nowhere.
@MainActor
final class AppRouter: ObservableObject {
    /// Refonte de la navigation du 16/12 : Messages devient un onglet, le Profil passe dans
    /// « ton espace », le tiroir ouvert par l'avatar de l'en-tête (`showsAccountSpace`).
    enum AppTab: String, Hashable { case home, map, speed, community, messages }

    @Published var selectedTab: AppTab {
        // Une route vers un onglet (notification, lien, raccourci) referme « ton espace » :
        // sinon l'onglet choisi resterait caché derrière le tiroir.
        didSet {
            if showsAccountSpace { showsAccountSpace = false }
            // Un résultat de la recherche qui mène à un onglet (carte, conversation) la referme.
            if showsSearch { showsSearch = false }
        }
    }
    /// Recherche unique (lot 3 de la refonte, 16/12) : membres, publications, lieux, sites et
    /// messages, dans une feuille ouverte par la loupe de l'Accueil, de Tester, de Communauté
    /// et du tiroir. Messages garde sa loupe, qui filtre sa liste.
    @Published var showsSearch = false
    /// Onglet retouché alors qu'il était déjà affiché : son écran racine remonte
    /// en tête et s'actualise. Un identifiant neuf à chaque toucher, pour que
    /// deux touchers de suite soient deux signaux.
    struct TabReselection: Equatable {
        let tab: AppTab
        let id = UUID()
    }
    @Published private(set) var tabReselection: TabReselection?
    /// Sélection des barres d'onglets (native et dock). Une barre écrit l'onglet
    /// touché même s'il est déjà affiché : ce toucher devient une re-sélection
    /// au lieu de ne rien faire. Les routes du code écrivent `selectedTab`.
    var tabBarSelection: AppTab {
        get { selectedTab }
        set {
            if newValue == selectedTab { tabReselection = TabReselection(tab: newValue) } else { selectedTab = newValue }
        }
    }
    /// Set to request opening a specific conversation on the Messages tab.
    @Published var openConversationId: String?
    /// Message sur lequel s'ouvre `openConversationId` (messages enregistrés).
    @Published var openMessageId: String?
    /// Message programmé qui n'est pas parti, visé par une alerte. Elle ne nomme pas la conversation :
    /// Messages la demande au serveur.
    @Published var pendingScheduledMessageId: String?
    /// Conversation dont « Messages programmés » s'ouvre, une fois le fil chargé et déverrouillé.
    @Published var openScheduledMessagesIn: String?
    /// Ouvre la liste de l'onglet Messages, même sans conversation ciblée.
    @Published var openMessagesInbox = false
    /// « Ton espace » (profil, relevés, réglages), le tiroir de l'avatar. Les routes qui
    /// menaient à l'ancien onglet Profil l'ouvrent, sans changer d'onglet.
    @Published var showsAccountSpace = false
    /// Set to request opening a specific post on the Feed tab.
    @Published var openPostId: String?
    /// Photo de la galerie ouverte par un lien `/gallery/<id>` ; la galerie du Profil la consomme.
    @Published var openPhotoId: String?
    /// Set to request opening a user profile on the Feed tab (notification de follow).
    @Published var openUserProfileId: String?
    /// Demande d'ami : la liste des amis, où elle s'accepte ; le profil n'a
    /// pas de bouton « Accepter » (SOC-25).
    @Published var openFriendRequests = false
    /// Set to request opening a site sheet on the Map tab (deep link carte).
    @Published var openSiteId: String?
    /// Marché où chercher ce site (favori d'un autre pays) ; nil = marché affiché.
    var openSiteMarket: String?
    /// Opérateur sur lequel ouvrir la fiche (site suivi : son fil est celui de cet opérateur) ; nil = filtre de la carte.
    var openSiteOperator: String?
    /// Message du fil à montrer dans l'onglet Discussion (site suivi, nouveau message).
    var openSiteCommentId: String?
    /// Panne communautaire dont la feuille doit s'ouvrir sur la carte, posée par la page
    /// « Pannes signalées ». L'objet ENTIER et non son identifiant : cette page est paginée sans
    /// tenir compte de l'emprise, donc la carte n'a en général pas chargé la panne demandée et
    /// n'aurait rien à retrouver.
    @Published var openCommunityOutage: CommunityOutage?
    /// Identifiant d'une panne à ouvrir, posé par le tap sur une notification. L'identifiant SEUL
    /// ici, contrairement au champ ci-dessus : un push ne transporte que des chaînes, c'est donc à
    /// la carte d'aller chercher la fiche.
    @Published var openCommunityOutageId: String?
    /// Panne déclarée par un opérateur, visée par une alerte de zone ou d'antenne favorite ; la
    /// carte la cherche dans le flux des pannes.
    @Published var pendingOperatorOutage: OperatorOutageRequest?
    /// Demande d'ouverture DIRECTE du fil de discussion d'un signalement d'antenne
    /// (tap sur une notification `antenna_report_reply`). Consommé par ProfileView,
    /// racine de l'onglet Profil qui héberge « Mes signalements d'antenne ».
    @Published var openAntennaReportId: String?
    /// Signalement « Bugs et idées » à ouvrir (tap sur une notification `bug_*`),
    /// consommé par ProfileView comme les signalements d'antenne.
    @Published var openBugId: String?
    /// Demande E2EE v2 validée issue d'une notification. L'identifiant opaque est
    /// consommé par ProfileView, puis revérifié côté serveur avant toute approbation.
    @Published var openE2EEDeviceApprovalId: String?
    /// Rappel demandé depuis les Récents de Téléphone : la conversation le lance
    /// elle-même, avec ses propres contrôles (chiffrement, participants).
    struct PendingCall: Equatable {
        let conversationId: String
        let video: Bool
        var requestedAt = Date()

        /// Un rappel ne part que dans la minute du geste : jamais plus tard,
        /// à l'ouverture suivante de la conversation.
        var isFresh: Bool { Date().timeIntervalSince(requestedAt) < 60 }
    }
    @Published var pendingCall: PendingCall?
    /// Pièces jointes d'un partage reçu (« Partager vers SignalQuest »), remises à
    /// la conversation choisie : elle les met en attente dans son compositeur.
    /// Le texte, lui, passe par le brouillon de la conversation.
    @Published var pendingShare: ShareHandoff?
    /// Texte et photo d'un partage reçu, que le fil ouvre dans son composer.
    @Published var pendingSharedPost: ComposerSharedContent?
    /// Chaîne v3 d'un QR d'approbation ouvert par son lien universel (v0.4.34).
    @Published var openE2EEApprovalQR: String?
    /// Box Sentinelle à ouvrir (tap sur une notification de coupure). Consommé
    /// par ProfileView : Sentinelle vit sous l'onglet Profil, dans les réglages.
    /// Sans identifiant, l'écran s'ouvre quand même — sur son accueil.
    @Published var openSentinelleTargetId: String?
    @Published var openSentinelle = false
    /// Lien « Réglages de notifications » d'iOS : l'écran Notifications de
    /// l'app, pas les Réglages d'iOS (TRX-21).
    @Published var openNotificationSettings = false
    /// Jeton d'un lien de partage ouvert depuis l'extérieur (lien universel).
    @Published var openSentinelleShareSlug: String?
    /// Écran du Profil ouvert par une notification qui ne vise pas une fiche précise :
    /// photos modérées, badge ou niveau, trajet clos par le serveur, statut de soutien ;
    /// ou les Réglages et leur rubrique Sécurité (codes de secours, contrat 2FA r3.3).
    enum ProfileScreen: String, Identifiable {
        /// `identifications` : « Mes identifications », ouvertes par la revue (identification_review).
        case photos, progression, sessions, subscription, settings, identifications
        var id: String { rawValue }
    }
    @Published var openProfileScreen: ProfileScreen?
    /// Décision de modération à ouvrir (push ou cloche `moderation_decision`, MOD-1) ;
    /// une chaîne vide ouvre la liste. Consommé par le Profil.
    @Published var openModerationDecisionId: String?
    /// Bilan mensuel (notification `recap.ready`, lien `/profile/bilan/{yyyy-mm}`) : le mois
    /// visé, ou une chaîne vide pour le dernier mois clos. Consommé par le Profil.
    @Published var openRecapMonth: String?
    /// Mise à jour ANFR : l'écran ANFR de l'onglet Carte, consommé par la carte.
    @Published var openANFRMap = false
    /// Statistiques des antennes sur un pays (lien `/stats`, annonce ISED), consommées par la carte.
    @Published var openANFRStats: ANFRStatsMarket?
    /// Relevé et zone visés par la notification, lus par la carte ANFR à son ouverture.
    @Published var pendingANFRFocus: ANFRFocus?
    /// Coordonnée à cadrer sur la carte (posée depuis un test de l'historique,
    /// consommée par MapExplorerView une fois l'onglet carte actif).
    @Published var pendingMapFocus: Coordinates?
    /// Ami dont la fiche s'ouvre sur la carte (alerte de partage de position en direct) ;
    /// la carte le cherche parmi les amis vivants et le cadre.
    @Published var pendingLiveFriendId: String?
    /// Session à voir seule sur la carte principale (« Voir le tracé » d'un post
    /// du fil, contrat #958) ; la carte la charge, la cadre et propose d'en sortir.
    @Published var pendingMapSession: MapSessionRequest?
    /// Couche à allumer avec ce cadrage : speedtests et pannes sont éteints par
    /// défaut, « Voir sur la carte » cadrait sur un point invisible (MES-15).
    @Published var pendingMapLayer: MapDisplayItem.Kind?
    /// Demande de présentation du mode Drive Test (posée par l'App Intent F4 ;
    /// consommée par SpeedtestView une fois l'onglet Speed actif).
    @Published var pendingDriveTest = false
    /// Test demandé par Siri, un raccourci ou le contrôle iOS 18 : l'onglet
    /// Tester le propose aussitôt, avec confirmation (MES-34).
    @Published var pendingSpeedtestStart = false
    /// Test demandé dans l'app même (capsule « Lancer un test » de l'Accueil) : le toucher vaut
    /// accord, Tester lance la mesure sans la confirmation des demandes extérieures.
    @Published var pendingSpeedtestStartInApp = false
    /// Demandes du clavier de l'iPad (⌘N, ⌘⇧N, ⌘F, ⌘K), consommées par
    /// l'écran concerné quand il s'affiche.
    @Published var openNewConversation = false
    /// Demandes de message (DM-REQ-1) : la messagerie s'ouvre sur l'écran des demandes, jamais sur une conversation.
    @Published var openMessageRequests = false
    @Published var openPostComposer = false
    /// Profil › Enregistrés : Communauté s'ouvre sur ses publications enregistrées.
    @Published var openSavedPosts = false
    @Published var focusMapSearch = false
    @Published var showsCommandPalette = false
    /// Masque le dock flottant (conversation ouverte : le composer prend le bas).
    /// Posé par les écrans plein-bas (ConversationDetailView) à l'apparition.
    @Published var isDockHidden = false
    /// Masquage du dock SignalQuest au défilement. Porté sans `@Published` : seul
    /// le dock l'observe, le routeur ne republie pas à chaque image (IOS-062).
    let dockScroll = SQDockScroll()
    /// Glissé d'ouverture de « ton espace » depuis le bord gauche (`SQAccountSpaceSwipe`).
    let accountSpaceSwipe = SQAccountSpaceSwipe()
    /// Pilules d'action des onglets, dessinées avec la barre (`SQTabActionHost`).
    let tabActions = SQTabActionRegistry()
    /// Vrai quand aucune racine d'onglet n'est à l'écran (écran poussé) : la
    /// tab bar native s'y redéploie et ne s'y rétracte pas.
    @Published private(set) var isDockMinimizeSuspended = false
    private var visibleDockRoots = Set<ObjectIdentifier>()

    /// Tenu par les racines d'onglet (`sqDockAutoMinimize`) : un ensemble
    /// plutôt qu'un booléen, l'ordre apparition/disparition d'un changement
    /// d'onglet n'étant pas garanti.
    func setDockRoot(_ id: ObjectIdentifier, visible: Bool) {
        if visible {
            visibleDockRoots.insert(id)
        } else {
            visibleDockRoots.remove(id)
        }
        let suspended = visibleDockRoots.isEmpty
        if isDockMinimizeSuspended != suspended { isDockMinimizeSuspended = suspended }
    }

    /// Une destination reçue de l'extérieur garde la priorité sur le choix
    /// générique de fin d'introduction, notamment après une connexion.
    var hasPendingContentRoute: Bool {
        openConversationId != nil || openMessagesInbox || openMessageRequests || openPostId != nil || openPhotoId != nil
            || openUserProfileId != nil || openSiteId != nil || openCommunityOutage != nil
            || openCommunityOutageId != nil || pendingOperatorOutage != nil || openAntennaReportId != nil || openBugId != nil
            || openE2EEDeviceApprovalId != nil || openE2EEApprovalQR != nil
            || openSentinelleTargetId != nil || openFriendRequests
            || openSentinelle || openSentinelleShareSlug != nil || openNotificationSettings
            || openProfileScreen != nil || openModerationDecisionId != nil || openANFRMap || openANFRStats != nil
            || pendingMapFocus != nil || pendingLiveFriendId != nil || pendingMapSession != nil || pendingDriveTest || pendingSpeedtestStart
            || pendingSpeedtestStartInApp
            || pendingShare != nil || pendingSharedPost != nil || pendingScheduledMessageId != nil
    }

    @discardableResult
    func routeFromOnboarding(to destination: OnboardingEntryDestination) -> Bool {
        guard !hasPendingContentRoute else { return false }
        selectedTab = destination == .map ? .map : .speed
        return true
    }

    /// Le preview invité consomme l'intention de présentation, tout en gardant
    /// l'onglet choisi pour l'arrivée dans MainTabView après connexion.
    func acknowledgeOnboardingGuest(_ lease: OnboardingGuestLease) -> Bool {
        guard !hasPendingContentRoute, lease.acknowledge() else { return false }
        selectedTab = lease.request.destination == .map ? .map : .speed
        return true
    }

    init() {
        // Tous les drapeaux passent par AppEnvironment : en Release ce sont des
        // constantes `false`, donc l'onglet initial est toujours `.home` et
        // aucun argument de lancement ne peut détourner la navigation.
        if let qaTab = Self.qaInitialTab(
            profile: AppEnvironment.startsOnProfileQA,
            community: AppEnvironment.startsOnCommunityQA
        ) {
            selectedTab = qaTab
        } else if AppEnvironment.runsSpeedtestQA || AppEnvironment.showsSpeedtestSharePreviewQA {
            selectedTab = .speed
        } else if AppEnvironment.startsOnMap
                    || AppEnvironment.usesDemoPhotos
                    || AppEnvironment.usesDemoFriends
                    || AppEnvironment.opensMapLayers
                    || AppEnvironment.opensAntennaSheet {
            selectedTab = .map
        } else if AppEnvironment.opensMessagesTab {
            selectedTab = .messages
        } else if AppEnvironment.opensANFRMap ||
                    AppEnvironment.opensANFRStats {
            // Les écrans ANFR ont quitté le menu Profil pour l'onglet Carte,
            // où l'on va naturellement chercher une carte d'antennes.
            selectedTab = .map
        } else {
            selectedTab = .home
        }
        if AppEnvironment.startsOnProfileQA { showsAccountSpace = true }
    }

    /// Ouvre « ton espace » (le bouton « Se connecter » d'un invité y mène aussi).
    func openAccountSpace() {
        showsAccountSpace = true
    }

    /// Ouvre la recherche unique, par-dessus l'onglet affiché ; referme le tiroir.
    func openSearch() {
        showsAccountSpace = false
        showsSearch = true
    }

    /// Sélection initiale réservée aux parcours UI Debug. Gardée pure pour que
    /// la priorité des deux arguments soit testable sans modifier ProcessInfo.
    /// L'ancien onglet Profil est devenu « ton espace » : un départ sur le Profil se fait
    /// sur l'Accueil, tiroir ouvert (`showsAccountSpace`, posé par `init`).
    static func qaInitialTab(profile: Bool, community: Bool) -> AppTab? {
        if profile { return .home }
        if community { return .community }
        return nil
    }

    /// Routes from an already-parsed APNs payload. The caller extracts the fields
    /// off the (non-Sendable) `userInfo` dictionary so only `String?` values cross
    /// the actor boundary. The backend uses Firebase-style payloads, so callers
    /// look identifiers up under both camelCase and snake_case.
    func handle(
        type rawType: String?,
        conversationId: String?,
        postId: String?,
        userId: String? = nil,
        siteId: String? = nil,
        reportId: String? = nil,
        targetId: String? = nil,
        outageId: String? = nil,
        e2eeDeviceApprovalId: String? = nil,
        bugId: String? = nil,
        anfrFocus: ANFRFocus? = nil,
        market: String? = nil,
        operatorKey: String? = nil,
        commentId: String? = nil,
        month: String? = nil,
        decisionId: String? = nil,
        outagePosition: Coordinates? = nil,
        messageId: String? = nil,
        scheduledId: String? = nil
    ) {
        switch rawType?.lowercased() {
        // Bilan mensuel prêt (contrat Abonnements v1.20 §3) : le Bilan du mois porté.
        case "recap.ready":
            route(toRecap: month)
        // Types réellement émis par le serveur : préfixés `message_*` et
        // `social_*` (confirmé le 30/09) ; les noms nus restent pour les
        // anciennes notifications.
        case "message", "conversation", "call", "dm", "e2ee_v2_envelope", "message_new":
            route(toConversation: conversationId)
        // Mention ou réaction, et rappel : la conversation, au message visé quand il est connu.
        case "message_reaction", "message_mention", "message_reminder":
            route(toConversation: conversationId, messageId: messageId)
        // Message programmé chiffré, à reprendre ou perdu : la page des programmés de sa conversation.
        case "scheduled_message_attention":
            route(toScheduledMessage: scheduledId)
        // Demande de message (DM-REQ-1) : l'écran des demandes. La charge ne porte pas de
        // `conversationId` et, s'il y en avait un, il ne doit pas ouvrir le fil : répondre vaudrait acceptation.
        case "message_request":
            routeToMessageRequests()
        // Réaction ou mention sur un MESSAGE : elle porte sa conversation, pas
        // un post ; elle ouvrait le fil sur rien (SOC-25).
        case "reaction" where conversationId != nil && postId == nil:
            route(toConversation: conversationId, messageId: messageId)
        case "mention" where conversationId != nil && postId == nil:
            route(toConversation: conversationId, messageId: messageId)
        // Mention dans une story : ni post ni story dans la charge, seulement
        // le lien du fil ; le rail des stories est en tête de Communauté.
        case "social_mention" where postId == nil:
            selectedTab = .community
        case "post", "reaction", "comment", "like", "favorite", "repost", "mention",
             "social_reaction", "social_comment", "social_repost", "social_mention",
             // Cloche d'un profil suivi (SOCIAL-BELL-1) : le post annoncé, d'origine pour une republication.
             "social_followed_post", "social_followed_repost", "social_followed_activity":
            route(toPost: postId)
        // Pas d'écran dédié aux stories : leur rail est en tête de Communauté.
        case "story":
            selectedTab = .community
        case "friend_request":
            selectedTab = .messages
            openFriendRequests = true
        case "follow", "friend", "profile", "social_follow", "friend_accepted":
            route(toUserProfile: userId)
        case "antenna_report_reply", "antenna_report", "site_report":
            route(toAntennaReport: reportId)
        // Bugs et idées : statut, réponse, commentaire de l'équipe ou récompense,
        // tous avec `bugId`. Avant ce cas, le repli ne savait rien en faire.
        // `new_bug` va aux administrateurs : ProfileView leur ouvre la fiche Admin.
        case "bug_status_change", "bug_response", "bug_comment", "bug_resolved_reward", "new_bug":
            route(toBug: bugId)
        // Antenne proche d'un lieu : le site, dans son marché quand la charge le donne.
        case "site", "antenna", "validation", "zone_new_antenna", "zone_antenna_upgrade":
            route(toSite: siteId, market: market)
        // Panne d'opérateur sur une antenne favorite ou près d'un lieu : la PANNE. Son code arrive
        // sous `siteId` ou `antennaId` (push) et `codeSiteOp` (centre de notifications).
        case "favorite_antenna_issue", "zone_antenna_issue":
            route(toOperatorOutage: OperatorOutageRequest(
                codeSiteOp: siteId, operatorKey: operatorKey, market: market, position: outagePosition
            ))
        // Site suivi (message, activation, nouvelle bande, panne confirmée) : la charge porte
        // son marché, sans lequel un site hors de France ne se retrouve pas, et l'opérateur
        // suivi : sur un support partagé, la fiche ouverte sur un autre montrait un autre fil.
        // Réponse à son message dans le fil d'un site (site-thread-v2, Q5) : la discussion, sur la réponse.
        case "site_follow", "site_thread_reply":
            route(toSite: siteId, market: market, operatorKey: operatorKey, commentId: commentId)
        case "anfr_update":
            selectedTab = .map
            // Sans relevé ni zone dans la charge, l'écran s'ouvre comme avant.
            pendingANFRFocus = anfrFocus
            openANFRMap = true
        // Carte ANFR mensuelle (ANFR-MONTHLY §7) : la même carte, sans relevé visé ;
        // `publishedAt` date le ZIP mensuel, pas un relevé hebdomadaire.
        case "anfr_map_update":
            selectedTab = .map
            pendingANFRFocus = nil
            openANFRMap = true
        // Nouvel extrait ISED (ISED-ANNOUNCE v1) : les statistiques sur le Canada.
        case "ised_map_update":
            route(toANFRStats: .ca)
        // Retiré d'un groupe : la boîte de réception, pas une conversation devenue illisible.
        case "group_member_removed":
            route(toConversation: nil)
        // Modération sans écran iOS : le centre de notifications ouvre la page
        // d'administration du site ; jamais la conversation d'un autre membre.
        case "message_report", "photo_reported", "photo_appeal", "moderation_appeal":
            break
        // Décision de modération ou issue d'un recours (MOD-1) : la décision elle-même. La charge
        // ne porte que `decisionId` ; le repli plus bas n'aurait rien ouvert.
        case "moderation_decision":
            route(toModerationDecision: decisionId)
        // Photo approuvée, masquée ou retirée, avertissement : la page Photos.
        case "improvement", "status_change", "photo_comment", "photo_like", "photo_mention", "photo_reply":
            route(toProfileScreen: .photos)
        case "badge", "badge_unlocked", "badge_earned", "level_up", "streak_milestone":
            route(toProfileScreen: .progression)
        // Trajet clos par le serveur : les enregistrements, le plus récent en tête.
        case "coverage_session_auto_closed":
            route(toProfileScreen: .sessions)
        case "supporter_granted":
            route(toProfileScreen: .subscription)
        // Revue des identifications (contrat identification-review-apps-v1 §3) : « Mes identifications »,
        // qui s'ouvre sur « À vérifier » s'il reste un dossier. La charge ne porte aucun identifiant.
        case "identification_review":
            route(toProfileScreen: .identifications)
        // Panne communautaire : le fan-out serveur (`lib/outages/fanout.ts`) envoie
        // `type: "community_outage"`, `outageId` et `siteId: outage.targetId`.
        // Le cas était déjà servi par le repli plus bas, mais par accident : ce
        // repli teste `reportId` puis `conversationId` avant `siteId`, et une clé
        // ajoutée au payload le détournerait sans qu'on s'en aperçoive.
        case "community_outage":
            route(toCommunityOutageId: outageId, fallbackSiteId: siteId, market: market)
        // Partage de position en direct : la carte quand l'ami est connu. La demande se traite dans
        // la conversation qui la porte (le bouton Accepter y est) ; sans ami connu, c'est aussi
        // elle qui montre la position et le bouton « Arrêter » (le serveur n'envoie pas `userId`).
        case let type? where type.hasPrefix("live_share_"):
            if type == "live_share_request" || userId == nil, conversationId != nil {
                route(toConversation: conversationId)
            } else {
                route(toLiveFriend: userId)
            }
        // Notification d'essai, ou fin d'un appel : rien à ouvrir.
        case "test_push", "call_cancelled", "call_rejected":
            break
        case "sentinelle", "sentinelle_incident", "sentinelle_follower":
            route(toSentinelle: targetId)
        case "e2ee_v2_device_approval":
            route(toE2EEDeviceApproval: e2eeDeviceApprovalId)
        default:
            if reportId != nil {
                route(toAntennaReport: reportId)
            } else if conversationId != nil {
                route(toConversation: conversationId)
            } else if postId != nil {
                route(toPost: postId)
            } else if userId != nil {
                route(toUserProfile: userId)
            } else if siteId != nil {
                route(toSite: siteId, market: market)
            }
        }
    }

    /// Une alerte de coupure doit mener à LA box concernée : quand on en
    /// surveille plusieurs, un écran d'accueil oblige à chercher laquelle.
    func route(toSentinelle id: String?) {
        showsAccountSpace = true
        openSentinelleTargetId = id
        openSentinelle = true
    }

    /// Test demandé hors de l'app (Siri, raccourci, contrôle iOS 18).
    func route(toANFRStats market: ANFRStatsMarket) {
        selectedTab = .map
        openANFRStats = market
    }

    func requestSpeedtestStart() {
        selectedTab = .speed
        pendingSpeedtestStart = true
    }

    /// La capsule de l'Accueil : Tester s'ouvre et mesure aussitôt.
    func requestSpeedtestStartInApp() {
        selectedTab = .speed
        pendingSpeedtestStartInApp = true
    }

    /// Drive Test demandé depuis le clavier de l'iPad ou la palette ⌘K.
    func requestDriveTest() {
        selectedTab = .speed
        pendingDriveTest = true
    }

    /// Préférences de notifications de l'app, depuis les Réglages d'iOS (TRX-21).
    func routeToNotificationSettings() {
        showsAccountSpace = true
        openNotificationSettings = true
    }

    /// Un lien de partage reçu par message ouvre la box, pas Safari.
    func route(toSentinelleShare slug: String) {
        showsAccountSpace = true
        openSentinelleShareSlug = slug
    }

    /// Notification d'une demande de message : l'écran « Demandes de message ».
    func routeToMessageRequests() {
        selectedTab = .messages
        openMessagesInbox = true
        openMessageRequests = true
    }

    func route(toConversation id: String?) {
        selectedTab = .messages
        openMessagesInbox = true
        if let id { openConversationId = id }
    }

    func route(toConversation id: String?, messageId: String?) {
        if id != nil { openMessageId = messageId }
        route(toConversation: id)
    }

    /// Sans identifiant exploitable (il part dans une adresse), la liste des conversations.
    func route(toScheduledMessage id: String?) {
        route(toConversation: nil)
        guard let id, id.range(of: "^[A-Za-z0-9_-]{1,128}$", options: .regularExpression) != nil else { return }
        pendingScheduledMessageId = id
    }

    func route(toCallBack conversationId: String, video: Bool) {
        route(toConversation: conversationId)
        pendingCall = PendingCall(conversationId: conversationId, video: video)
    }

    func route(toPost id: String?) {
        selectedTab = .community
        if let id { openPostId = id }
    }

    /// Lien `/gallery/<id>` : la galerie du Profil, puis la fiche de la photo.
    func route(toPhoto id: String) {
        openPhotoId = id
        route(toProfileScreen: .photos)
    }

    func route(toUserProfile id: String?) {
        selectedTab = .community
        if let id { openUserProfileId = id }
    }

    /// Alerte de partage de position : la carte, sur la fiche de l'ami quand son identifiant est connu.
    func route(toLiveFriend id: String?) {
        selectedTab = .map
        if let id, !id.isEmpty { pendingLiveFriendId = id }
    }

    func route(toMapSession id: String, title: String? = nil) {
        guard !id.isEmpty else { return }
        selectedTab = .map
        pendingMapSession = MapSessionRequest(id: id, title: title)
    }

    func route(toSite id: String?, market: String? = nil, operatorKey: String? = nil, commentId: String? = nil) {
        selectedTab = .map
        guard let id else { return }
        // Posés avant l'identifiant, que la carte observe.
        openSiteMarket = market
        openSiteOperator = operatorKey
        openSiteCommentId = commentId
        openSiteId = id
    }

    /// Une ligne de « Pannes signalées » renvoie à la carte, cadrée sur le site, feuille ouverte.
    ///
    /// La feuille de PANNE et non la fiche antenne : « une cible = une destination », et c'est la
    /// panne qu'on vient de lire dans la liste. Le cadrage passe par `pendingMapFocus` plutôt que
    /// par `openSiteId` pour deux raisons : une panne peut viser un `targetKind = "geo"`, c'est-à-
    /// dire un pylône hors référentiel dont aucun `siteId` n'est cherchable ; et la panne porte
    /// déjà sa position, ce qui évite l'aller-retour de recherche d'antenne.
    func route(toCommunityOutage outage: CommunityOutage) {
        selectedTab = .map
        openCommunityOutage = outage
        // Une position à (0, 0) est le repli du décodeur, pas un lieu : cadrer dessus enverrait la
        // carte au large du golfe de Guinée. La feuille, elle, s'ouvre quand même.
        if outage.latitude != 0 || outage.longitude != 0 {
            pendingMapFocus = Coordinates(latitude: outage.latitude, longitude: outage.longitude)
            pendingMapLayer = .outage
        }
    }

    /// Tap sur une notification de panne : la feuille de PANNE, pas la fiche antenne.
    ///
    /// La notification parle d'une panne précise — « Panne confirmée sur… », « Rétabli sur… » — et
    /// c'est elle qu'on vient lire ; ouvrir la fiche du site obligerait à la retrouver dedans, et
    /// une notification de rétablissement n'y figurerait même plus (la fiche ne montre que les
    /// pannes ouvertes). Sans `outageId` — un payload plus ancien — on retombe sur le site, qui
    /// reste mieux que rien.
    func route(toCommunityOutageId id: String?, fallbackSiteId siteId: String?, market: String? = nil) {
        guard let id, !id.isEmpty else {
            route(toSite: siteId, market: market)
            return
        }
        selectedTab = .map
        openCommunityOutageId = id
    }

    /// Alerte d'une panne d'opérateur : la carte cadrée sur le site (à défaut sur la zone), pannes
    /// affichées ; la carte ouvre ensuite la panne si l'opérateur la déclare encore.
    func route(toOperatorOutage request: OperatorOutageRequest) {
        selectedTab = .map
        if let position = request.position {
            pendingMapFocus = position
            pendingMapLayer = .outage
        }
        if request.codeSiteOp != nil { pendingOperatorOutage = request }
    }

    func route(toAntennaReport id: String?) {
        showsAccountSpace = true
        if let id { openAntennaReportId = id }
    }

    func route(toProfileScreen screen: ProfileScreen) {
        showsAccountSpace = true
        openProfileScreen = screen
    }

    /// Sans identifiant lisible, la liste des décisions.
    func route(toModerationDecision id: String?) {
        showsAccountSpace = true
        openModerationDecisionId = id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Un mois mal formé ou absent ouvre le dernier mois clos.
    func route(toRecap month: String?) {
        showsAccountSpace = true
        openRecapMonth = month.flatMap { MonthlyRecapLink.isMonth($0) ? $0 : nil } ?? ""
    }

    func route(toBug id: String?) {
        showsAccountSpace = true
        if let id, !id.isEmpty { openBugId = id }
    }

    func route(toE2EEDeviceApproval id: String?) {
        guard let id, !id.isEmpty else { return }
        showsAccountSpace = true
        openE2EEDeviceApprovalId = id
    }

    func route(toE2EEApprovalQR payload: String) {
        showsAccountSpace = true
        openE2EEApprovalQR = payload
    }
}

/// Session demandée par le fil : son identifiant et, s'il est servi, le titre du post.
struct MapSessionRequest: Equatable {
    let id: String
    let title: String?
}
