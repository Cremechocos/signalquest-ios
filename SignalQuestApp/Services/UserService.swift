import Foundation

struct UserProfilePatch: Codable {
    /// `""` vide le nom affiché (le serveur l'enregistre à `null`) ; `nil` n'y touche pas.
    let name: String?
    let handle: String?
    let bio: String?
    let avatarUrl: String?
    /// Identité membre v1 : garde le nom d'utilisateur actuel et remplit `handleConfirmedAt`.
    var confirmHandle: Bool? = nil
}

/// Réponse de `GET /api/user/profile/handle-availability`, et de sa version publique
/// `GET /api/auth/handle-availability` (sans compte : `handle` normalisé, `available`, `code`).
struct HandleAvailability: Codable {
    var handle: String? = nil
    let available: Bool
    let current: Bool?
    let cooldownActive: Bool?
    let remainingDays: Int?
    let code: String?
}

struct UserStats: Codable {
    let totalSpeedtests: Int?
    let totalPhotos: Int?
    let totalValidations: Int?
    let totalCoverageSessions: Int?
    let totalPoints: Int?
    let level: Int?

    enum CodingKeys: String, CodingKey {
        case profile
        case speedtests
        case photos
        case validations
        case coverageSessions
        case totalSpeedtests
        case totalPhotos
        case totalValidations
        case totalCoverageSessions
        case totalPoints
        case level
    }

    struct ProfileContainer: Codable {
        let level: Int?
        let gamificationPoints: Int?
    }

