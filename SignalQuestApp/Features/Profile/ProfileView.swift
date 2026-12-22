import SwiftUI

/// Enveloppe `Identifiable` autour d'un identifiant de signalement, pour piloter
/// une `.sheet(item:)` sur deep link (l'`id` `String` seul n'est pas `Identifiable`).
struct AntennaReportDeepLink: Identifiable {
    let id: String
}

/// Sans identifiant de box, on ouvre quand même Sentinelle : une alerte de
/// coupure doit mener à l'écran, même si le payload est incomplet.
struct SentinelleDeepLink: Identifiable {
    let id: String
    var targetId: String? { id.isEmpty ? nil : id }
}

/// Demande d'approbation E2EE v2 issue d'un push validé localement. Le détail
/// complet est toujours relu sur le serveur avant d'être présenté à l'utilisateur.
struct E2EEDeviceApprovalDeepLink: Identifiable {
    let id: String
}

/// QR d'approbation ouvert par le lien universel ; `id` est la chaîne v3.
struct E2EEApprovalQRDeepLink: Identifiable {
    let id: String
}

/// Profil Halo : en-tête compact (photo, nom, @, « Modifier »), points, tests,
/// validations et niveau sur une carte, tuiles Récompenses / Classements avec
/// ce qui t'attend, sections en petites capitales, déconnexion en ligne rouge
/// et version en pied. Header custom scrollable (pas de titre nav système).
struct ProfileView: View {
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var session: AuthSessionViewModel
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var versionPolicy: VersionPolicyService
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    /// Le pied se cale sur le dock de la page restée à droite (voir `profileFooter`).
    @Environment(\.sqUsesLiquidGlass) private var usesGlass
    @Environment(\.sqScreenBottomInset) private var screenBottomInset
    let user: AuthUser
    /// Écrans nourris par l'app Android, montrés seulement avec des données.
    @StateObject private var androidPresence: AndroidDataPresence
    @State private var showEdit = false
    /// Écran poussé depuis le Profil (une ligne du menu, une tuile, « À faire »).
    @State private var pushed: ProfileDestination?
    /// Dans « ton espace » : un écran poussé fait couvrir au tiroir toute la largeur.
    @Environment(\.sqAccountSpaceExpanded) private var accountSpaceExpanded

    /// Note l'écran demandé pour la sonde de gel (iOS 16), avant tout rendu.
    private func push(_ destination: ProfileDestination) {
        MainThreadHangProbe.mark("profile.push.\(destination)")
        // L'écran arrive en plein écran d'un seul glissement (Réglages s'ouvrait d'abord étroit, puis en
        // grand une seconde plus tard, retour d'Alexandre du 17/12). UIKit fige la largeur d'un écran
        // pendant sa transition : le tiroir s'élargit donc d'un coup, sans animation, et l'écran n'est
        // poussé qu'à l'image suivante, dans la pleine largeur.
        guard let expanded = accountSpaceExpanded, !expanded.wrappedValue else {
            pushed = destination
            return
        }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { expanded.wrappedValue = true }
        DispatchQueue.main.async { pushed = destination }
    }
    /// Choix du nom d'utilisateur depuis l'en-tête quand le compte n'en a pas encore.
    @State private var showHandleSheet = false
    @State private var stats: UserStats?
    @State private var statsError: String?
    @State private var progression: GamificationProfile?
    /// « À faire » de l'espace personnel (plan 3, vague 2).
    @State private var overview: UserOverview?
    /// Rang de la semaine parmi les amis, sous la tuile Classements (même
    /// source que le module « Ta semaine » de l'Accueil).
    @State private var weekRank: Int?
    /// Signalements « Bugs et idées » où l'équipe a bougé depuis la dernière lecture.
    @State private var unseenBugReplies = 0
    /// Fil de signalement à ouvrir en sheet (tap sur une notification
    /// `antenna_report_reply`), résolu depuis `router.openAntennaReportId`.
    @State private var deepLinkReport: AntennaReportDeepLink?
    /// Signalement « Bugs et idées » à ouvrir en sheet (notification `bug_*`).
    @State private var deepLinkBug: AntennaReportDeepLink?
    @State private var deepLinkScreen: AppRouter.ProfileScreen?
    /// Décision de modération ouverte par un push ou la cloche ; `id` vide = la liste.
    @State private var deepLinkModeration: AntennaReportDeepLink?
    /// Écran Sentinelle à ouvrir en sheet (tap sur une notification de coupure).
    @State private var deepLinkSentinelle: SentinelleDeepLink?
    /// Box partagée ouverte depuis un lien universel.
    @State private var deepLinkShare: SentinelleDeepLink?
    /// Nouvel appareil à examiner après un tap sur une notification E2EE v2.
    @State private var deepLinkE2EEApproval: E2EEDeviceApprovalDeepLink?
    @State private var deepLinkE2EEApprovalQR: E2EEApprovalQRDeepLink?
    /// Écran Notifications ouvert depuis les Réglages d'iOS (TRX-21).
    @State private var showNotificationSettings = false
    /// La déconnexion se confirme : un appui accidentel coupait la session (TRX-31).
    @State private var confirmLogout = false
    /// Ce que la déconnexion supprimerait de l'appareil faute d'être parti, relevé à l'ouverture de la confirmation.
    @State private var unsent = UnsentItems()
    /// « Envoyer d'abord » vide les files avant de redemander la confirmation.
    @State private var isSendingFirst = false
    /// `logout()` enchaîne plusieurs appels réseau : sans état d'attente, l'action semblait ignorée et pouvait être relancée.
    @State private var isLoggingOut = false
    /// Bilan mensuel : rangée Premium, carte gratuite ou rien (D20).
    @State private var recapEntry: MonthlyRecapEntryState = .hidden
    /// Palier de confiance REP-1 ; nil tant qu'il n'est pas lu, ou si la route échoue.
    @State private var reputation: MyReputation?
    @State private var showReputation = false

    init(user: AuthUser) {
        self.user = user
        _androidPresence = StateObject(wrappedValue: AndroidDataPresence(ownerScope: "user:\(user.id)"))
        // Les dernières valeurs de CE compte : le tiroir rouvert ne repart pas de zéro (ACC-8).
        if let kept = ProfileSnapshotCache.shared.snapshot(for: user.id) {
            _stats = State(initialValue: kept.stats)
            _progression = State(initialValue: kept.progression)
            _weekRank = State(initialValue: kept.weekRank)
            _reputation = State(initialValue: kept.reputation)
            _overview = State(initialValue: kept.overview)
            _unseenBugReplies = State(initialValue: kept.unseenBugReplies)
        }
    }

