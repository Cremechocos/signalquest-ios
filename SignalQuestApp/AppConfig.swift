import Foundation

enum SQDeploymentEnvironment: String, Codable, Sendable {
    case development
    case staging
    case production
    case test
}

/// Indicateurs de fonctionnalité compilés — kill-switch de repli (App Store /
/// prod). Volontairement des constantes : pas de toggle utilisateur ni de
/// remote-config. Pour désactiver une fonctionnalité, passer le flag à `false`
/// puis rebuild ; rien d'autre n'est requis (CALL-SCOPE-17).
enum SQFeatures {
    /// Appels VoIP/CallKit/LiveKit. À passer à `false` si la campagne de
    /// validation device échoue : masque toute initiation d'appel sans bloquer
    /// le reste de l'app (l'enregistrement push reste inchangé).
    static let callsEnabled = true

    /// Le partage d'écran n'est pas encore validé en interopérabilité
    /// Android↔iOS. Le code média reste inaccessible tant que ce verrou compilé
    /// n'est pas explicitement ouvert après la campagne de tests.
    static let callScreenSharingEnabled = false

    /// Achat App Store. Ouvert sur **toutes** les configurations depuis la
    /// recette de production : la chaîne serveur est en place (variables
    /// `APPLE_ROOT_CERTIFICATES_BASE64` / `APPLE_BUNDLE_ID` présentes, vérifié
    /// par `/api/billing/apple/notifications` qui les contrôle avant de lire son
    /// corps de requête) et les quatre produits sont enregistrés en base avec
    /// `provider = 'app_store'`, seule forme que la résolution de palier lit.
    ///
    /// L'ouverture ne dépend PAS de l'état d'App Store Connect : tant qu'aucun
    /// produit n'y est disponible, `Product.products(for:)` rend une liste vide
    /// et l'écran Premium dit l'offre indisponible — aucun achat ne peut partir,
    /// donc aucun paiement ne peut rester sans contrepartie.
    static let storeKitPurchasesEnabled = true

    /// Livraison d'une transaction StoreKit vérifiée au backend. Ce second
    /// verrou empêche qu'un simple changement du flag d'UI autorise un achat
    /// local sans octroyer les droits multiplateformes côté serveur. Aligné sur
    /// `storeKitPurchasesEnabled` : les deux doivent être vrais (et le
    /// synchroniseur présent) pour qu'un achat soit éligible.
    static let storeKitServerVerificationEnabled = true

    /// Passage de `purchaseAccountToken` en `appAccountToken` à chaque achat
    /// (contrat abonnements v1 §4). Un jeton écrit dans une transaction y reste
    /// à vie. Ouvert le 16/11 (décision d'Alexandre, « dans la prochaine
    /// build ») : le serveur rattache un achat par ce jeton depuis le 16/11 à
    /// 13:21 (#1353, 409 `PURCHASE_ALREADY_LINKED` si un autre compte l'a).
    static let storeKitAppAccountTokenEnabled = true

    /// Lecture du fil de site en `?v=2` (#833) : réponses, messages anonymisés,
    /// messages privés de l'auteur. Fermé tant qu'aucune build publiée ne porte
    /// le décodeur tolérant et l'auteur facultatif : la v2 peut servir
    /// `author: null`, qui fait tomber la page entière dans les builds d'avant.
    /// Fermé, la v1 ne sert ni `replyCount` ni `canReply` : rien des réponses
    /// ne s'affiche. Ouvert le 09/11 : la 184 (publiée) porte le décodeur
    /// tolérant (88b0538e) et la lecture v2 (98a6cc33).
    static let siteThreadV2 = true

    /// Réactions chiffrées (spec E2EE D.16) : l'appareil annonce l'enveloppe
    /// v3, `REACTION` et `reactions` quand ce verrou est ouvert ET que le
    /// chiffrement automatique est actif (`E2EEV2ServerGate.autoActive`).
    /// Sans l'annonce, le bouton de réaction reste masqué dans une conversation
    /// chiffrée. Le verrou ne sert plus qu'à couper la fonction par une build.
    static let e2eeReactionsEnabled = true

    /// Chiffrement automatique (contrat E2EE-AUTO) : les appareils des membres
    /// viennent du journal vérifié au lieu des paquets de confiance v2. Ouvert
    /// au lot 9 (05/11) avec la clé du journal épinglée
    /// (`E2EEAutoLogReader.productionLogKeys`) ; le mode suit ensuite la
    /// bascule du serveur (`E2EEV2ServerGate.autoActive`).
    static let e2eeAutoLogEnabled = true

