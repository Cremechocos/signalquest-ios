import UIKit
import SwiftUI
import UserNotifications
import os
import FirebaseCore
import FirebaseMessaging

/// We bridge UIApplicationDelegate via SwiftUI's `@UIApplicationDelegateAdaptor`
/// to receive the APNs device token. The push service is injected from the
/// SwiftUI environment once it's available.
/// 
final class AppDelegate: NSObject, UIApplicationDelegate {
    static weak var sharedPush: PushNotificationService?
    static weak var sharedCallManager: CallManager?
    // `E2EEServicing` n'est pas class-bound (donc pas `weak`). Référence forte :
    // le service vit le temps de l'app (détenu par AppServices), aucun cycle.
    static var sharedE2EE: E2EEServicing?

    /// `GoogleService-Info.plist` est volontairement gitignoré (dépôt public ;
    /// il est réinjecté par `ci_scripts/ci_post_clone.sh` sur Xcode Cloud). Sur
    /// un clone frais, `FirebaseApp.configure()` lève une exception Objective-C
    /// non rattrapable en Swift : l'app crashait au lancement avant même
    /// d'afficher un écran. On dégrade donc proprement — push et Crashlytics
    /// inopérants, tout le reste fonctionne.
    /// Lu aussi hors du fil principal (rappel du jeton FCM) : un verrou plutôt que
    /// l'isolation de l'AppDelegate (IOS-009).
    nonisolated private static let firebaseConfiguredFlag = OSAllocatedUnfairLock(initialState: false)
    nonisolated static var isFirebaseConfigured: Bool { firebaseConfiguredFlag.withLock { $0 } }

    private static let logger = Logger(subsystem: "fr.signalquest.ios", category: "firebase")

