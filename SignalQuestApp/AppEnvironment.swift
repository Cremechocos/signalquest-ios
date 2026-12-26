import Foundation

/// Journalisation de debug : compilée uniquement hors Release, pour qu'aucun
/// `print()` (erreurs moteur speedtest, échecs de sauvegarde…) ne s'exécute en
/// production. Remplace les `print()` bruts des services (cf. audit SEC-09).
@inline(__always)
func sqDebugLog(_ message: @autoclosure () -> String) {
    #if DEBUG
    print(message())
    #endif
}

enum AppEnvironment {
    private static func boolEnvironmentValue(_ key: String) -> Bool {
        let value = ProcessInfo.processInfo.environment[key]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return ["1", "true", "yes", "on"].contains(value ?? "")
    }

    /// Autorise le binaire Release de mesure uniquement dans CoreSimulator.
    /// Sur appareil physique, `targetEnvironment(simulator)` est éliminé à la
    /// compilation : aucune variable d'environnement ne peut ouvrir le mode démo.
    private static var allowsSimulatorPerformanceQA: Bool {
        #if targetEnvironment(simulator)
        boolEnvironmentValue("SQ_PERFORMANCE_QA")
        #else
        false
        #endif
    }

    // Drapeaux de lancement réservés à la QA. Debug les conserve pour les tests
    // courants ; Release ne les accepte que dans le simulateur de performance
    // explicitement marqué. Une archive App Store physique reste fail-closed.
    static var usesDemoData: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--mock-auth") ||
            ProcessInfo.processInfo.arguments.contains("--demo-data")
        #else
        return allowsSimulatorPerformanceQA && (
            ProcessInfo.processInfo.arguments.contains("--mock-auth") ||
            ProcessInfo.processInfo.arguments.contains("--demo-data")
        )
        #endif
    }

    static var resetsAuthOnLaunch: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--reset-auth")
        #else
        return allowsSimulatorPerformanceQA &&
            ProcessInfo.processInfo.arguments.contains("--reset-auth")
        #endif
    }

    /// Réinitialise uniquement le drapeau d'onboarding pour les tests UI qui
    /// doivent démarrer sur une première ouverture. Ne jamais utiliser ce
    /// mécanisme hors Debug : il ne doit pas pouvoir modifier le parcours d'un
    /// utilisateur distribué.
    static var resetsOnboardingOnLaunch: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--reset-onboarding")
        #else
        return allowsSimulatorPerformanceQA &&
            ProcessInfo.processInfo.arguments.contains("--reset-onboarding")
        #endif
    }

    static var startsOnMap: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--start-map")
        #else
        return allowsSimulatorPerformanceQA &&
            ProcessInfo.processInfo.arguments.contains("--start-map")
        #endif
    }

    /// Réservé au simulateur avec les deux origines API et app neutralisées.
    static var runsOfflineSpeedtestQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        usesDemoData && hasQAFlag("speedtest-offline") &&
            AppConfig.current.apiBaseURL.absoluteString == "http://127.0.0.1:9" &&
            AppConfig.current.appBaseURL.absoluteString == "http://127.0.0.1:9"
        #else
        false
        #endif
    }

    #if DEBUG
    static var runsSpeedtestQA: Bool {
        runsOfflineSpeedtestQA ||
        ProcessInfo.processInfo.arguments.contains("--qa-speedtest-run") ||
        boolEnvironmentValue("SQ_QA_SPEEDTEST_AUTORUN")
    }

    static var exitsAfterSpeedtestQA: Bool {
        ProcessInfo.processInfo.arguments.contains("--qa-speedtest-exit") ||
        boolEnvironmentValue("SQ_QA_SPEEDTEST_EXIT")
    }

    /// Ouvre directement la prévisualisation de partage avec une mesure
    /// déterministe. Cette porte est réservée aux tests UI et disparaît des
    /// builds de distribution avec le reste du bloc `DEBUG`.
    static var showsSpeedtestSharePreviewQA: Bool {
        ProcessInfo.processInfo.arguments.contains("--qa-speedtest-share-preview")
    }
    /// Formulaire local de recette : aucun lien ni jeton réseau n'est émis.
    static var showsPasswordResetQA: Bool {
        #if targetEnvironment(simulator)
        ProcessInfo.processInfo.arguments.contains("--qa-password-reset-form")
        #else
        false
        #endif
    }
    /// Affiche le vrai formulaire de vérification 2FA sans passer par la feuille
    /// système de sauvegarde du mot de passe. Strictement Debug + simulateur,
    /// et uniquement vers le serveur HTTPS synthétique local.
    static var showsTwoFactorLoginQA: Bool {
        #if targetEnvironment(simulator)
        ProcessInfo.processInfo.arguments.contains("--qa-two-factor-login") &&
            AppConfig.current.apiBaseURL.absoluteString == "https://127.0.0.1:4325"
        #else
        false
        #endif
    }
    #else
    static var runsSpeedtestQA: Bool { false }
    static var exitsAfterSpeedtestQA: Bool { false }
    static var showsSpeedtestSharePreviewQA: Bool { false }
    static var showsPasswordResetQA: Bool { false }
    static var showsTwoFactorLoginQA: Bool { false }
    #endif

    #if DEBUG
    /// Drapeau `--qa-<name>` des écrans de QA : la lecture des arguments de lancement
    /// reste ici, derrière #if DEBUG, comme les autres drapeaux.
    static func hasQAFlag(_ name: String) -> Bool {
        ProcessInfo.processInfo.arguments.contains("--qa-" + name)
    }

    static var injectedAuthToken: String? {
        let value = ProcessInfo.processInfo.environment["SQ_AUTH_TOKEN"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }
    #else
    static var injectedAuthToken: String? { nil }
    #endif

    // Drapeaux de mise en scène QA (carte, navigation, temporisations). En
    // Release ils exigent la même garde CoreSimulator explicite.
    private static func hasArgument(_ flag: String) -> Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains(flag)
        #else
        return allowsSimulatorPerformanceQA &&
            ProcessInfo.processInfo.arguments.contains(flag)
        #endif
    }

    static var usesDemoPhotos: Bool { hasArgument("--qa-demo-photos") }
    static var showsRemoteImageQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        hasArgument("--qa-remote-image")
        #else
        false
        #endif
    }
    static var showsSentinelleAlertSettingsQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        hasArgument("--qa-sentinelle-alerts")
        #else
        false
        #endif
    }
    static var showsE2EEReportQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        hasArgument("--qa-e2ee-report") || hasArgument("--qa-e2ee-report-unavailable")
            || hasArgument("--qa-e2ee-report-comment")
        #else
        false
        #endif
    }
    static var showsApprovalScannerQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        hasArgument("--qa-approval-scanner")
        #else
        false
        #endif
    }
    /// « C'est moi », côté demandeur (E2EE-AUTO §5.3).
    static var showsAutoHistoryRequestQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        hasArgument("--qa-auto-history-request")
        #else
        false
        #endif
    }
    /// « C'est moi », côté approbateur.
    static var showsAutoHistoryApprovalQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        hasArgument("--qa-auto-history-approval")
        #else
        false
        #endif
    }
    /// Alerte « Nouvelle clé d'historique » (§5.1 r23) : `--qa-auto-history-key-alert`, et ses
    /// variantes `-banner`, `-removed`, `-t4`.
    static var showsAutoHistoryKeyAlertQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--qa-auto-history-key-alert") }
        #else
        false
        #endif
    }
    /// Alerte « Nouvel appareil » ; avec `--qa-auto-devices-recent`, sous la garde des 24 h.
    static var showsAutoNewDeviceQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        hasArgument("--qa-auto-new-device")
        #else
        false
        #endif
    }
    /// Alerte de fourche ; `--qa-auto-log-alert-rollback`, `-invalid`, `-missing` ou `-sent` pour ses états.
    static var showsAutoLogAlertQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        hasArgument("--qa-auto-log-alert") || hasArgument("--qa-auto-log-alert-rollback") || hasArgument("--qa-auto-log-alert-invalid")
            || hasArgument("--qa-auto-log-alert-missing") || hasArgument("--qa-auto-log-alert-sent")
            || hasArgument("--qa-auto-log-alert-banner")
        #else
        false
        #endif
    }
    /// Pile QA locale (3201) : son journal est celui des vecteurs du contrat,
    /// signé par leurs clés de test. `--qa-auto-log-vector-keys` les épingle,
    /// face à un hôte local seulement ; jamais compilé hors simulateur Debug.
    static var pinsAutoLogVectorKeysQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        let host = AppConfig.current.apiBaseURL.host?.lowercased()
        return hasArgument("--qa-auto-log-vector-keys") && (host == "localhost" || host == "127.0.0.1")
        #else
        false
        #endif
    }
    /// Ligne « le journal de X ne correspond pas » ; `--qa-auto-log-mismatch-sent` après le signalement.
    static var showsAutoLogMismatchQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        hasArgument("--qa-auto-log-mismatch") || hasArgument("--qa-auto-log-mismatch-sent")
        #else
        false
        #endif
    }
    /// Code de sécurité d'un contact ; `--qa-auto-safety-code-changed` ou `-verified` pour ses états.
    static var showsAutoSafetyCodeQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        hasArgument("--qa-auto-safety-code") || hasArgument("--qa-auto-safety-code-changed")
            || hasArgument("--qa-auto-safety-code-verified")
        #else
        false
        #endif
    }
    /// États d'une pièce jointe chiffrée (E2EE-AUTO §7.7), sans pile serveur.
    static var showsAutoAttachmentsQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        hasArgument("--qa-auto-attachments")
        #else
        false
        #endif
    }
    static var showsAutoDevicesQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        hasArgument("--qa-auto-devices") || hasArgument("--qa-auto-devices-recent")
            || hasArgument("--qa-auto-devices-refused")
        #else
        false
        #endif
    }

    /// Banc des codes de secours 2FA : `--qa-two-factor-backup-codes`, `-regenerate`, `-disable`,
    /// `-settings`, `-login`, `-last` ou `-card` ; rend la variante, sans le préfixe.
    static var twoFactorBackupQAVariant: String? {
        #if DEBUG && targetEnvironment(simulator)
        let prefix = "--qa-two-factor-backup-"
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        #else
        return nil
        #endif
    }

    /// Banc du Bilan mensuel : `--qa-monthly-recap-full`, `-partial`, `-notfound`, `-error`,
    /// `-notready`, `-expired`, `-ended` ou `-share` (écran sur un faux service), `-entries`
    /// (Profil et Notifications d'un compte Premium) ou `-free` (carte d'un compte gratuit).
    static var monthlyRecapQAVariant: String? {
        #if DEBUG && targetEnvironment(simulator)
        let prefix = "--qa-monthly-recap-"
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        #else
        return nil
        #endif
    }

    static var showsUsernameConfirmationQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        hasArgument("--qa-username-confirmation") || hasArgument("--qa-username-confirmation-none")
        #else
        false
        #endif
    }

    static var showsDisplayNamePromptQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        hasArgument("--qa-display-name-prompt")
        #else
        false
        #endif
    }

    static var showsCommentsQA: Bool {
        #if DEBUG && targetEnvironment(simulator)
        hasArgument("--qa-comments") || hasArgument("--qa-comments-replies")
        #else
        false
        #endif
    }
    static var usesDemoFriends: Bool { hasArgument("--qa-demo-friends") }
    static var walksDemoFriends: Bool { hasArgument("--qa-friends-walk") }
    static var opensMapLayers: Bool { hasArgument("--qa-map-layers") }
    static var opensAntennaSheet: Bool { hasArgument("--qa-open-antenna") }
    static var opensPhotoSheet: Bool { hasArgument("--qa-open-photo") }
    static var opensFriendSheet: Bool { hasArgument("--qa-open-friend") }
    static var opensMessagesTab: Bool { hasArgument("--qa-tab-messages") }
    static var startsOnProfileQA: Bool { hasArgument("--qa-tab-profile") }
    static var startsOnCommunityQA: Bool { hasArgument("--qa-tab-community") }
    /// La démo ne restaure pas le dernier onglet (chaque test d'interface part de
    /// l'Accueil), sauf pour le test de « Reprendre où j'en étais ».
    static var restoresLastTabQA: Bool { hasArgument("--qa-restore-tab") }
    static var opensANFRMap: Bool { hasArgument("--qa-anfr-map") }
    static var opensANFRStats: Bool { hasArgument("--qa-anfr-stats") }
    static var usesLegacyDock: Bool { hasArgument("--qa-legacy-dock") }
    /// Garde la barre en bas sur l'iPhone Duo : voir le dock des autres iPhone sans changer d'appareil.
    static var forcesBottomDock: Bool { hasArgument("--qa-bottom-dock") }
    static var delaysLoadForQA: Bool { hasArgument("--qa-slow-load") }
    static var resetsMapOnLaunch: Bool { hasArgument("--reset-map") }
    /// Ouvre uniquement le chemin d'appel E2EE v2 local. Le gate réseau vérifie
    /// encore séparément que l'API et LiveKit utilisent des origines loopback.
    static var runsE2EEV2CallQA: Bool { hasArgument("--qa-e2ee-v2-calls") }
    /// Messagerie v2 contre une pile serveur locale (Debug seulement, voir
    /// `E2EEV2MessagingQAGate`).
    static var runsE2EEV2MessagingQA: Bool { hasArgument("--qa-e2ee-v2-messaging") }
    /// Écran de fin d'appel (« Pas de réponse ») pour la relecture au
    /// simulateur, où aucun vrai appel n'aboutit.
    static var showsCallEndQA: Bool { hasArgument("--qa-call-ended") }
    /// Éditeur « Flouter » sur une image générée : le sélecteur de photos du
    /// système ne se pilote pas de façon fiable en test d'interface.
    static var showsBlurEditorQA: Bool { hasArgument("--qa-blur-editor") }
    /// Messages passagers de Mes identifications et de Logs antennes, et barre d'erreur
    /// d'action, affichés sans écrire : sinon il faudrait retirer ou identifier pour de vrai.
    static var showsBottomNoticesQA: Bool { hasArgument("--qa-bottom-notices") }
}