    /// Rotation depuis la base servie (E2EE-AUTO r23.1, §5.6 bis) : après « Ce n'est pas moi »,
    /// l'alerte « Nouvelle clé d'historique » promet « Ensuite, un de tes appareils remet ton
    /// historique en route. » Fermé jusqu'au « servi » de Backend, pour ne rien promettre qui
    /// n'existe pas (§5.1, A4). Ouvert le 16/11 : r23.1 servi le 15/11 à 23:58 (#1335, API en
    /// 037239d17), R1 actif au dépôt et à la lecture de la chaîne.
    static let e2eeHistoryRotationFromBaseServed = true

    /// Envoi des tests d'expérience (`POST /api/experience-tests`, contrat
    /// `experience-tests-v1`). Ouvert le 03/11 (décision d'Alexandre) : les tests
    /// gardés en attente sur le téléphone partent au premier passage de la file.
    static let experienceTestsUploadEnabled = true

    /// Statistiques ANFR des cinq départements d'outre-mer (contrats ANFR DROM
    /// v1 et bandes DROM v2) : sélecteur France / Outre-mer sur les statistiques
    /// et les générations. Ouvert après l'annonce « servi données » du serveur
    /// (26/10) ; le refermer masque le sélecteur, la France reste inchangée.
    static let anfrDromStatsEnabled = true

    /// Carte des modifications du Canada (contrat ISED-STATS v1, §10) : bascule
    /// France / Canada sur la carte des relevés. Ouvert le 03/11, routes `market=CA`
    /// servies (#911, #914) ; le refermer rend la carte à la France seule.
    static let isedChangesMapEnabled = true

    /// Dock SignalQuest sur toutes les versions d'iOS (piste E, choix d'Alexandre du 14/12) :
    /// icônes seules, pastille sous l'onglet actif, glissé du doigt avec étiquette, et masquage
    /// qui suit le défilement. Le refermer rend la barre Liquid Glass native dès iOS 26.
    static let signalQuestDockEverywhere = true

    /// Secteurs en base 1 partout (contrat SECTOR-BASE-1 r3.2) : SFR et la zone blanche
    /// numérotent S1..SN comme Orange, Bouygues et Free, et tout autre opérateur aussi
    /// (« Tout en base 1 », §5 : plus de mode legacy, comme Android),
    /// chaque requête porte `X-SQ-Sector-Base: 1` et un signalement envoie le numéro et
    /// l'azimut à part, et les cônes suivent l'ordre du serveur (`SectorOrientation` :
    /// regroupement à 20°, nord d'abord pour SFR sur un Crozon mené par Bouygues).
    /// Le serveur est en base 1 depuis le 16/11 (#1349, 04:27) et au nord d'abord SFR
    /// depuis le 16/11 (SECTOR-NORTH-2, 12:57) ; il convertit les builds sans l'en-tête.
    /// Ouvert pour les deux à la fois : décision d'Alexandre, « Mêmes builds ».
    static let sectorBaseOne = true

    /// Relevé de blocage de l'envoi iPerf3 (`stall`, contrat Backend #2088, choix d'Alexandre du
    /// 20/12 : serveur puis iOS). Le schéma de trace est strict : un champ inconnu fait rejeter
    /// toute la trace (400). #2088 servi le 20/12 (release b8dfdb0ff, vérifiée sur /api/ready).
    static let speedtestStallTrace = true
}

struct AppConfig: Equatable {
    let environment: SQDeploymentEnvironment
    let appBaseURL: URL
    let apiBaseURL: URL
    let debugLogsEnabled: Bool

    static let current = AppConfig(bundle: .main)

    init(
        environment: SQDeploymentEnvironment = .test,
        appBaseURL: URL,
        apiBaseURL: URL,
        debugLogsEnabled: Bool
    ) {
        self.environment = environment
        self.appBaseURL = appBaseURL
        self.apiBaseURL = apiBaseURL
        self.debugLogsEnabled = debugLogsEnabled
    }

    init(bundle: Bundle) {
        let environment = Self.environment(bundle)
        let fallback = Self.fallbackURLs(for: environment)
        self.init(
            environment: environment,
            appBaseURL: Self.url(bundle, "SQ_APP_BASE_URL", fallback: fallback.app),
            apiBaseURL: Self.url(bundle, "SQ_API_BASE_URL", fallback: fallback.api),
            debugLogsEnabled: Self.bool(bundle, "SQ_DEBUG_LOGS", fallback: false)
        )
    }

