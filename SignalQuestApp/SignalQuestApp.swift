import os
import SwiftUI
import UIKit
import UserNotifications
import FirebaseCore

@main
struct SignalQuestApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var services: AppServices
    @StateObject private var session: AuthSessionViewModel
    @StateObject private var appLock = AppLockController()
    @StateObject private var onboardingEntry: OnboardingEntryState
    /// Observé À LA RACINE, et nulle part ailleurs : les jetons de surface lisent
    /// ce réglage au moment du rendu, mais rien ne les ferait ré-évaluer si
    /// personne ne l'observait. Sans cette ligne, activer le mode OLED ne
    /// changerait l'apparence qu'au redémarrage de l'app.
    @AppStorage(SQOledPalette.storageKey) private var pureBlack = false

    init() {
        // Avant toute vue : les clés observées par @AppStorage perdent leur
        // point, sans quoi toute écriture recalculait l'arbre entier (TRX-39).
        SQObservedDefaultsKeys.migrate()
        // Avant toute vue : le premier rendu est déjà dans le ton du compte (ADDR-1).
        SQAddress.install()
        MapBackdrop.migrateLegacyPreference()
        if AppEnvironment.resetsAuthOnLaunch {
            UserDefaults.standard.set(false, forKey: RootView.guestPreferenceKey)
        }
        // Le test UI d'onboarding doit pouvoir repartir d'une première
        // ouverture, même après les autres parcours de la même suite. Ce flag
        // est éliminé des binaires Release par AppEnvironment.
        if AppEnvironment.resetsOnboardingOnLaunch {
            UserDefaults.standard.set(false, forKey: OnboardingEntryState.completionKey)
        }
        // Le graphe vient du holder plutôt que d'être construit ici : une scène
        // CarPlay peut se connecter AVANT cette fenêtre (app lancée en
        // arrière-plan au branchement du véhicule) et doit partager exactement
        // le même `AppServices` — deux graphes signifieraient deux `APIClient`,
        // donc deux jeux de cookies et deux refresh concurrents sur 401.
        _onboardingEntry = StateObject(wrappedValue: OnboardingEntryState())
        _services = StateObject(wrappedValue: AppServicesHolder.services)
        _session = StateObject(wrappedValue: AppServicesHolder.session)
        Self.configureNavigationTypography()
    }

    /// Sora pour les titres de navigation (Halo `.h-h1` à 22, `.h-h2` à 17) — les
    /// `navigationTitle` SwiftUI passent par UINavigationBar, qu'on ne peut
    /// styler que via l'appearance UIKit. Retombe sur SF si la police manque.
    private static func configureNavigationTypography() {
        guard SQShareFonts.areEmbedded else { return }
        // Fichier variable : la graisse se règle sur l'axe `wght`, comme pour la carte de partage.
        let large = SQShareFonts.display(size: 22, weight: 800)
        let inline = SQShareFonts.display(size: 17, weight: 800)
        let appearance = UINavigationBarAppearance()
        appearance.configureWithDefaultBackground()
        appearance.largeTitleTextAttributes[.font] = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: large)
        appearance.titleTextAttributes[.font] = UIFontMetrics(forTextStyle: .headline).scaledFont(for: inline)
        UINavigationBar.appearance().standardAppearance = appearance
        UINavigationBar.appearance().scrollEdgeAppearance = appearance
        UINavigationBar.appearance().compactAppearance = appearance
    }

    var body: some Scene {
        // Lus ICI, dans `body` : `StateObject.wrappedValue` est `@MainActor`, donc
        // illisible depuis la fermeture `@Sendable` ci-dessous. Les trois sont des
        // classes `@MainActor`, donc `Sendable` — la capture est légale.
        let services = self.services
        let session = self.session
        let appLock = self.appLock
        let onboardingEntry = self.onboardingEntry
        // `@Sendable` n'est PAS décoratif et ne doit pas être retiré : sans lui,
        // cette fermeture hérite de l'isolation `@MainActor` d'`App.body` et le
        // mode langage Swift 6 lui greffe une vérification d'exécuteur qui piège
        // (EXC_BREAKPOINT) quand SwiftUI l'évalue depuis son renderer asynchrone.
        // Une fermeture `@Sendable` n'hérite d'aucune isolation, donc plus de
        // vérification. Voir la note d'en-tête d'`AppRootView`.
        return WindowGroup { @Sendable in
            AppRootView(services: services, session: session, appLock: appLock, onboardingEntry: onboardingEntry)
        }
        .commands { SignalQuestCommands() }
    }
}

/// Contenu de la scène principale.
///
/// Tout ce qui compose la racine vit ici plutôt que directement dans la
/// fermeture `WindowGroup { … }`, et ce n'est pas cosmétique.
///
/// SwiftUI enveloppe le contenu du `WindowGroup` dans un `LazyView` et le
/// ré-évalue depuis son thread de rendu asynchrone
/// (`com.apple.SwiftUI.AsyncRenderer`), pas depuis le thread principal. Or une
/// fermeture non-`@Sendable` hérite *inconditionnellement* — quel que soit son
/// contenu — de l'isolation `@MainActor` d'`App.body` ; en mode langage Swift 6,
/// la convertir vers le type non isolé attendu par `WindowGroup.init(content:)`
/// y greffe une vérification d'exécuteur (`swift_task_isCurrentExecutor`) qui
/// piège en EXC_BREAKPOINT/SIGTRAP hors du thread principal. D'où le crash
/// intermittent, y compris au lancement.
///
/// La fermeture est donc marquée `@Sendable` (elle n'hérite alors d'aucune
/// isolation, et la vérification disparaît — constaté au désassemblage), ce qui
/// lui interdit du même coup tout accès `@MainActor`. Ce code doit bien vivre
/// quelque part : c'est cette vue. Le `body` d'une `View` n'est, lui, pas
/// instrumenté ainsi — SwiftUI l'appelle depuis son renderer sans franchir de
/// frontière d'isolation vérifiée.
///
/// Conséquence pratique : ce qu'on ajoute à la racine se met ICI. Le compilateur
/// refusera de toute façon de le mettre dans la fermeture.
struct AppRootView: View {
    // `@ObservedObject` et non `let` : `.onChangeCompat(of: session.state)` et le
    // badge `services.unreadConversations` n'ont d'effet que si cette vue est
    // bien invalidée — c'est ce que faisaient les `@StateObject` de l'`App`
    // quand cette hiérarchie était construite dans la fermeture.
    @ObservedObject var services: AppServices
    @ObservedObject var session: AuthSessionViewModel
    @ObservedObject var appLock: AppLockController
    @ObservedObject var onboardingEntry: OnboardingEntryState
    @StateObject private var onboardingScene = OnboardingSceneContext()
    /// Routeur de CETTE fenêtre : deux fenêtres iPad ne se copient plus (TRX-08).
    @StateObject private var windowRouterStore = WindowRouterStore()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @State private var passwordResetRoute: PasswordResetRoute?
    @State private var pendingEmailVerificationRefresh = false
    /// Lancement en arrière-plan (réveil, push silencieuse) : les relectures du compte
    /// attendent que l'app soit visible, puis partent toutes (PRF-A1).
    @State private var launchRefreshesDeferred = false
    @AppStorage(OnboardingEntryState.completionKey) private var hasCompletedOnboarding = false
    /// Miroir observable de l'unité de distance. Détenu ICI, là où se fait
    /// l'injection : les vues s'y abonnent pour se rafraîchir au changement,
    /// les formateurs purs (`SQUnits`) lisent le `UserDefaults` derrière.
    @StateObject private var unitsStore = SQUnitsStore()
    /// Ton en français (tutoiement ou vouvoiement), porté par le compte.
    @StateObject private var addressStore = SQAddressStore()
    @StateObject private var inAppNotifications = SQInAppNotificationCenter()