    init(totalSpeedtests: Int? = nil, totalPhotos: Int? = nil, totalValidations: Int? = nil, totalCoverageSessions: Int? = nil, totalPoints: Int? = nil, level: Int? = nil) {
        self.totalSpeedtests = totalSpeedtests
        self.totalPhotos = totalPhotos
        self.totalValidations = totalValidations
        self.totalCoverageSessions = totalCoverageSessions
        self.totalPoints = totalPoints
        self.level = level
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        if container.contains(.profile) {
            let profile = try container.decodeIfPresent(ProfileContainer.self, forKey: .profile)
            self.level = profile?.level
            self.totalPoints = profile?.gamificationPoints

            // For arrays returned by the backend, count their elements to get total counts
            if let speedtests = try? container.decodeIfPresent([JSONValue].self, forKey: .speedtests) {
                self.totalSpeedtests = speedtests.count
            } else {
                self.totalSpeedtests = nil
            }

            if let photos = try? container.decodeIfPresent([JSONValue].self, forKey: .photos) {
                self.totalPhotos = photos.count
            } else {
                self.totalPhotos = nil
            }

            if let validations = try? container.decodeIfPresent([JSONValue].self, forKey: .validations) {
                self.totalValidations = validations.count
            } else {
                self.totalValidations = nil
            }

            self.totalCoverageSessions = nil
        } else {
            // Flat / direct decoding fallback
            self.totalSpeedtests = try container.decodeIfPresent(Int.self, forKey: .totalSpeedtests)
            self.totalPhotos = try container.decodeIfPresent(Int.self, forKey: .totalPhotos)
            self.totalValidations = try container.decodeIfPresent(Int.self, forKey: .totalValidations)
            self.totalCoverageSessions = try container.decodeIfPresent(Int.self, forKey: .totalCoverageSessions)
            self.totalPoints = try container.decodeIfPresent(Int.self, forKey: .totalPoints)
            self.level = try container.decodeIfPresent(Int.self, forKey: .level)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(totalSpeedtests, forKey: .totalSpeedtests)
        try container.encodeIfPresent(totalPhotos, forKey: .totalPhotos)
        try container.encodeIfPresent(totalValidations, forKey: .totalValidations)
        try container.encodeIfPresent(totalCoverageSessions, forKey: .totalCoverageSessions)
        try container.encodeIfPresent(totalPoints, forKey: .totalPoints)
        try container.encodeIfPresent(level, forKey: .level)
    }
}

struct NotificationPreferences: Codable {
    var notifyPhotoCommentsEmail: Bool?
    var notifyPhotoCommentsPush: Bool?
    var notifyPhotoCommentsInApp: Bool?
    var notifyPhotoLikesEmail: Bool?
    var notifyPhotoLikesPush: Bool?
    var notifyPhotoLikesInApp: Bool?
    var notifyPhotoMentionsEmail: Bool?
    var notifyPhotoMentionsPush: Bool?
    var notifyPhotoMentionsInApp: Bool?
    var notifyPhotoRepliesEmail: Bool?
    var notifyPhotoRepliesPush: Bool?
    var notifyPhotoRepliesInApp: Bool?
    var notifyMessagesEmail: Bool?
    var notifyMessagesPush: Bool?
    var notifySocialPush: Bool?
    var notifyMessagesInApp: Bool?
    var notifyAnfrUpdatesPush: Bool?
    var notifyAnfrUpdatesEmail: Bool?
    // Réponses de la modération à mes signalements d'antenne. Push/in-app sont
    // toujours délivrés (réponse importante) ; seul l'e-mail est opt-out ici.
    // `= nil` : garde le memberwise init synthétisé compatible avec
    // `NotificationPreferences.empty`, qui ne fournit pas ce champ.
    var notifyAntennaReportsEmail: Bool? = nil
    /// Pannes signalées par la communauté sur une antenne que j'utilise.
    ///
    /// Par défaut ACTIVÉE côté serveur, contrairement aux autres : une coupure sur un site où
    /// l'on passe tous les jours est exactement le genre d'information qu'on veut sans avoir à
    /// la demander. `= nil` garde l'init memberwise compatible avec les appelants existants.
    var notifyCommunityOutagesPush: Bool? = nil
    /// Activité des antennes suivies (messages, activations, nouvelles bandes, panne
    /// confirmée), au plus une alerte par site et par jour. Activée par défaut côté serveur.
    var notifySiteFollowsPush: Bool? = nil
    /// Bilan mensuel Premium (contrat Abonnements v1.20 §3) : e-mail et push du 1er du mois,
    /// et nom ou profil sur l'image de partage. Tous trois activés par défaut côté serveur.
    var notifyMonthlyRecapEmail: Bool? = nil
    var notifyMonthlyRecapPush: Bool? = nil
    var recapShareIdentity: Bool? = nil
    var callsDoNotDisturb: Bool?
}

extension NotificationPreferences {
    /// Aucun champ renseigné : base d'un PATCH qui n'envoie que le réglage
    /// touché (les `nil` ne sont pas encodés, le serveur ne change que ce qu'il
    /// reçoit).
    static var empty: NotificationPreferences {
        NotificationPreferences(
            notifyPhotoCommentsEmail: nil, notifyPhotoCommentsPush: nil, notifyPhotoCommentsInApp: nil,
            notifyPhotoLikesEmail: nil, notifyPhotoLikesPush: nil, notifyPhotoLikesInApp: nil,
            notifyPhotoMentionsEmail: nil, notifyPhotoMentionsPush: nil, notifyPhotoMentionsInApp: nil,
            notifyPhotoRepliesEmail: nil, notifyPhotoRepliesPush: nil, notifyPhotoRepliesInApp: nil,
            notifyMessagesEmail: nil, notifyMessagesPush: nil, notifySocialPush: nil,
            notifyMessagesInApp: nil,
            notifyAnfrUpdatesPush: nil, notifyAnfrUpdatesEmail: nil,
            callsDoNotDisturb: nil
        )
    }
}

struct AccountDeletionPreview: Codable, Sendable {
    struct ReauthMethods: Codable, Sendable {
        let password: Bool
        let apple: Bool
        let email: Bool
    }