    private var profileList: some View {
        ScrollView {
            VStack(spacing: SQSpace.md) {
                profileHeader
                    .sqFadeUp()
                if user.isEmailVerificationPending {
                    EmailVerificationCard(userID: user.id, email: user.email)
                }
                if stats == nil, levelProgress == nil, let statsError {
                    ErrorStateView(title: "Stats indisponibles", message: statsError) {
                        Task { await loadStats(force: true) }
                    }
                        .sqFadeUp()
                }
                // REP-1 : les limites d'un nouveau compte, juste sous le palier qui les lève.
                if let limits = reputation?.newAccount {
                    ReputationFirstDaysCard(limits: limits)
                }

                // Le bilan du mois, sous le niveau ; la progression a rejoint sa section (16/12).
                recapEntryView
                    .background(MonthlyRecapEntryLoader(store: services.entitlements, service: services.monthlyRecap,
                                                        state: $recapEntry))

                // Pas de sqFadeUp sur le menu : plus haut que le viewport, la
                // scrollTransition ne l'amène jamais à l'identité → il resterait
                // estompé en permanence tant qu'on ne scrolle pas.
                menuCard

                logoutCard

                Text(verbatim: Self.versionLine)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.ink2)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("profile.version")
            }
            .padding(.horizontal, SQSpace.lg)
            .padding(.top, SQSpace.sm)
            .padding(.bottom, SQSpace.xl)
            .sqReadableWidth()
        }
    }

    var body: some View {
        let _ = SQRenderProbe.hit("profile")
        // Le pied possède sa propre ligne, y compris quand son fond laisse
        // voir le verre. Aucune destination ne peut défiler sous ses commandes.
        // La liste s'estompe juste au-dessus, comme dans le tiroir de Claude : un
        // masque, pas un aplat, pour rester juste sur le papier comme sur le verre.
        VStack(spacing: 0) {
            profileList
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                            .frame(height: SQSpace.xl)
                    }
                }
            profileFooter
        }
        // Push par état, comme Accueil et Communauté : sous iOS 16.7, tout
        // NavigationLink du Profil (par valeur comme par closure) gelait l'app,
        // alors que les boutons à feuille et les pushes programmatiques des
        // autres onglets répondaient.
        .profileDestinationCompat($pushed) { shown in
            let _ = SQRenderProbe.hit("profile.destination")
            destination(for: shown)
                .onAppear { MainThreadHangProbe.mark("profile.shown.\(shown)") }
        }
        .onChangeCompat(of: pushed != nil) { _, deep in
            accountSpaceExpanded?.wrappedValue = deep
        }
        // Pas de `sqDockAutoMinimize` : le Profil vit dans « ton espace », sans dock ; faire
        // défiler sa liste réduisait le dock de la page restée derrière (relecture du 17/12).
        .toolbar(.hidden, for: .navigationBar)
        .signalQuestBackground()
        .sqPresent(isPresented: $showEdit) {
            EditProfileView(user: user)
        }
        .sqPresent(isPresented: $showHandleSheet) {
            ChooseHandleSheet(onSuccess: { _ in Task { await session.refreshUser() } })
        }
        // Deep link « antenna_report_reply » : ouvre DIRECTEMENT le fil du bon
        // signalement, en sheet (l'onglet Profil héberge « Mes signalements »).
        .sqPresent(item: $deepLinkReport) { link in
            NavigationStack {
                AntennaReportThreadView(
                    service: services.antennaReports,
                    reportId: link.id,
                    onClose: { deepLinkReport = nil }
                )
            }
        }
        .sqPresent(item: $deepLinkBug) { link in
            NavigationStack {
                // Un administrateur suit tous les bugs depuis l'espace Admin : la vue de
                // l'auteur ne distingue pas les notes internes, que le serveur lui sert aussi.
                if case .authenticated(let user) = session.state, user.role == "admin" {
                    AdminBugDetailView(service: services.adminBugs, bugId: link.id,
                                       onClose: { deepLinkBug = nil })
                } else {
                    BugReportDetailView(service: services.bugReports, reportId: link.id,
                                        onClose: { deepLinkBug = nil })
                }
            }
        }
        .sqPresent(item: $deepLinkModeration) { link in
            NavigationStack {
                if link.id.isEmpty {
                    ModerationDecisionsView(service: services.moderationDecisions)
                } else {
                    ModerationDecisionDetailView(service: services.moderationDecisions, decisionId: link.id,
                                                 onClose: { deepLinkModeration = nil })
                }
            }
        }
        // Notification sans fiche précise : l'écran du Profil qui en parle.
        .sqPresent(item: $deepLinkScreen) { screen in
            NavigationStack {
                switch screen {
                case .photos: PhotosView(service: services.photos)
                case .progression: GamificationView(service: services.gamification)
                case .sessions: SessionsListView(service: services.sessions)
                case .subscription: PaywallView(store: services.entitlements, entryPoint: .profile)
                case .settings: SettingsView(userService: services.users, authService: services.auth)
                case .identifications: MyIdentificationsView(service: services.identify)
                }
            }
        }
        // Sentinelle vit dans les réglages, eux-mêmes sous l'onglet Profil : une
        // sheet évite d'avoir à dérouler cette pile pour arriver à la box.
        .sqPresent(item: $deepLinkSentinelle) { link in
            NavigationStack {
                SentinelleView(service: services.sentinelle, initialTargetId: link.targetId)
                    // Ouverte par un lien : sans « Fermer », seul le glissement en
                    // sortait (AF-PROF-03).
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Fermer") { deepLinkSentinelle = nil }
                        }
                    }
            }
        }
        .sqPresent(item: $deepLinkShare) { link in
            NavigationStack {
                // La page Sentinelle habituelle, avec le jeton : l'écran dédié
                // a été retiré, son contenu a sa place dans la liste.
                SentinelleView(service: services.sentinelle, initialShareSlug: link.id)
                    // Ouverte par un lien : sans « Fermer », seul le glissement en
                    // sortait (AF-PROF-03).
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Fermer") { deepLinkShare = nil }
                        }
                    }
            }
        }
        .sqPresent(item: $deepLinkE2EEApproval) { _ in
            NavigationStack {
                // E2EE-REVOKE-SYNC r1 (choix d'Alexandre, 09/11) : un ancien lien
                // d'approbation v2 ouvre les appareils du journal ; plus aucun
                // chemin n'appelle la révocation ni la réinitialisation v2.
                E2EEAutoDevicesView(api: services.api)
                    // Ouverte par un lien : sans « Fermer », seul le glissement en
                    // sortait (AF-PROF-03).
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Fermer") { deepLinkE2EEApproval = nil }
                        }
                    }
            }
        }
        .sqPresent(item: $deepLinkE2EEApprovalQR) { _ in
            NavigationStack {
                // E2EE-REVOKE-SYNC r1 (choix d'Alexandre, 09/11) : un ancien lien
                // d'approbation v2 ouvre les appareils du journal ; plus aucun
                // chemin n'appelle la révocation ni la réinitialisation v2.
                E2EEAutoDevicesView(api: services.api)
                    // Ouverte par un lien : sans « Fermer », seul le glissement en
                    // sortait (AF-PROF-03).
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Fermer") { deepLinkE2EEApprovalQR = nil }
                        }
                    }
            }
        }
        .sqPresent(isPresented: $showNotificationSettings) {
            NavigationStack {
                NotificationSettingsView(userService: services.users)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("OK") { showNotificationSettings = false }
                        }
                    }
            }
        }
        .onAppear {
            // Un tiroir qui s'ouvre montre sa racine, à sa largeur de tiroir : il ne garde jamais
            // l'élargissement d'un écran poussé avant sa fermeture (17/12).
            accountSpaceExpanded?.wrappedValue = pushed != nil
            consumeAntennaReportDeepLink()
            consumeBugDeepLink()
            consumeScreenDeepLink()
            consumeModerationDeepLink()
            consumeSentinelleDeepLink()
            consumeShareDeepLink()
            consumeE2EEApprovalDeepLink()
            consumeE2EEApprovalQRDeepLink()
            consumeNotificationSettingsDeepLink()
            consumeRecapDeepLink()
        }
        .onChangeCompat(of: router.openNotificationSettings) { _, _ in consumeNotificationSettingsDeepLink() }
        .onChangeCompat(of: router.openRecapMonth) { _, _ in consumeRecapDeepLink() }
        .onChangeCompat(of: router.openSentinelleShareSlug) { _, _ in consumeShareDeepLink() }
        .onChangeCompat(of: router.openAntennaReportId) { _, _ in consumeAntennaReportDeepLink() }
        .onChangeCompat(of: router.openBugId) { _, _ in consumeBugDeepLink() }
        .onChangeCompat(of: router.openProfileScreen) { _, _ in consumeScreenDeepLink() }
        .onChangeCompat(of: router.openModerationDecisionId) { _, _ in consumeModerationDeepLink() }
        .onChangeCompat(of: router.openSentinelle) { _, _ in consumeSentinelleDeepLink() }
        .onChangeCompat(of: router.openE2EEDeviceApprovalId) { _, _ in consumeE2EEApprovalDeepLink() }
        .onChangeCompat(of: router.openE2EEApprovalQR) { _, _ in consumeE2EEApprovalQRDeepLink() }
        .task { await loadStats() }
        // À chaque retour sur le Profil : une mission réclamée ou une photo
        // validée entre-temps doit quitter « À faire ».
        .onAppear { Task { await loadOverview() } }
        .task { await refreshAndroidPresence() }
        .sqRefreshable {
            await loadStats(force: true)
            await loadOverview()
        }
    }

    /// Consomme l'intention de deep link posée par le routeur (idempotent : on
    /// remet la valeur à `nil` une fois lue, comme `openSiteFromRouterIfNeeded`).
    /// Même contrat que ci-dessous : idempotent, l'intention est remise à zéro
    /// une fois lue.
    /// Même contrat : idempotent, l'intention est remise à zéro une fois lue.
    private func consumeShareDeepLink() {
        guard let slug = router.openSentinelleShareSlug else { return }
        router.openSentinelleShareSlug = nil
        deepLinkShare = SentinelleDeepLink(id: slug)
    }

    private func consumeSentinelleDeepLink() {
        guard router.openSentinelle else { return }
        let targetId = router.openSentinelleTargetId
        router.openSentinelle = false
        router.openSentinelleTargetId = nil
        deepLinkSentinelle = SentinelleDeepLink(id: targetId ?? "")
    }

    private func consumeAntennaReportDeepLink() {
        guard let id = router.openAntennaReportId else { return }
        router.openAntennaReportId = nil
        deepLinkReport = AntennaReportDeepLink(id: id)
    }

    private func consumeBugDeepLink() {
        guard let id = router.openBugId else { return }
        router.openBugId = nil
        deepLinkBug = AntennaReportDeepLink(id: id)
    }

    private func consumeModerationDeepLink() {
        guard let id = router.openModerationDecisionId else { return }
        router.openModerationDecisionId = nil
        deepLinkModeration = AntennaReportDeepLink(id: id)
    }

    private func consumeScreenDeepLink() {
        guard let screen = router.openProfileScreen else { return }
        router.openProfileScreen = nil
        // Les Réglages se poussent comme depuis le menu : leur bouton retour ramène au Profil.
        if screen == .settings {
            push(ProfileDestination.settings)
            return
        }
        // « Mes identifications » a son propre retour, pensé pour une page poussée (revue du 21/12).
        if screen == .identifications {
            push(ProfileDestination.identifications)
            return
        }
        deepLinkScreen = screen
    }

    /// Bilan mensuel (notification `recap.ready`, lien `/profile/bilan/…`) : poussé comme
    /// depuis la rangée ; une chaîne vide ouvre le dernier mois clos.
    private func consumeRecapDeepLink() {
        guard let month = router.openRecapMonth else { return }
        router.openRecapMonth = nil
        push(ProfileDestination.recap(month))
    }

    private func consumeNotificationSettingsDeepLink() {
        guard router.openNotificationSettings else { return }
        router.openNotificationSettings = false
        showNotificationSettings = true
    }

    private func consumeE2EEApprovalDeepLink() {
        guard let id = router.openE2EEDeviceApprovalId else { return }
        router.openE2EEDeviceApprovalId = nil
        // Même règle que l'entrée des Réglages (E2E-03).
        guard E2EEV2ServerGate.autoActive else { return }
        deepLinkE2EEApproval = E2EEDeviceApprovalDeepLink(id: id)
    }

    private func consumeE2EEApprovalQRDeepLink() {
        guard let payload = router.openE2EEApprovalQR else { return }
        router.openE2EEApprovalQR = nil
        guard E2EEV2ServerGate.autoActive else { return }
        deepLinkE2EEApprovalQR = E2EEApprovalQRDeepLink(id: payload)
    }

    // MARK: - En-tête

    /// « Ton espace » allégé (choix d'Alexandre du 16/12, « liste nue ») : photo, nom, niveau et
    /// points sur une ligne, une fine barre de progression, le crayon à droite. Plus de carte.
    private var profileHeader: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.sm))
            : AnyLayout(HStackLayout(alignment: .center, spacing: SQSpace.md))
        return layout {
            SQAvatar(url: user.avatarUrl, name: user.displayName, size: 52)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(user.displayName)
                    .font(SQFont.display(19, .bold, relativeTo: .title3))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("profile.displayName")
                    .sqHeader()
                if user.handle?.isEmpty ?? true {
                    Button {
                        showHandleSheet = true
                    } label: {
                        Text("Ajoute un nom d’utilisateur")
                            .font(SQType.callout(.semibold))
                            .foregroundStyle(SQColor.accentInk)
                            .multilineTextAlignment(.leading)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("profile.chooseHandle")
                }
                if let line = levelLine {
                    Text(verbatim: line)
                        .font(SQType.callout)
                        .monospacedDigit()
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("profile.progression.level")
                }
                if let progress = levelProgress {
                    levelBar(progress.fraction)
                        .accessibilityLabel(Text("Niveau \(progress.level)"))
                        .accessibilityValue(Text("Encore \(progress.remaining.formatted()) pts"))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            SQIconButton("pencil", label: "Modifier le profil", identifier: "profile.edit") {
                showEdit = true
            }
        }
        .padding(.top, SQSpace.xs)
        .padding(.bottom, SQSpace.sm)
    }

    /// « Niveau 12 · 4 250 pts » : le niveau quand le serveur le donne, sinon les points seuls.
    private var levelLine: String? {
        let points = stats?.totalPoints.map { "\($0.formatted()) \(String(localized: "pts"))" }
        guard let progress = levelProgress else { return points }
        return [String(localized: "Niveau \(progress.level)"), points].compactMap { $0 }.joined(separator: " · ")
    }

    private func levelBar(_ fraction: Double) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule(style: .continuous).fill(SQColor.controlTrack)
                if fraction > 0 {
                    Capsule(style: .continuous)
                        .fill(SQColor.brandRed)
                        .frame(width: max(6, proxy.size.width * fraction))
                }
            }
        }
        .frame(height: 4)
        .padding(.top, 2)
    }

    // MARK: - Stats et niveau

    /// Niveau et avancement dans le palier courant, quand le serveur les donne.
    private var levelProgress: (level: Int, fraction: Double, remaining: Int)? {
        guard let progression, let level = progression.level,
              let fraction = progression.levelFraction,
              let remaining = progression.pointsRemaining else { return nil }
        // Même lecture que la jauge de GamificationView : avancement et restant
        // viennent du serveur.
        return (level, fraction, remaining)
    }

    // MARK: - Menu
    //
    // « Ton espace » (refonte de la navigation du 16/12) : ce que tu as relevé, ce que tu
    // suis, les antennes publiques, ta progression, puis ton compte. Une seule maison par
    // fonction : Confidentialité, Aide et Bugs vivent dans Réglages ; la section Antennes
    // reste ici (choix d'Alexandre : plus simple qu'en passant par Carte › Calques).

    private var menuCard: some View {
        VStack(spacing: SQSpace.lg) {
            // Tout ce que tu as relevé, l'app Android comprise quand elle a envoyé des données.
            // « À faire » n'a plus sa section (16/12) : chaque compte se lit sur sa rangée.
            menuSection("Mes relevés") {
                if androidPresence.showsAndroidScreens {
                    Button { push(ProfileDestination.sessions) } label: {
                        menuRow(title: "Trajets", icon: "point.topleft.down.curvedto.point.bottomright.up")
                    }
                    .accessibilityIdentifier("profile.menu.sessions")
                }
                Button { push(ProfileDestination.measurements) } label: {
                    menuRow(title: "Mes mesures", icon: "mappin.and.ellipse")
                }
                .accessibilityIdentifier("profile.menu.measurements")
                if androidPresence.showsAndroidScreens {
                    Button { push(ProfileDestination.radioLogs) } label: {
                        menuRow(title: "Logs antennes", icon: "antenna.radiowaves.left.and.right")
                    }
                    .accessibilityIdentifier("profile.menu.radioLogs")
                    Button { push(ProfileDestination.identifications) } label: {
                        menuRow(title: "Mes identifications", icon: "checkmark.seal",
                                badge: todoCount(\.identificationConflicts))
                    }
                    .accessibilityIdentifier("profile.menu.identifications")
                }
                Button {
                    push(todoCount(\.photosInReview) == nil ? ProfileDestination.photos : ProfileDestination.pendingPhotos)
                } label: {
                    menuRow(title: "Photos", icon: "photo.stack", badge: todoCount(\.photosInReview))
                }
                .accessibilityIdentifier("profile.menu.photos")
                Button { push(ProfileDestination.antennaReports) } label: {
                    menuRow(title: "Signalements d’antenne", icon: "exclamationmark.bubble")
                }
                .accessibilityIdentifier("profile.menu.antennaReports")
                Button { push(ProfileDestination.outages) } label: {
                    menuRow(title: "Pannes signalées", icon: "exclamationmark.triangle")
                }
                .accessibilityIdentifier("profile.menu.outages")
            }

            // Sans données Android : ce que l'app Android ajoute, plutôt que trois écrans vides.
            if !androidPresence.showsAndroidScreens {
                menuSection("Avec l’app Android") { androidHint }
            }

            // Remontés des Réglages (MES-21, TRX-22) : Sentinelle, l'une des
            // rares fonctions Premium utilisées, était à cinq niveaux.
            menuSection("Suivis") {
                Button { push(ProfileDestination.favorites) } label: {
                    FavoriteCountMenuRow(favorites: services.favoriteAntennas)
                }
                .accessibilityIdentifier("profile.menu.favorites")
                // Publications enregistrées (choix d'Alexandre du 01/12) : la liste de Communauté,
                // avec toutes ses actions, triée par date d'enregistrement.
                Button {
                    router.openSavedPosts = true
                    router.selectedTab = .community
                } label: {
                    menuRow(title: "Enregistrées", icon: "bookmark")
                }
                .accessibilityHint(Text("Ouvre l’onglet Communauté"))
                .accessibilityIdentifier("profile.menu.saved")
                Button { push(ProfileDestination.sentinelle) } label: {
                    menuRow(title: "Sentinelle", icon: "wifi.router")
                }
                .accessibilityIdentifier("profile.menu.sentinelle")
            }

            // Données publiques ANFR / ISED : gardées dans « ton espace » (16/12), plus simple
            // qu'en passant par Carte › Calques.
            menuSection("Antennes") {
                Button { push(ProfileDestination.antennaStats) } label: {
                    menuRow(title: "Statistiques des antennes", icon: "chart.bar.xaxis")
                }
                .accessibilityIdentifier("profile.menu.antennaStats")
                Button { push(ProfileDestination.antennaChanges) } label: {
                    menuRow(title: "Carte des modifications", icon: "map")
                }
                .accessibilityIdentifier("profile.menu.antennaChanges")
            }

            // Les écrans de jeu ; les missions à réclamer se comptent sur « Récompenses ».
            menuSection("Progression") {
                Button { push(ProfileDestination.rewards) } label: {
                    menuRow(title: "Récompenses", icon: "rosette", badge: todoCount(\.missionsToClaim))
                }
                .accessibilityIdentifier("profile.progression.tile.Récompenses")
                Button { push(ProfileDestination.leaderboards) } label: {
                    menuRow(title: "Classements", icon: "trophy",
                            value: weekRank.map { String(localized: "\($0)e de tes amis") })
                }
                .accessibilityIdentifier("profile.progression.tile.Classements")
                Button { push(ProfileDestination.territories) } label: {
                    menuRow(title: "Carte de conquête", icon: "square.grid.3x3")
                }
                .accessibilityIdentifier("profile.menu.territories")
                if let reputation, let tier = reputation.level {
                    Button { showReputation = true } label: {
                        menuRow(title: "Palier de confiance", icon: "checkmark.shield",
                                value: ReputationText.tierLabel(tier))
                    }
                    .accessibilityHint(Text("Ouvre le détail du palier"))
                    .accessibilityIdentifier("profile.reputation")
                    .sqPresent(isPresented: $showReputation) {
                        ReputationSheet(reputation: reputation)
                    }
                }
            }

            // Mise à jour et administration, quand elles s'appliquent. Confidentialité, Aide et
            // glossaire, Bugs et idées sont dans Réglages, au pied du tiroir.
            let hasUpdate: Bool = {
                if case .updateRecommended = versionPolicy.state { return true }
                return false
            }()
            let isAdmin: Bool = {
                if case .authenticated(let user) = session.state { return user.role == "admin" }
                return false
            }()
            if hasUpdate || isAdmin {
                menuSection("Compte") {
                    if case .updateRecommended(_, let storeURL) = versionPolicy.state,
                       let updateURL = ForcedUpdateView.resolvedUpdateURL(storeURL: storeURL) {
                        Button { openURL(updateURL) } label: {
                            menuRow(title: "Mise à jour recommandée", icon: "arrow.down.circle")
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(.isLink)
                        .accessibilityIdentifier("profile.updateRecommended")
                    }
                    // Réservé aux administrateurs ; le serveur refuse de toute façon les autres comptes.
                    if isAdmin {
                        Button { push(ProfileDestination.adminBugs) } label: {
                            menuRow(title: "Admin · bugs et retours", icon: "wrench.and.screwdriver",
                                    subtitle: String(localized: "Trier et répondre à tous les signalements"))
                        }
                        .accessibilityIdentifier("profile.admin")
                    }
                }
            }
        }
    }

    /// Le compte d'une ligne « À faire » du serveur, posé sur la rangée qu'elle concerne.
    private func todoCount(_ kind: KeyPath<TodoCounts, Int>) -> String? {
        let count = TodoCounts(overview?.todos ?? [])[keyPath: kind]
        return count > 0 ? count.formatted() : nil
    }

    private struct TodoCounts {
        var missionsToClaim = 0
        var photosInReview = 0
        var identificationConflicts = 0

        init(_ todos: [UserOverview.Todo]) {
            for todo in todos {
                switch todo {
                case .claimMissions(let count, _): missionsToClaim += count
                case .photosInReview(let count): photosInReview += count
                case .identificationConflicts(let count): identificationConflicts += count
                }
            }
        }
    }

    /// Pied du tiroir, façon Claude (choix d'Alexandre du 17/12, après l'avis d'un utilisateur sur
    /// iPhone 8) : la roue des Réglages, avec les réponses de l'équipe à tes bugs en pastille, la
    /// recherche en capsule et la couronne de l'abonnement, sur une rangée qui flotte sur le fond du
    /// tiroir, sans bande ni filet. Ses commandes se centrent sur les icônes du dock de la page restée
    /// à droite : elles tombaient 4 pt plus bas, et à 4 pt du bord d'un iPhone sans indicateur d'accueil.
    private var profileFooter: some View {
        // Dès AX3, « Rechercher » ne tient plus entre les deux boutons ronds : empilés, sans jamais
        // être coupé ni remplacé (audit Dynamic Type d'Apple).
        let layout = dynamicTypeSize >= .accessibility3
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.sm))
            : AnyLayout(HStackLayout(spacing: SQSpace.sm))
        let lift = SQDock.bottomLift(usesGlass: usesGlass, screenBottomInset: screenBottomInset)
        return layout {
            SQIconButton("gearshape", label: "Réglages", identifier: "profile.settings") {
                push(ProfileDestination.settings)
            }
            .accessibilityValue(unseenBugReplies > 0
                ? Text("Bugs et idées") + Text(verbatim: " : \(unseenBugReplies.formatted())")
                : Text(verbatim: ""))
            .overlay(alignment: .topTrailing) {
                // Le badge du dock, en carmin comme l'était ce compte ; le nombre est lu sur le bouton.
                if unseenBugReplies > 0 {
                    SQCountBadge(count: unseenBugReplies, fill: SQColor.accent, ink: SQColor.onAccent)
                        .offset(x: 6, y: -4)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            Button { router.openSearch() } label: {
                Text("Rechercher")
                    .font(SQFont.body(16, .regular, relativeTo: .body))
                    .foregroundStyle(SQColor.chipInk)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, SQSpace.lg)
                    .sqGlassSurface(SQColor.chip, in: Capsule(), interactive: true)
                    .contentShape(Capsule())
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityIdentifier("profile.search")
            // Une couronne plutôt que le mot « Premium » (retour d'Alexandre du 17/12) : la
            // recherche gagne la place. Même pictogramme que la rangée Premium des Réglages.
            SQIconButton("crown", label: "Abonnements", identifier: "profile.subscription") {
                push(ProfileDestination.subscription)
            }
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.top, SQSpace.sm)
        .padding(.bottom, SQDock.alignedBottomPadding(controlHeight: 44, lift: lift))
    }

    /// « Se déconnecter » : une ligne rouge dans sa carte, toujours confirmée.
    private var logoutCard: some View {
        Button {
            Task {
                unsent = await services.unsentItems()
                confirmLogout = true
            }
        } label: {
            HStack(spacing: SQSpace.md) {
                if !dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(SQColor.dangerInk)
                        .frame(width: 26)
                        .accessibilityHidden(true)
                }
                Text("Se déconnecter")
                    .font(SQFont.body(16, .semibold, relativeTo: .body))
                    .foregroundStyle(SQColor.dangerInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isLoggingOut || isSendingFirst {
                    ProgressView()
                }
            }
            .padding(.horizontal, SQSpace.xs)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLoggingOut || isSendingFirst)
        .accessibilityIdentifier("profile.logout")
        .sqConfirmation("Te déconnecter ?", isPresented: $confirmLogout) {
            if unsent.canSendFirst {
                // Vide les files comme au retour du réseau, puis redemande avec ce qui reste.
                SQAction("Envoyer d’abord") {
                    guard !isSendingFirst else { return }
                    isSendingFirst = true
                    Task {
                        unsent = await services.sendUnsentItemsFirst()
                        isSendingFirst = false
                        confirmLogout = true
                    }
                }
            }
            SQAction("Se déconnecter", role: .destructive) {
                guard !isLoggingOut else { return }
                isLoggingOut = true
                Task {
                    await session.logout()
                    isLoggingOut = false
                }
            }
        } message: {
            if let warning = unsent.warning {
                Text(warning)
            } else {
                Text("Tu pourras te reconnecter à tout moment avec ton compte.")
            }
        }
    }

    /// « SignalQuest 1.0 (169) », comme dans les réglages d'iOS.
    private static var versionLine: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "SignalQuest \(version) (\(build))"
    }

    /// Sans données Android : ce que l'app Android ajoute, plutôt que trois
    /// écrans vides. Le titre de la section dit déjà « Avec l’app Android ».
    private var androidHint: some View {
        HStack(alignment: .top, spacing: SQSpace.md) {
            if !dynamicTypeSize.isAccessibilitySize {
                ProfileMenuIcon(systemImage: "iphone.gen3.radiowaves.left.and.right")
            }
            Text("Elle enregistre tes trajets, tient un journal des antennes captées et aide à les identifier. Ces écrans apparaissent ici dès qu’elle a envoyé des données.")
                .font(SQType.callout)
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.vertical, SQSpace.md)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("profile.android.hint")
    }

    /// Vérifie, au besoin, si le compte a des données Android (trajets,
    /// identifications, journal radio local).
    private func refreshAndroidPresence() async {
        guard !AppEnvironment.usesDemoData else { return }
        let sessions = services.sessions
        let identify = services.identify
        let radioLogs = services.radioLogs
        await androidPresence.refresh(
            sessionsTotal: {
                guard let page = try? await sessions.sessions(offset: 0, limit: 1) else { return nil }
                return page.pagination?.total ?? page.sessions.count
            },
            identifications: {
                guard let page = try? await identify.minePage(cursor: nil, conflictOnly: false, includeRelated: false, limit: 1) else { return nil }
                return page.totals?.nodes ?? page.identifications.count
            },
            hasLocalLogs: { !radioLogs.cachedSnapshot().entries.isEmpty }
        )
    }

    /// Une section du menu : surtitre Halo en petites capitales + carte.
    @ViewBuilder
    private func menuSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text(LocalizedStringKey(title))
                .sqKicker()
                .padding(.leading, SQSpace.xs)
                .accessibilityAddTraits(.isHeader)
            // Plus de carte blanche (16/12) : les rangées reposent sur le fond du tiroir.
            VStack(spacing: 0) { content() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var recapEntryView: some View {
        switch recapEntry {
        case .hidden:
            EmptyView()
        case .premium(let month):
            MonthlyRecapProfileRow(month: month) { push(ProfileDestination.recap(month)) }
        case .free:
            MonthlyRecapFreeCard { push(ProfileDestination.subscription) }
        }
    }

    /// `subtitle` : précision sous le titre ; `badge` : compteur en pastille à
    /// droite, pour que le titre ne porte jamais le chiffre sur une 2e ligne.
    private func menuRow(title: String, icon: String, subtitle: String? = nil, value: String? = nil,
                         badge: String? = nil) -> some View {
        ProfileMenuRow(title: title, icon: icon, subtitle: subtitle, value: value, badge: badge)
    }

    @ViewBuilder
    private func destination(for destination: ProfileDestination) -> some View {
        switch destination {
        case .favorites:
            FavoriteAntennasView(favorites: services.favoriteAntennas) { favorite in
                router.route(toSite: favorite.siteId, market: favorite.market)
            }
        case .sentinelle: SentinelleView(service: services.sentinelle)
        case .antennaStats: ANFRStatsView(service: services.anfr)
        case .antennaChanges: ANFRMapView(service: services.anfr)
        case .measurements: MyMeasurementsView(service: services.sessions)
        case .photos: PhotosView(service: services.photos)
        case .pendingPhotos: PhotosView(service: services.photos, initialFilter: .pending)
        case .antennaReports: AntennaReportsListView(service: services.antennaReports)
        case .outages: CommunityOutagesListView(service: services.communityOutages, markets: services.markets,
                                     zones: services.privacy, alerts: .live(api: services.api, users: services.users), locate: { [location = services.location] in await location.currentLocation(maxAge: 600) })
        case .territories: TerritoriesView(service: services.gamification, markets: services.markets)
        case .sessions: SessionsListView(service: services.sessions)
        case .radioLogs:
            RadioLogsView(service: services.radioLogs, antennas: services.antennas, networkPath: services.networkPath)
        case .identifications: MyIdentificationsView(service: services.identify)
        case .settings: SettingsView(userService: services.users, authService: services.auth)
        case .privacy: PrivacySettingsView(service: services.privacy)
        case .subscription: PaywallView(store: services.entitlements, entryPoint: .profile)
        case .glossary: SQGlossaryView()
        case .bugs: BugReportsListView()
        case .adminBugs: AdminBugsView(service: services.adminBugs)
        case .rewards: GamificationView(service: services.gamification)
        case .leaderboards: LeaderboardsView(service: services.leaderboards, gamification: services.gamification, user: user)
        case .recap(let month):
            MonthlyRecapView(model: MonthlyRecapViewModel.live(services: services, initialMonth: month.isEmpty ? nil : month))
        }
    }

    // MARK: - Données

    private func loadOverview() async {
        // Un échec laisse simplement la section absente : rien d'autre n'en dépend.
        var pointsMayHaveMoved = false
        if let value = try? await UserOverviewService(api: services.api).overview() {
            // Une mission réclamée quitte « À faire » : ses points sont relus sans attendre.
            pointsMayHaveMoved = overview.map { $0.missions != value.missions } ?? false
            overview = value
        }
        if let reports = try? await services.bugReports.myReports() {
            unseenBugReplies = BugReportsSeenStore.unseenCount(in: reports)
        }
        keepSnapshot(loadedStats: false)
        if pointsMayHaveMoved { await loadStats(force: true) }
    }

    /// Garde ce que l'écran montre pour ce compte seulement ; jamais après un changement de compte.
    private func keepSnapshot(loadedStats: Bool) {
        guard LocalAccountScope.currentUserId == user.id else { return }
        ProfileSnapshotCache.shared.store(
            userID: user.id, stats: stats, progression: progression, weekRank: weekRank, reputation: reputation,
            overview: overview, unseenBugReplies: unseenBugReplies, statsLoadedAt: loadedStats ? Date() : nil)
    }

    /// `force` : retrait du geste « tirer pour actualiser » et du bouton Réessayer ; sinon, des
    /// valeurs lues il y a moins d'une minute pour ce compte ne sont pas relues.
    private func loadStats(force: Bool = false) async {
        if !force, ProfileSnapshotCache.shared.statsAreFresh(for: user.id) { return }
        // Démonstration : pas d'appel réseau avec la session factice, qui
        // affichait « Stats indisponibles — Session expirée » dans les captures.
        if AppEnvironment.usesDemoData {
            stats = UserStats(totalSpeedtests: 128, totalPhotos: 14, totalValidations: 37,
                              totalCoverageSessions: 6, totalPoints: 4250, level: 12)
            statsError = nil
            progression = .demo
            weekRank = 3
            return
        }
        async let weekTask = try? await services.leaderboards.pointsLeaderboard(period: "week", scope: "friends")
        // Progression (niveau / points / palier) : même source de données que
        // GamificationView (service existant) ; en cas d'échec, la carte de
        // progression est simplement omise.
        async let profileTask = services.gamification.profile()
        async let reputationTask = try? await ReputationService(api: services.api).mine()
        do {
            stats = try await services.users.stats()
            statsError = nil
        } catch {
            statsError = error.userFacingMessage
        }
        let freshProgression = try? await profileTask
        if let freshProgression { progression = freshProgression }
        // Un échec de relecture garde le palier déjà montré.
        if let value = await reputationTask { reputation = value }
        // Un rang n'a de sens qu'à plusieurs : seul, la tuile reste sans sous-titre.
        if let week = await weekTask, week.entries.count > 1 {
            weekRank = week.currentUserRank ?? week.entries.first { $0.userId == user.id }?.rank
        }
        keepSnapshot(loadedStats: statsError == nil && freshProgression != nil)
    }
}