    /// Une feuille ou un écran plein couvre la page.
    private static var hasPresentedSheet: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .contains { $0.isKeyWindow && $0.rootViewController?.presentedViewController != nil }
    }

    /// Enregistre les notifications APNs + le token VoIP dès que la session
    /// devient authentifiée. Ne pose jamais la question des notifications
    /// (TRX-01) : `registerIfAuthorized` n'enregistre que si elles sont déjà
    /// autorisées ; `registerForVoIPPushes` garde sur `voipRegistry == nil`.
    @MainActor
    private func registerPushIfAuthenticated(_ state: AuthSessionViewModel.State) async {
        guard case .authenticated = state, hasCompletedOnboarding else { return }
        // En démo/QA, ne pas solliciter l'autorisation système de notifications
        // (la popup masquerait les captures et n'a pas de sens sans vrai compte).
        guard !AppEnvironment.usesDemoData else { return }
        await services.push.registerIfAuthorized()
        services.callManager.registerForVoIPPushes()
        // CALL-VOIP-04 : un login dans une session déjà lancée (install→1er login,
        // ou changement de compte) ne re-livre pas `didUpdate` (registry déjà créé) ;
        // on ré-associe explicitement le token VoIP connu au nouvel utilisateur.
        // No-op au tout premier login (token pas encore livré).
        await services.callManager.registerVoIPTokenForSession()
        // Rattrape un appel entrant déjà en attente au moment où l'on devient authentifié.
        if LaunchRefreshGate.shouldRun("pending-calls") {
            await services.callManager.reconcilePendingIncomingCall()
        }
    }

    private var signedInUser: AuthUser? {
        if case .authenticated(let user) = session.state { return user }
        return nil
    }

    private func authenticatedUserID(in state: AuthSessionViewModel.State) -> String? {
        guard case .authenticated(let user) = state else { return nil }
        return user.id
    }

    var body: some View {
        // L'onboarding vit DANS la hiérarchie (ZStack d'`OnboardingHost`) et non
        // plus dans un `fullScreenCover` : son drapeau « complété » n'est écrit
        // que par un geste utilisateur, jamais par le démontage de la
        // présentation. C'est ce qui remplace le garde `set: { _ in }` de
        // l'ancien cover (UXP-06), et ce qui permet à la transition de sortie
        // d'être animée au lieu d'être coupée par la fermeture du cover.
        OnboardingHost(sceneID: onboardingScene.id) {
            RootView(onboardingSceneID: onboardingScene.id, hasPriorityAuthRoute: passwordResetRoute != nil)
        }
            .onAppear { onboardingScene.attach(to: onboardingEntry) }
            .environmentObject(onboardingEntry)
            .environmentObject(services)
            .environment(\.feedSpeedTraceReader, services.feedSpeedTraces)
            .environmentObject(session)
            .environmentObject(windowRouter)
            .environmentObject(services.callManager)
            .environmentObject(services.networkPath)
            .environmentObject(unitsStore)
            .environmentObject(addressStore)
            // Injecté SÉPARÉMENT, comme networkPath et callManager : un
            // ObservableObject imbriqué dans AppServices n'est pas observé
            // de façon transitive, donc `RootView` ne se reconstruirait pas
            // au changement d'état de la politique de version.
            .environmentObject(services.versionPolicy)
            .environmentObject(appLock)
            .environmentObject(inAppNotifications)
            // Un envoi gardé hors ligne que le serveur a refusé (publication, site, signalement).
            .onReceive(NotificationCenter.default.publisher(for: SQReturnedSubmission.didReturn).receive(on: RunLoop.main)) { note in
                guard let content = SQReturnedSubmission.content(from: note) else { return }
                Task {
                    // Le bandeau se dessine sous les feuilles : il attend que la page soit dégagée.
                    while Self.hasPresentedSheet { try? await Task.sleep(nanoseconds: 1_000_000_000) }
                    inAppNotifications.show(SQInAppNotificationItem(
                        title: content.title, body: content.body, variant: .warning, duration: .seconds(8)
                    ))
                }
            }
            .environment(\.signedInUser, signedInUser)
            .modifier(SQHostedAppearance(presentation: .page))
            .background(PasswordResetPresentation(route: passwordResetRoute,
                canPresent: canPresentPasswordReset, mustDismiss: mustDismissPasswordReset,
                session: session, locale: locale, onClose: closePasswordReset, onSuccess: completePasswordReset))
            .onAppear {
                // Référence faible prise ici, pas sur `self.session` déjà capturé fort (IOS-009).
                let currentSession = session
                appLock.signOut = { [weak currentSession] in await currentSession?.logout() }
                // Déconnexion sans réseau : le système dit « hors ligne », on n'attend pas les serveurs.
                let path = services.networkPath
                currentSession.isOffline = { !path.isOnline }
                if AppEnvironment.showsPasswordResetQA, passwordResetRoute == nil {
                    passwordResetRoute = PasswordResetRoute(request: PasswordResetRequest(token: "qa-layout-only"))
                }
            }
            .onOpenURL(perform: receiveAccountOrPostURL)
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                if let url = activity.webpageURL { receiveAccountOrPostURL(url) }
            }
            // Appui sur un appel SignalQuest dans les Récents de Téléphone. À la
            // racine : au démarrage à froid, l'onglet principal n'existe pas encore.
            .onContinueUserActivity("INStartCallIntent") { receiveCallBack($0) }
            .onContinueUserActivity("INStartAudioCallIntent") { receiveCallBack($0) }
            .onContinueUserActivity("INStartVideoCallIntent") { receiveCallBack($0) }
            .task {
                // `networkPath.start()` et `session.bootstrap()` ont migré dans
                // `bootstrapIfNeeded` : la scène CarPlay a besoin des deux, et
                // elle peut se connecter sans qu'aucune fenêtre n'apparaisse.
                // Les ponts `AppDelegate.shared*` sont désormais posés par
                // `AppServicesHolder` à la construction du graphe — donc avant
                // le premier rendu, là où ils arrivaient trop tard pour une push
                // silencieuse reçue au lancement.
                //
                // PushKit doit être prêt avant tout `await` de bootstrap : au
                // lancement à froid provoqué par une push VoIP, retarder la
                // création du registre peut faire expirer le watchdog avant
                // le report CallKit. Le token n'est associé au compte qu'après
                // authentification par `registerPushIfAuthenticated`.
                services.callManager.registerForVoIPPushes()
                // Best-effort et NON bloquant : lancé en parallèle du
                // bootstrap pour ne pas rallonger le démarrage. Un échec
                // laisse l'état à `.unknown`, donc l'app fonctionne.
                //
                // Lancée en arrière-plan sans fenêtre visible, l'app ne fait que le
                // nécessaire (session, push, appels, verrou, files en attente) ;
                // les relectures pour l'affichage partent à la première visibilité.
                let launchedInBackground = UIApplication.shared.applicationState == .background
                if !launchedInBackground { Task { await services.versionPolicy.refresh() } }
                await services.bootstrapIfNeeded(session: session)
                if !launchedInBackground { refreshEmailVerificationIfPossible() }
                await registerPushIfAuthenticated(session.state)
                // Verrouillage biométrique à l'ouverture (si activé + authentifié). Si
                // iOS avait fermé l'app et que le délai de déconnexion est écoulé,
                // la session se ferme aussi.
                if case .authenticated = session.state {
                    if appLock.coldLaunchExceedsAutoLogout() {
                        Task { await session.logout() }
                    } else {
                        appLock.lockOnActivationIfNeeded()
                    }
                }
                if launchedInBackground {
                    launchRefreshesDeferred = true
                    // Devenue visible pendant l'amorçage : rien ne les relancerait.
                    if UIApplication.shared.applicationState != .background { await runDeferredLaunchRefreshes() }
                } else {
                    await runLaunchRefreshes()
                }
            }
            .onChangeCompat(of: session.state) { oldState, newState in
                // Un login effectué dans une session déjà lancée (cas nominal
                // installation → premier login, ou après logout/login) doit lui
                // aussi déclencher l'enregistrement push/VoIP — sinon l'utilisateur
                // ne reçoit ni notifications ni appels tant qu'il ne relance pas
                // l'app à froid. Les deux appels sont idempotents.
                if authenticatedUserID(in: oldState) != authenticatedUserID(in: newState) {
                    windowRouter.dockScroll.closeMenu()
                    windowRouter.tabActions.reset()
                    services.resetAccountPresentationState()
                    addressStore.restart()
                    // « Mon pays » appartient au compte précédent.
                    MapMarketStore.saveAccountDefault(nil)
                }
                Task {
                    await registerPushIfAuthenticated(newState)
                    if case .authenticated = newState {
                        await services.customSites.retryPending()
                    }
                }
                if case .authenticated = newState {
                    // Session rétablie par un lancement en arrière-plan : les relectures
                    // d'affichage attendent la première visibilité (PRF-A1).
                    let inBackground = UIApplication.shared.applicationState == .background
                    if inBackground { launchRefreshesDeferred = true }
                    // E2EE-AUTO §4.1 : l'appareil s'inscrit seul à la connexion.
                    if !inBackground, LaunchRefreshGate.shouldRun("e2ee-enroll") {
                        Task { await services.enrollE2EEAutoDevice() }
                    }
                    if !inBackground { refreshEmailVerificationIfPossible() }
                    services.epochRotations.resume()
                    appLock.lockOnActivationIfNeeded()
                    if !inBackground {
                        Task {
                            if LaunchRefreshGate.shouldRun("preferences"),
                               let preferences = await addressStore.refresh(using: services.privacy) {
                                unitsStore.apply(preferences.unitsSystem)
                                MapMarketStore.saveAccountDefault(preferences.defaultMarket)
                            }
                            addressStore.applyTone()
                        }
                        // Langue du compte : envoyée à chaque connexion (le compte a pu en
                        // changer sur le site), sinon seulement quand celle de l'app change.
                        let signedIn: Bool = {
                            switch oldState {
                            case .loggedOut, .requires2FA: return true
                            default: return false
                            }
                        }()
                        Task { await AccountLocaleSync.sync(api: services.api, force: signedIn) }
                    }
                    Task {
                        if !inBackground, LaunchRefreshGate.shouldRun("presence-settings") {
                            await services.livePresence.refreshSharingSettings()
                        }
                        if case .authenticated(let user) = newState {
                            if LaunchRefreshGate.shouldRun("live-share") {
                                await services.liveShare.bootstrap(currentUserId: user.id)
                            }
                            await services.speedtest.retryPendingSaves()
                        }
                    }
                } else {
                    services.epochRotations.stop()
                    appLock.reset()   // jamais verrouillé par-dessus l'écran de login
                    services.livePresence.stopForSignOut()
                    services.liveShare.stopForSignOut()
                }
            }
            .onChangeCompat(of: hasCompletedOnboarding) { _, completed in
                guard completed else { return }
                Task { await registerPushIfAuthenticated(session.state) }
            }
            .onReceive(NotificationCenter.default.publisher(for: E2EEV2RotationEvents.resume).receive(on: RunLoop.main)) { note in
                guard let owner = note.userInfo?["owner"] as? String,
                      let id = note.userInfo?["session"] as? String else { return }
                services.epochRotations.resume(expected: .init(ownerScopeId: owner, sessionId: id))
            }
            // Époque rangée ici : sauvegardée vers HK tout de suite (E2EE-AUTO §5.2).
            .onReceive(NotificationCenter.default.publisher(for: E2EEV2EpochEvents.didAdvance).receive(on: RunLoop.main)) { note in
                guard let advance = E2EEV2EpochEvents.advance(from: note) else { return }
                services.scheduleHistoryEpochBackfill(ownerNamespace: advance.ownerNamespace)
            }
            // Appareils ajoutés vus dans le journal (E2EE-AUTO §3.5, §7).
            .onReceive(NotificationCenter.default.publisher(for: E2EEAutoDeviceEvents.name).receive(on: RunLoop.main)) { note in
                guard let account = LocalAccountScope.sessionSnapshot(),
                      let added = E2EEAutoDeviceEvents.added(note, ownerScopeId: account.ownerScopeId) else { return }
                Task { await services.handleAddedDevices(added, session: account) }
            }
            // Porte E2EE v2 levée (ou refermée) pendant que l'app tourne.
            .onReceive(NotificationCenter.default.publisher(for: E2EEV2ServerGate.didChange).receive(on: RunLoop.main)) { _ in
                services.epochRotations.resume()
                // Jetons d'appel liés à l'appareil v2 dès l'ouverture des appels.
                if case .authenticated = session.state {
                    Task { await services.callManager.registerVoIPTokenForSession() }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: E2EEV2NotificationContextEvents.refresh).receive(on: RunLoop.main)) { note in
                guard let reason = note.userInfo?["reason"] as? String,
                      reason == "identity" || reason == "credentials" else { return }
                services.epochRotations.resume()
                // Appareil tout juste approuvé (ou identité changée) : ses jetons
                // d'appel v2 partent aussitôt, sinon le premier appel chiffré ne
                // sonne pas app fermée tant que l'app n'a pas été relancée.
                if reason == "identity", case .authenticated = session.state {
                    Task { await services.callManager.registerVoIPTokenForSession() }
                }
            }
            .onChangeCompat(of: scenePhase) { _, phase in
                if phase != .active { onboardingEntry.releaseGuestScene(onboardingScene.id) }
                switch phase {
                case .active:
                    // Lancement fait en arrière-plan : les relectures reportées partent maintenant (PRF-A1).
                    let deferredRefreshes = launchRefreshesDeferred
                    if deferredRefreshes { Task { await runDeferredLaunchRefreshes() } }
                    // Capacité Face ID / code relue hors du fil principal, pour les écrans qui la lisent.
                    Task { await BiometricAuth.reloadCapability() }
                    // Les routes venues de l'extérieur vont à cette fenêtre.
                    services.routing.activate(windowRouter)
                    // Badge de l'icône : le nombre de conversations non lues connu, et non 0 (M16).
                    services.syncIconBadge()
                    // Échecs de speedtest en attente : l'envoi part si son heure est venue (SPEEDTEST-FAIL-1).
                    Task { await SpeedtestFailureReporter.shared.flushIfDue() }
                    // Jeton illisible au lancement (Keychain pas encore déverrouillé) :
                    // on relance l'amorçage au retour au premier plan.
                    if case .offline = session.state, session.credentialsAreUnreadable {
                        Task { await session.retryBootstrap() }
                    }
                    // Verrouillage / déconnexion par inactivité au retour au 1er plan.
                    if case .authenticated = session.state, appLock.willEnterForeground() {
                        Task { await session.logout() }
                    }
                    // Le ton a pu changer depuis un autre appareil.
                    if case .authenticated = session.state {
                        // E2EE-AUTO §4.3 : rotation de la clé d'accord au premier plan.
                        if LaunchRefreshGate.shouldRun("e2ee-enroll") {
                            Task { await services.enrollE2EEAutoDevice() }
                        }
                        Task {
                            // Reportée : la relecture complète (unités, pays) part avec les autres.
                            if !deferredRefreshes, LaunchRefreshGate.shouldRun("preferences") {
                                await addressStore.refresh(using: services.privacy)
                            }
                            addressStore.applyTone()
                        }
                    }
                    if case .authenticated = session.state {
                        // Notifications autorisées depuis les Réglages d'iOS : l'appareil s'enregistre (APL-6).
                        if hasCompletedOnboarding, !AppEnvironment.usesDemoData {
                            Task { await services.push.registerAfterForeground() }
                        }
                        // Rappels de messages : la file d'iOS (64 places) se recale sur le dépôt local (MSG-3).
                        Task { await MessageReminderNotifications.resync() }
                    }
                    // Les bannières de la conversation ouverte, arrivées pendant l'absence, sont lues (MSG-2).
                    if let openId = OpenConversationTracker.conversationId {
                        PushNotificationService.removeDeliveredMessageNotifications(conversationId: openId)
                    }
                    // Retrait de jeton d'appel en attente : rejoué aussi sans compte connecté.
                    Task { await services.callManager.retryPendingVoIPRevocations() }
                    // CALL-INCOMING-03 / CALL-VOIP-04 : ré-enregistrer le token VoIP
                    // et rattraper un appel entrant que le push VoIP aurait manqué.
                    if case .authenticated = session.state {
                        Task {
                            await services.callManager.retryVoIPTokenRegistrationIfNeeded()
                            if LaunchRefreshGate.shouldRun("pending-calls") {
                                await services.callManager.reconcilePendingIncomingCall()
                            }
                            if LaunchRefreshGate.shouldRun("presence-settings") {
                                await services.livePresence.refreshSharingSettings()
                            }
                            if LaunchRefreshGate.shouldRun("e2ee-notification-context") {
                                await services.push.refreshE2eeV2NotificationContext()
                                await services.refreshEncryptedNotificationMirrors()
                            }
                        }
                    }
                    services.enterForeground()
                    services.callManager.sceneDidBecomeActive()
                    Task { await services.versionPolicy.refreshIfStale() }
                case .background:
                    // Badge de l'icône recalculé à la mise en arrière-plan (M16).
                    services.syncIconBadge()
                    if case .authenticated = session.state {
                        Task { await services.refreshInboxBadge(force: true) }
                    }
                    // On ne coupe QUE si plus aucune fenêtre n'est visible.
                    // `scenePhase` est par scène, mais `appLock` et `services`
                    // sont uniques au process : depuis que plusieurs scènes
                    // coexistent, masquer une fenêtre iPad verrouillait celle
                    // restée à l'écran — et pouvait même déconnecter la session
                    // via le délai d'inactivité de `willEnterForeground()`.
                    //
                    // Ne pas appeler `didEnterBackground()` laisse
                    // `backgroundedAt` à nil, ce qui rend le retour au premier
                    // plan de l'autre fenêtre inoffensif : sa garde anti-boucle
                    // s'en charge déjà. Corriger ce seul cas suffit donc.
                    guard !services.hasVisibleWindowScene else { break }
                    services.epochRotations.stop()
                    appLock.didEnterBackground()
                    services.enterBackground()
                default:
                    break
                }
            }
    }

    /// Relectures du compte au lancement : indépendantes, elles partent ensemble
    /// (PRF-5). Le ton reste appliqué après la lecture des préférences.
    private func runLaunchRefreshes() async {
        guard case .authenticated = session.state else { return }
        // Des `Task` qui héritent de l'acteur principal, comme partout ici : elles se croisent aux `await`.
        let account = Task { await refreshAccountPreferencesAtLaunch() }
        let locale = Task { await AccountLocaleSync.sync(api: services.api, force: false) }
        let presence = Task { await refreshPresenceAtLaunch() }
        let migration = Task { await migrateReadyConversationsAtLaunch() }
        await account.value
        await locale.value
        await presence.value
        await migration.value
    }

    private func refreshAccountPreferencesAtLaunch() async {
        if LaunchRefreshGate.shouldRun("preferences"),
           let preferences = await addressStore.refresh(using: services.privacy) {
            unitsStore.apply(preferences.unitsSystem)
            MapMarketStore.saveAccountDefault(preferences.defaultMarket)
        }
        addressStore.applyTone()
    }

    private func refreshPresenceAtLaunch() async {
        // La présence est indépendante des coordonnées : le mode local
        // pilote seulement l'ajout de la position au heartbeat.
        if LaunchRefreshGate.shouldRun("presence-settings") {
            await services.livePresence.refreshSharingSettings()
        }
    }

    private func migrateReadyConversationsAtLaunch() async {
        // §14.2 : les conversations chiffrées prêtes passent en v2 sans attendre leur ouverture.
        if LaunchRefreshGate.shouldRun("migrate-ready") {
            await services.migrateReadyConversations()
        }
    }

    /// Premier affichage après un lancement en arrière-plan : tout ce qui a été reporté part maintenant.
    private func runDeferredLaunchRefreshes() async {
        guard launchRefreshesDeferred else { return }
        launchRefreshesDeferred = false
        refreshEmailVerificationIfPossible()
        await runLaunchRefreshes()
    }

    private var windowRouter: AppRouter {
        windowRouterStore.router(claimingFrom: services.routing)
    }

    private var mustDismissPasswordReset: Bool {
        if services.versionPolicy.state.blocksApp || !hasCompletedOnboarding { return true }
        if case .requires2FA = session.state { return true }
        return false
    }

    private var canPresentPasswordReset: Bool {
        guard !mustDismissPasswordReset, !appLock.isLocked, scenePhase == .active else { return false }
        if case .checking = session.state { return false }
        return true
    }

    private func receiveCallBack(_ activity: NSUserActivity) {
        guard let request = CallRecentsHandle.callBack(from: activity) else { return }
        windowRouter.route(toCallBack: request.conversationId, video: request.video)
    }

    private func receiveAccountOrPostURL(_ url: URL) {
        // Itinéraire demandé par Plans (schéma geo-navigation) : l'AppDelegate
        // ne le reçoit jamais dans une app à scènes (CAR-02).
        if AppDelegate.routeDirectionsRequest(url) { return }
        // Le routeur survit à l'onboarding et à la connexion : un lien ouvert à
        // froid reste disponible quand le fil Communauté est enfin monté.
        if let postID = PostDeepLink.postID(
            from: url,
            appOrigin: AppConfig.current.appBaseURL,
            appScheme: SQSharedConfiguration.urlScheme
        ) {
            windowRouter.route(toPost: postID)
            return
        }
        if let photoID = PhotoDeepLink.photoID(from: url, appOrigin: AppConfig.current.appBaseURL) {
            windowRouter.route(toPhoto: photoID)
            return
        }
        // Bilan mensuel (`/profile/bilan/{yyyy-mm}`, e-mail du 1er du mois).
        if let month = MonthlyRecapLink.month(from: url, appOrigin: AppConfig.current.appBaseURL) {
            windowRouter.route(toRecap: month)
            return
        }
        // Le web a consommé le jeton de confirmation. L'app ne se déclare pas
        // vérifiée sur la foi du lien : elle relit le reçu de /api/auth/me.
        if url.scheme == SQSharedConfiguration.urlScheme, url.host == "verify-email" {
            pendingEmailVerificationRefresh = true
            refreshEmailVerificationIfPossible()
            return
        }
        switch PasswordResetLink.parse(url, origin: AppConfig.current.appBaseURL) {
        case .unrelated: break
        case .invalid: passwordResetRoute = PasswordResetRoute(content: .invalid)
        case .request(let request):
            if passwordResetRoute?.contains(request) != true { passwordResetRoute = PasswordResetRoute(request: request) }
        }
    }

    private func refreshEmailVerificationIfPossible() {
        guard pendingEmailVerificationRefresh, case .authenticated = session.state else { return }
        pendingEmailVerificationRefresh = false
        Task { await session.refreshUser() }
    }

    private func closePasswordReset(_ id: UUID) {
        if passwordResetRoute?.id == id { passwordResetRoute = nil }
    }

    private func completePasswordReset(_ id: UUID) {
        guard passwordResetRoute?.id == id else { return }
        // Remplacer la route retire son jeton du modèle pendant la confirmation.
        passwordResetRoute = PasswordResetRoute(id: id, content: .completed)
    }
}