    let confirmationText: String
    let reauthMethods: ReauthMethods
    let maskedEmail: String
    let willBeDeleted: [String: String]
    let willBeAnonymized: [String: String]
    let warning: String
}

struct AccountDeletionEmailChallenge: Codable, Sendable {
    let success: Bool
    let method: String
    let challengeId: String
    let maskedEmail: String
    let expiresAt: Date
}

struct AccountDeletionResult: Codable, Sendable {
    let success: Bool
    let reauthMethod: String
    let message: String
}

enum AccountDeletionProof: Sendable {
    case password(String)
    case apple(identityToken: String)
    case email(challengeId: String, code: String)
}

protocol UserServicing: Sendable {
    func profile() async throws -> AuthUser
    func updateProfile(_ patch: UserProfilePatch) async throws -> AuthUser
    func checkHandleAvailability(_ handle: String) async throws -> HandleAvailability
    /// Sans compte, pour l'inscription : aucune information sur un éventuel titulaire.
    func checkPublicHandleAvailability(_ handle: String) async throws -> HandleAvailability
    func uploadAvatar(data: Data, filename: String, mimeType: String) async throws -> AuthUser
    func stats() async throws -> UserStats
    func notificationPreferences() async throws -> NotificationPreferences
    func updateNotificationPreferences(_ prefs: NotificationPreferences) async throws -> NotificationPreferences
    /// Les autres peuvent-ils appeler ce compte ? `nil` si le serveur ne le dit pas.
    func receivesCalls() async throws -> Bool?
    /// Choix du membre, pour tous ses appareils : jamais envoyé sans son geste.
    func setReceivesCalls(_ enabled: Bool) async throws -> Bool
    func heartbeat() async throws
    func accountDeletionPreview() async throws -> AccountDeletionPreview
    func requestAccountDeletionEmailCode() async throws -> AccountDeletionEmailChallenge
    func deleteAccount(using proof: AccountDeletionProof) async throws -> AccountDeletionResult
    /// `acknowledgingActiveSubscriptions` : l'avertissement d'abonnement payé a été
    /// montré (contrat abonnements v1, D4). Sans lui, le serveur répond `409
    /// ACTIVE_PAID_SUBSCRIPTION` avant de vérifier la preuve, qui reste donc valable.
    func deleteAccount(using proof: AccountDeletionProof, expectedSession: LocalAccountSession,
                       acknowledgingActiveSubscriptions: Bool) async throws -> AccountDeletionResult
    /// Un fichier de « Mes données » (RGPD, art. 15 et 20), écrit au fil de l'eau dans
    /// `destination` : l'archive JSON complète, ou les points de couverture en CSV.
    func downloadPersonalData(_ file: PersonalDataFile, to destination: URL,
                              progress: (@Sendable (Int64) -> Void)?) async throws
    /// Le nombre de points de couverture du compte (`summary=1`), pour annoncer la taille du
    /// CSV ; `nil` quand le serveur ne le donne pas.
    func personalDataPointCount() async throws -> Int?
}

/// L34-2 : les deux fichiers de « Mes données ». Les points partent dans un CSV à part (jusqu'à
/// environ 620 Mo, décision d'Alexandre du 15/12) ; chacun se télécharge 6 fois par heure.
enum PersonalDataFile: String, CaseIterable, Sendable {
    case archive
    case coveragePoints

    var path: String {
        switch self {
        case .archive: return "/api/export/my-data"
        case .coveragePoints: return "/api/export/my-data/coverage-points.csv"
        }
    }

    /// Le type attendu d'une réponse 200 : une page HTML (proxy, refus lisible) n'est jamais
    /// enregistrée comme si elle était le fichier.
    var expectedMimeTypes: Set<String> {
        switch self {
        case .archive: return ["application/json"]
        case .coveragePoints: return ["text/csv"]
        }
    }

    func fileName(date: Date) -> String {
        switch self {
        case .archive: return "signalquest-mes-donnees-\(SQExportCSV.exportDay(date)).json"
        case .coveragePoints: return "signalquest-points-de-couverture-\(SQExportCSV.exportDay(date)).csv"
        }
    }

    /// Octets par point du CSV, mesurés par Backend en prod sur 5 000 lignes (15/12) : un ordre
    /// de grandeur, comme sur le site.
    static let coverageBytesPerPoint = 350
}

extension UserServicing {
    /// Les doubles de test qui n'exportent rien n'ont pas à les écrire.
    func downloadPersonalData(_ file: PersonalDataFile, to destination: URL,
                              progress: (@Sendable (Int64) -> Void)?) async throws {
        throw APIError.transport("personal-data-unsupported")
    }

    func personalDataPointCount() async throws -> Int? { nil }

    func deleteAccount(using proof: AccountDeletionProof, expectedSession: LocalAccountSession) async throws -> AccountDeletionResult {
        try await deleteAccount(using: proof, expectedSession: expectedSession, acknowledgingActiveSubscriptions: false)
    }