    /// True when a non-production binary still targets one of the canonical
    /// production services. The Xcode build gate enforces this for Beta; this
    /// property keeps the invariant testable in Swift as well.
    var usesProductionServicesOutsideProduction: Bool {
        guard environment != .production else { return false }
        return serviceURLs.contains { Self.productionHosts.contains($0.host?.lowercased() ?? "") }
    }

    var hasPlaceholderServices: Bool {
        serviceURLs.contains { ($0.host?.lowercased() ?? "").hasSuffix(".invalid") }
    }

    private var serviceURLs: [URL] {
        [appBaseURL, apiBaseURL]
    }

    private static let productionHosts: Set<String> = [
        "signalquest.fr",
        "api.signalquest.fr",
    ]

    /// Une Beta dont les build settings seraient absents doit rester
    /// non-routable. Elle ne doit jamais retomber silencieusement sur production.
    private static func fallbackURLs(for environment: SQDeploymentEnvironment) -> (
        app: String,
        api: String
    ) {
        if environment == .staging {
            return (
                "https://app.staging.invalid",
                "https://api.staging.invalid"
            )
        }
        return (
            "https://signalquest.fr",
            "https://signalquest.fr"
        )
    }

    private static func environment(_ bundle: Bundle) -> SQDeploymentEnvironment {
        let raw = (bundle.object(forInfoDictionaryKey: "SQ_ENVIRONMENT") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if let raw, !raw.contains("$("), let value = SQDeploymentEnvironment(rawValue: raw) {
            return value
        }
        #if STAGING
        return .staging
        #elseif DEBUG
        return .development
        #else
        return .production
        #endif
    }

    private static func url(_ bundle: Bundle, _ key: String, fallback: String) -> URL {
        let raw = bundle.object(forInfoDictionaryKey: key) as? String
        let value = raw.flatMap { $0.contains("$(") ? nil : $0 }.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        if let url = URL(string: value) { return url }
        if let url = URL(string: fallback) { return url }
        // Both the (sanitised) bundle value and the hardcoded fallback failed to
        // parse — a programming error, not a runtime state. Fail loudly in debug
        // and degrade to a non-routable URL in release instead of crashing on launch.
        assertionFailure("Invalid SignalQuest URL for \(key): value=\(value) fallback=\(fallback)")
        return URL(fileURLWithPath: "/")
    }

    private static func bool(_ bundle: Bundle, _ key: String, fallback: Bool) -> Bool {
        guard let raw = bundle.object(forInfoDictionaryKey: key) as? String, !raw.contains("$(") else {
            return fallback
        }
        return ["YES", "TRUE", "1"].contains(raw.uppercased())
    }

    // MARK: - Legal documents
    //
    // Pages servies par le site signalquest.fr. Chemins vérifiés en production
    // (`/terms`, `/privacy`, `/legal` renvoient 200 ; les anciens `/cgu` et
    // `/confidentialite` renvoyaient 404). Centralisés ici pour éviter toute
    // dérive et pour être testables.

    // Une page par langue : `/en/terms`, `/en/privacy`, `/en/legal` pour l'app
    // en anglais (servies depuis le 27/10), les pages françaises sinon. Le
    // français fait foi.

    /// Conditions générales d'utilisation (EULA).
    var termsURL: URL { legalBaseURL.appendingPathComponent("terms") }
    /// Politique de confidentialité (RGPD, App Store).
    var privacyURL: URL { legalBaseURL.appendingPathComponent("privacy") }
    /// Mentions légales (éditeur, hébergeur, médiateur conso).
    var legalURL: URL { legalBaseURL.appendingPathComponent("legal") }

    private var legalBaseURL: URL {
        Bundle.main.preferredLocalizations.first?.hasPrefix("fr") == true
            ? appBaseURL : appBaseURL.appendingPathComponent("en")
    }
    /// Adresse de contact pour la modération / l'exercice des droits RGPD.
    var contactEmail: String { "legal@signalquest.fr" }
    /// Lien `mailto:` prêt à l'emploi pour le contact modération/RGPD.
    var contactMailtoURL: URL? { URL(string: "mailto:\(contactEmail)") }
}