struct RootView: View {
    nonisolated static let guestPreferenceKey = "sq_browseAsGuest"
    let onboardingSceneID: UUID
    let hasPriorityAuthRoute: Bool
    @AppStorage(RootView.guestPreferenceKey) private var guestBrowsing = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var guestLease: OnboardingGuestLease?
    @State private var guestEntryInFlight = false
    @State private var mainApplicationAppeared = false
    /// Question du ton (tutoiement ou vouvoiement), au plus une fois par jour.
    @State private var showsAddressPrompt = false
    /// Identité membre v1 : « Ton nom d'utilisateur », à garder ou changer, non repoussable.
    @State private var showsUsernameConfirmation = false
    /// Nom affiché facultatif, proposé en entrant dans Communauté (fil et messagerie).
    @State private var showsDisplayNamePrompt = false
    /// Appareils ajoutés à son compte, tirés du journal vérifié (E2EE-AUTO §4.2).
    @StateObject private var newDeviceAlerts = E2EEAutoNewDeviceAlertCoordinator()
    /// Fourche ou retour en arrière du journal gardé ici (E2EE-AUTO §3.5) : passe avant les autres invites.
    @StateObject private var logAlerts = E2EEAutoLogAlertCoordinator()
    /// « C'est moi » (E2EE-AUTO §5.3) : demande de cet appareil et demandes des autres.
    @StateObject private var historyRequests = E2EEAutoHistoryRequestCoordinator.live(services: AppServicesHolder.services)
    /// « Nouvelle clé d'historique » (E2EE-AUTO §5.1 r23) : bandeau dans Messages, fenêtre au toucher.
    @StateObject private var historyKeyAlerts = E2EEAutoHistoryKeyAlertCoordinator()
    /// Carte « Protège ton compte » (contrat 2FA r3.4, §6) : en tête de la liste Messages.
    @StateObject private var securityPrompt = SecurityPromptCoordinator()
    /// Rapports de plantage : une question, une fois par appareil, invités compris.
    @ObservedObject private var crashConsent = CrashReportingConsentStore.shared
    @EnvironmentObject private var addressStore: SQAddressStore
    @EnvironmentObject private var onboardingEntry: OnboardingEntryState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var session: AuthSessionViewModel
    @EnvironmentObject private var callManager: CallManager
    @EnvironmentObject private var networkPath: NetworkPathMonitor
    @EnvironmentObject private var appLock: AppLockController
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var versionPolicy: VersionPolicyService