    func deleteAccount(using proof: AccountDeletionProof, expectedSession: LocalAccountSession,
                       acknowledgingActiveSubscriptions: Bool) async throws -> AccountDeletionResult {
        guard expectedSession.isCurrent else { throw APIError.cancelled }
        let value = try await deleteAccount(using: proof)
        guard expectedSession.isCurrent else { throw APIError.cancelled }
        return value
    }
}

final class UserService: UserServicing {
    private let api: APIClient
    init(api: APIClient) { self.api = api }

    func profile() async throws -> AuthUser {
        struct Response: Codable { let user: AuthUser }
        return try await api.request(APIEndpoint(path: "/api/user/profile"), as: Response.self).user
    }

    func updateProfile(_ patch: UserProfilePatch) async throws -> AuthUser {
        struct Response: Codable { let user: AuthUser }
        // Le backend n'expose que PUT (pas PATCH) sur /api/user/profile → un PATCH
        // renvoyait 405 et AUCUNE modif (nom/handle) ne passait. Android utilise PUT.
        let response: Response = try await api.requestJSON("/api/user/profile", method: .put, body: patch)
        return response.user
    }

    func checkHandleAvailability(_ handle: String) async throws -> HandleAvailability {
        try await api.request(
            APIEndpoint(
                path: "/api/user/profile/handle-availability",
                query: [URLQueryItem(name: "handle", value: handle)]
            ),
            as: HandleAvailability.self
        )
    }

    func checkPublicHandleAvailability(_ handle: String) async throws -> HandleAvailability {
        try await api.request(
            APIEndpoint(
                path: "/api/auth/handle-availability",
                query: [URLQueryItem(name: "handle", value: handle)],
                authenticated: false
            ),
            as: HandleAvailability.self
        )
    }

    func uploadAvatar(data: Data, filename: String, mimeType: String) async throws -> AuthUser {
        // Le backend renvoie { success, avatarUrl } (PAS l'utilisateur complet) :
        // on déclenche l'upload puis on recharge le profil pour l'AuthUser à jour.
        struct UploadResponse: Codable { let success: Bool?; let avatarUrl: URL? }
        let _: UploadResponse = try await api.uploadMultipart(
            path: "/api/user/avatar",
            fields: [:],
            fileField: "file",
            fileName: filename,
            mimeType: mimeType,
            data: data,
            as: UploadResponse.self
        )
        return try await profile()
    }

    func stats() async throws -> UserStats {
        try await api.request(APIEndpoint(path: "/api/user/stats"), as: UserStats.self)
    }

    func notificationPreferences() async throws -> NotificationPreferences {
        try await api.request(APIEndpoint(path: "/api/user/notification-preferences"), as: NotificationPreferences.self)
    }

    func updateNotificationPreferences(_ prefs: NotificationPreferences) async throws -> NotificationPreferences {
        try await api.requestJSON("/api/user/notification-preferences", method: .patch, body: prefs)
    }

    private struct CallsSetting: Codable { let callsEnabled: Bool? }

    func receivesCalls() async throws -> Bool? {
        try await api.request(APIEndpoint(path: "/api/user/preferences"), as: CallsSetting.self).callsEnabled
    }

    func setReceivesCalls(_ enabled: Bool) async throws -> Bool {
        let saved: CallsSetting = try await api.requestJSON(
            "/api/user/calls-enabled", method: .post, body: CallsSetting(callsEnabled: enabled)
        )
        return saved.callsEnabled ?? enabled
    }

    func heartbeat() async throws {
        let _: SuccessResponse = try await api.request(
            APIEndpoint(path: "/api/user/heartbeat", method: .post),
            as: SuccessResponse.self
        )
    }

    func accountDeletionPreview() async throws -> AccountDeletionPreview {
        try await api.request(
            APIEndpoint(path: "/api/user/delete-account"),
            as: AccountDeletionPreview.self
        )
    }

    func requestAccountDeletionEmailCode() async throws -> AccountDeletionEmailChallenge {
        struct Request: Encodable { let method = "email" }
        return try await api.requestJSON(
            "/api/user/delete-account",
            body: Request()
        )
    }

