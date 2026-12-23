import Foundation
import CryptoKit
import os
import UserNotifications
import WidgetKit

struct LocalAccountSession: Codable, Equatable, Sendable {
    let ownerScopeId: String
    let sessionId: String
    var ownerNamespace: String { LocalAccountScope.storageNamespace(for: ownerScopeId) }
    var isCurrent: Bool { LocalAccountScope.sessionSnapshot() == self }
    func matchesAuthToken(_ token: String) -> Bool {
        guard ownerScopeId.hasPrefix("user:") else { return false }
        return E2EEV2NotificationSessionClaims.expirationMs(token: token,
            expectedUserId: String(ownerScopeId.dropFirst(5)), now: Date()) != nil
    }
}

/// Portée locale active des caches et files privées. Les anciennes données sans
/// propriétaire restent dans leur ancien namespace et ne sont jamais attribuées
/// automatiquement au compte qui se connecte ensuite.
enum LocalAccountScope {
    /// Les lectures UI ne doivent jamais attendre une écriture `UserDefaults` :
    /// celle-ci notifie SwiftUI synchronement et peut reprendre le main thread.
    /// `stateLock` ne protège donc que l'état mémoire, tandis que `mutationLock`
    /// sérialise mutations + persistance sans être acquis par les lecteurs.
    private static let stateLock = NSLock()
    private static let mutationLock = NSRecursiveLock()
    private static let userKey = "SignalQuest.LocalAccountScope.userId.v1"
    private static let sessionKey = "SignalQuest.LocalAccountScope.sessionId.v1"

    private struct State {
        var userId: String?
        var sessionId: String?
    }