    /// Jamais pendant un appel ni par-dessus une autre invite ; jamais
    /// avant la fin de l'onboarding (RootView n'existe pas avant) ni pour un invité.
    private func refreshAddressPrompt() {
        guard !showsAddressPrompt, newDeviceAlerts.presented == nil, !logAlerts.isPresented,
              !callManager.showCallScreen, callManager.activeCall == nil,
              SQAddress.shouldAsk(isAuthenticated: isAuthenticated, chosen: addressStore.chosen,
                                  appIsFrench: SQAddress.appIsFrench, lastAsked: SQAddress.lastAsked)
        else { return }
        SQAddress.markAsked()
        showsAddressPrompt = true
    }

    /// Achats App Store à livrer au serveur (contrat abonnements v1 §5) : au
    /// lancement et au retour au premier plan, silencieusement.
    private func reconcileAppStoreTransactions() {
        guard isAuthenticated else { return }
        Task { await services.entitlements.reconcileAppStoreTransactions() }
    }

    /// L'écran ne se repousse pas : il attend un profil relu sur le serveur depuis ce
    /// lancement (jamais sur le seul cache, donc jamais hors ligne) et laisse passer un lien
    /// vers un contenu, puis il se décide au prochain changement d'onglet ou retour dans l'app.
    private func refreshUsernameConfirmation() {
        guard !showsUsernameConfirmation, !AppEnvironment.usesDemoData, !router.hasPendingContentRoute,
              let user = authenticatedUser, user.needsHandleConfirmation,
              session.serverProfileUserID == user.id else { return }
        #if DEBUG
        // Les tours de tests UI injectent le jeton d'un compte de test : l'écran, non repoussable,
        // les bloquerait. `--qa-username-confirmation-live` le remet pour l'essayer avec ce compte.
        if AppEnvironment.injectedAuthToken != nil, !AppEnvironment.hasQAFlag("username-confirmation-live") { return }
        #endif
        showsUsernameConfirmation = true
    }

    /// Caché, sans être fermé, tant qu'une autre invite ou une alerte de sécurité est à l'écran.
    private var presentsUsernameConfirmation: Bool {
        guard showsUsernameConfirmation, let user = authenticatedUser, user.needsHandleConfirmation,
              session.serverProfileUserID == user.id else { return false }
        return !showsOtherLaunchPrompt
    }

    private var presentsLastBackupCodeNotice: Bool {
        session.lastBackupCodeNotice && isAuthenticated && !showsOtherLaunchPrompt && !presentsUsernameConfirmation
            && !presentsDisplayNamePrompt && !presentsCrashConsent && !callManager.showCallScreen
    }

    /// Au-dessous de toutes les autres invites : cachée, sans être fermée, tant que
    /// l'une d'elles ou une alerte de sécurité est à l'écran.
    private var presentsCrashConsent: Bool {
        crashConsent.needsDecision && !showsOtherLaunchPrompt && !presentsUsernameConfirmation
            && !presentsDisplayNamePrompt
    }

    private var showsOtherLaunchPrompt: Bool {
        showsAddressPrompt || newDeviceAlerts.presented != nil || logAlerts.isPresented
            || showsHistoryApproval || showsHistoryRequester || showsHistoryKeyAlert
    }

    /// Le nom affiché se propose là où les autres le lisent : en entrant dans Communauté (fil et
    /// messagerie), après « Ton nom d'utilisateur », sans passer devant un lien vers un contenu.
    private func refreshDisplayNamePrompt() {
        guard !showsDisplayNamePrompt, !showsUsernameConfirmation, router.selectedTab == .community,
              !router.hasPendingContentRoute, !AppEnvironment.usesDemoData,
              let user = authenticatedUser, session.serverProfileUserID == user.id,
              DisplayNamePromptPolicy.shouldPresent(user: user) else { return }
        #if DEBUG
        if AppEnvironment.injectedAuthToken != nil, !AppEnvironment.hasQAFlag("display-name-prompt-live") { return }
        #endif
        DisplayNamePromptPolicy.markPresented(userID: user.id)
        showsDisplayNamePrompt = true
    }

    private var presentsDisplayNamePrompt: Bool {
        guard showsDisplayNamePrompt, let user = authenticatedUser, session.serverProfileUserID == user.id,
              MemberIdentity.name(user.name, handle: nil) == nil else { return false }
        return !presentsUsernameConfirmation && !showsOtherLaunchPrompt
    }

    /// Comme les autres invites : jamais pendant un appel ni par-dessus l'une d'elles.
    /// L'alerte de fourche, lue dans le trousseau sans réseau, passe la première.
    private func refreshNewDeviceAlert() {
        guard SQFeatures.e2eeAutoLogEnabled, isAuthenticated, !callManager.showCallScreen, callManager.activeCall == nil,
              !showsAddressPrompt, !AppEnvironment.usesDemoData, newDeviceAlerts.presented == nil,
              let session = LocalAccountScope.sessionSnapshot() else { return }
        let services = services
        logAlerts.refresh(ownerScopeId: session.ownerScopeId) {
            .live(alert: $0, ownerScopeId: session.ownerScopeId, services: services)
        }
        guard !logAlerts.isPresented else { return }
        let api = services.api
        Task {
            await newDeviceAlerts.refresh(ownerNamespace: session.ownerNamespace) { E2EEAutoDevicesViewModel.live(api: api) }
        }
    }

    /// `seq` annoncé par un push et pas encore atteint : relu au premier plan.
    private func readOwnDevicesAfterAddedPush() {
        guard isAuthenticated, !AppEnvironment.usesDemoData, LaunchRefreshGate.shouldRun("own-devices") else { return }
        let services = services
        Task { await services.readOwnDevicesAfterAddedPush() }
    }

    private var showsHistoryApproval: Bool {
        historyRequests.approval != nil && newDeviceAlerts.presented == nil && !logAlerts.isPresented
    }

    private var showsHistoryRequester: Bool {
        historyRequests.presentsRequester && historyRequests.approval == nil && newDeviceAlerts.presented == nil && !logAlerts.isPresented
    }

    /// Ouverte par le bandeau : cachée, sans être fermée, sous la fourche, « Nouvel appareil » et
    /// les demandes « C'est moi ».
    private var showsHistoryKeyAlert: Bool {
        historyKeyAlerts.isPresented && historyKeyAlerts.model != nil && newDeviceAlerts.presented == nil
            && !logAlerts.isPresented && !showsHistoryApproval && !showsHistoryRequester
    }

    /// Demandes relues au premier plan puis toutes les 60 s ; rien en arrière-plan.
    private func refreshHistoryRequests(active: Bool) {
        guard active, SQFeatures.e2eeAutoLogEnabled, isAuthenticated, !AppEnvironment.usesDemoData else {
            historyRequests.resignedActive()
            return
        }
        historyRequests.becameActive()
    }