    /// iPhone en portrait (Info.plist), sauf pendant un graphique plein écran ;
    /// l'iPad garde toutes ses orientations.
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        if UIDevice.current.userInterfaceIdiom == .pad { return .all }
        return SQOrientation.allowsLandscape ? .allButUpsideDown : .portrait
    }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Le délégué des notifications doit être posé AVANT la fin du lancement :
        // c'est à lui qu'iOS remet le tap qui a ouvert l'app. Posé plus tard (après
        // la connexion), ce tap était perdu au démarrage à froid et l'app s'ouvrait
        // sur l'accueil au lieu de la conversation ou du post visé (TRX-02).
        // Indépendant de Firebase : les notifications locales et APNs en dépendent aussi.
        UNUserNotificationCenter.current().delegate = AppServicesHolder.services.push
        // PushKit dès le lancement : quand iOS réveille l'app fermée pour une
        // push VoIP, aucune fenêtre n'est affichée et le `.task` de la scène ne
        // tourne pas. Sans registre ici, l'appel n'est jamais rapporté à
        // CallKit, iOS tue l'app puis cesse de lui livrer les VoIP.
        AppServicesHolder.services.callManager.registerForVoIPPushes()
        // Retrait de jeton d'appel resté en attente d'une déconnexion hors ligne : rejoué sans compte connecté.
        let callManager = AppServicesHolder.services.callManager
        Task { await callManager.retryPendingVoIPRevocations() }
        // Tâches d'arrière-plan : iOS exige leur enregistrement avant la fin du lancement.
        PendingQueueBackgroundTasks.register()
        SpeedtestLiveActivityController.endLeftoversFromPreviousLaunch()
        // Pièces d'une reprise de messages coupée au lancement précédent (REC-5) : aucune ne tourne
        // encore, le dossier se vide avant qu'une nouvelle puisse commencer.
        E2EEAutoHistoryImporter.purgeWorkDirectory()
        E2EEAutoMediaCache.purgeTemporaryCopies()
        E2EEAutoMediaCache.dropCacheFromOlderVersions()
        guard Bundle.main.url(forResource: "GoogleService-Info", withExtension: "plist") != nil else {
            Self.logger.error("GoogleService-Info.plist absent : Firebase désactivé (push et Crashlytics inopérants).")
            return true
        }
        FirebaseApp.configure()
        Self.firebaseConfiguredFlag.withLock { $0 = true }
        // Collecte coupée par l'Info.plist : seul un « oui » enregistré la rallume, un
        // « non » supprime les rapports restés sur l'appareil.
        CrashReportingConsent.applyAtLaunch(collector: .crashlytics)
        // Sorties par chien de garde ou mémoire, blocages, énergie : ce que
        // Crashlytics ne voit pas seul (OBS-01).
        MetricKitReporter.shared.start()
        // Gels du fil principal sous iOS 16, avec l'écran en cause.
        MainThreadHangProbe.shared.start()
        #if DEBUG
        // Preuve de bout en bout de la remontée : un non-fatal reconnaissable,
        // envoyé au prochain lancement par le SDK.
        if AppEnvironment.hasQAFlag("crashlytics-proof") {
            SQDiagnostics.recordReport("chain_proof", area: .qa, info: [
                "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
            ])
        }
        #endif
        // FCM remonte le token de registration via MessagingDelegate ci-dessous.
        Messaging.messaging().delegate = self
        return true
    }

    /// Toutes les scènes passent par ici. CarPlay garde la configuration de
    /// l'Info.plist (même nom) ; les fenêtres de l'app reçoivent le délégué qui
    /// traite les actions rapides de l'icône. Au démarrage à froid, l'action
    /// choisie arrive dans `options` : on pose sa route tout de suite.
    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(
            name: connectingSceneSession.configuration.name,
            sessionRole: connectingSceneSession.role
        )
        if connectingSceneSession.role == .windowApplication {
            configuration.delegateClass = SQWindowSceneDelegate.self
            if let shortcutItem = options.shortcutItem {
                SQQuickActions.handle(shortcutItem)
            }
        }
        return configuration
    }

    /// Push silencieux `e2ee_sync` : un destinataire (ex. un appareil Android
    /// fraîchement configuré) demande le re-partage de la clé de conversation.
    /// Best-effort : le matériel E2EE est stocké en Keychain `whenUnlocked`
    /// (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`), donc lisible SEULEMENT
    /// écran déverrouillé — verrouillé, `shareConversationKeyIfNeeded` no-op (voulu :
    /// ne pas abaisser la protection des clés). Le re-partage se fera à la prochaine
    /// ouverture/déverrouillage (SEC-06).
    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        // Appel annulé par l'appelant : la sonnerie CallKit s'arrête tout de suite. Le
        // serveur ne joint pas de destinataire à cette annonce ; seul l'appel que cet
        // iPhone fait sonner sous ce même identifiant en est touché (APL-1).
        if (userInfo["type"] as? String) == "call_cancelled",
           let callId = (userInfo["callId"] as? String) ?? (userInfo["call_id"] as? String), !callId.isEmpty {
            await AppDelegate.sharedCallManager?.handleCallCancelled(callId: callId)
            return .newData
        }
        guard AppDelegate.sharedPush?.acceptsPush(userInfo) == true else {
            return .noData
        }
        // Message reçu app suspendue : la pastille de l'icône se recale sur le serveur (MSG-1).
        if PushNotificationService.isInboxMessagePush(userInfo) {
            await PushNotificationService.refreshInboxBadgeAfterMessagePush()
            if (userInfo["type"] as? String) != "e2ee_v2_envelope" { return .newData }
        }
        // The service extension owns this alert; never post a second local notification.
        if E2EEV2NotificationDeliveryPolicy.usesServiceExtension(userInfo) {
            return .noData
        }
        if let receipt = OutageNotificationReceiptPayload.parse(userInfo, state: "received"),
           let push = AppDelegate.sharedPush {
            return await push.acknowledgeOutageNotification(
                id: receipt.id,
                payload: receipt.payload
            ) ? .newData : .noData
        }
        // « C'est moi » clos ailleurs (E2EE-AUTO §5.3) : la notification livrée
        // sous son `apns-collapse-id` se retire, et l'app relit ses demandes.
        if (userInfo["type"] as? String) == "e2ee_history_request_closed" {
            guard let requestId = userInfo["requestId"] as? String,
                  E2EEAutoHistoryRequestContract.isRequestId(requestId) else { return .noData }
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [requestId])
            await MainActor.run {
                NotificationCenter.default.post(
                    name: E2EEAutoHistoryRequestCoordinator.requestsChanged, object: nil, userInfo: ["closedRequestId": requestId]
                )
            }
            return .newData
        }
        // HK′ déposée pour cet appareil après une révocation (E2EE-AUTO §5.6) :
        // relue tout de suite, avec ses vérifications sur le journal.
        if (userInfo["type"] as? String) == "e2ee_history_transfer" {
            guard let requestId = userInfo["requestId"] as? String,
                  E2EEAutoHistory.rotationRequestSeq(requestId) != nil else { return .noData }
            await AppServicesHolder.services.runE2EEAutoHistoryKeySteps()
            return .newData
        }
        if (userInfo["type"] as? String) == "e2ee_v2_envelope",
           let envelopeId = userInfo["envelopeId"] as? String,
           let push = AppDelegate.sharedPush {
            return await push.handleE2eeV2Envelope(envelopeId) ? .newData : .noData
        }
        guard (userInfo["type"] as? String) == "e2ee_sync",
              let conversationId = (userInfo["conversationId"] as? String)
                  ?? (userInfo["conversation_id"] as? String),
              let e2ee = AppDelegate.sharedE2EE else {
            return .noData
        }
        await e2ee.shareConversationKeyIfNeeded(conversationId: conversationId)
        return .newData
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        // Jeton APNs gardé pour la sonnerie des appels chiffrés (E.1, push-tokens).
        E2EEV2CallPushTokens.apnsToken = E2EEV2CallPushTokens.hex(deviceToken)
        // On transmet le token APNs à FCM, qui en dérive le token de registration
        // FCM (le seul que le backend sait utiliser via firebase-admin). Le token
        // FCM remonte ensuite via `messaging(_:didReceiveRegistrationToken:)`.
        // `Messaging.messaging()` exige une app Firebase par défaut : sans plist,
        // l'appel serait fatal (cf. `isFirebaseConfigured`).
        guard Self.isFirebaseConfigured else { return }
        Messaging.messaging().apnsToken = deviceToken
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        AppDelegate.sharedPush?.didFailToRegister(error: error)
    }

    /// Demande d'itinéraire venant de Plan.
    ///
    /// L'`Info.plist` déclare `MKDirectionsApplicationSupportedModes`, donc
    /// SignalQuest figure dans la liste des apps d'itinéraire de Plan. Sans ce
    /// handler, la choisir ouvrirait l'app sur rien — motif de rejet en revue.
    ///
    /// La destination ouvre la carte de l'app sur le point demandé. (CarPlay ne
    /// guide pas : Apple n'a accordé que la catégorie « driving task ».)
    func application(_ app: UIApplication, open url: URL,
                     options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        Self.routeDirectionsRequest(url)
    }

    /// Demande d'itinéraire (Plans, « Y aller » d'une autre app). Une app SwiftUI
    /// à scènes reçoit ces liens par `onOpenURL`, pas par l'AppDelegate : sans
    /// cet appel depuis la scène, ils étaient perdus (CAR-02).
    @MainActor @discardableResult
    static func routeDirectionsRequest(_ url: URL) -> Bool {
        guard let destination = DirectionsRequestHandler.destination(from: url) else { return false }
        // Passe par le holder plutôt qu'une statique de plus : le graphe est déjà
        // construit à cet instant (didFinishLaunching précède toujours l'ouverture
        // d'URL), et c'est le même routeur que la fenêtre SwiftUI observe.
        let services = AppServicesHolder.services
        let router = services.router
        router.pendingMapFocus = Coordinates(latitude: destination.coordinate.latitude,
                                             longitude: destination.coordinate.longitude)
        router.selectedTab = .map
        return true
    }
}