    func deleteAccount(using proof: AccountDeletionProof) async throws -> AccountDeletionResult {
        struct PasswordRequest: Encodable {
            let password: String
            let confirmation: String
            var subscriptionAware = true
        }
        struct AppleRequest: Encodable {
            let appleIdentityToken: String
            let confirmation: String
            var subscriptionAware = true
        }
        struct EmailRequest: Encodable {
            let challengeId: String
            let emailCode: String
            let confirmation: String
            var subscriptionAware = true
        }

        let confirmation = "SUPPRIMER MON COMPTE"
        switch proof {
        case .password(let password):
            return try await api.requestJSON(
                "/api/user/delete-account",
                method: .delete,
                body: PasswordRequest(password: password, confirmation: confirmation)
            )
        case .apple(let identityToken):
            return try await api.requestJSON(
                "/api/user/delete-account",
                method: .delete,
                body: AppleRequest(appleIdentityToken: identityToken, confirmation: confirmation)
            )
        case .email(let challengeId, let code):
            return try await api.requestJSON(
                "/api/user/delete-account",
                method: .delete,
                body: EmailRequest(challengeId: challengeId, emailCode: code, confirmation: confirmation)
            )
        }
    }

    func deleteAccount(using proof: AccountDeletionProof, expectedSession: LocalAccountSession,
                       acknowledgingActiveSubscriptions: Bool) async throws -> AccountDeletionResult {
        guard expectedSession.isCurrent, let token = api.credentials.accessToken(), expectedSession.matchesAuthToken(token) else {
            throw APIError.missingAuthToken
        }
        // `subscriptionAware` : cette app sait lire le 409 ACTIVE_PAID_SUBSCRIPTION
        // (contrat abonnements v1, D4) ; sans lui, le serveur supprime directement.
        var payload: [String: Any] = ["confirmation": "SUPPRIMER MON COMPTE", "subscriptionAware": true]
        if acknowledgingActiveSubscriptions { payload["acknowledgeActiveSubscriptions"] = true }
        switch proof {
        case .password(let value): payload["password"] = value
        case .apple(let value): payload["appleIdentityToken"] = value
        case .email(let id, let code): payload["challengeId"] = id; payload["emailCode"] = code
        }
        let endpoint = APIEndpoint(path: "/api/user/delete-account", method: .delete,
            headers: ["Content-Type": "application/json"],
            body: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
            authenticated: true, skipsAutoRefresh: true)
        let (data, response) = try await api.performSingleAttempt(endpoint, fixedAuthToken: token, expectedSession: expectedSession)
        guard (200..<300).contains(response.statusCode) else {
            let error = try? JSONDecoder.signalQuest.decode(BackendErrorResponse.self, from: data)
            throw APIError.http(status: response.statusCode, code: error?.code, message: error?.error ?? "",
                requestId: error?.requestId, retryAfter: nil)
        }
        return try JSONDecoder.signalQuest.decode(AccountDeletionResult.self, from: data)
    }

    func downloadPersonalData(_ file: PersonalDataFile, to destination: URL,
                              progress: (@Sendable (Int64) -> Void)?) async throws {
        // Sur le disque au fil de l'eau : l'archive n'a plus de plafond depuis #2035, et les
        // points d'un gros compte pèsent des centaines de Mo, que la mémoire ne tiendrait pas.
        let response = try await api.download(APIEndpoint(path: file.path), to: destination, progress: progress)
        guard let mime = response.mimeType?.lowercased(), file.expectedMimeTypes.contains(mime) else {
            try? FileManager.default.removeItem(at: destination)
            throw APIError.decoding("unexpected-content-type")
        }
    }

    func personalDataPointCount() async throws -> Int? {
        struct Summary: Decodable {
            struct Statistics: Decodable { let totalCoveragePoints: Int? }
            let statistics: Statistics?
        }
        let summary = try await api.request(
            APIEndpoint(path: "/api/export/my-data", query: [URLQueryItem(name: "summary", value: "1")]),
            as: Summary.self)
        return summary.statistics?.totalCoveragePoints.flatMap { $0 >= 0 ? $0 : nil }
    }
}