    var body: some View {
        let _ = SQRenderProbe.hit("root")
        Group {
            if AppEnvironment.showsCommentsQA {
                CommentsQAScreen()
            } else if AppEnvironment.showsSentinelleAlertSettingsQA {
                SentinelleAlertSettingsQAScreen()
            } else if AppEnvironment.showsRemoteImageQA {
                RemoteImageQAScreen()
            } else if AppEnvironment.showsE2EEReportQA {
                E2EEV2MessageReportQAScreen()
            } else if AppEnvironment.showsAutoLogAlertQA {
                E2EEAutoLogAlertQAScreen()
            } else if AppEnvironment.showsAutoLogMismatchQA {
                E2EEAutoAccountAlertQAScreen()
            } else if AppEnvironment.showsAutoSafetyCodeQA {
                E2EEAutoSafetyCodeQAScreen()
            } else if AppEnvironment.showsAutoNewDeviceQA {
                E2EEAutoNewDeviceAlertQAScreen()
            } else if AppEnvironment.showsAutoHistoryKeyAlertQA {
                E2EEAutoHistoryKeyAlertQAScreen()
            } else if AppEnvironment.showsAutoHistoryRequestQA || AppEnvironment.showsAutoHistoryApprovalQA {
                E2EEAutoHistoryRequestQAScreen(approval: AppEnvironment.showsAutoHistoryApprovalQA)
            } else if AppEnvironment.showsAutoAttachmentsQA {
                E2EEAutoAttachmentsQAScreen()
            } else if AppEnvironment.showsAutoDevicesQA {
                E2EEAutoDevicesQAScreen()
            } else if let variant = AppEnvironment.twoFactorBackupQAVariant {
                TwoFactorBackupCodesQAScreen(variant: variant)
            } else if let variant = AppEnvironment.monthlyRecapQAVariant, MonthlyRecapQAScreen.screenVariants.contains(variant) {
                MonthlyRecapQAScreen(variant: variant)
            } else if AppEnvironment.showsUsernameConfirmationQA {
                UsernameConfirmationQAScreen()
            } else if AppEnvironment.showsDisplayNamePromptQA {
                DisplayNamePromptQAScreen()
            } else if AppEnvironment.showsApprovalScannerQA {
                // Au simulateur, sans caméra : le message de repli.
                E2EEV2ApprovalScannerView { _ in }
            } else if case .updateRequired(let message, let storeURL) = versionPolicy.state {
                // Un ancien build ne construit rien d'autre : le dock restait
                // atteignable sous un simple overlay de mise à jour forcée.
                ForcedUpdateView(message: message, storeURL: storeURL)
                    // Plus d'interface pour arrêter un trajet en cours (MES-02).
                    .onAppear { services.stopMeasurementSessions() }
            } else if isAuthenticated || isGuestApplicationAllowed {
                MainTabView(user: authenticatedUser)
                    .id(addressStore.treeRevision)
                    // Bandeau de l'historique dans Messages.
                    .environmentObject(historyRequests)
                    .environmentObject(historyKeyAlerts)
                    .environmentObject(securityPrompt)
                    .onAppear {
                        mainApplicationAppeared = true
                        acknowledgeGuestPresentation()
                        refreshAddressPrompt()
                        refreshNewDeviceAlert()
                        refreshHistoryRequests(active: true)
                        refreshUsernameConfirmation()
                        reconcileAppStoreTransactions()
                    }
                    .onDisappear { mainApplicationAppeared = false; historyRequests.resignedActive() }
                    .onChangeCompat(of: session.serverProfileUserID) { _, _ in refreshUsernameConfirmation() }
                    .onChangeCompat(of: addressStore.chosen) { _, _ in refreshAddressPrompt() }
                    // Un ton choisi dans Réglages s'applique au changement d'onglet : l'écran
                    // qu'on quitte n'a plus rien à perdre.
                    .onChangeCompat(of: router.selectedTab) { _, _ in
                        addressStore.applyTone()
                        refreshUsernameConfirmation()
                        refreshDisplayNamePrompt()
                    }
                    .onChangeCompat(of: scenePhase) { _, phase in
                        if phase == .active {
                            refreshAddressPrompt(); refreshNewDeviceAlert()
                            readOwnDevicesAfterAddedPush()
                            refreshUsernameConfirmation()
                            reconcileAppStoreTransactions()
                        }
                        refreshHistoryRequests(active: phase == .active)
                    }
                    .onReceive(NotificationCenter.default.publisher(for: E2EEAutoHistoryRequestCoordinator.historyKeyMissing).receive(on: RunLoop.main)) { note in
                        guard note.userInfo?["ownerNamespace"] as? String == LocalAccountScope.sessionSnapshot()?.ownerNamespace else { return }
                        if note.userInfo?["activate"] as? Bool == true {
                            historyRequests.activationNeeded()
                        } else if let hkPubB64 = note.userInfo?["hkPubB64"] as? String {
                            historyRequests.historyKeyMissing(hkPubB64: hkPubB64)
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: E2EEAutoHistoryKeyAlertCoordinator.changed).receive(on: RunLoop.main)) { note in
                        historyKeyAlerts.apply(note.userInfo, ownerNamespace: LocalAccountScope.sessionSnapshot()?.ownerNamespace)
                    }
                    .onReceive(NotificationCenter.default.publisher(for: E2EEAutoHistoryRequestCoordinator.requestsChanged).receive(on: RunLoop.main)) { note in
                        let closed = note.userInfo?["closedRequestId"] as? String
                        Task {
                            if let closed { await historyRequests.requestClosed(closed) } else { await historyRequests.refresh() }
                        }
                    }
                    .onChangeCompat(of: callManager.showCallScreen) { _, shown in
                        if !shown { refreshAddressPrompt(); refreshNewDeviceAlert() }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: E2EEAutoNewDeviceAlerts.didChange).receive(on: RunLoop.main)) { _ in
                        refreshNewDeviceAlert()
                    }
                    // Push « Nouvel appareil » (révision 21) : son propre compte relu.
                    .onReceive(NotificationCenter.default.publisher(for: E2EEAutoNewDeviceAlerts.pushReceived).receive(on: RunLoop.main)) { _ in
                        readOwnDevicesAfterAddedPush()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: E2EEAutoLogAlerts.didChange).receive(on: RunLoop.main)) { _ in
                        refreshNewDeviceAlert()
                    }
                    // Calque plutôt que `fullScreenCover` : l'écran d'appel, présenté
                    // plus haut, doit pouvoir passer devant. Deux présentations
                    // modales concurrentes, et l'appel entrant restait invisible.
                    .accessibilityHidden(showsAddressPrompt || newDeviceAlerts.presented != nil || logAlerts.isPresented
                                         || showsHistoryApproval || showsHistoryRequester || showsHistoryKeyAlert
                                         || presentsUsernameConfirmation
                                         || presentsDisplayNamePrompt || presentsCrashConsent)
                    .overlay {
                        if presentsCrashConsent {
                            CrashReportingConsentPrompt(store: crashConsent) {}
                                .accessibilityAddTraits(.isModal)
                                .transition(.move(edge: .bottom))
                        }
                    }
                    .sqAnimation(SQMotion.smooth, value: presentsCrashConsent)
                    .overlay {
                        if showsAddressPrompt {
                            SQAddressFormPrompt(onClose: {
                                showsAddressPrompt = false
                                addressStore.applyTone()
                                refreshNewDeviceAlert()
                            })
                            .accessibilityAddTraits(.isModal)
                            .transition(.move(edge: .bottom))
                        }
                    }
                    .overlay {
                        // Sous les alertes de sécurité, qui se dessinent par-dessus.
                        if presentsUsernameConfirmation, let user = authenticatedUser {
                            UsernameConfirmationView(
                                user: user,
                                check: { [users = services.users] in try await users.checkHandleAvailability($0) },
                                save: { [users = services.users] in try await users.updateProfile($0) },
                                onSaved: { updated in
                                    session.applyProfileIdentity(updated)
                                    showsUsernameConfirmation = false
                                    // Le nom affiché vient d'être proposé sur cet écran : pas avant une semaine.
                                    DisplayNamePromptPolicy.markPresented(userID: updated.id)
                                    Task { await session.refreshUser() }
                                }
                            )
                            .id(user.id)
                            .accessibilityAddTraits(.isModal)
                            .transition(.move(edge: .bottom))
                        }
                    }
                    .sqAnimation(SQMotion.smooth, value: presentsUsernameConfirmation)
                    .overlay {
                        if presentsDisplayNamePrompt, let user = authenticatedUser {
                            DisplayNamePromptView(
                                user: user,
                                save: { [users = services.users] in try await users.updateProfile($0) },
                                onSaved: { updated in
                                    session.applyProfileIdentity(updated)
                                    showsDisplayNamePrompt = false
                                },
                                onLater: { showsDisplayNamePrompt = false }
                            )
                            .id(user.id)
                            .accessibilityAddTraits(.isModal)
                            .transition(.move(edge: .bottom))
                        }
                    }
                    .sqAnimation(SQMotion.smooth, value: presentsDisplayNamePrompt)
                    // Règle B des codes de secours (contrat 2FA r3.3) : la connexion a utilisé le
                    // dernier code. Une fois, après les autres invites, avec un accès aux Réglages.
                    .modifier(LastBackupCodeNoticeModifier(isPresented: Binding(
                        get: { presentsLastBackupCodeNotice },
                        set: { if !$0 { session.lastBackupCodeNotice = false } }
                    ), openSecurity: { router.route(toProfileScreen: .settings) }))
                    .overlay {
                        if let presented = newDeviceAlerts.presented, let model = newDeviceAlerts.model {
                            E2EEAutoNewDeviceAlertView(deviceId: presented.deviceId, model: model) { resolved in
                                newDeviceAlerts.close(resolved: resolved)
                                // Un autre appareil ajouté attend peut-être son tour.
                                refreshNewDeviceAlert()
                            }
                            .accessibilityAddTraits(.isModal)
                            .transition(.move(edge: .bottom))
                        }
                    }
                    .sqAnimation(SQMotion.smooth, value: showsAddressPrompt)
                    .overlay {
                        if let model = logAlerts.model {
                            E2EEAutoLogAlertView(model: model) {
                                logAlerts.close(ownerScopeId: LocalAccountScope.sessionSnapshot()?.ownerScopeId)
                                refreshNewDeviceAlert()
                                refreshAddressPrompt()
                            }
                            .accessibilityAddTraits(.isModal)
                            .transition(.move(edge: .bottom))
                        }
                    }
                    .overlay {
                        if showsHistoryKeyAlert, let model = historyKeyAlerts.model {
                            E2EEAutoHistoryKeyAlertView(
                                coordinator: historyKeyAlerts, model: model,
                                onItsMe: {
                                    // A3 : la demande « C'est moi » de cet appareil s'ouvre au passage suivant.
                                    historyKeyAlerts.itsMe()
                                    historyRequests.expectKeyChange()
                                    let services = services
                                    Task { await services.runE2EEAutoHistoryKeySteps() }
                                },
                                onRevoked: {
                                    // Signataire retiré : la rotation depuis la base peut partir.
                                    let services = services
                                    Task { await services.runE2EEAutoHistoryKeySteps() }
                                }
                            )
                            .accessibilityAddTraits(.isModal)
                            .transition(.move(edge: .bottom))
                        }
                    }
                    .overlay {
                        // Après la fourche et l'alerte « Nouvel appareil » : celle-ci
                        // offre « Ce n'est pas moi » pour le même appareil.
                        if showsHistoryApproval {
                            E2EEAutoHistoryApprovalView(coordinator: historyRequests)
                                .accessibilityAddTraits(.isModal)
                                .transition(.move(edge: .bottom))
                        } else if showsHistoryRequester {
                            E2EEAutoHistoryRequesterView(coordinator: historyRequests)
                                .accessibilityAddTraits(.isModal)
                                .transition(.move(edge: .bottom))
                        }
                    }
                    .sqAnimation(SQMotion.smooth, value: newDeviceAlerts.presented)
                    .sqAnimation(SQMotion.smooth, value: logAlerts.isPresented)
                    .sqAnimation(SQMotion.smooth, value: showsHistoryApproval)
                    .sqAnimation(SQMotion.smooth, value: showsHistoryRequester)
                    .sqAnimation(SQMotion.smooth, value: showsHistoryKeyAlert)
            } else {
                switch session.state {
                case .checking:
                    LaunchLoadingView()
                case .loggedOut, .requires2FA:
                    LoginView(onContinueAsGuest: { enterGuestApplication() })
                case .offline:
                    OfflineRetryView()
                case .authenticated:
                    // Déjà pris par `isAuthenticated` plus haut.
                    EmptyView()
                }
            }
        }
        .sqAnimation(SQMotion.smooth, value: session.state)
        .sqCover(isPresented: $callManager.showCallScreen) {
            CallScreen(callManager: callManager)
                .modifier(SQWindowCornerScope())
        }
        // Les bandeaux du haut partagent un même conteneur : chacun se place sous
        // la hauteur réelle du précédent (Dynamic Type compris), sans se superposer.
        .overlay(alignment: .top) {
            VStack(spacing: 0) {
                OfflineBanner(isVisible: !networkPath.isOnline)
                // Écran d'appel réduit : on y revient par ce bandeau (SOC-13).
                ActiveCallBanner(callManager: callManager)
                    .padding(.top, SQSpace.xs)
                    .sqAnimation(SQMotion.smooth, value: callManager.showCallScreen)
                SQInAppNotificationHost()
                    .padding(.top, SQSpace.sm)
            }
        }
        // La fenêtre de protection couvre aussi les feuilles présentées, tout
        // en conservant leurs tâches et les mesures déjà en cours.
        .background(AppPrivacyShield(lock: appLock, authenticated: isAuthenticated))
        .sqAnimation(SQMotion.smooth, value: versionPolicy.state)
        .onAppear { consumeOnboardingDestination() }
        .onChangeCompat(of: onboardingResolution) { _, _ in consumeOnboardingDestination() }
        .onChangeCompat(of: onboardingEntry.guestPresentationRevision) { _, _ in consumeOnboardingDestination() }
        .onChangeCompat(of: session.isBusy) { _, busy in if !busy { consumeOnboardingDestination() } }
        .onChangeCompat(of: scenePhase) { _, phase in
            if phase == .active { consumeOnboardingDestination(); acknowledgeGuestPresentation() }
            else if let lease = guestLease, !lease.didPresent { lease.release(); guestLease = nil }
        }
        .onChangeCompat(of: isAuthenticated) { _, authenticated in
            if authenticated { guestBrowsing = false; guestLease?.release(); guestLease = nil }
            else { newDeviceAlerts.reset(); logAlerts.reset(); historyRequests.reset(); historyKeyAlerts.reset() }
        }
        // CALL-VOIP-07 : au retour du réseau (sortie de tunnel/mode avion), si le
        // dernier enregistrement du token VoIP avait échoué, on le rejoue — sinon
        // l'utilisateur resterait injoignable jusqu'au prochain passage foreground.
        .onChangeCompat(of: networkPath.isOnline) { _, online in
            // Sans compte connecté aussi : un jeton d'appel retiré hors ligne attend ce retour du réseau.
            if online { Task { await callManager.retryPendingVoIPRevocations() } }
            guard online, case .authenticated = session.state else { return }
            services.epochRotations.resume()
            services.refreshFavoritesForCurrentAccount()
            // Tout ce qui attendait le réseau repart, pas seulement les sites.
            services.pendingQueues.flush()
            Task {
                await callManager.retryVoIPTokenRegistrationIfNeeded()
                await callManager.retryPendingCallTerminations()
            }
        }
    }

    private var isAuthenticated: Bool {
        if case .authenticated = session.state { return true }
        return false
    }

    private var authenticatedUser: AuthUser? {
        if case .authenticated(let user) = session.state { return user }
        return nil
    }

    private var isGuestApplicationAllowed: Bool {
        guard guestBrowsing, case .loggedOut = session.state else { return false }
        return session.canBrowseAsGuest || (mainApplicationAppeared && session.isBusy)
    }

    private var onboardingResolution: OnboardingEntryState.Resolution {
        let access: OnboardingEntryState.Access
        switch session.state {
        case .checking: access = .checking
        case .loggedOut: access = .loggedOut
        case .requires2FA: access = .twoFactor
        case .offline: access = .offline
        case .authenticated: access = .authenticated
        }
        let updateRequired: Bool
        if case .updateRequired = versionPolicy.state { updateRequired = true }
        else { updateRequired = false }
        return onboardingEntry.resolve(access: access, updateRequired: updateRequired,
            locked: appLock.isLocked, hasExternalRoute: router.hasPendingContentRoute || hasPriorityAuthRoute)
    }

    private func consumeOnboardingDestination() {
        switch onboardingResolution {
        case .authenticated(let request):
            router.routeFromOnboarding(to: request.destination)
            onboardingEntry.consume(request)
        case .superseded(let request):
            onboardingEntry.consume(request)
        case .guest(let request):
            guard scenePhase == .active, !session.isBusy, !guestEntryInFlight,
                  guestLease?.isValid != true,
                  let lease = reserveOnboardingGuest(request) else { return }
            enterGuestApplication(lease: lease)
        case .wait: break
        }
    }

    private func enterGuestApplication(lease: OnboardingGuestLease? = nil) {
        guard !session.isBusy, !guestEntryInFlight else { return }
        guestEntryInFlight = true
        guestLease = lease
        Task {
            defer { guestEntryInFlight = false }
            let allowed: Bool
            if session.canBrowseAsGuest { allowed = true }
            else { allowed = await session.prepareGuestAccess() }
            guard allowed, scenePhase == .active else { lease?.release(); return }
            if case .updateRequired = versionPolicy.state { lease?.release(); return }
            if let lease {
                guard lease.isValid else { return }
                router.routeFromOnboarding(to: lease.request.destination)
            } else {
                if let pending = onboardingEntry.pending { onboardingEntry.consume(pending) }
                if !router.hasPendingContentRoute { router.selectedTab = .home }
            }
            router.isDockHidden = false
            router.dockScroll.reveal(nil)
            guestBrowsing = true
            acknowledgeGuestPresentation()
        }
    }

    private func acknowledgeGuestPresentation() {
        guard mainApplicationAppeared, scenePhase == .active,
              let lease = guestLease, !lease.didPresent else { return }
        if !acknowledgeOnboardingGuest(lease) { lease.release() }
        guestLease = nil
    }

    private func reserveOnboardingGuest(_ request: OnboardingEntryRequest) -> OnboardingGuestLease? {
        guard case .guest(let current) = onboardingResolution, current.id == request.id else { return nil }
        return onboardingEntry.reserveGuestPresentation(request, sceneID: onboardingSceneID)
    }

    private func acknowledgeOnboardingGuest(_ lease: OnboardingGuestLease) -> Bool {
        guard case .guest(let current) = onboardingResolution, current.id == lease.request.id else {
            lease.release()
            return false
        }
        return router.acknowledgeOnboardingGuest(lease)
    }
}