/// Dernières valeurs du compte montrées par le Profil et le tiroir « Ton espace », gardées en
/// mémoire seulement : le tiroir se reconstruit à chaque ouverture, et repartait de zéro avec six
/// demandes au serveur (ACC-8). Elles servent d'affichage de départ ; les stats ne sont relues
/// qu'après `lifetime`, ou sur « tirer pour actualiser ». Rattachées à un compte, jamais servies à
/// un autre, et vidées à la déconnexion.
final class ProfileSnapshotCache: @unchecked Sendable {
    static let shared = ProfileSnapshotCache()
    static let lifetime: TimeInterval = 60

    struct Snapshot {
        var userID: String
        var stats: UserStats?
        var progression: GamificationProfile?
        var weekRank: Int?
        var reputation: MyReputation?
        var overview: UserOverview?
        var unseenBugReplies: Int
        var statsLoadedAt: Date?
    }

    private let lock = NSLock()
    private var kept: Snapshot?

    func snapshot(for userID: String) -> Snapshot? {
        lock.withLock { kept?.userID == userID ? kept : nil }
    }

    func statsAreFresh(for userID: String, now: Date = Date()) -> Bool {
        lock.withLock {
            guard let kept, kept.userID == userID, let loadedAt = kept.statsLoadedAt else { return false }
            let age = now.timeIntervalSince(loadedAt)
            return age >= 0 && age < Self.lifetime
        }
    }