// MARK: - Firebase Cloud Messaging
extension AppDelegate: MessagingDelegate {
    /// Token de registration FCM (généré/rafraîchi par le SDK). C'est lui — et non
    /// le token APNs brut — qu'on enregistre côté backend. `nonisolated` car le
    /// protocole FCM n'est pas isolé au MainActor ; on y repasse pour l'accès au
    /// service partagé.
    nonisolated func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        guard let fcmToken, !fcmToken.isEmpty else { return }
        Task { @MainActor in
            AppDelegate.sharedPush?.didRegister(fcmToken: fcmToken)
        }
    }
}

/// Paysage sur iPhone, le temps d'un graphique plein écran : son contrôleur
/// le demande à l'ouverture, l'app revient en portrait à la fermeture.
@MainActor
enum SQOrientation {
    private(set) static var allowsLandscape = false

    /// `restoresPortrait` : faux quand l'écran était déjà large avant le graphique (iPhone Duo déplié).
    static func allowLandscape(_ allowed: Bool, restoresPortrait: Bool = true) {
        guard UIDevice.current.userInterfaceIdiom == .phone, allowsLandscape != allowed else { return }
        allowsLandscape = allowed
        guard !allowed else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        for window in scene.windows {
            window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
        guard restoresPortrait else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
    }
}