/// Bandeau global discret affiché en haut de l'écran lors d'une perte de
/// connexion réseau (mode avion, tunnel…). Respecte Reduce Motion.
struct OfflineBanner: View {
    let isVisible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if isVisible {
                HStack(spacing: SQSpace.sm) {
                    Image(systemName: "wifi.slash")
                        .font(.system(size: 13, weight: .bold))
                    Text("Hors ligne — certaines actions sont indisponibles")
                        .font(SQFont.archivo(13, .semibold))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Bouton encre du design system : nuit en clair, crème en sombre.
                .foregroundStyle(SQColor.onInk)
                .padding(.horizontal, SQSpace.md)
                .padding(.vertical, SQSpace.sm)
                .frame(maxWidth: .infinity)
                .background(SQColor.label.opacity(0.94))
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                .accessibilityAddTraits(.isStaticText)
            }
        }
        .animation(reduceMotion ? nil : SQMotion.smooth, value: isVisible)
        // Un bandeau qui apparaît en haut de l'écran passe inaperçu avec
        // VoiceOver : on l'annonce, et le retour du réseau aussi (TRX-16).
        .onChangeCompat(of: isVisible) { _, offline in
            UIAccessibility.post(
                notification: .announcement,
                argument: offline
                    ? String(localized: "Hors ligne — certaines actions sont indisponibles")
                    : String(localized: "Connexion rétablie")
            )
        }
    }
}

/// Shown when we have a stored session but couldn't reach the server at launch,
/// so a transient network outage doesn't force a logged-in user back to login.
struct OfflineRetryView: View {
    @EnvironmentObject private var session: AuthSessionViewModel
    @EnvironmentObject private var services: AppServices
    @State private var confirmLogout = false
    @State private var unsent = UnsentItems()

    var body: some View {
        ZStack {
            SQColor.bg.ignoresSafeArea()
            // Aux grandes tailles de texte ou en paysage, le contenu défile au lieu d'être coupé.
            ViewThatFits(in: .vertical) {
                content
                ScrollView { content }
            }
        }
    }

    private var content: some View {
        VStack(spacing: SQSpace.lg) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 52))
                .foregroundStyle(SQColor.brandOrange)
                .accessibilityHidden(true)
            Text("Connexion indisponible")
                .font(SQType.title)
                .sqHeader()
                .foregroundStyle(SQColor.label)
            Text("Impossible de joindre SignalQuest. Vérifie ta connexion puis réessaie.")
                .font(SQType.body)
                .foregroundStyle(SQColor.labelSecondary)
                .multilineTextAlignment(.center)
            // Système typographique + bouton DA (capsule 56 pt) comme le reste de
            // l'app, au lieu d'un .borderedProminent système détonnant (UI-13).
            GradientButton("Réessayer", systemImage: "arrow.clockwise") {
                Task { await session.retryBootstrap() }
            }
            Button("Se déconnecter") {
                Task {
                    unsent = await services.unsentItems()
                    confirmLogout = true
                }
            }
                .font(SQType.body)
                .tint(SQColor.labelSecondary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                // Même confirmation qu'au Profil (TRX-31).
                .sqConfirmation("Te déconnecter ?", isPresented: $confirmLogout) {
                    SQAction("Se déconnecter", role: .destructive) {
                        Task { await session.logout() }
                    }
                } message: {
                    if let warning = unsent.warning {
                        Text(warning)
                    }
                }
        }
        .padding(SQSpace.xxl)
        .frame(maxWidth: .infinity)
    }
}

struct MainTabView: View {
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var router: AppRouter
    @Environment(\.sqDockEdge) private var dockEdge
    @EnvironmentObject private var session: AuthSessionViewModel
    @EnvironmentObject private var appLock: AppLockController
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let user: AuthUser?
    @State private var showGuestReceipts = false
    /// Partage déposé par l'extension « Partager vers SignalQuest », proposé à
    /// l'utilisateur. Chaque dépôt n'est présenté qu'une fois par session : fermer
    /// la feuille sans choisir ne la fait pas revenir à chaque retour dans l'app.
    @State private var receivedShare: ShareInbox.Entry?
    @State private var presentedShareIds = Set<String>()
    /// Dernier onglet de cette fenêtre. @SceneStorage le rend quand iOS a fermé
    /// l'app en arrière-plan, pas après un arrêt forcé par l'utilisateur.
    @SceneStorage("sq.lastTab") private var lastTab = ""
    @State private var didRestoreTab = false
    /// Action choisie dans la palette ⌘K : jouée à sa fermeture, pour qu'une
    /// feuille qu'elle ouvre (publication, conversation) ne rate pas sa présentation.
    @State private var pendingPaletteAction: SQKeyboardAction?
    #if DEBUG
    @State private var showsBlurEditorQA = false
    #endif

    init(user: AuthUser?) {
        self.user = user
    }