    /// Une lecture sans les stats (À faire seul) garde l'heure des stats déjà lues pour ce compte.
    func store(userID: String, stats: UserStats?, progression: GamificationProfile?, weekRank: Int?,
               reputation: MyReputation?, overview: UserOverview?, unseenBugReplies: Int, statsLoadedAt: Date?) {
        lock.withLock {
            let previousLoadedAt = kept?.userID == userID ? kept?.statsLoadedAt : nil
            kept = Snapshot(userID: userID, stats: stats, progression: progression, weekRank: weekRank,
                            reputation: reputation, overview: overview, unseenBugReplies: unseenBugReplies,
                            statsLoadedAt: statsLoadedAt ?? previousLoadedAt)
        }
    }

    func clear() {
        lock.withLock { kept = nil }
    }
}

private extension View {
    /// Sous iOS 16, les écrans du Profil s'ouvrent en feuille (décision du
    /// 20/10). Les y pousser figeait l'app sur un iPhone 8 en 16.7, même après
    /// le passage au push par état : chien de garde 0x8BADF00D, fil principal
    /// pris dans une mise à jour de SwiftUI sans aucune de nos frames (pile
    /// MetricKit de la 177). Les feuilles du Profil, elles, n'ont jamais gelé.
    /// Le bouton retour des en-têtes (`dismiss`) ferme alors la feuille ; « Fermer »
    /// sert aux écrans qui gardent la barre de navigation.
    @ViewBuilder
    func profileDestinationCompat<Destination: View>(
        _ item: Binding<ProfileDestination?>,
        @ViewBuilder destination: @escaping (ProfileDestination) -> Destination
    ) -> some View {
        if #available(iOS 17.0, *) {
            navigationDestinationItemCompat(item, destination: destination)
        } else {
            sheet(isPresented: Binding(
                get: { item.wrappedValue != nil },
                set: { if !$0 { item.wrappedValue = nil } }
            )) {
                if let value = item.wrappedValue {
                    NavigationStack {
                        destination(value)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("Fermer") { item.wrappedValue = nil }
                                }
                            }
                    }
                    .id(value)
                }
            }
        }
    }
}

