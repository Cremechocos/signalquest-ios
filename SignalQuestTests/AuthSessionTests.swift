import Combine
import XCTest
@testable import SignalQuest

/// TokenStore en mémoire pour tester le cache d'utilisateur (PERF-START-01) sans Keychain.
final class InMemoryTokenStore: TokenStore, @unchecked Sendable {
    private var storage: [String: String] = [:]
    func string(for key: String) throws -> String? { storage[key] }
    func set(_ value: String, for key: String, accessibility: KeychainAccessibility) throws { storage[key] = value }
    func remove(_ key: String) throws { storage[key] = nil }
    func keys(withPrefix prefix: String) throws -> [String] {
        storage.keys.filter { $0.hasPrefix(prefix) }.sorted()
    }
    func removeAll() throws { storage.removeAll() }
}

/// Mock d'`AuthServicing` pour les tests du view model. Seules les méthodes exercées par
/// bootstrap/revalidation/session-expirée sont utiles ; le reste échoue (jamais appelé).
final class MockAuthService: AuthServicing, @unchecked Sendable {
    enum Unused: Error { case notImplemented }

    var meResult: Result<AuthUser, Error> = .success(.mock)
    var storedCredentials = false
    var credentialsUnreadable = false
    var credentialID: UUID?
    var signupResponse: LoginResponse?
    var signupCredentialID: UUID?
    var signupReplacementBeforeReturn: UUID?
    var appleResponses: [Result<LoginResponse, Error>] = []
    private(set) var appleTermsSent: [Bool] = []
    var verifyResponses: [Result<LoginResponse, Error>] = []
    private(set) var verifyProofs: [TwoFactorProof] = []
    private(set) var appleHandlesSent: [String?] = []
    var loginError: Error?
    var wipeIdentity: (@Sendable () async -> Void)?
    private(set) var identityWipeCalls = 0
    private(set) var cached: AuthUser?
    private(set) var clearLocalSessionCount = 0
    private(set) var cacheUserCalls: [AuthUser] = []
    private(set) var meCallCount = 0

    /// Retient une réponse le temps qu'un test fasse passer autre chose avant.
    var beforeMeReturns: (@Sendable () async -> Void)?
    var beforeLogoutReturns: (@Sendable () async -> Void)?

    func me() async throws -> AuthUser {
        meCallCount += 1
        await beforeMeReturns?()
        return try meResult.get()
    }
    func hasStoredCredentials() -> Bool { storedCredentials }
    func credentialsAreUnreadable() -> Bool { credentialsUnreadable }
    func cacheUser(_ user: AuthUser) { cacheUserCalls.append(user); cached = user }
    func cachedUser() -> AuthUser? { cached }
    func clearLocalSession() async { clearLocalSessionCount += 1; cached = nil }
    func credentialSessionID() -> UUID? { credentialID }
    func wipeE2EEIfIdentityChanged(to userId: String) async {
        identityWipeCalls += 1
        await wipeIdentity?()
    }

    // Non exercées.
    func login(identifier: String, password: String) async throws -> LoginResponse {
        throw loginError ?? Unused.notImplemented
    }
    func signup(email: String, password: String, handle: String, acceptedTerms: Bool, turnstileToken: String?) async throws -> CredentialResponse<LoginResponse> {
        guard let signupResponse, let signupCredentialID else { throw Unused.notImplemented }
        credentialID = signupReplacementBeforeReturn ?? signupCredentialID
        return CredentialResponse(value: signupResponse, credentialSessionID: signupCredentialID)
    }
    func verify2FA(tempToken: String, proof: TwoFactorProof) async throws -> LoginResponse {
        verifyProofs.append(proof)
        guard !verifyResponses.isEmpty else { throw Unused.notImplemented }
        return try verifyResponses.removeFirst().get()
    }
    func signInWithApple(identityToken: String, fullName: String?, handle: String?, acceptedTerms: Bool) async throws -> LoginResponse {
        appleTermsSent.append(acceptedTerms)
        appleHandlesSent.append(handle)
        guard !appleResponses.isEmpty else { throw Unused.notImplemented }
        return try appleResponses.removeFirst().get()
    }
    func linkApple(identityToken: String) async throws { throw Unused.notImplemented }
    func unlinkApple() async throws { throw Unused.notImplemented }
    func setup2FA() async throws -> TwoFactorSetupResponse { throw Unused.notImplemented }
    func confirm2FA(secret: String, code: String) async throws { throw Unused.notImplemented }
    func disable2FA(code: String) async throws { throw Unused.notImplemented }
    func forgotPassword(email: String, turnstileToken: String?) async throws { throw Unused.notImplemented }
    func resetPassword(token: String, newPassword: String) async throws { throw Unused.notImplemented }
    func changePassword(currentPassword: String, newPassword: String) async throws { throw Unused.notImplemented }
    func refresh() async throws { throw Unused.notImplemented }
    func logout() async throws { throw Unused.notImplemented }
    private(set) var logoutReachability: [Bool] = []
    func logout(serverReachable: Bool) async throws {
        logoutReachability.append(serverReachable)
        await beforeLogoutReturns?()
    }
}

/// Keychain en mémoire dont les lectures ou les suppressions peuvent échouer.
final class FlakyTokenStore: TokenStore, @unchecked Sendable {
    private var storage: [String: String] = [:]
    var readsFail = false
    var removalsFail = false
    func string(for key: String) throws -> String? {
        if readsFail { throw KeychainError.unexpectedStatus(-25308) }
        return storage[key]
    }
    func set(_ value: String, for key: String, accessibility: KeychainAccessibility) throws { storage[key] = value }
    func remove(_ key: String) throws {
        if removalsFail { throw KeychainError.unexpectedStatus(-25308) }
        storage[key] = nil
    }
    func removeAll() throws { storage.removeAll() }
}