    var body: some View {
        let _ = SQRenderProbe.hit("main_tab")
        // « Ton espace » (l'ancien onglet Profil) s'ouvre par l'avatar des en-têtes : la page
        // glisse à droite et laisse voir son bord (refonte de la navigation du 16/12).
        AccountSpaceDrawer(isPresented: $router.showsAccountSpace, swipe: router.accountSpaceSwipe) {
            tabContainer
        } drawer: {
            accountSpace
        }
        .environment(\.sqSignedInUser, user)
        .focusedSceneObject(router)
        .task(id: user?.id) {
            SQQuickActions.install(signedIn: user != nil)
            consumeIntentRoutes()
            restoreLastTabIfNeeded()
            checkShareInbox()
            #if DEBUG
            if AppEnvironment.showsCallEndQA { services.callManager.presentQAEndNotice() }
            if AppEnvironment.showsBlurEditorQA { showsBlurEditorQA = true }
            #endif
            guard user != nil else { return }
            // Le passage de la scène à « active » demande les mêmes badges au même instant :
            // ces relectures de routine se joignent (IOS-058).
            await services.refreshInboxBadge(joiningRecent: true)
            await services.refreshNotificationBadge(joiningRecent: true)
        }
        .modifier(FriendsShareQuestion(
            service: services.livePresence,
            canAsk: user != nil && scenePhase == .active && !appLock.isLocked && receivedShare == nil
        ))
        .sqPresent(isPresented: $showGuestReceipts) {
            NavigationStack { GuestSpeedtestReceiptsView() }
        }
        .sqPresent(item: $receivedShare) { entry in
            ReceivedShareSheet(
                entry: entry,
                onDelivered: { conversation, attachments in
                    deliverShare(entry, to: conversation, attachments: attachments)
                },
                onFeed: { content in shareToFeed(entry, content: content) },
                onIgnore: { finishShare(entry) }
            )
        }
        #if DEBUG
        .sqCover(isPresented: $showsBlurEditorQA) {
            PhotoEditorView(image: PhotoBlur.qaSample(), initialTool: .blur) { _, _ in }
        }
        #endif
        .sqPresent(isPresented: $router.showsCommandPalette, onDismiss: {
            guard let action = pendingPaletteAction else { return }
            pendingPaletteAction = nil
            action.perform(on: router)
        }) {
            SQCommandPalette { action in
                pendingPaletteAction = action
                router.showsCommandPalette = false
            }
        }
        .onChangeCompat(of: scenePhase) { _, phase in
            if phase == .active {
                if user != nil {
                    Task {
                        await services.refreshInboxBadge(force: true, joiningRecent: true)
                        await services.refreshNotificationBadge(force: true, joiningRecent: true)
                    }
                }
                consumeIntentRoutes()
                checkShareInbox()
            }
        }
        // Déverrouillage : un partage arrivé pendant le verrouillage est proposé.
        .onChangeCompat(of: appLock.isLocked) { _, locked in
            if !locked { checkShareInbox() }
        }
        .onChangeCompat(of: router.selectedTab) { _, tab in
            lastTab = tab.rawValue
            // Changement d'onglet (tap, deep-link, intent) : dock redéployé.
            router.dockScroll.reveal(SQMotion.resolve(SQMotion.snappy, reduceMotion))
            if user != nil {
                Task {
                    await services.refreshInboxBadge(joiningRecent: true)
                    // La cloche est dans l'en-tête de chaque onglet.
                    await services.refreshNotificationBadge(joiningRecent: true)
                }
            }
        }
        .onChangeCompat(of: router.isDockHidden) { _, hidden in
            // Retour de conversation : le dock réapparaît toujours déployé
            // (le reset se fait pendant qu'il est masqué, sans pop visible).
            if hidden { router.dockScroll.reveal(nil) }
        }
        .onOpenURL { url in handleDeepLink(url) }
        // Lien universel : `onOpenURL` ne suffit pas au démarrage à froid, où
        // iOS passe par une activité de navigation. Les deux chemins mènent au
        // même routage.
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
            if let url = activity.webpageURL { handleDeepLink(url) }
        }
    }

    /// Dock SignalQuest (piste E) sur toutes les versions d'iOS : icônes seules,
    /// glissé du doigt avec étiquette, masquage qui suit le défilement
    /// (`SQFeatures.signalQuestDockEverywhere`). Le drapeau refermé, iOS 26+ rend
    /// la tab bar système Liquid Glass native et sa rétraction au scroll
    /// (`tabBarMinimizeBehavior`) ; avant iOS 26, le dock reste le seul chemin.
    @ViewBuilder
    private var tabContainer: some View {
        if #available(iOS 26.0, *), !SQDock.isInUse {
            glassTabView
        } else {
            dockTabView
        }
    }

    /// Un test, un trajet ou une note vocale est en cours : revenir à la racine de l'onglet le couperait,
    /// et un trajet ne s'arrête qu'après confirmation (TRB-1).
    private var isWorkInProgress: Bool {
        services.speedtest.isRunning || services.driveTest.isRunning
            || services.experienceSessionIfCreated?.running == true || VoiceNoteRecorder.isRecordingNow
    }

    private var speedtestTab: some View {
        NavigationStack {
            SpeedtestTabRoot(user: user, showGuestReceipts: $showGuestReceipts)
                .sqAccountSpaceSwipe()
                .sqDockNavigationReserve(!router.isDockHidden)
                .sqTabReselection(.speed, isBusy: { isWorkInProgress })
        }
    }

    @ViewBuilder
    private var communityTab: some View {
        if user != nil {
            NavigationStack {
                CommunityTabRoot().sqAccountSpaceSwipe()
                    .sqDockNavigationReserve(!router.isDockHidden)
                    // Le rond de Publier flotte au-dessus de la barre : la liste lui garde sa place.
                    .sqComposeClearance(router.tabActions, active: !router.isDockHidden)
            }
        } else {
            // Sans pile de navigation : la réserve SwiftUI suffit.
            SignedOutTabRoot(context: .community)
                .sqDockSafeArea(SQDock.isInUse && !router.isDockHidden)
        }
    }

    /// L'onglet Messages (16/12) : la messagerie, ses amis et ses appels.
    @ViewBuilder
    private var messagesTab: some View {
        if user != nil {
            NavigationStack {
                MessagesTabRoot().sqAccountSpaceSwipe(rowsHaveSwipeActions: true)
                    .sqDockNavigationReserve(!router.isDockHidden)
                    .sqTabReselection(.messages, isBusy: { isWorkInProgress })
            }
        } else {
            SignedOutTabRoot(context: .messages)
                .sqDockSafeArea(SQDock.isInUse && !router.isDockHidden)
        }
    }

    /// Contenu du tiroir de l'avatar : le Profil, ou la connexion pour un invité.
    @ViewBuilder
    private var accountSpace: some View {
        if let user {
            NavigationStack { ProfileView(user: user).modifier(SQDropsStrayTrailingInset()) }
                // Pas de dock sous le tiroir : ses écrans ne lui gardent pas de place.
                .environment(\.sqHasDock, false)
        } else {
            LoginView(context: .profile)
        }
    }

    // MARK: Tab bar Liquid Glass native (iOS 26+)

    @available(iOS 26.0, *)
    var glassTabView: some View {
        TabView(selection: $router.tabBarSelection) {
            NavigationStack { HomeTabRoot(user: user).sqAccountSpaceSwipe() }
                .tabItem { Label("Accueil", systemImage: "house") }
                .tag(AppRouter.AppTab.home)

            NavigationStack {
                MapTabRoot()
#if DEBUG
                    .sqPushes([
                        .page("anfrMap", isPresented: .constant(AppEnvironment.opensANFRMap)) {
                            ANFRMapView(service: services.anfr)
                        },
                        .page("anfrStats", isPresented: .constant(AppEnvironment.opensANFRStats)) {
                            ANFRStatsView(service: services.anfr)
                        }
                    ])
#endif
            }
                .tabItem { Label("Carte", systemImage: "map") }
                .tag(AppRouter.AppTab.map)

            speedtestTab
                .tabItem { Label("Tester", systemImage: "speedometer") }
                .tag(AppRouter.AppTab.speed)

            communityTab
                .toolbar(router.isDockHidden ? .hidden : .automatic, for: .tabBar)
                .tabItem { Label("Communauté", systemImage: "person.2") }
                .tag(AppRouter.AppTab.community)

            messagesTab
                // La conversation pose isDockHidden : on masque aussi la barre
                // système pour laisser le composer prendre le bas de l'écran.
                .toolbar(router.isDockHidden ? .hidden : .automatic, for: .tabBar)
                .tabItem { Label("Messages", systemImage: "bubble.left.and.bubble.right") }
                .tag(AppRouter.AppTab.messages)
                .badge(user == nil ? 0 : services.unreadConversations)
        }
        // Rétraction au scroll (Liquid Glass) : la barre se réduit en pastille
        // quand on descend et se redéploie quand on remonte. Sur un écran
        // poussé, elle reste déployée.
        .tabBarMinimizeBehavior(router.isDockMinimizeSuspended ? .never : .onScrollDown)
        .tint(SQColor.brandRed)
    }

    // MARK: Dock flottant custom (avant iOS 26)

    /// La tab bar système est masquée sur chaque onglet et remplacée par
    /// `SQDock`, posé à ras de la safe area, qui suit le défilement des racines
    /// d'onglet (`sqDockAutoMinimize`, iOS 18+).
    var dockTabView: some View {
        TabView(selection: $router.tabBarSelection) {
            // Chaque pile garde la place du dock pour tous ses écrans (`sqDockNavigationReserve`) :
            // ils n'ont plus à l'ajouter eux-mêmes (`sqHasDock` à faux).
            NavigationStack {
                HomeTabRoot(user: user).toolbar(.hidden, for: .tabBar).sqAccountSpaceSwipe()
                    .sqDockNavigationReserve(!router.isDockHidden)
                    .sqTabReselection(.home, isBusy: { isWorkInProgress })
            }
                .sqStackKeepsDockSpace(!router.isDockHidden)
                .tag(AppRouter.AppTab.home)

            NavigationStack {
                MapTabRoot()
                    .toolbar(.hidden, for: .tabBar)
                    .sqTabReselection(.map, isBusy: { isWorkInProgress })
#if DEBUG
                    .sqPushes([
                        .page("anfrMap", isPresented: .constant(AppEnvironment.opensANFRMap)) {
                            ANFRMapView(service: services.anfr)
                        },
                        .page("anfrStats", isPresented: .constant(AppEnvironment.opensANFRStats)) {
                            ANFRStatsView(service: services.anfr)
                        }
                    ])
#endif
            }
                // Barre sur le côté (iPhone Duo) : rien ne se pose au bas de la carte.
                .environment(\.sqHasDock, dockEdge == nil)
                .tag(AppRouter.AppTab.map)

            speedtestTab.toolbar(.hidden, for: .tabBar)
                .sqStackKeepsDockSpace(!router.isDockHidden)
                .tag(AppRouter.AppTab.speed)

            communityTab.toolbar(.hidden, for: .tabBar)
                .sqStackKeepsDockSpace(!router.isDockHidden)
                .tag(AppRouter.AppTab.community)

            messagesTab.toolbar(.hidden, for: .tabBar)
                .sqStackKeepsDockSpace(!router.isDockHidden)
                .tag(AppRouter.AppTab.messages)
        }
        .tint(SQColor.brandRed)
        // Glissé sur le dock : la page s'efface sous le dock (voir `SQDockScrubVeil`), et la
        // pilule d'action de l'onglet survolé s'y pose (lot 2 de la refonte).
        .overlay { SQDockScrubVeil(scroll: router.dockScroll, registry: router.tabActions) }
        .overlay(alignment: .bottom) {
            // Onglets posés DANS la safe area, jamais sur l'indicateur home ;
            // seul le fond papier de la barre descend jusqu'au bord.
            if !router.isDockHidden {
                SQDock(
                    selection: $router.tabBarSelection,
                    messagesBadge: user == nil ? 0 : services.unreadConversations,
                    scroll: router.dockScroll,
                    quickActions: { dockQuickActions(for: $0) }
                )
                .padding(.bottom, SQDock.bottomGap)
                .transition(.move(edge: dockEdge.map { $0 == .leading ? .leading : .trailing } ?? .bottom).combined(with: .opacity))
            }
        }
        // L'action de l'onglet, au-dessus de la barre ET de son fondu : la pilule, ou en Communauté
        // le rond carmin flottant (barre A du 22/12).
        .overlay(alignment: .bottomLeading) {
            if !router.isDockHidden {
                if let dockEdge {
                    SQSideAction(registry: router.tabActions, scroll: router.dockScroll, tab: router.selectedTab, edge: dockEdge)
                } else if router.selectedTab == .community {
                    SQCommunityComposeButton(registry: router.tabActions, scroll: router.dockScroll)
                } else {
                    SQTabActionHost(registry: router.tabActions, scroll: router.dockScroll, tab: router.selectedTab)
                }
            }
        }
        // Liquid Glass sans indicateur d'accueil : la capsule et tout ce qui se cale sur elle
        // remontent ensemble (`SQDock.bottomLift`).
        .sqDockBottomLift(!router.isDockHidden)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .sqAnimation(SQMotion.standard, value: router.isDockHidden)
        // Recherche unique (lot 3) : la même feuille depuis l'Accueil, Tester, Communauté et le tiroir.
        .sqPresent(isPresented: $router.showsSearch) {
            NavigationStack { ExploreView(service: services.feed) }
        }
    }

    /// Appui long sur une icône de la barre : les récents de l'onglet, puis ses actions.
    private func dockQuickActions(for tab: AppRouter.AppTab) -> SQDockQuickActions {
        Self.dockQuickActions(
            for: tab,
            signedIn: user != nil,
            conversations: services.recentConversations,
            recentlyViewed: RecentlyViewedStore.items(),
            router: router
        )
    }

    static func dockQuickActions(
        for tab: AppRouter.AppTab,
        signedIn: Bool,
        conversations: [AppServices.RecentConversation],
        recentlyViewed: [RecentlyViewedStore.Item],
        router: AppRouter
    ) -> SQDockQuickActions {
        typealias Item = SQDockQuickActions.Item
        let runTest = Item(id: "runTest", title: String(localized: "Lancer un test"), systemImage: "speedometer") {
            router.requestSpeedtestStartInApp()
        }
        let driveTest = Item(id: "driveTest", title: String(localized: "Drive Test"),
                             systemImage: "location.north.line.fill") { router.requestDriveTest() }
        switch tab {
        case .home, .speed:
            return SQDockQuickActions(actions: [runTest, driveTest])
        case .map:
            // Sites et lieux consultés sur cet appareil, les plus récents d'abord.
            let recents = recentlyViewed.compactMap { item -> Item? in
                switch item.kind {
                case .site:
                    let title = item.title.isEmpty ? (item.siteNumber ?? "") : item.title
                    guard !title.isEmpty else { return nil }
                    return Item(id: "site.\(item.targetId)", title: title, subtitle: item.subtitle,
                                systemImage: "antenna.radiowaves.left.and.right") {
                        router.route(toSite: item.targetId, market: item.market)
                    }
                case .place:
                    guard !item.title.isEmpty, let latitude = item.latitude, let longitude = item.longitude else { return nil }
                    return Item(id: "place.\(item.targetId)", title: item.title, subtitle: item.subtitle,
                                systemImage: "mappin") {
                        router.selectedTab = .map
                        router.pendingMapFocus = Coordinates(latitude: latitude, longitude: longitude)
                    }
                case .profile:
                    return nil
                }
            }
            let search = Item(id: "searchMap", title: String(localized: "Rechercher sur la carte"),
                              systemImage: "magnifyingglass") { SQKeyboardAction.searchMap.perform(on: router) }
            return SQDockQuickActions(recents: Array(recents.prefix(4)), actions: [search])
        case .community:
            guard signedIn else { return SQDockQuickActions() }
            return SQDockQuickActions(actions: [
                Item(id: "newPost", title: String(localized: "Publier"), systemImage: "square.and.pencil") {
                    SQKeyboardAction.newPost.perform(on: router)
                }
            ])
        case .messages:
            guard signedIn else { return SQDockQuickActions() }
            let recents = conversations.map { conversation in
                Item(id: "conversation.\(conversation.id)", title: conversation.title,
                     systemImage: conversation.isGroup ? "person.2" : "person") {
                    router.route(toConversation: conversation.id)
                }
            }
            return SQDockQuickActions(recents: recents, actions: [
                Item(id: "newMessage", title: String(localized: "Nouveau message"), systemImage: "square.and.pencil") {
                    SQKeyboardAction.newMessage.perform(on: router)
                }
            ])
        }
    }

    /// Applique une route demandée par un App Intent / raccourci Siri (onglet Speed/Carte).
    /// « Reprendre où j'en étais » : une seule fois par fenêtre, et seulement si
    /// rien d'autre n'a choisi l'onglet (lien, intent, fin d'introduction, QA).
    private func restoreLastTabIfNeeded() {
        guard !didRestoreTab else { return }
        didRestoreTab = true
        guard !AppEnvironment.usesDemoData || AppEnvironment.restoresLastTabQA,
              router.selectedTab == .home, !router.hasPendingContentRoute,
              let tab = AppRouter.AppTab(rawValue: lastTab), tab != .home else { return }
        router.selectedTab = tab
    }

    /// Au lancement et au retour au premier plan : les dépôts de plus de 24 h
    /// partent, et le plus récent est proposé à un compte connecté. Un invité ne
    /// voit rien : le partage l'attend, dans la limite des 24 h.
    private func checkShareInbox() {
        guard let inbox = ShareInbox.appGroup() else { return }
        inbox.purgeExpired()
        guard user != nil, !appLock.isLocked, receivedShare == nil,
              !showGuestReceipts, !router.showsCommandPalette,
              let entry = inbox.pending(), !presentedShareIds.contains(entry.id) else { return }
        presentedShareIds.insert(entry.id)
        receivedShare = entry
    }

    /// Le partage est remis à la conversation (brouillon et pièces jointes) et la
    /// conversation s'ouvre. Le dépôt ne quitte la boîte que lorsqu'elle l'a repris :
    /// si elle ne s'ouvre pas, le partage est reproposé au prochain lancement.
    private func deliverShare(_ entry: ShareInbox.Entry, to conversation: MessageConversation, attachments: [ShareHandoffAttachment]) {
        receivedShare = nil
        // Toujours posé, même sans pièce jointe : la conversation déjà ouverte y lit
        // qu'un texte l'attend dans son brouillon.
        router.pendingShare = ShareHandoff(conversationId: conversation.id, attachments: attachments, inboxEntryId: entry.id)
        router.route(toConversation: conversation.id)
    }

    private func shareToFeed(_ entry: ShareInbox.Entry, content: ComposerSharedContent) {
        finishShare(entry)
        router.selectedTab = .community
        router.pendingSharedPost = content
    }

    /// Remis ou ignoré : le dépôt est supprimé et la feuille se ferme.
    private func finishShare(_ entry: ShareInbox.Entry) {
        ShareInbox.appGroup()?.remove(id: entry.id)
        receivedShare = nil
    }

    private func consumeIntentRoutes() {
        if SQIntentRoute.consumeSpeedtest() {
            router.requestSpeedtestStart()
        } else if SQIntentRoute.consumeMap() {
            router.selectedTab = .map
        } else if SQIntentRoute.consumeMessages() {
            router.route(toConversation: nil)
        } else if SQIntentRoute.consumeDriveTest() {
            router.selectedTab = .speed
            router.pendingDriveTest = true
        }
    }

    /// Deep-link de l'environnement (widgets, raccourcis) → onglet correspondant.
    private func handleDeepLink(_ url: URL) {
        // Liens universels https : partage Sentinelle, QR d'approbation d'un
        // appareil et Messages. Le chemin est vérifié ici ET dans
        // .well-known/apple-app-site-association — iOS n'ouvre l'app que si les
        // deux concordent.
        if url.scheme == "https" {
            let parts = url.path.split(separator: "/").map(String.init)
            if parts.count >= 3, parts[0] == "sentinelle", parts[1] == "p" {
                router.route(toSentinelleShare: parts[2])
            } else if parts == ["e2ee", "approve"],
                      let payload = E2EEV2DeviceApprovalContract.rawQRPayload(fromScanned: url.absoluteString) {
                // QR d'approbation scanné avec l'appareil photo (v0.4.34).
                router.route(toE2EEApprovalQR: payload)
            } else if parts == ["messages"] {
                router.route(toConversation: nil)
            } else if let market = ANFRStatsLink.market(from: url.absoluteString, appOrigin: AppConfig.current.appBaseURL) {
                router.route(toANFRStats: market)
            }
            return
        }

        guard url.scheme == SQSharedConfiguration.urlScheme else { return }
        switch url.host {
        // Le contrôle iOS 18 « Speedtest » ouvre ce lien : il lance le test,
        // après confirmation, au lieu de seulement ouvrir l'onglet (MES-34).
        case "speedtest": router.requestSpeedtestStart()
        case "speed": router.selectedTab = .speed
        case "map", "carte": router.selectedTab = .map
        case "messages": router.route(toConversation: nil)
        case "community", "communaute": router.selectedTab = .community
        default: break
        }
    }
}