/// Écrans ouverts depuis le Profil, poussés par `pushed`.
private enum ProfileDestination: Hashable {
    case favorites, sentinelle, antennaStats, antennaChanges, measurements, photos, pendingPhotos, antennaReports, outages, territories
    case sessions, radioLogs, identifications
    case settings, privacy, subscription, glossary, bugs, adminBugs
    case rewards, leaderboards
    /// Bilan mensuel d'un mois `yyyy-mm` ; vide pour le dernier mois clos.
    case recap(String)
}

/// Petite icône de ligne Halo : glyphe dans un carré arrondi de 30 pt.
struct ProfileMenuIcon: View {
    let systemImage: String
    var tint: Color = SQColor.labelSecondary
    var fill: Color = SQColor.surfaceMuted

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 30, height: 30)
            .background(fill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Ligne du menu Profil : icône, titre (et sous-titre), valeur ou pastille,
/// chevron. Le titre reste aligné à gauche même sur deux lignes.
struct ProfileMenuRow: View {
    /// Retrait du filet : marge + icône + espacement, pour s'aligner sur le titre.
    static let separatorInset: CGFloat = SQSpace.lg + 30 + SQSpace.md
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let icon: String
    var subtitle: String?
    var value: String?
    var badge: String?
    var accentIcon = false

    var body: some View {
        HStack(spacing: SQSpace.md) {
            // En très grand texte, l'icône cède sa place au titre : « Sentinelle »
            // se coupait en « Senti-/nelle » (tour AX5, 30/09). Icône nue, sans pastille :
            // « ton espace » allégé, façon Claude (16/12).
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(accentIcon ? SQColor.accentInk : SQColor.label)
                    .frame(width: 26)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                Text(LocalizedStringKey(title))
                    .font(SQFont.body(16, .medium, relativeTo: .body))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                    // Plafonné à AX3 : en AX5, « Identifications » est plus large que la rangée.
                    .dynamicTypeSize(...DynamicTypeSize.accessibility3)
                    .accessibilityIdentifier("profile.menu.title")
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("profile.menu.subtitle")
                }
                // En très grand texte, valeur et pastille passent sous le titre :
                // à côté, elles coupaient « vérificatio / n » (DEV-01, tour AX du 12/10).
                if dynamicTypeSize.isAccessibilitySize, value != nil || badge != nil {
                    HStack(spacing: SQSpace.xs) { trailingDetails }
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !dynamicTypeSize.isAccessibilitySize {
                trailingDetails
            }
        }
        .padding(.horizontal, SQSpace.xs)
        .padding(.vertical, SQSpace.xs2)
        .frame(minHeight: subtitle == nil ? 46 : 54)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var trailingDetails: some View {
        if let value {
            Text(verbatim: value)
                .font(SQType.callout)
                .foregroundStyle(SQColor.labelSecondary)
                .lineLimit(1)
                .accessibilityIdentifier("profile.menu.value")
        }
        // Un nombre à l'encre de l'accent, sans pastille (choix du 16/12).
        if let badge {
            Text(verbatim: badge)
                .font(SQType.callout(.bold))
                .monospacedDigit()
                .foregroundStyle(SQColor.accentInk)
                .lineLimit(1)
                .accessibilityIdentifier("profile.menu.badge")
        }
    }
}

/// « Antennes suivies » avec leur nombre, tenu à jour par le service.
private struct FavoriteCountMenuRow: View {
    @ObservedObject var favorites: FavoriteAntennasService

    var body: some View {
        ProfileMenuRow(title: "Antennes suivies", icon: "star",
                       value: favorites.hasLoaded ? favorites.favorites.count.formatted() : nil)
    }
}

/// « Abonnements » avec la formule, seulement quand le serveur l'a confirmée.
private struct SubscriptionMenuRow: View {
    @ObservedObject var store: EntitlementsStore

    var body: some View {
        ProfileMenuRow(title: "Abonnements", icon: "creditcard",
                       value: store.serverState.snapshot?.tier.displayName)
    }
}

private struct EmailVerificationRequestReceipt: Decodable {
    let alreadyVerified: Bool
    let sent: Bool
}

/// Une adresse non confirmée n'empêche pas de mesurer. Les actions publiques
/// restent gardées côté serveur ; cette carte donne une issue native à ce 403.
private struct EmailVerificationCard: View {
    let userID: String
    let email: String
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var session: AuthSessionViewModel
    @State private var isSending = false
    @State private var isRefreshing = false
    @State private var feedback: String?
    @State private var feedbackIsError = false

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            Label("Confirme ton adresse e-mail", systemImage: "envelope.fill")
                .font(SQType.heading)
                .foregroundStyle(SQColor.label)
            Text("Ouvre le lien reçu pour publier et contacter la communauté. La carte et les tests restent disponibles.")
                .font(SQType.body)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(email)
                .font(SQType.caption)
                .foregroundStyle(SQColor.label)
                .textSelection(.enabled)

            GradientButton("Renvoyer le lien", isBusy: isSending, style: .accent) {
                Task { await resend() }
            }
            .disabled(isSending || isRefreshing)
            .accessibilityIdentifier("profile.emailVerification.resend")

            GradientButton("J’ai confirmé", style: .secondary) {
                Task { await refresh() }
            }
            .disabled(isSending || isRefreshing)
            .accessibilityIdentifier("profile.emailVerification.refresh")

            if let feedback {
                Text(feedback)
                    .font(SQType.caption)
                    .foregroundStyle(feedbackIsError ? SQColor.dangerInk : SQColor.label)
                    .accessibilityIdentifier("profile.emailVerification.feedback")
            }
        }
        .padding(SQSpace.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SQColor.warningSoft, in: RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
    }

    private var isCurrentAccount: Bool {
        guard case .authenticated(let current) = session.state else { return false }
        return current.id == userID
    }

    private func resend() async {
        guard !isSending, isCurrentAccount else { return }
        isSending = true
        defer { isSending = false }
        do {
            let receipt: EmailVerificationRequestReceipt = try await services.api.requestJSON(
                "/api/auth/verify-email/request", body: [String: String]()
            )
            guard isCurrentAccount else { return }
            if receipt.alreadyVerified {
                await session.refreshUser()
                feedback = String(localized: "Adresse déjà confirmée.")
            } else if receipt.sent {
                feedback = String(localized: "Lien envoyé. Vérifie ta boîte e-mail.")
            } else {
                feedback = String(localized: "Envoi non confirmé. Réessaie.")
            }
            feedbackIsError = !receipt.alreadyVerified && !receipt.sent
        } catch let error as APIError where error.isCancellation {
            return
        } catch {
            guard isCurrentAccount else { return }
            feedback = error.userFacingMessage
            feedbackIsError = true
        }
    }

    private func refresh() async {
        guard !isRefreshing, isCurrentAccount else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        // `refreshUser()` avale l'échec : on appelle la variante qui le remonte,
        // pour ne pas répondre « encore en attente » faute de réseau.
        let auth = services.auth
        let account = LocalAccountScope.sessionSnapshot()
        let generation = auth.credentialSessionID()
        do {
            try await session.refreshUser(expectedUserID: userID, isCurrent: {
                LocalAccountScope.sessionSnapshot() == account && auth.credentialSessionID() == generation
            }, fetchUser: { try await auth.me() })
        } catch {
            guard !error.isCancellation, isCurrentAccount else { return }
            feedback = String(localized: "Actualisation impossible. Vérifie ta connexion puis réessaie.")
            feedbackIsError = true
            return
        }
        guard isCurrentAccount else { return }
        feedback = String(localized: "Confirmation encore en attente. Ouvre le lien reçu puis actualise.")
        feedbackIsError = false
    }
}