@MainActor
final class AuthSessionTests: XCTestCase {
    func testUnreadableCredentialsOfferARetryInsteadOfTheLoginScreen() async {
        let service = MockAuthService()
        service.credentialsUnreadable = true
        let session = AuthSessionViewModel(service: service)

        await session.bootstrap()

        XCTAssertEqual(session.state, .offline)
        XCTAssertTrue(session.credentialsAreUnreadable)
        service.credentialsUnreadable = false
        service.storedCredentials = true
        service.cacheUser(.mock)
        await session.retryBootstrap()
        XCTAssertEqual(session.state, .authenticated(.mock))
    }

    func testSignInDropsAStaleInfoMessage() async {
        let service = MockAuthService()
        service.appleResponses = [.success(LoginResponse(user: .mock, requires2FA: false, tempToken: nil))]
        let session = AuthSessionViewModel(service: service)
        await session.bootstrap()
        session.infoMessage = "Ta session a expiré. Reconnecte-toi pour continuer."

        _ = await session.signInWithApple(identityToken: "synthetic", fullName: nil, acceptedTerms: false)

        XCTAssertEqual(session.state, .authenticated(.mock))
        XCTAssertNil(session.infoMessage)
    }

    func testProfileDecodingToleratesAnEmptyAvatarAndMissingFields() throws {
        let tolerant = try JSONDecoder.signalQuest.decode(
            AuthUser.self, from: Data(#"{"id":"u-1","avatarUrl":"","role":null,"email":null,"name":"Camille"}"#.utf8))
        XCTAssertEqual(tolerant.id, "u-1")
        XCTAssertNil(tolerant.avatarUrl)
        XCTAssertEqual(tolerant.role, "user")
        XCTAssertEqual(tolerant.name, "Camille")
        XCTAssertThrowsError(try JSONDecoder.signalQuest.decode(AuthUser.self, from: Data(#"{"avatarUrl":""}"#.utf8)))

        let roundTrip = try JSONDecoder.signalQuest.decode(AuthUser.self, from: JSONEncoder.signalQuest.encode(AuthUser.mock))
        XCTAssertEqual(roundTrip, .mock)
    }

    /// IOS-060 : le délai du nom d'utilisateur vient du serveur (7 jours en Premium, 30 sinon) ;
    /// absent ou absurde, l'app annonce la règle sans Premium. Il survit au cache du compte.
    func testHandleCooldownComesFromTheServer() throws {
        func user(_ extra: String) throws -> AuthUser {
            try JSONDecoder.signalQuest.decode(AuthUser.self, from: Data(#"{"id":"u-1"\#(extra)}"#.utf8))
        }
        let premium = try user(#","handleCooldownDays":7"#)
        XCTAssertEqual(premium.handleCooldownDayCount, 7)
        XCTAssertEqual(try user("").handleCooldownDayCount, 30)
        XCTAssertEqual(try user(#","handleCooldownDays":0"#).handleCooldownDayCount, 30)
        XCTAssertEqual(try user(#","handleCooldownDays":"7""#).handleCooldownDayCount, 30)
        let cached = try JSONDecoder.signalQuest.decode(AuthUser.self, from: JSONEncoder.signalQuest.encode(premium))
        XCTAssertEqual(cached.handleCooldownDayCount, 7)
    }

    func testCredentialStoreTellsAnUnreadableKeychainFromAnAbsentToken() throws {
        let keychain = FlakyTokenStore()
        let credentials = CredentialStore(tokenStore: keychain)
        XCTAssertNil(credentials.accessToken())
        XCTAssertFalse(credentials.isUnreadable, "Un jeton absent n'est pas un Keychain illisible")

        try credentials.setAccessToken("synthetic-token")
        let relaunched = CredentialStore(tokenStore: keychain)
        keychain.readsFail = true
        XCTAssertNil(relaunched.accessToken())
        XCTAssertTrue(relaunched.isUnreadable)
        keychain.readsFail = false
        XCTAssertEqual(relaunched.accessToken(), "synthetic-token")
        XCTAssertFalse(relaunched.isUnreadable)
    }

    func testTokenWhoseRemovalFailedIsNotServedAgain() throws {
        let keychain = FlakyTokenStore()
        let credentials = CredentialStore(tokenStore: keychain)
        try credentials.setAccessToken("synthetic-token")
        keychain.removalsFail = true

        credentials.clearAll()

        XCTAssertNil(credentials.accessToken(), "Le jeton ne doit pas revenir du Keychain après la déconnexion")
        try credentials.setAccessToken("next-token")
        XCTAssertEqual(credentials.accessToken(), "next-token")
    }

    func testAppleAccountCreationWaitsForTermsAndOnlyThenAuthenticates() async {
        let service = MockAuthService()
        service.appleResponses = [
            .failure(APIError.http(status: 428, code: "APPLE_TERMS_REQUIRED", message: "",
                                    requestId: nil, retryAfter: nil)),
            .success(LoginResponse(user: .mock, requires2FA: false, tempToken: nil)),
        ]
        let session = AuthSessionViewModel(service: service)
        await session.bootstrap()

        let first = await session.signInWithApple(identityToken: "synthetic", fullName: "Test",
                                                  acceptedTerms: false)
        XCTAssertEqual(first, .requiresTerms)
        XCTAssertEqual(session.state, .loggedOut)
        XCTAssertNil(session.errorMessage)
        let accepted = await session.signInWithApple(identityToken: "synthetic", fullName: "Test",
                                                     acceptedTerms: true)
        XCTAssertEqual(accepted, .continued)
        XCTAssertEqual(session.state, .authenticated(.mock))
        XCTAssertEqual(service.appleTermsSent, [false, true])
    }

    /// Identité membre v1 : un nom d'utilisateur refusé ne crée aucun compte ; le même jeton
    /// Apple repart avec un autre nom.
    func testAppleHandleRefusalKeepsTheConsentSheetOpen() async {
        let service = MockAuthService()
        service.appleResponses = [
            .failure(APIError.http(status: 409, code: "HANDLE_ALREADY_USED", message: "",
                                    requestId: nil, retryAfter: nil)),
            .success(LoginResponse(user: .mock, requires2FA: false, tempToken: nil)),
        ]
        let session = AuthSessionViewModel(service: service)
        await session.bootstrap()

        let refused = await session.signInWithApple(identityToken: "synthetic", fullName: nil, handle: "lucie",
                                                    acceptedTerms: true)
        XCTAssertEqual(refused, .handleRejected)
        XCTAssertEqual(session.state, .loggedOut)
        XCTAssertNil(session.errorMessage)
        XCTAssertEqual(session.handleErrorMessage, String(localized: "Déjà pris : choisis-en un autre."))
        let accepted = await session.signInWithApple(identityToken: "synthetic", fullName: nil, handle: "lucie_b",
                                                     acceptedTerms: true)
        XCTAssertEqual(accepted, .continued)
        XCTAssertNil(session.handleErrorMessage)
        XCTAssertEqual(service.appleHandlesSent, ["lucie", "lucie_b"])
    }

    func testWrongCredentialsNameBothWaysOfSigningIn() async {
        let service = MockAuthService()
        service.loginError = APIError.http(status: 401, code: "INVALID_CREDENTIALS",
                                           message: "Email ou mot de passe incorrect", requestId: nil, retryAfter: nil)
        let session = AuthSessionViewModel(service: service)
        await session.login(identifier: "lucie_b", password: "synthetic-password")
        XCTAssertEqual(session.errorMessage, String(localized: "Identifiant ou mot de passe incorrect."))
    }

    func testExistingAppleAccountSignsInWithoutInventingAcceptance() async {
        let service = MockAuthService()
        service.appleResponses = [.success(LoginResponse(user: .mock, requires2FA: false, tempToken: nil))]
        let session = AuthSessionViewModel(service: service)
        await session.bootstrap()

        let outcome = await session.signInWithApple(identityToken: "synthetic", fullName: nil,
                                                    acceptedTerms: false)
        XCTAssertEqual(outcome, .continued)
        XCTAssertEqual(session.state, .authenticated(.mock))
        XCTAssertEqual(service.appleTermsSent, [false])
    }

    func testBootstrapWithoutCredentialsOpensGuestEntryWithoutNetwork() async {
        let service = MockAuthService()
        service.meResult = .success(.mock)
        let session = AuthSessionViewModel(service: service)

        await session.bootstrap()

        XCTAssertEqual(session.state, .loggedOut)
        XCTAssertEqual(service.meCallCount, 0)
    }

    func testGuestAccessClearsAnOldCachedIdentityWithoutAuthenticating() async {
        let service = MockAuthService()
        service.meResult = .failure(APIError.http(status: 401, code: nil, message: "", requestId: nil, retryAfter: nil))
        let session = AuthSessionViewModel(service: service)
        await session.bootstrap()
        service.cacheUser(.mock)
        XCTAssertFalse(session.canBrowseAsGuest)
        let allowed = await session.prepareGuestAccess()
        XCTAssertTrue(allowed)
        XCTAssertNil(service.cachedUser())
        XCTAssertEqual(session.state, .loggedOut)
        XCTAssertFalse(session.isBusy)
    }

    func testGuestAccessCannotBypassCheckingBusyOrAuthenticatedState() async {
        let service = MockAuthService()
        service.storedCredentials = true
        let session = AuthSessionViewModel(service: service)
        let duringChecking = await session.prepareGuestAccess()
        XCTAssertFalse(duringChecking)
        await session.bootstrap()
        let whileAuthenticated = await session.prepareGuestAccess()
        XCTAssertFalse(whileAuthenticated)
        XCTAssertEqual(service.clearLocalSessionCount, 0)
        XCTAssertEqual(session.state, .authenticated(.mock))

        let loggedOutService = MockAuthService()
        loggedOutService.meResult = .failure(APIError.missingAuthToken)
        let loggedOut = AuthSessionViewModel(service: loggedOutService)
        await loggedOut.bootstrap()
        loggedOut.isBusy = true
        let duringLogin = await loggedOut.prepareGuestAccess()
        XCTAssertFalse(duringLogin)
        XCTAssertTrue(loggedOut.isBusy)
        XCTAssertEqual(loggedOutService.clearLocalSessionCount, 0)
    }

    private var previousPushService: PushNotificationService?

    override func setUp() async throws {
        previousPushService = AppDelegate.sharedPush
        // Ces tests utilisent un AuthService simulé : ils ne doivent pas attendre
        // une révocation FCM réelle appartenant au processus hôte XCTest.
        AppDelegate.sharedPush = nil
    }

    override func tearDown() async throws {
        AppDelegate.sharedPush = previousPushService
        previousPushService = nil
    }


    private func makeSecondUser() -> AuthUser {
        AuthUser(
            id: "user-2", email: "second@signalquest.test", name: "Deux", handle: "deux",
            handleChangedAt: nil, avatarUrl: nil, bio: nil, role: "user",
            twoFactorEnabled: false, notifyMessagesPush: nil, notifySocialPush: nil,
            notifyMessagesInApp: nil,
            callsDoNotDisturb: nil, appleLinked: nil
        )
    }

    /// Attend qu'une condition devienne vraie (timeout de sûreté) pour les chemins asynchrones.
    private func waitUntil(timeout: TimeInterval = 2, _ condition: @MainActor () -> Bool) async {
        let start = Date()
        while !condition() {
            if Date().timeIntervalSince(start) > timeout { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func testCachedProfileMustMatchThePresentCredentialOwnerAndExpiry() throws {
        func token(_ userID: String, expiry: Int = 4_102_444_800) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: ["userId": userID, "exp": expiry])
            let payload = data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            return "synthetic.\(payload).signature"
        }
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        let service = AuthService(api: APIClient(config: .test, credentials: credentials), sessionStore: InMemoryTokenStore())
        let user = makeSecondUser()
        try credentials.setAccessToken(token(user.id))
        service.cacheUser(user)
        XCTAssertEqual(service.cachedUser(), user)
        try credentials.setAccessToken(token("another-account"))
        XCTAssertNil(service.cachedUser(), "The previous profile cannot label a different session")
        try credentials.setAccessToken(token(user.id, expiry: 1))
        XCTAssertNil(service.cachedUser())
        try credentials.setAccessToken(token(user.id))
        XCTAssertEqual(service.cachedUser(), user, "Rejecting stale cache must not erase its data")
    }

    func testLateProfileCannotUndoAcknowledgedTwoFactorActivation() async throws {
        let mock = MockAuthService()
        mock.storedCredentials = true
        mock.cacheUser(.mock)
        let model = AuthSessionViewModel(service: mock)
        await model.bootstrap()
        await waitUntil { mock.meCallCount >= 1 }
        let started = expectation(description: "profile read started")
        let gate = TwoFactorProfileReadGate(started: started)
        let pending = Task {
            try await model.refreshUser(expectedUserID: AuthUser.mock.id, isCurrent: { true },
                fetchUser: { try await gate.wait() })
        }
        await fulfillment(of: [started], timeout: 2)
        try model.acknowledgeTwoFactorState(expectedUserID: AuthUser.mock.id, isCurrent: { true })
        await gate.resume(.mock)
        do { try await pending.value; XCTFail("A stale profile overwrote the activation receipt") }
        catch { XCTAssertTrue(error.isCancellation) }
        guard case .authenticated(let user) = model.state else { return XCTFail("Account state lost") }
        XCTAssertEqual(user.twoFactorEnabled, true)
        XCTAssertEqual(mock.cachedUser()?.twoFactorEnabled, true)
    }

    func testDisableReceiptUpdatesOnlyItsAccountAndPreservesProfileFields() async throws {
        let mock = MockAuthService()
        mock.storedCredentials = true
        let model = AuthSessionViewModel(service: mock)
        await model.bootstrap()
        try model.acknowledgeTwoFactorState(expectedUserID: AuthUser.mock.id, isCurrent: { true })
        XCTAssertThrowsError(try model.acknowledgeTwoFactorState(enabled: false,
            expectedUserID: "other", isCurrent: { true }))
        XCTAssertEqual(mock.cachedUser()?.twoFactorEnabled, true)
        XCTAssertThrowsError(try model.acknowledgeTwoFactorState(enabled: false,
            expectedUserID: AuthUser.mock.id, isCurrent: { false }))
        try model.acknowledgeTwoFactorState(enabled: false,
            expectedUserID: AuthUser.mock.id, isCurrent: { true })
        XCTAssertEqual(mock.cachedUser(), AuthUser.mock.withConfirmedTwoFactor(enabled: false))
    }

    func testSignupRejectsAResponseWhoseGenerationChangedBeforeTheViewModelResumes() async throws {
        let mock = MockAuthService()
        mock.meResult = .failure(APIError.cancelled)
        mock.credentialID = UUID()
        mock.signupCredentialID = UUID()
        mock.signupReplacementBeforeReturn = UUID()
        mock.signupResponse = LoginResponse(user: .mock, requires2FA: false, tempToken: nil)
        let vm = AuthSessionViewModel(service: mock)
        await vm.bootstrap()
        let context = try vm.beginPublicForm()
        await vm.signup(email: "synthetic@example.invalid", password: "synthetic-password", handle: "test",
                        acceptedTerms: true, proof: MobileChallengeProof(action: .signup, token: "synthetic-proof"),
                        context: context)
        XCTAssertEqual(vm.state, .loggedOut)
        XCTAssertTrue(mock.cacheUserCalls.isEmpty)
        XCTAssertEqual(mock.identityWipeCalls, 0, "A stale response must be refused before E2EE work")
    }

    func testSignupDoesNotPublishAfterCredentialsAreReplacedDuringIdentityWipe() async throws {
        try await verifySignupAfterIdentityWipe(replacement: UUID(), shouldAuthenticate: false)
    }

    func testSignupDoesNotPublishAfterCredentialsAreClearedDuringIdentityWipe() async throws {
        try await verifySignupAfterIdentityWipe(replacement: nil, shouldAuthenticate: false)
    }

    func testSignupAcceptsItsNewCredentialGenerationWhenItRemainsCurrent() async throws {
        try await verifySignupAfterIdentityWipe(replacement: nil, shouldAuthenticate: true)
    }

    private func verifySignupAfterIdentityWipe(replacement: UUID?, shouldAuthenticate: Bool) async throws {
        let mock = MockAuthService()
        mock.meResult = .failure(APIError.cancelled)
        mock.credentialID = UUID()
        mock.signupCredentialID = UUID()
        mock.signupResponse = LoginResponse(user: .mock, requires2FA: false, tempToken: nil)
        let gate = SignupIdentityWipeGate()
        mock.wipeIdentity = { await gate.suspend() }
        let vm = AuthSessionViewModel(service: mock)
        await vm.bootstrap()
        let context = try vm.beginPublicForm()
        let submission = Task {
            await vm.signup(email: "synthetic@example.invalid", password: "synthetic-password", handle: "test",
                            acceptedTerms: true, proof: MobileChallengeProof(action: .signup, token: "synthetic-proof"),
                            context: context)
        }
        await gate.waitUntilSuspended()
        XCTAssertEqual(vm.state, .loggedOut)
        XCTAssertTrue(mock.cacheUserCalls.isEmpty)
        if !shouldAuthenticate { mock.credentialID = replacement }
        await gate.resume()
        await submission.value
        XCTAssertEqual(vm.state, shouldAuthenticate ? .authenticated(.mock) : .loggedOut)
        XCTAssertEqual(mock.cacheUserCalls.count, shouldAuthenticate ? 1 : 0,
                       "A stale signup must never activate its local account namespace through cacheUser")
        XCTAssertEqual(mock.cached?.id, shouldAuthenticate ? AuthUser.mock.id : nil)
    }

    // MARK: PERF-START-01 — cache SWR

    func testCacheUserRoundTripAndClear() async {
        let store = InMemoryTokenStore()
        let service = AuthService(
            api: APIClient(config: .test, credentials: CredentialStore(tokenStore: InMemoryTokenStore())),
            e2ee: nil,
            sessionStore: store
        )
        XCTAssertNil(service.cachedUser())

        service.cacheUser(.mock)
        let cached = service.cachedUser()
        XCTAssertEqual(cached?.id, AuthUser.mock.id)
        XCTAssertEqual(cached?.email, AuthUser.mock.email)

        await service.clearLocalSession()
        XCTAssertNil(service.cachedUser(), "clearLocalSession doit purger l'utilisateur en cache")
    }

    // MARK: PERF-START-01 — bootstrap optimiste

    func testBootstrapShowsCachedUserImmediately() async {
        let mock = MockAuthService()
        mock.storedCredentials = true
        mock.cacheUser(.mock)                 // utilisateur en cache
        mock.meResult = .success(.mock)       // revalidation OK
        let vm = AuthSessionViewModel(service: mock)

        await vm.bootstrap()

        // Affichage optimiste immédiat : authentifié dès le retour de bootstrap,
        // sans avoir attendu le réseau bloquant.
        XCTAssertEqual(vm.state, .authenticated(.mock))
    }

    func testBootstrapWithoutCacheUsesBlockingMe() async {
        let mock = MockAuthService()
        mock.storedCredentials = true         // token présent…
        // …mais AUCUN utilisateur en cache → chemin bloquant `me()`.
        mock.meResult = .success(.mock)
        let vm = AuthSessionViewModel(service: mock)

        await vm.bootstrap()

        XCTAssertEqual(vm.state, .authenticated(.mock))
        XCTAssertEqual(mock.meCallCount, 1, "sans cache, bootstrap appelle me() de façon bloquante")
    }

    func testOptimisticRevalidationLogsOutOnUnauthorized() async {
        let mock = MockAuthService()
        mock.storedCredentials = true
        mock.cacheUser(makeSecondUser())
        // Revalidation : session révoquée côté serveur.
        mock.meResult = .failure(APIError.http(status: 401, code: nil, message: "Non authentifié", requestId: nil, retryAfter: nil))
        let vm = AuthSessionViewModel(service: mock)

        await vm.bootstrap()
        // Affichage optimiste d'abord…
        XCTAssertEqual(vm.state, .authenticated(makeSecondUser()))

        // …puis la revalidation d'arrière-plan doit déconnecter proprement.
        await waitUntil { vm.state == .loggedOut && mock.clearLocalSessionCount >= 1 }
        XCTAssertEqual(vm.state, .loggedOut)
        XCTAssertGreaterThanOrEqual(mock.clearLocalSessionCount, 1)
    }

    /// Un serveur sans `emailVerified` dans `/api/auth/me` ne laisse que le 403 comme
    /// preuve : il doit faire apparaître la carte de confirmation de Profil, pour ce
    /// seul compte, et une relecture du profil reste l'autorité ensuite.
    func testEmailNotVerifiedRefusalRevealsConfirmationOnlyForItsSession() async throws {
        let mock = MockAuthService()
        let sessionA = UUID()
        mock.storedCredentials = true
        mock.credentialID = sessionA
        mock.meResult = .success(.mock)
        let vm = AuthSessionViewModel(service: mock)
        await vm.bootstrap()
        guard case .authenticated(let initial) = vm.state else { return XCTFail("session attendue") }
        XCTAssertFalse(initial.isEmailVerificationPending)

        vm.noteEmailVerificationRequired(credentialSessionID: UUID())
        guard case .authenticated(let unchanged) = vm.state else { return XCTFail("session attendue") }
        XCTAssertFalse(unchanged.isEmailVerificationPending, "Un refus d'une autre session ne touche pas ce compte")

        NotificationCenter.default.post(name: .sqEmailVerificationRequired, object: sessionA)
        guard case .authenticated(let pending) = vm.state else { return XCTFail("session attendue") }
        XCTAssertTrue(pending.isEmailVerificationPending)
        XCTAssertFalse(mock.cacheUserCalls.contains { $0.emailVerified == false }, "L'indice n'est jamais mis en cache")

        await vm.refreshUser()
        guard case .authenticated(let refreshed) = vm.state else { return XCTFail("session attendue") }
        XCTAssertFalse(refreshed.isEmailVerificationPending, "La relecture du profil fait autorité")
    }

    // MARK: ROB-02 — signal global de session expirée

    func testSessionExpiredNotificationRoutesToLogin() async throws {
        let mock = MockAuthService()
        mock.storedCredentials = true
        mock.cacheUser(.mock)
        let vm = AuthSessionViewModel(service: mock)
        await vm.bootstrap()
        // Laisse la revalidation optimiste d'arrière-plan (meResult succès) se poser
        // AVANT de poster, pour isoler l'effet de la notification (sinon un
        // setAuthenticated tardif écraserait le .loggedOut — combinaison qui
        // n'arrive pas en prod, où une session morte fait aussi échouer me()).
        await waitUntil { mock.meCallCount >= 1 }
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(vm.state, .authenticated(.mock))

        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("synthetic-expired-session")
        let expiration = AuthSessionExpiration(credentials: credentials, snapshot: credentials.snapshot(),
            localSession: LocalAccountScope.sessionSnapshot())
        NotificationCenter.default.post(name: .sqAuthSessionExpired, object: expiration)

        await waitUntil { vm.state == .loggedOut && mock.clearLocalSessionCount >= 1 }
        XCTAssertEqual(vm.state, .loggedOut, "un 401 non récupérable doit re-router vers login (ROB-02)")
        XCTAssertNotNil(vm.infoMessage)
        XCTAssertGreaterThanOrEqual(mock.clearLocalSessionCount, 1)
    }

    func testSessionExpiredIgnoredWhenNotAuthenticated() async throws {
        let mock = MockAuthService()
        let vm = AuthSessionViewModel(service: mock)
        // État initial `.checking` (ni authentifié).
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("synthetic-expired-session")
        let expiration = AuthSessionExpiration(credentials: credentials, snapshot: credentials.snapshot(),
            localSession: LocalAccountScope.sessionSnapshot())
        NotificationCenter.default.post(name: .sqAuthSessionExpired, object: expiration)
        await waitUntil(timeout: 0.3) { vm.state == .loggedOut }
        // Ne bascule PAS : rien à déconnecter, et surtout aucune boucle de nettoyage.
        XCTAssertEqual(mock.clearLocalSessionCount, 0)
    }

    func testQueuedExpirationFromAccountACannotLogOutAccountB() async throws {
        let mock = MockAuthService()
        mock.storedCredentials = true
        mock.meResult = .success(makeSecondUser())
        mock.cacheUser(makeSecondUser())
        let vm = AuthSessionViewModel(service: mock)
        await vm.bootstrap()
        await waitUntil { mock.meCallCount >= 1 }
        try await Task.sleep(nanoseconds: 30_000_000)

        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("account-a")
        let expirationA = AuthSessionExpiration(credentials: credentials, snapshot: credentials.snapshot(),
            localSession: LocalAccountScope.sessionSnapshot())
        try credentials.setAccessToken("account-b")
        NotificationCenter.default.post(name: .sqAuthSessionExpired, object: expirationA)
        await Task.yield()

        XCTAssertEqual(vm.state, .authenticated(makeSecondUser()))
        XCTAssertEqual(mock.clearLocalSessionCount, 0)
        XCTAssertNil(vm.infoMessage)
    }

    func testUnscopedExpirationNotificationCannotLogOutAuthenticatedUser() async throws {
        let mock = MockAuthService()
        mock.storedCredentials = true
        mock.cacheUser(.mock)
        let vm = AuthSessionViewModel(service: mock)
        await vm.bootstrap()
        await waitUntil { mock.meCallCount >= 1 }
        try await Task.sleep(nanoseconds: 30_000_000)

        NotificationCenter.default.post(name: .sqAuthSessionExpired, object: nil)
        await Task.yield()
        XCTAssertEqual(vm.state, .authenticated(.mock))
        XCTAssertEqual(mock.clearLocalSessionCount, 0)
    }
}

@MainActor
private final class JoinerReadCounter {
    var value = 0
}

@MainActor
final class InboxBadgePresentationStateTests: XCTestCase {
    /// IOS-058 : au lancement, deux relectures de routine demandées au même instant ne font
    /// qu'un GET ; une demande arrivée après la fenêtre, ou une fois la lecture revenue, repart.
    func testRoutineBadgeRefreshesJoinTheOneInFlight() async {
        let joiner = RecentRefreshJoiner(window: 1)
        let reads = JoinerReadCounter()
        func refresh() async {
            if let recent = joiner.recent() { return await recent.value }
            await joiner.start {
                reads.value += 1
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
        async let first: Void = refresh()
        async let second: Void = refresh()
        _ = await (first, second)
        XCTAssertEqual(reads.value, 1, "le passage à « active » rejoint la lecture du lancement")
        await refresh()
        XCTAssertEqual(reads.value, 2, "la lecture revenue, une nouvelle demande relit")

        let started = Date()
        async let slow: Void = joiner.start(now: started) {
            reads.value += 1
            try? await Task.sleep(for: .milliseconds(80))
        }
        try? await Task.sleep(for: .milliseconds(10))
        XCTAssertNotNil(joiner.recent(now: started.addingTimeInterval(0.5)))
        XCTAssertNil(joiner.recent(now: started.addingTimeInterval(1.5)), "au-delà d'une seconde, plus de jonction")
        await slow
        XCTAssertEqual(reads.value, 3)
    }

    func testResetClearsAccountABadgeAndReopensThrottleForAccountB() throws {
        let sessionA = LocalAccountSession(ownerScopeId: "user:account-a", sessionId: UUID().uuidString)
        let sessionB = LocalAccountSession(ownerScopeId: "user:account-b", sessionId: UUID().uuidString)
        var currentSession: LocalAccountSession? = sessionA
        let state = InboxBadgePresentationState(sessionSnapshot: { currentSession })
        let firstRefresh = Date(timeIntervalSince1970: 100)

        let ticketA = try XCTUnwrap(state.beginRefresh(force: false, now: firstRefresh))
        XCTAssertTrue(state.publish(unreadCount: 7, for: ticketA, now: firstRefresh))
        XCTAssertEqual(state.unreadCount, 7)
        XCTAssertNil(state.beginRefresh(force: false, now: firstRefresh.addingTimeInterval(1)))

        state.reset()
        currentSession = sessionB

        XCTAssertEqual(state.unreadCount, 0)
        XCTAssertNotNil(
            state.beginRefresh(force: false, now: firstRefresh.addingTimeInterval(1)),
            "B doit pouvoir charger son badge immédiatement après la déconnexion de A"
        )
    }

    func testLateAccountAResponseCannotPublishUnderAccountB() throws {
        let sessionA = LocalAccountSession(ownerScopeId: "user:account-a", sessionId: UUID().uuidString)
        let sessionB = LocalAccountSession(ownerScopeId: "user:account-b", sessionId: UUID().uuidString)
        var currentSession: LocalAccountSession? = sessionA
        let state = InboxBadgePresentationState(sessionSnapshot: { currentSession })
        let ticketA = try XCTUnwrap(state.beginRefresh(force: true))

        state.reset()
        currentSession = sessionB

        XCTAssertFalse(state.publish(unreadCount: 9, for: ticketA))
        XCTAssertEqual(state.unreadCount, 0)
    }

    func testConfirmedNotificationMutationRejectsEarlierFetchAndOldSession() throws {
        let sessionA = LocalAccountSession(ownerScopeId: "user:account-a", sessionId: UUID().uuidString)
        let sessionB = LocalAccountSession(ownerScopeId: "user:account-b", sessionId: UUID().uuidString)
        var currentSession: LocalAccountSession? = sessionA
        let state = InboxBadgePresentationState(sessionSnapshot: { currentSession })
        let staleFetch = try XCTUnwrap(state.beginRefresh(force: true))

        XCTAssertTrue(state.replaceAfterMutation(unreadCount: 3, for: sessionA))
        XCTAssertFalse(state.publish(unreadCount: 4, for: staleFetch))
        XCTAssertEqual(state.unreadCount, 3)

        state.reset()
        currentSession = sessionB
        XCTAssertFalse(state.replaceAfterMutation(unreadCount: 2, for: sessionA))
        XCTAssertEqual(state.unreadCount, 0)
        let currentFetch = try XCTUnwrap(state.beginRefresh(force: false))
        XCTAssertTrue(state.publish(unreadCount: 6, for: currentFetch))
        XCTAssertEqual(state.unreadCount, 6)
    }

    /// Deux lectures de la pastille se croisent : la plus ancienne ne remplace pas la plus récente.
    func testAnOlderBadgeFetchNeverReplacesANewerOne() throws {
        let session = LocalAccountSession(ownerScopeId: "user:account-a", sessionId: UUID().uuidString)
        let state = InboxBadgePresentationState(sessionSnapshot: { session })
        let older = try XCTUnwrap(state.beginRefresh(force: true))
        let newer = try XCTUnwrap(state.beginRefresh(force: true))
        XCTAssertTrue(state.publish(unreadCount: 1, for: newer))
        XCTAssertFalse(state.publish(unreadCount: 4, for: older))
        XCTAssertEqual(state.unreadCount, 1)
        XCTAssertTrue(state.publish(unreadCount: 2, for: try XCTUnwrap(state.beginRefresh(force: true))))
        XCTAssertEqual(state.unreadCount, 2)
    }

    /// Audit perf, D2 : AppServices est observé par toute l'app ; un compteur relu à
    /// l'identique ne doit plus réveiller ses observateurs.
    func testAnUnchangedBadgeCountDoesNotWakeTheAppServicesObservers() throws {
        let previousUserId = LocalAccountScope.currentUserId
        LocalAccountScope.activate(userId: "d2-badge-account")
        defer { if let previousUserId { LocalAccountScope.activate(userId: previousUserId) } else { LocalAccountScope.deactivate() } }
        let services = AppServices(config: .test)
        var changes = 0
        let observation = services.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }

        services.publishNotificationBadge(unreadCount: 3, for: try XCTUnwrap(services.notificationBadgeRefreshTicket()))
        XCTAssertEqual(services.unreadNotifications, 3)
        XCTAssertEqual(changes, 1)

        services.publishNotificationBadge(unreadCount: 3, for: try XCTUnwrap(services.notificationBadgeRefreshTicket()))
        let session = try XCTUnwrap(LocalAccountScope.sessionSnapshot())
        services.applyNotificationBadgeMutation(unreadCount: 3, for: session)
        XCTAssertEqual(changes, 1, "Même valeur : aucune notification aux vues")

        services.applyNotificationBadgeMutation(unreadCount: 2, for: session)
        XCTAssertEqual(services.unreadNotifications, 2)
        XCTAssertEqual(changes, 2, "Une vraie variation se publie toujours")
    }
}

@MainActor
final class PushLogoutSessionBoundaryTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.requestHandler = nil
        LocalAccountScope.deactivate()
        super.tearDown()
    }

    func testPushUnregisterPreservesSnapshotUntilAuthServiceClearsAccountA() async throws {
        LocalAccountScope.deactivate()
        let tokenStore = InMemoryTokenStore()
        let credentials = CredentialStore(tokenStore: tokenStore)
        try credentials.setAccessToken("token-a")
        let api = APIClient(config: .test, credentials: credentials, session: Self.mockSession())
        let push = PushNotificationService(
            api: api,
            router: AppRouter(),
            identity: InstallationIdentity(store: InMemoryTokenStore())
        )
        let auth = AuthService(api: api, e2ee: nil, sessionStore: tokenStore)
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/auth/logout")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"success":true}"#.utf8))
        }

        LocalAccountScope.activate(userId: "account-a")
        let accountA = try XCTUnwrap(LocalAccountScope.sessionSnapshot())

        await push.unregister()
        XCTAssertEqual(LocalAccountScope.sessionSnapshot(), accountA)

        try await auth.logout()
        XCTAssertNil(LocalAccountScope.currentUserId)
        XCTAssertNil(LocalAccountScope.currentSessionId)
        XCTAssertNil(credentials.accessToken())
    }

    func testLateAccountALogoutResponseCannotClearAccountB() async throws {
        LocalAccountScope.deactivate()
        let tokenStore = InMemoryTokenStore()
        let credentials = CredentialStore(tokenStore: tokenStore)
        try credentials.setAccessToken("token-a")
        let api = APIClient(config: .test, credentials: credentials, session: Self.mockSession())
        let auth = AuthService(api: api, e2ee: nil, sessionStore: tokenStore)
        let requestStarted = expectation(description: "logout A parti")
        let releaseResponse = DispatchSemaphore(value: 0)
        MockURLProtocol.requestHandler = { request in
            requestStarted.fulfill()
            _ = releaseResponse.wait(timeout: .now() + 2)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"success":true}"#.utf8))
        }

        LocalAccountScope.activate(userId: "account-a")
        let logoutA = Task { try await auth.logout() }
        await fulfillment(of: [requestStarted], timeout: 1)

        LocalAccountScope.activate(userId: "account-b")
        let accountB = try XCTUnwrap(LocalAccountScope.sessionSnapshot())
        try credentials.setAccessToken("token-b")
        releaseResponse.signal()
        try await logoutA.value

        XCTAssertEqual(LocalAccountScope.sessionSnapshot(), accountB)
        XCTAssertEqual(LocalAccountScope.currentUserId, "account-b")
        XCTAssertEqual(credentials.accessToken(), "token-b")
    }

    func testBackgroundDeactivateCannotDeadlockForegroundSessionRead() async {
        LocalAccountScope.deactivate()
        LocalAccountScope.activate(userId: "account-lock-order")
        let observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            _ = LocalAccountScope.sessionSnapshot()
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let completed = expectation(description: "deactivate terminé")

        Task.detached {
            LocalAccountScope.deactivate()
            completed.fulfill()
        }

        await fulfillment(of: [completed], timeout: 2)
        XCTAssertNil(LocalAccountScope.sessionSnapshot())
    }

    private static func mockSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

@MainActor
final class AppRouterAccountSwitchQATests: XCTestCase {
    func testDebugAccountSwitchTabsHaveDeterministicPriority() {
        XCTAssertEqual(AppRouter.qaInitialTab(profile: true, community: false), .home)
        XCTAssertEqual(AppRouter.qaInitialTab(profile: false, community: true), .community)
        XCTAssertEqual(AppRouter.qaInitialTab(profile: true, community: true), .home)
        XCTAssertNil(AppRouter.qaInitialTab(profile: false, community: false))
    }
}

private actor TwoFactorProfileReadGate {
    let started: XCTestExpectation
    private var continuation: CheckedContinuation<AuthUser, Error>?
    init(started: XCTestExpectation) { self.started = started }
    func wait() async throws -> AuthUser {
        try await withCheckedThrowingContinuation { continuation = $0; started.fulfill() }
    }
    func resume(_ user: AuthUser) { continuation?.resume(returning: user); continuation = nil }
}

private actor SignupIdentityWipeGate {
    private var continuation: CheckedContinuation<Void, Never>?
    func suspend() async { await withCheckedContinuation { continuation = $0 } }
    func waitUntilSuspended() async {
        while continuation == nil { await Task.yield() }
    }
    func resume() {
        continuation?.resume()
        continuation = nil
    }
}

extension AuthSessionTests {
    /// La raison d'un retour à la connexion (compte suspendu, session expirée,
    /// compte supprimé) n'a de sens que si l'écran de connexion la montre.
    func testLoginScreenShowsTheSessionInfoMessage() throws {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: repository.appendingPathComponent("SignalQuestApp/Features/Auth/LoginView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(source.contains("if let info = session.infoMessage"))
    }

    func testLoginAttemptClearsThePreviousInfoMessage() async {
        let mock = MockAuthService()
        let vm = AuthSessionViewModel(service: mock)
        vm.infoMessage = "Ta session a expiré. Reconnecte-toi pour continuer."
        await vm.login(identifier: "qa@example.test", password: "synthetic-password")
        XCTAssertNil(vm.infoMessage)
    }
}