// TabView assemble les cinq piles avant le premier affichage. Un NavigationStack
// stocke sa racine par valeur. Garder ici des racines légères pour que les états
// des écrans ne se cumulent pas sur la pile du thread principal (TestFlight 205).
// SwiftUI construit chaque écran dans le body de sa propre racine.
private struct HomeTabRoot: View {
    let user: AuthUser?

    var body: some View { SignalQuestHomeView(user: user) }
}

private struct MapTabRoot: View {
    @EnvironmentObject private var services: AppServices

    var body: some View {
        MapExplorerView(service: services.map, antennas: services.antennas,
                        markets: services.markets, communityOutages: services.communityOutages)
    }
}

private struct SpeedtestTabRoot: View {
    let user: AuthUser?
    @Binding var showGuestReceipts: Bool

    var body: some View {
        SpeedtestView(guestMode: user == nil, user: user,
                      showGuestReceipts: user == nil ? { showGuestReceipts = true } : nil)
    }
}

private struct CommunityTabRoot: View {
    @EnvironmentObject private var services: AppServices

    var body: some View { FeedView(service: services.feed, location: services.location) }
}

private struct MessagesTabRoot: View {
    @EnvironmentObject private var services: AppServices

    var body: some View { MessagesView(service: services.messages, e2ee: services.e2ee) }
}

private struct SignedOutTabRoot: View {
    let context: LoginContext

    var body: some View { LoginView(context: context) }
}

/// Au lancement à froid, la tâche de démarrage, l'arrivée de la session et le
/// passage au premier plan demandaient chacun les mêmes relectures, à quelques
/// secondes d'écart (audit IOS-051). Une relecture déjà faite pour la même
/// session ne repart pas avant `window` ; une autre session, ou un retour au
/// premier plan plus tard, repartent normalement.
enum LaunchRefreshGate {
    private static let lastRun = OSAllocatedUnfairLock<[String: ContinuousClock.Instant]>(initialState: [:])

    static func shouldRun(_ key: String, window: Duration = .seconds(10),
                          sessionId: String? = LocalAccountScope.sessionSnapshot()?.sessionId,
                          now: ContinuousClock.Instant = ContinuousClock().now) -> Bool {
        guard let sessionId else { return true }
        let scoped = sessionId + "|" + key
        return lastRun.withLock { runs in
            if let previous = runs[scoped], now - previous < window { return false }
            runs[scoped] = now
            return true
        }
    }
}