    // Accès exclusivement sous `stateLock` ; l'annotation documente cette
    // synchronisation explicite pour Swift 6.
    nonisolated(unsafe) private static var state: State = {
        let defaults = UserDefaults.standard
        let rawUser = defaults.string(forKey: userKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let userId = rawUser?.isEmpty == false ? rawUser : nil
        let rawSession = defaults.string(forKey: sessionKey)
        let sessionId = userId != nil && rawSession.flatMap(UUID.init(uuidString:)) != nil
            ? rawSession
            : nil
        return State(userId: userId, sessionId: sessionId)
    }()

    static var currentUserId: String? {
        stateLock.lock(); defer { stateLock.unlock() }
        return state.userId
    }

    static var currentOwnerScopeId: String {
        guard let userId = currentUserId else {
            return "guest"
        }
        return "user:\(userId)"
    }

    static var currentSessionId: String? {
        stateLock.lock(); defer { stateLock.unlock() }
        guard state.userId != nil else { return nil }
        return state.sessionId
    }

    static var storageNamespace: String {
        storageNamespace(for: currentOwnerScopeId)
    }

    static func storageNamespace(for ownerScopeId: String) -> String {
        SHA256.hash(data: Data(ownerScopeId.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    static func activate(userId: String) {
        if currentUserId != userId { E2EEV2NotificationContextEvents.revoke() }
        mutationLock.lock(); defer { mutationLock.unlock() }
        stateLock.lock()
        if state.userId != userId || state.sessionId == nil {
            state.sessionId = UUID().uuidString.lowercased()
        }
        state.userId = userId
        let snapshot = state
        stateLock.unlock()
        persist(snapshot)
    }

    static func invalidateNotificationSession() {
        mutationLock.lock(); defer { mutationLock.unlock() }
        stateLock.lock()
        state.sessionId = nil
        let snapshot = state
        stateLock.unlock()
        persist(snapshot)
    }

    static func deactivate() {
        mutationLock.lock()
        stateLock.lock()
        state = State(userId: nil, sessionId: nil)
        let snapshot = state
        stateLock.unlock()
        persist(snapshot)
        mutationLock.unlock()
        E2EEV2NotificationContextEvents.revoke()
    }

    static func sessionSnapshot() -> LocalAccountSession? {
        stateLock.lock(); defer { stateLock.unlock() }
        guard let userId = state.userId, let sessionId = state.sessionId else { return nil }
        return .init(ownerScopeId: "user:\(userId)", sessionId: sessionId)
    }

    /// Préparer réseau, crypto et données hors verrou ; publier seulement les écritures locales prêtes.
    static func publish<T>(for session: LocalAccountSession, _ commit: () throws -> T) throws -> T {
        try publishIfUnchanged(session, commit)
    }

    static func publishIfUnchanged<T>(_ session: LocalAccountSession?, _ commit: () throws -> T) throws -> T {
        mutationLock.lock(); defer { mutationLock.unlock() }
        stateLock.lock()
        let current = state.userId.flatMap { userId in
            state.sessionId.map { LocalAccountSession(ownerScopeId: "user:\(userId)", sessionId: $0) }
        }
        stateLock.unlock()
        guard current == session else { throw CancellationError() }
        return try commit()
    }

    private static func persist(_ snapshot: State) {
        let defaults = UserDefaults.standard
        if let userId = snapshot.userId {
            defaults.set(userId, forKey: userKey)
        } else {
            defaults.removeObject(forKey: userKey)
        }
        if let sessionId = snapshot.sessionId {
            defaults.set(sessionId, forKey: sessionKey)
        } else {
            defaults.removeObject(forKey: sessionKey)
        }
    }
}

enum LocalOfflineOwnership {
    private static func key(kind: String, id: String) -> String {
        "SignalQuest.OfflineOwner.v1.\(kind).\(id)"
    }

    static func claim(kind: String, id: String) {
        UserDefaults.standard.set(LocalAccountScope.currentOwnerScopeId, forKey: key(kind: kind, id: id))
    }

    static func belongsToCurrentScope(kind: String, id: String) -> Bool {
        UserDefaults.standard.string(forKey: key(kind: kind, id: id)) == LocalAccountScope.currentOwnerScopeId
    }

    static func release(kind: String, id: String) {
        UserDefaults.standard.removeObject(forKey: key(kind: kind, id: id))
    }
}

protocol AuthServicing: Sendable {
    func login(identifier: String, password: String) async throws -> LoginResponse
    func signup(email: String, password: String, handle: String, acceptedTerms: Bool, turnstileToken: String?) async throws -> CredentialResponse<LoginResponse>
    func verify2FA(tempToken: String, proof: TwoFactorProof) async throws -> LoginResponse
    /// Sign in with Apple : envoie le jeton d'identité Apple (JWT) + le nom
    /// (1re autorisation) ; le backend vérifie le jeton et crée/connecte l'utilisateur.
    func signInWithApple(identityToken: String, fullName: String?, handle: String?, acceptedTerms: Bool) async throws -> LoginResponse
    /// Associe un Apple ID au compte authentifié courant (depuis les Réglages).
    func linkApple(identityToken: String) async throws
    /// Dissocie l'Apple ID du compte authentifié courant.
    func unlinkApple() async throws
    func setup2FA() async throws -> TwoFactorSetupResponse
    func confirm2FA(secret: String, code: String) async throws
    func disable2FA(code: String) async throws
    func forgotPassword(email: String, turnstileToken: String?) async throws
    func resetPassword(token: String, newPassword: String) async throws
    func changePassword(currentPassword: String, newPassword: String) async throws
    func refresh() async throws
    func logout() async throws
    /// Hors ligne (`serverReachable` faux) : pas de requête, la session locale se ferme seule.
    func logout(serverReachable: Bool) async throws
    func me() async throws -> AuthUser
    func hasStoredCredentials() -> Bool
    /// Le jeton existe peut-être mais le Keychain ne l'a pas rendu (appareil pas
    /// encore déverrouillé) : ce n'est pas une absence de session.
    func credentialsAreUnreadable() -> Bool
    /// Identité de la connexion HTTP, indépendante des rotations de son token.
    func credentialSessionID() -> UUID?
    /// Jeton de cette connexion, pour reconnaître la révocation qui la concerne.
    func storedAccessToken() -> String?
    func installAuthTokenForDebugQA(_ token: String)
    /// QA `--reset-auth` : efface la session LOCALE (credentials + clés E2EE)
    /// sans révoquer le token côté serveur — contrairement à `logout()`.
    func clearLocalSessionForDebugQA() async
    /// Efface la session LOCALE (credentials + clés E2EE + utilisateur en cache)
    /// SANS appel réseau. Utilisé sur session expirée (ROB-02) : pas de POST logout
    /// (qui re-échouerait en 401 et boucherait), juste le nettoyage local.
    func clearLocalSession() async
    /// Only after the server has acknowledged deletion of this exact account.
    func eraseDeletedAccountVault(ownerScopeId: String) async
    /// PERF-START-01 : mémorise le dernier utilisateur authentifié pour un démarrage
    /// à froid optimiste (affichage immédiat + revalidation en arrière-plan).
    func cacheUser(_ user: AuthUser)
    /// Dernier utilisateur authentifié connu (Keychain), ou `nil`.
    func cachedUser() -> AuthUser?
    /// E2EE-WIPE-02 : purge les clés E2EE si l'utilisateur authentifié diffère du
    /// dernier connu sur cet appareil (changement de compte sans logout, ex.
    /// expiration de session). À appeler avant de passer en `.authenticated`.
    func wipeE2EEIfIdentityChanged(to userId: String) async
}

extension AuthServicing {
    func logout(serverReachable: Bool) async throws { try await logout() }
    func credentialSessionID() -> UUID? { nil }
    func storedAccessToken() -> String? { nil }
    func installAuthTokenForDebugQA(_ token: String) {}
    func clearLocalSessionForDebugQA() async {}
    func clearLocalSession() async {}
    func eraseDeletedAccountVault(ownerScopeId: String) async {}
    func cacheUser(_ user: AuthUser) {}
    func cachedUser() -> AuthUser? { nil }
    func hasStoredCredentials() -> Bool { false }
    func credentialsAreUnreadable() -> Bool { false }
    func wipeE2EEIfIdentityChanged(to userId: String) async {}
}

/// Passerelle d'effacement des données qu'un service garde pour un compte
/// (historique et files de speedtest). `AppServices` y branche les services une
/// fois construits ; la déconnexion volontaire et le changement de compte la
/// déclenchent.
final class AccountDataEraser: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (String) async -> Void)?

    func install(_ handler: @escaping @Sendable (String) async -> Void) {
        lock.withLock { self.handler = handler }
    }

    func erase(ownerScopeId: String) async {
        let handler = lock.withLock { self.handler }
        await handler?(ownerScopeId)
    }
}

final class AuthService: AuthServicing {
    private let api: APIClient
    private let e2ee: E2EEServicing?
    private let accountDataEraser: AccountDataEraser
    /// Keychain AUTH (`fr.signalquest.ios`, `afterFirstUnlock`) : même service que le
    /// token, donc lisible au cold start dans les mêmes conditions.
    private let sessionStore: TokenStore
    private static let cachedUserKey = "cachedAuthUser"

    init(api: APIClient, e2ee: E2EEServicing? = nil, sessionStore: TokenStore = KeychainStore(),
         accountDataEraser: AccountDataEraser = AccountDataEraser()) {
        self.api = api
        self.e2ee = e2ee
        self.sessionStore = sessionStore
        self.accountDataEraser = accountDataEraser
    }

    // MARK: Login / signup

    /// Connexion, inscription, Apple et 2FA : sans réseau, l'écran rend la main
    /// avec une erreur claire au lieu d'attendre le retour de la connectivité.
    private static let interactiveDeadline: Duration = .seconds(25)
    /// Révocation serveur d'une déconnexion : au mieux, jamais bloquante.
    private static let logoutDeadline: Duration = PushNotificationService.signOutDeadline

    func login(identifier: String, password: String) async throws -> LoginResponse {
        try await api.requestJSON(
            "/api/auth/login",
            body: LoginRequest(identifier: identifier, password: password),
            authenticated: false,
            responseDeadline: Self.interactiveDeadline
        )
    }

    func signup(email: String, password: String, handle: String, acceptedTerms: Bool, turnstileToken: String? = nil) async throws -> CredentialResponse<LoginResponse> {
        try await api.requestJSONSingleAttemptWithCredentials(
            "/api/auth/signup",
            body: SignupRequest(email: email, password: password, handle: handle, acceptedTerms: acceptedTerms, turnstileToken: turnstileToken),
            authenticated: false,
            responseDeadline: Self.interactiveDeadline
        )
    }

    func signInWithApple(identityToken: String, fullName: String?, handle: String?, acceptedTerms: Bool) async throws -> LoginResponse {
        struct AppleSignInRequest: Encodable {
            let identityToken: String
            let fullName: String?
            /// Nom d'utilisateur d'un NOUVEAU compte Apple, envoyé avec le consentement ; un compte
            /// Apple existant l'ignore.
            let handle: String?
            let acceptedTerms: Bool
        }
        return try await api.requestJSON(
            "/api/auth/apple",
            body: AppleSignInRequest(identityToken: identityToken, fullName: fullName, handle: handle, acceptedTerms: acceptedTerms),
            authenticated: false,
            responseDeadline: Self.interactiveDeadline
        )
    }

    func linkApple(identityToken: String) async throws {
        struct AppleLinkRequest: Encodable { let identityToken: String }
        let _: AppleLinkResponse = try await api.requestJSON(
            "/api/auth/apple/link",
            body: AppleLinkRequest(identityToken: identityToken)
        )
    }

    func unlinkApple() async throws {
        let _: AppleLinkResponse = try await api.request(
            APIEndpoint(path: "/api/auth/apple/unlink", method: .post),
            as: AppleLinkResponse.self
        )
    }

    // MARK: 2FA

    func verify2FA(tempToken: String, proof: TwoFactorProof) async throws -> LoginResponse {
        try await api.requestJSON(
            "/api/auth/2fa/verify",
            body: TwoFactorVerifyRequest(tempToken: tempToken, proof: proof),
            authenticated: false,
            responseDeadline: Self.interactiveDeadline
        )
    }

    func setup2FA() async throws -> TwoFactorSetupResponse {
        try await api.request(
            APIEndpoint(path: "/api/auth/2fa/setup", method: .post),
            as: TwoFactorSetupResponse.self
        )
    }

    func confirm2FA(secret: String, code: String) async throws {
        let response: SuccessResponse = try await api.requestJSON(
            "/api/auth/2fa/verify-setup",
            body: TwoFactorVerifySetupRequest(secret: secret, code: code)
        )
        guard response.isAcknowledged else { throw TwoFactorEnrollmentError.unconfirmedResponse }
    }

    func disable2FA(code: String) async throws {
        let response: SuccessResponse = try await api.requestJSON(
            "/api/auth/2fa/disable",
            body: TwoFactorProofRequest(proof: .app(code))
        )
        guard response.isAcknowledged else { throw APIError.decoding("two-factor-disable-acknowledgement-missing") }
    }

    // MARK: Password

    func forgotPassword(email: String, turnstileToken: String? = nil) async throws {
        let response: SuccessResponse = try await api.requestJSONSingleAttempt(
            "/api/auth/forgot-password",
            body: ForgotPasswordRequest(email: email, turnstileToken: turnstileToken),
            authenticated: false
        )
        guard response.isAcknowledged else { throw APIError.decoding("password-reset-request-acknowledgement-missing") }
    }

    func resetPassword(token: String, newPassword: String) async throws {
        let response: SuccessResponse = try await api.requestJSONSingleAttempt(
            "/api/auth/reset-password",
            body: ResetPasswordRequest(token: token, password: newPassword),
            authenticated: false
        )
        guard response.isAcknowledged else { throw APIError.decoding("password-reset-acknowledgement-missing") }
    }

    func changePassword(currentPassword: String, newPassword: String) async throws {
        let _: SuccessResponse = try await api.requestJSON(
            "/api/user/change-password",
            body: ChangePasswordRequest(currentPassword: currentPassword, newPassword: newPassword)
        )
    }

    // MARK: Session lifecycle

    func refresh() async throws {
        _ = try await api.request(
            APIEndpoint(path: "/api/auth/refresh", method: .post, skipsAutoRefresh: true),
            as: SuccessResponse.self
        )
    }

    func logout() async throws { try await logout(serverReachable: true) }

    func logout(serverReachable: Bool) async throws {
        let closing = LocalAccountScope.sessionSnapshot()
        let token = api.credentials.accessToken()
        // Hors ligne, la requête n'aboutirait pas : le jeton est effacé plus bas, sans l'attendre.
        if serverReachable, let closing, let token {
            _ = try? await api.performSingleAttempt(
                APIEndpoint(path: "/api/auth/logout", method: .post, responseDeadline: Self.logoutDeadline),
                fixedAuthToken: token, expectedSession: closing)
        }
        guard LocalAccountScope.sessionSnapshot() == closing, api.credentials.accessToken() == token else { return }
        // Révoquer l'accès avant de quitter la session ; le coffre v2 propriétaire reste chiffré.
        await e2ee?.lockLocalKeys(expectedSession: closing)
        if e2ee == nil {
            try? LocalAccountScope.publishIfUnchanged(closing) { LocalAccountScope.invalidateNotificationSession() }
        }
        guard LocalAccountScope.currentSessionId == nil,
              LocalAccountScope.currentOwnerScopeId == (closing?.ownerScopeId ?? "guest"),
              api.credentials.accessToken() == token else { return }
        if let ownerScopeId = closing?.ownerScopeId {
            Self.purgeScopedStores(ownerScopeId: ownerScopeId)
            // Déconnexion volontaire : les masquages de stories (préférences) et
            // tout ce que l'appareil gardait pour ce compte partent avec elle.
            HiddenStoryAuthorsStore.purge(ownerScopeId: ownerScopeId)
            Self.eraseLocalAccountData(ownerScopeId: ownerScopeId)
        }
        // Un partage reçu attend sans compte : il part avec la session qui s'en va.
        ShareInbox.appGroup()?.purgeAll()
        LocalAccountScope.deactivate()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        Self.clearDeviceSurfaces()
        api.credentials.clearAll()
        try? sessionStore.remove(Self.cachedUserKey)
        // Le prochain compte repart d'une page blanche : ni identité précédente
        // ni dernière région vue.
        try? KeychainStore().remove("lastUserId")
        MapRegionStore.reset()
        // En dernier : aucune suspension au milieu de la fermeture de session.
        if let ownerScopeId = closing?.ownerScopeId {
            await MessageDraftStore.shared.purge(ownerScopeId: ownerScopeId)
            await VoiceNoteDraftStore.shared.purge(ownerScopeId: ownerScopeId)
            // Photos, vidéos et vocaux chiffrés pas encore partis : sources et clés avec le reste.
            try? await E2EEAutoMediaOutbox.shared.purge(ownerScopeId: ownerScopeId)
            await accountDataEraser.erase(ownerScopeId: ownerScopeId)
        }
    }

    /// Magasins locaux rattachés au compte que toute fermeture de session vide.
    private static func purgeScopedStores(ownerScopeId: String) {
        OutageReportDraftStore.purge(ownerScopeId: ownerScopeId)
        // Les messages masqués « pour moi » restent tant que l'historique chiffré local reste :
        // ils ne partent qu'avec le coffre (`eraseDeletedAccountVault`, révocation de l'appareil).
        RecentlyViewedStore.purge(ownerScopeId: ownerScopeId)
        PrivateImageDiskCache.purge(ownerScopeId: ownerScopeId)
        E2EEAutoMediaCache.purge(ownerScopeId: ownerScopeId)
        CallConversationDirectory.shared.purge(ownerScopeId: ownerScopeId)
        ConversationSecretPolicyCache.purge(ownerScopeId: ownerScopeId)
        SQAddress.purge(ownerScopeId: ownerScopeId)
    }

    /// Ce que l'appareil garde pour un compte quand il le quitte pour de bon
    /// (déconnexion volontaire, suppression du compte, autre compte connecté) :
    /// journal radio, files d'envoi, brouillons, notes vocales téléchargées et
    /// archives de couverture, qui ne sont rattachées à aucun compte.
    static func eraseLocalAccountData(ownerScopeId: String) {
        RadioLogLocalFiles.erase(ownerScopeId: ownerScopeId)
        MessageTextOutboxStore.erase(ownerScopeId: ownerScopeId)
        MessageAttachmentOutboxStore.erase(ownerScopeId: ownerScopeId)
        SocialPostOutboxStore.erase(ownerScopeId: ownerScopeId)
        VoiceNoteCache.erase(ownerScopeId: ownerScopeId)
        CustomSiteOutboxStore.erase(ownerScopeId: ownerScopeId)
        BugReportOutboxStore.erase(ownerScopeId: ownerScopeId)
        ComposerViewModel.eraseDrafts(ownerScopeId: ownerScopeId)
        // Récaps de trajet pas encore envoyés, et brouillon du trajet interrompu.
        DriveTripSummaryService.erase(ownerScopeId: ownerScopeId)
        LocalCoverageArchiveReader.eraseAll()
    }

    /// Ce que l'app expose HORS de l'app (widgets, Spotlight) appartient au
    /// compte qui se déconnecte : on l'efface avec la session (MES-13).
    ///
    /// La clé des anciennes destinations CarPlay (guidage retiré le 12/11/2026)
    /// est encore effacée : une installation mise à jour peut la conserver, et
    /// ces adresses appartiennent au compte.
    private static func clearDeviceSurfaces() {
        WidgetSharedStore.clear()
        SQSpotlight.removeAll()
        UserDefaults.standard.removeObject(forKey: "sq.carplay.recentDestinations.v1")
        WidgetCenter.shared.reloadAllTimelines()
    }

    func clearLocalSession() async {
        // Verrouillage local, sans appel réseau : l'expiration ne détruit pas l'identité v2 approuvée.
        let closing = LocalAccountScope.sessionSnapshot()
        let token = api.credentials.accessToken()
        ProfileSnapshotCache.shared.clear()
        await e2ee?.lockLocalKeys(expectedSession: closing)
        guard LocalAccountScope.currentSessionId == nil || LocalAccountScope.sessionSnapshot() == closing else { return }
        guard LocalAccountScope.currentOwnerScopeId == (closing?.ownerScopeId ?? "guest"),
              api.credentials.accessToken() == token else { return }
        if let ownerScopeId = closing?.ownerScopeId {
            // Session expirée : les masquages de stories, les envois en attente et
            // l'historique restent pour la reconnexion au même compte.
            Self.purgeScopedStores(ownerScopeId: ownerScopeId)
        }
        // Un partage reçu attend sans compte : il part avec la session qui s'en va.
        ShareInbox.appGroup()?.purgeAll()
        LocalAccountScope.deactivate()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        Self.clearDeviceSurfaces()
        api.credentials.clearAll()
        try? sessionStore.remove(Self.cachedUserKey)
        // Les brouillons et les textes chiffrés en attente restent, chiffrés et liés au compte :
        // le même compte les retrouve à la reconnexion, un autre ne les voit pas.
    }

    func clearLocalSessionForDebugQA() async {
        // Même purge locale que `logout()`, sans l'appel serveur : le JWT reste
        // valide pour les autres passes QA (tours UI avec token injecté).
        await clearLocalSession()
    }

    func eraseDeletedAccountVault(ownerScopeId: String) async {
        await e2ee?.eraseLocalVault(ownerScopeId: ownerScopeId)
        E2EEV2HiddenMessagesStore.purge(ownerScopeId: ownerScopeId)
    }

    func cacheUser(_ user: AuthUser) {
        let previousUserId = LocalAccountScope.currentUserId
        if let previousUserId, previousUserId != user.id {
            let previousScope = "user:\(previousUserId)"
            Self.purgeScopedStores(ownerScopeId: previousScope)
            // Widgets, Spotlight et destinations CarPlay appartiennent au compte précédent.
            Self.clearDeviceSurfaces()
            // Le partage en attente a été fait pour l'ancien compte, pas pour celui-ci.
            ShareInbox.appGroup()?.purgeAll()
            Task {
                await MessageDraftStore.shared.purge(ownerScopeId: previousScope)
                await VoiceNoteDraftStore.shared.purge(ownerScopeId: previousScope)
            }
        }
        LocalAccountScope.activate(userId: user.id)
        if previousUserId != user.id {
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        }
        guard
            let data = try? JSONEncoder.signalQuest.encode(user),
            let json = String(data: data, encoding: .utf8)
        else { return }
        try? sessionStore.set(json, for: Self.cachedUserKey)
    }

    func cachedUser() -> AuthUser? {
        guard
            let json = try? sessionStore.string(for: Self.cachedUserKey),
            let data = json.data(using: .utf8)
        else { return nil }
        guard let user = try? JSONDecoder.signalQuest.decode(AuthUser.self, from: data) else { return nil }
        if let token = api.credentials.accessToken(),
           E2EEV2NotificationSessionClaims.expirationMs(token: token, expectedUserId: user.id, now: Date()) == nil {
            return nil
        }
        return user
    }

    func wipeE2EEIfIdentityChanged(to userId: String) async {
        // API conservée : le changement de propriétaire verrouille désormais le coffre,
        // sans effacer son identité approuvée ni ses époques historiques.
        let account = LocalAccountScope.sessionSnapshot()
        let credentials = api.credentials.snapshot()
        let store = KeychainStore()
        let last = try? store.string(for: "lastUserId")
        if let last, last != userId {
            await e2ee?.lockLocalKeys(expectedSession: LocalAccountScope.sessionSnapshot())
            // Un autre compte prend la place : ce que l'appareil gardait pour le
            // précédent (session expirée) n'a plus de destinataire.
            let previousScope = "user:\(last)"
            HiddenStoryAuthorsStore.purge(ownerScopeId: previousScope)
            Self.eraseLocalAccountData(ownerScopeId: previousScope)
            await MessageDraftStore.shared.purge(ownerScopeId: previousScope)
            await VoiceNoteDraftStore.shared.purge(ownerScopeId: previousScope)
            try? await E2EEAutoMediaOutbox.shared.purge(ownerScopeId: previousScope)
            await accountDataEraser.erase(ownerScopeId: previousScope)
        }
        guard LocalAccountScope.sessionSnapshot() == account, api.credentials.isCurrent(credentials) else { return }
        try? store.set(userId, for: "lastUserId")
    }

    func me() async throws -> AuthUser {
        let response: AuthMeResponse = try await api.request(
            APIEndpoint(path: "/api/auth/me"),
            as: AuthMeResponse.self
        )
        guard let user = response.user else {
            // `{ user: null }` en 200 = session invalide → traiter comme un 401
            // pour que le bootstrap bascule proprement en déconnecté.
            throw APIError.http(status: 401, code: nil, message: "Non authentifié", requestId: nil, retryAfter: nil)
        }
        return user
    }

    func credentialSessionID() -> UUID? { api.credentials.snapshot().sessionID }

    func storedAccessToken() -> String? { api.credentials.accessToken() }

    func hasStoredCredentials() -> Bool {
        api.credentials.accessToken() != nil
    }

    func credentialsAreUnreadable() -> Bool {
        api.credentials.isUnreadable
    }

    func installAuthTokenForDebugQA(_ token: String) {
        #if DEBUG
        try? api.credentials.setAccessToken(token)
        #endif
    }
}

@MainActor
final class AuthSessionViewModel: ObservableObject {
    struct PublicFormContext: Equatable, Sendable {
        fileprivate let stateID: UUID
        fileprivate let credentialID: UUID?
    }
    enum State: Equatable {
        case checking
        case loggedOut
        /// We hold a session token but couldn't reach the server at launch.
        case offline
        case requires2FA(tempToken: String)
        case authenticated(AuthUser)
    }

    @Published private(set) var state: State = .checking {
        didSet {
            if oldValue != state { stateID = UUID(); profileRevision = UUID() }
            if case .authenticated = state {} else { lastBackupCodeNotice = false }
        }
    }
    @Published var errorMessage: String?
    /// Refus du nom d'utilisateur à l'inscription (e-mail ou Apple) : affiché sous ce champ.
    @Published var handleErrorMessage: String?
    @Published var infoMessage: String?
    @Published var isBusy = false
    /// Règle B des codes de secours : la connexion vient d'utiliser le dernier. Montré une fois,
    /// par-dessus l'app, avec un accès à la rubrique Sécurité.
    @Published var lastBackupCodeNotice = false
    /// Compte dont le profil a été relu sur le serveur depuis ce lancement (pas seulement
    /// le cache) : l'écran « Ton nom d'utilisateur » n'apparaît qu'après, donc jamais hors ligne.
    @Published private(set) var serverProfileUserID: String?

    private let service: AuthServicing
    /// Vrai quand le système dit qu'aucun réseau n'est exploitable ; posé par la racine.
    var isOffline: @MainActor () -> Bool = { false }
    /// Déconnexion voulue en cours : un 401 qui la croise n'est pas une session expirée.
    private var isSigningOutOnPurpose = false
    private var stateID = UUID()
    private var profileRevision = UUID()
    // Écrit une seule fois (init, MainActor), lu une seule fois (deinit, quand plus
    // aucune autre référence n'existe) → `nonisolated(unsafe)` sûr pour permettre le
    // retrait de l'observateur depuis le deinit nonisolé.
    private nonisolated(unsafe) var sessionExpiredObserver: NSObjectProtocol?
    private nonisolated(unsafe) var emailVerificationObserver: NSObjectProtocol?

    init(service: AuthServicing) {
        self.service = service
        if AppEnvironment.usesDemoData {
            state = .authenticated(AuthUser.mock)
        }
        // ROB-02 : une requête authentifiée dont le 401 n'a pas pu être récupéré
        // par le refresh diffuse `sqAuthSessionExpired`. On rebascule alors
        // globalement vers l'écran de login au lieu de laisser des écritures
        // échouer en silence.
        sessionExpiredObserver = NotificationCenter.default.addObserver(
            forName: .sqAuthSessionExpired, object: nil, queue: .main
        ) { [weak self] notification in
            guard let expiration = notification.object as? AuthSessionExpiration else { return }
            MainActor.assumeIsolated { self?.handleSessionExpired(expiration) }
        }
        emailVerificationObserver = NotificationCenter.default.addObserver(
            forName: .sqEmailVerificationRequired, object: nil, queue: .main
        ) { [weak self] notification in
            guard let sessionID = notification.object as? UUID else { return }
            MainActor.assumeIsolated { self?.noteEmailVerificationRequired(credentialSessionID: sessionID) }
        }
    }

    deinit {
        if let sessionExpiredObserver {
            NotificationCenter.default.removeObserver(sessionExpiredObserver)
        }
        if let emailVerificationObserver {
            NotificationCenter.default.removeObserver(emailVerificationObserver)
        }
    }

    /// Le refus du serveur prouve une adresse non confirmée : Profil affiche alors
    /// sa carte de renvoi du lien, même si `/api/auth/me` n'expose pas encore le champ.
    /// Rien n'est mis en cache ; la prochaine relecture du profil fait autorité.
    func noteEmailVerificationRequired(credentialSessionID: UUID) {
        guard service.credentialSessionID() == credentialSessionID,
              case .authenticated(var user) = state, user.emailVerified != false else { return }
        user.emailVerified = false
        state = .authenticated(user)
    }

    /// ROB-02 : bascule vers login sur session expirée. `.loggedOut` est posé AVANT
    /// le nettoyage asynchrone pour qu'une notification ré-entrante (autres requêtes
    /// 401 concurrentes) voie déjà l'état déconnecté et devienne un no-op (pas de
    /// boucle, pas de POST logout qui re-échouerait).
    private func handleSessionExpired(_ expiration: AuthSessionExpiration) {
        // Mode démo / QA : la session est un utilisateur mock SANS vrai token — tout
        // appel authentifié renvoie 401, ce qui déclencherait à tort une déconnexion.
        // On ne réagit jamais au signal dans ce mode (parité avec le guard de bootstrap).
        guard !AppEnvironment.usesDemoData else { return }
        guard expiration.isCurrent else { return }
        guard case .authenticated = state else { return }
        guard !isSigningOutOnPurpose else { return }
        state = .loggedOut
        infoMessage = Self.sessionEndedMessage(
            suspended: expiration.suspensionMessage,
            removal: Self.deviceRemoval(in: expiration.localSession, accessToken: expiration.credentials.accessToken())
        )
        Task {
            guard expiration.isCurrent else { return }
            // La session HTTP est peut-être déjà invalide, mais le secret de révocation
            // push reste disponible dans le Trousseau et rend la suppression rejouable.
            await AppDelegate.sharedPush?.unregister()
            guard expiration.isCurrent else { return }
            await service.clearLocalSession()
        }
    }

    /// E2EE-WIPE-02 : centralise tous les passages RÉELS en `.authenticated`. Purge
    /// les clés E2EE de l'ancien compte si l'identité a changé sur cet appareil
    /// (changement de compte sans logout, ex. expiration de session). No-op pour le
    /// même utilisateur → aucune ressaisie du mot de passe E2EE.
    private func setAuthenticated(_ user: AuthUser, expectedStateID: UUID? = nil,
                                  expectedCredentialSessionID: UUID? = nil) async {
        guard !Task.isCancelled, expectedStateID == nil || expectedStateID == stateID,
              expectedCredentialSessionID == nil || expectedCredentialSessionID == service.credentialSessionID() else { return }
        let revision = UUID()
        profileRevision = revision
        let credentials = service.credentialSessionID()
        await service.wipeE2EEIfIdentityChanged(to: user.id)
        guard !Task.isCancelled, profileRevision == revision, service.credentialSessionID() == credentials,
              expectedStateID == nil || expectedStateID == stateID,
              expectedCredentialSessionID == nil || expectedCredentialSessionID == service.credentialSessionID() else { return }
        // Active d'abord le namespace local. Les observers de `state` peuvent lancer
        // immédiatement l'enregistrement push et des reprises de files ; ils doivent
        // tous voir le nouveau propriétaire, jamais le précédent.
        service.cacheUser(user)
        infoMessage = nil
        serverProfileUserID = user.id
        state = .authenticated(user)
    }

    func bootstrap() async {
        if case .authenticated = state { return }
        guard !AppEnvironment.usesDemoData else { return }
        if AppEnvironment.showsTwoFactorLoginQA {
            await service.clearLocalSessionForDebugQA()
            state = .requires2FA(tempToken: "synthetic-temporary-token")
            return
        }
        if let injectedAuthToken = AppEnvironment.injectedAuthToken {
            service.installAuthTokenForDebugQA(injectedAuthToken)
        }
        if AppEnvironment.resetsAuthOnLaunch {
            // QA `--reset-auth` : purge LOCALE uniquement (credentials + E2EE).
            // Surtout pas de POST /api/auth/logout : le flag sert aux tours de
            // test UI, et invalider le JWT côté serveur casserait les autres
            // passes QA qui réutilisent le même token injecté.
            await service.clearLocalSessionForDebugQA()
            state = .loggedOut
            return
        }
        // Sans jeton Keychain, le transport n'enverra aucun cookie implicite :
        // `/api/auth/me` ne peut pas authentifier cette ouverture invitée.
        // Évite un écran de chargement jusqu'au timeout réseau après relance.
        guard service.hasStoredCredentials() else {
            // Jeton illisible (Keychain pas encore déverrouillé), pas absent :
            // on propose de réessayer au lieu d'afficher l'écran de connexion.
            state = service.credentialsAreUnreadable() ? .offline : .loggedOut
            return
        }
        // PERF-START-01 : démarrage à froid optimiste. Si on a un token ET un
        // utilisateur en cache, afficher l'app IMMÉDIATEMENT puis revalider
        // `/api/auth/me` en arrière-plan (stale-while-revalidate) au lieu de bloquer
        // l'UI jusqu'à 30 s sur le réseau. La revalidation corrige l'utilisateur
        // affiché et déconnecte proprement si la session a été révoquée.
        if let cached = service.cachedUser() {
            // Active le namespace local avant que les services lisent leurs caches.
            service.cacheUser(cached)
            state = .authenticated(cached)
            Task { await revalidateSession() }
            return
        }
        do {
            let user = try await service.me()
            await setAuthenticated(user)
        } catch let error as APIError {
            switch error {
            case .http(let status, _, _, _, _) where status == 401 || status == 403:
                await closeRefusedSession(error)
            case .transport, .cancelled:
                // Network problem at launch — keep the session and offer a retry
                // instead of bouncing a logged-in user to the login screen.
                state = service.hasStoredCredentials() ? .offline : .loggedOut
            case .http(let status, _, _, _, _) where status >= 500 || status == 429:
                // Panne / backpressure serveur au lancement : ne pas déconnecter un
                // utilisateur authentifié (le login échouerait aussi). Proposer un
                // réessai via l'écran « offline » plutôt que l'écran de login (ROB-03).
                state = service.hasStoredCredentials() ? .offline : .loggedOut
            default:
                state = .loggedOut
            }
        } catch {
            state = .loggedOut
        }
    }

    /// Revalidation d'arrière-plan après un affichage optimiste (PERF-START-01).
    /// Succès → rafraîchit l'utilisateur affiché ; 401/403 → déconnexion propre ;
    /// réseau/serveur → on conserve l'affichage optimiste (déjà `.authenticated`).
    private func revalidateSession() async {
        // Session quittée avant même le départ de cette tâche : elle ne la rouvre pas.
        guard case .authenticated = state else { return }
        let revision = profileRevision
        do {
            let user = try await service.me()
            guard profileRevision == revision else { return }
            await setAuthenticated(user)
        } catch let error as APIError {
            guard profileRevision == revision else { return }
            if case .http(let status, _, _, _, _) = error, status == 401 || status == 403 {
                await closeRefusedSession(error)
            }
            // transport / 5xx / annulation : garder l'affichage optimiste.
        } catch {
            // garder l'affichage optimiste.
        }
    }

    /// Le serveur a refusé la session à la lecture du compte (401 ou 403).
    private func closeRefusedSession(_ error: APIError) async {
        // Se déconnecter soi-même révoque aussi la session : ce refus-là ne s'explique pas.
        if !isSigningOutOnPurpose {
            var suspended: String?
            if case .http(_, "ACCOUNT_SUSPENDED", _, _, _) = error { suspended = error.userFacingMessage }
            infoMessage = Self.sessionEndedMessage(
                suspended: suspended,
                removal: Self.deviceRemoval(in: LocalAccountScope.sessionSnapshot(), accessToken: service.storedAccessToken())
            )
        }
        state = .loggedOut
        await AppDelegate.sharedPush?.unregister()
        await service.clearLocalSession()
    }

    /// Appareil retiré à distance de ce compte, avec la raison connue.
    private static func deviceRemoval(in session: LocalAccountSession?, accessToken: String?) -> E2EEAutoEnrollment.Revocation? {
        session.flatMap {
            E2EEAutoRevocationMarker.read(store: KeychainStore(service: "fr.signalquest.ios.e2ee"),
                                          ownerNamespace: $0.ownerNamespace, authToken: accessToken)
        }.flatMap { E2EEAutoRemovedDevice.isRemoval($0.reason) ? $0 : nil }
    }

    /// Raison affichée sur la connexion quand le serveur a fermé la session, au lancement comme en
    /// cours d'usage : compte suspendu (avec sa date), appareil retiré, sinon session expirée.
    static func sessionEndedMessage(suspended: String?, removal: E2EEAutoEnrollment.Revocation?) -> String {
        suspended ?? removal.map { E2EEAutoRemovedDevice.loginMessage(reason: $0.reason) }
            ?? String(localized: "Ta session a expiré. Reconnecte-toi pour continuer.")
    }

    /// Le dernier amorçage a échoué faute de pouvoir lire le jeton.
    var credentialsAreUnreadable: Bool { service.credentialsAreUnreadable() }

    func retryBootstrap() async {
        state = .checking
        await bootstrap()
    }

    /// Recharge l'utilisateur courant (/api/auth/me) sans repasser par l'écran de chargement.
    /// Utilisé après un changement de @handle pour rafraîchir l'état (et fermer la modale de
    /// choix de handle). Conserve la session en cas d'échec réseau.
    func refreshUser() async {
        guard case .authenticated(let current) = state else { return }
        let account = LocalAccountScope.sessionSnapshot()
        let generation = service.credentialSessionID()
        let service = service
        try? await refreshUser(expectedUserID: current.id, isCurrent: {
            LocalAccountScope.sessionSnapshot() == account && service.credentialSessionID() == generation
        }, fetchUser: { try await service.me() })
    }

    /// Carte « Protège ton compte » (contrat 2FA r3.4, §6) : le profil relu sur le serveur, jamais
    /// le cache. Lève une erreur si la lecture échoue, pour que le moment attende la suivante.
    func readSecurityPrompt() async throws -> SecurityPrompt? {
        guard case .authenticated(let current) = state else { throw APIError.cancelled }
        let account = LocalAccountScope.sessionSnapshot()
        let generation = service.credentialSessionID()
        let service = service
        try await refreshUser(expectedUserID: current.id, isCurrent: {
            LocalAccountScope.sessionSnapshot() == account && service.credentialSessionID() == generation
        }, fetchUser: { try await service.me() })
        guard case .authenticated(let user) = state, user.id == current.id else { throw APIError.cancelled }
        return user.securityPrompt
    }

    /// Le chargeur est lié à la session capturée par l'action qui a demandé le
    /// refresh. Ne jamais installer le profil d'une autre connexion après await.
    func refreshUser(expectedUserID: String, isCurrent: @MainActor () -> Bool,
                     fetchUser: @Sendable () async throws -> AuthUser) async throws {
        guard isCurrent(), case .authenticated(let current) = state, current.id == expectedUserID else {
            throw APIError.cancelled
        }
        let revision = profileRevision
        let user = try await fetchUser()
        guard !Task.isCancelled, isCurrent(), profileRevision == revision, user.id == expectedUserID,
              case .authenticated(let latest) = state, latest.id == expectedUserID else { throw APIError.cancelled }
        profileRevision = UUID()
        service.cacheUser(user)
        serverProfileUserID = user.id
        state = .authenticated(user)
    }

    /// Profil renvoyé par `PUT /api/user/profile` : son identité s'applique tout de suite,
    /// sans attendre une relecture de /me (qui peut échouer et laisser l'écran affiché).
    func applyProfileIdentity(_ updated: AuthUser) {
        guard case .authenticated(let current) = state, current.id == updated.id else { return }
        let merged = current.withIdentity(of: updated)
        profileRevision = UUID()
        service.cacheUser(merged)
        serverProfileUserID = merged.id
        state = .authenticated(merged)
    }

    /// La réponse de connexion ne contient qu'une partie du profil (ni
    /// `twoFactorEnabled`, ni `emailVerified`) : on relit /api/auth/me en arrière-
    /// plan pour que Réglages et Profil affichent l'état réel du compte (TRX-33).
    private func completeProfileAfterLogin() {
        Task { [weak self] in await self?.refreshUser() }
    }

    /// Le reçu d'activation est une preuve serveur : l'afficher immédiatement,
    /// même si la relecture du profil échoue ensuite. Aucune requête supplémentaire.
    func acknowledgeTwoFactorState(enabled: Bool = true, expectedUserID: String, isCurrent: @MainActor () -> Bool) throws {
        guard isCurrent(), case .authenticated(let current) = state, current.id == expectedUserID else {
            throw APIError.cancelled
        }
        let updated = current.withConfirmedTwoFactor(enabled: enabled)
        profileRevision = UUID()
        service.cacheUser(updated)
        state = .authenticated(updated)
    }

    func login(identifier: String, password: String) async {
        isBusy = true
        errorMessage = nil
        infoMessage = nil
        defer { isBusy = false }
        do {
            let response = try await service.login(identifier: identifier, password: password)
            if response.requires2FA == true, let tempToken = response.tempToken {
                state = .requires2FA(tempToken: tempToken)
            } else if let user = response.user {
                await setAuthenticated(user)
                completeProfileAfterLogin()
            } else {
                errorMessage = String(localized: "Réponse auth invalide")
            }
        } catch APIError.http(401, "INVALID_CREDENTIALS", _, _, _) {
            // Le serveur dit « Email ou mot de passe incorrect » pour les deux voies ;
            // l'écran demande un e-mail OU un nom d'utilisateur.
            errorMessage = String(localized: "Identifiant ou mot de passe incorrect.")
        } catch {
            errorMessage = error.userFacingMessage
        }
    }

    func beginPublicForm() throws -> PublicFormContext {
        guard case .loggedOut = state, !isBusy else { throw APIError.cancelled }
        return PublicFormContext(stateID: stateID, credentialID: service.credentialSessionID())
    }

    var canBrowseAsGuest: Bool {
        guard case .loggedOut = state else { return false }
        return !service.hasStoredCredentials() && service.cachedUser() == nil
            && LocalAccountScope.currentUserId == nil
    }

    /// Guest browsing never installs a synthetic authenticated identity and
    /// must not expose an old account's local namespace after expiration.
    func prepareGuestAccess() async -> Bool {
        guard case .loggedOut = state, !isBusy else { return false }
        let expected = stateID
        isBusy = true
        defer { if stateID == expected { isBusy = false } }
        errorMessage = nil
        await service.clearLocalSession()
        guard stateID == expected, !Task.isCancelled else { return false }
        return canBrowseAsGuest
    }

    private func acceptsPublicForm(_ context: PublicFormContext, checkCredentials: Bool = true) -> Bool {
        guard case .loggedOut = state, context.stateID == stateID, !Task.isCancelled else { return false }
        return !checkCredentials || context.credentialID == service.credentialSessionID()
    }

    func signup(email: String, password: String, handle: String, acceptedTerms: Bool,
                proof: MobileChallengeProof, context: PublicFormContext) async {
        guard !isBusy, acceptsPublicForm(context) else { return }
        isBusy = true
        errorMessage = nil
        handleErrorMessage = nil
        defer { isBusy = false }
        do {
            let token = try proof.consume(for: .signup)
            let received = try await service.signup(
                email: email, password: password, handle: handle, acceptedTerms: acceptedTerms, turnstileToken: token
            )
            // Le cookie peut ouvrir une nouvelle génération légitime ; vérifier
            // le reçu de cette réponse, jamais un snapshot relu après son await.
            guard acceptsPublicForm(context, checkCredentials: false),
                  received.credentialSessionID == service.credentialSessionID() else { return }
            let response = received.value
            if response.requires2FA == true, let tempToken = response.tempToken {
                state = .requires2FA(tempToken: tempToken)
            } else if let user = response.user {
                await setAuthenticated(user, expectedStateID: context.stateID,
                                       expectedCredentialSessionID: received.credentialSessionID)
            } else {
                errorMessage = String(localized: "Compte créé mais session non initialisée")
            }
        } catch {
            guard acceptsPublicForm(context, checkCredentials: false) else { return }
            if let handleError = Self.handleRefusal(error) {
                handleErrorMessage = handleError
            } else {
                errorMessage = error.userFacingMessage
            }
        }
    }

    /// Nom d'utilisateur refusé à la création du compte (`HANDLE_INVALID`, 400, ou
    /// `HANDLE_ALREADY_USED`, 409) : aucun compte n'a été créé.
    static func handleRefusal(_ error: Error) -> String? {
        guard case APIError.http(_, let code, _, _, _) = error else { return nil }
        switch code {
        case "HANDLE_ALREADY_USED": return String(localized: "Déjà pris : choisis-en un autre.")
        case "HANDLE_INVALID", "INVALID_HANDLE", "EMPTY_HANDLE":
            return String(localized: "2 caractères minimum (lettres, chiffres, « . », « _ » ou « - »).")
        default: return nil
        }
    }

    enum AppleSignInOutcome: Equatable {
        case continued
        case requiresTerms
        /// Nouveau compte Apple : nom d'utilisateur refusé, aucun compte créé. Le même jeton
        /// Apple peut repartir avec un autre nom (`handleErrorMessage`).
        case handleRejected
        case failed
    }

    @discardableResult
    func signInWithApple(identityToken: String, fullName: String?, handle: String? = nil,
                         acceptedTerms: Bool = false) async -> AppleSignInOutcome {
        guard case .loggedOut = state, !isBusy else { return .failed }
        isBusy = true
        errorMessage = nil
        handleErrorMessage = nil
        defer { isBusy = false }
        do {
            let response = try await service.signInWithApple(identityToken: identityToken, fullName: fullName,
                                                              handle: handle, acceptedTerms: acceptedTerms)
            if response.requires2FA == true, let tempToken = response.tempToken {
                state = .requires2FA(tempToken: tempToken)
                return .continued
            } else if let user = response.user {
                await setAuthenticated(user)
                return .continued
            } else {
                errorMessage = String(localized: "Réponse Apple invalide")
                return .failed
            }
        } catch APIError.http(_, let code, _, _, _) where code == "APPLE_TERMS_REQUIRED" && !acceptedTerms {
            return .requiresTerms
        } catch where handle != nil && Self.handleRefusal(error) != nil {
            handleErrorMessage = Self.handleRefusal(error)
            return .handleRejected
        } catch {
            errorMessage = error.userFacingMessage
            return .failed
        }
    }

    func verify2FA(proof: TwoFactorProof) async {
        guard case .requires2FA(let tempToken) = state else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            let response = try await service.verify2FA(tempToken: tempToken, proof: proof)
            if let user = response.user {
                // La réponse de validation ne porte pas `twoFactorEnabled` (seul
                // /api/auth/me le donne) ; or elle prouve justement que la 2FA est
                // active. Sans ce marquage, Réglages proposait « Activer la 2FA »
                // juste après une connexion par code (TRX-33).
                await setAuthenticated(user.withConfirmedTwoFactor(enabled: true))
                // Règle B (contrat 2FA r3.3) : `backupCodesRemaining` n'est servi qu'après une
                // connexion par code de secours. Le dernier code utilisé appelle un message ; il en
                // reste : rien, l'e-mail du serveur suffit.
                if case .authenticated(let current) = state, current.id == user.id {
                    lastBackupCodeNotice = response.backupCodesRemaining == 0
                }
                completeProfileAfterLogin()
            } else {
                errorMessage = String(localized: "Code 2FA accepté mais utilisateur absent")
            }
        } catch APIError.http(401, "INVALID_TEMP_TOKEN", _, _, _) {
            // Le jeton de la première étape dure 5 minutes : retour à la connexion, adresse gardée.
            state = .loggedOut
            errorMessage = String(localized: "Ta vérification a expiré. Reconnecte-toi.")
        } catch {
            errorMessage = error.userFacingMessage
        }
    }

    func forgotPassword(email: String, proof: MobileChallengeProof, context: PublicFormContext) async -> Bool {
        guard !isBusy, acceptsPublicForm(context) else { return false }
        isBusy = true
        errorMessage = nil
        infoMessage = nil
        defer { isBusy = false }
        do {
            let token = try proof.consume(for: .passwordReset)
            try await service.forgotPassword(email: email, turnstileToken: token)
            guard acceptsPublicForm(context) else { return false }
            infoMessage = String(localized: "Si l’adresse existe, un lien de réinitialisation t’a été envoyé.")
            return true
        } catch {
            guard acceptsPublicForm(context) else { return false }
            errorMessage = error.userFacingMessage
            return false
        }
    }

    func resetPassword(token: String, newPassword: String) async -> Bool {
        guard !isBusy, !Task.isCancelled else { return false }
        let startingState = stateID
        let credentials = service.credentialSessionID()
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            try await service.resetPassword(token: token, newPassword: newPassword)
            guard !Task.isCancelled, stateID == startingState, credentials == service.credentialSessionID() else { return false }
            infoMessage = String(localized: "Mot de passe mis à jour. Connecte-toi avec le nouveau mot de passe.")
            return true
        } catch {
            guard !Task.isCancelled, stateID == startingState, credentials == service.credentialSessionID() else { return false }
            errorMessage = error.userFacingMessage
            return false
        }
    }

    #if DEBUG
    func enterDemoMode() {
        state = .authenticated(.mock)
    }
    #endif

    func cancelTwoFactor() {
        // L'erreur du code refusé ne doit pas rester affichée sur la connexion.
        errorMessage = nil
        state = .loggedOut
    }

    /// Appareil retiré du compte à distance : le serveur a déjà fermé la session, il ne reste
    /// qu'à la quitter, comme une session expirée (rien n'est effacé), avec la raison à l'écran.
    func reconnectAfterDeviceRemoval(reason: E2EEAutoLog.RevokeReason?) async {
        await leaveClosedSession(message: E2EEAutoRemovedDevice.loginMessage(reason: reason))
    }

    /// Mot de passe changé : le serveur vient de fermer toutes les sessions. Brouillons et
    /// envois en attente restent, le même compte les retrouve avec son nouveau mot de passe.
    func reconnectAfterPasswordChange(message: String) async {
        await leaveClosedSession(message: message)
    }

    private func leaveClosedSession(message: String) async {
        guard case .authenticated = state else {
            // Un 401 est passé avant : la session est déjà quittée, il reste à dire pourquoi.
            if state == .loggedOut { infoMessage = message }
            return
        }
        let expiring = LocalAccountScope.sessionSnapshot()
        let credentialID = service.credentialSessionID()
        state = .loggedOut
        infoMessage = message
        await AppDelegate.sharedPush?.unregister()
        // Le membre a pu se reconnecter entre-temps : sa nouvelle session n'est pas touchée.
        guard LocalAccountScope.sessionSnapshot() == expiring, service.credentialSessionID() == credentialID else { return }
        await service.clearLocalSession()
    }

    /// `deviceDisconnected` : « Déconnecter cet appareil » (Appareils) ; l'écran de connexion
    /// dit alors que l'appareil est déconnecté, pas que la session a expiré.
    func logout(deviceDisconnected: Bool = false) async {
        isSigningOutOnPurpose = true
        defer { isSigningOutOnPurpose = false }
        let closing = LocalAccountScope.sessionSnapshot()
        // Révoque le token push (session encore valide) et le token VoIP côté
        // serveur, pour qu'un autre compte sur cet appareil ne reçoive pas les
        // pushes de l'ancien utilisateur. Au mieux et plafonné : hors ligne ou
        // serveur lent, la déconnexion locale ne les attend pas (la révocation
        // push reste rejouable).
        let offline = isOffline()
        let push = Task<Void, Never> { _ = await AppDelegate.sharedPush?.unregister(serverReachable: !offline) }
        let voip = Task<Void, Never> { _ = await AppDelegate.sharedCallManager?.unregisterVoIPToken() }
        // Hors ligne, rien ne partira : on laisse seulement la révocation push entrer dans sa file
        // rejouable, qui a besoin du compte encore ouvert.
        await Self.wait(for: offline ? [push] : [push, voip], atMost: offline ? Self.offlineBudget : Self.revocationBudget)
        guard LocalAccountScope.sessionSnapshot() == closing else { return }
        try? await service.logout(serverReachable: !offline)
        // Valeurs du compte gardées en mémoire pour l'affichage : elles partent avec la session.
        ProfileSnapshotCache.shared.clear()
        guard LocalAccountScope.currentUserId == nil else { return }
        state = .loggedOut
        if deviceDisconnected { infoMessage = String(localized: "Cet appareil est déconnecté.") }
    }

    /// Plafond d'attente des révocations serveur d'une déconnexion (secondes).
    private static let revocationBudget = 6.0
    /// Hors ligne : le temps de l'écriture locale, pas d'un appel.
    private static let offlineBudget = 1.0

    /// Attend `tasks` au plus `seconds` ; passé ce délai, elles se poursuivent
    /// en arrière-plan et l'appelant reprend la main.
    private static func wait(for tasks: [Task<Void, Never>], atMost seconds: Double) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let resume: @Sendable () -> Void = {
                let first = resumed.withLock { done -> Bool in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume() }
            }
            Task {
                for task in tasks { await task.value }
                resume()
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                resume()
            }
        }
    }
}

extension AuthUser {
    static let mock = AuthUser(
        id: "mock-user",
        email: "ios@signalquest.fr",
        name: "SignalQuest iOS",
        handle: "ios",
        handleChangedAt: nil,
        handleConfirmedAt: "2026-11-13T00:00:00.000Z",
        avatarUrl: nil,
        bio: nil,
        role: "user",
        twoFactorEnabled: false,
        notifyMessagesPush: false,
        notifySocialPush: true,
        notifyMessagesInApp: true,
        callsDoNotDisturb: false,
        appleLinked: false
    )
}
