import XCTest
@testable import SignalQuest

/// Vague 6 : compte suspendu daté, deuxième étape de la connexion, session fermée ailleurs,
/// bornes du profil. Aucun texte n'est comparé en dur : seuls comptent les écarts avec les
/// messages de repli, donc le test ne dépend pas de la langue.
@MainActor
final class Wave6AuthAndFormsTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    private let french = Locale(identifier: "fr_FR")

    private func decode(_ json: String) throws -> BackendErrorResponse {
        try JSONDecoder().decode(BackendErrorResponse.self, from: Data(json.utf8))
    }

    private var fixedSuspensionMessage: String {
        APIError.userFacingMessage(status: 403, code: "ACCOUNT_SUSPENDED", serverMessage: "")
    }

    // MARK: AG6-2

    func testSuspensionWithDeadlineShowsTheDateInTheFixedZone() throws {
        let body = try decode(#"{"error":"Votre compte est suspendu jusqu’au 24 décembre 2026","code":"ACCOUNT_SUSPENDED","details":{"suspendedUntil":"2026-12-24T09:30:00.000Z"}}"#)
        XCTAssertEqual(body.code, "ACCOUNT_SUSPENDED")
        let message = try XCTUnwrap(APIError.suspensionMessage(serverMessage: body.error ?? "", locale: french, timeZone: paris))
        XCTAssertTrue(message.contains("10:30"), "09:30 UTC = 10:30 à Paris : \(message)")
        XCTAssertTrue(message.contains("2026"))
        let tokyoMessage = try XCTUnwrap(APIError.suspensionMessage(serverMessage: body.error ?? "", locale: french, timeZone: tokyo))
        XCTAssertTrue(tokyoMessage.contains("18:30"), "le fuseau est celui de l'iPhone : \(tokyoMessage)")
        XCTAssertNotEqual(message, tokyoMessage)
    }

    func testSuspensionMessageIsUsedByTheUserFacingText() throws {
        let body = try decode(#"{"error":"x","code":"ACCOUNT_SUSPENDED","details":{"suspendedUntil":"2026-12-24T09:30:00Z"}}"#)
        let shown = APIError.userFacingMessage(status: 403, code: body.appCode, serverMessage: body.error ?? "")
        XCTAssertNotEqual(shown, fixedSuspensionMessage, "la date remplace la phrase fixe")
        XCTAssertFalse(shown.contains(APIError.suspensionMarker), "le marqueur technique ne s'affiche jamais")
    }

    func testSuspensionWithoutEndSaysSoInsteadOfTheDatedText() throws {
        let body = try decode(#"{"error":"Votre compte est suspendu","code":"ACCOUNT_SUSPENDED","details":{"suspendedUntil":null}}"#)
        let shown = APIError.userFacingMessage(status: 403, code: body.appCode, serverMessage: body.error ?? "")
        XCTAssertNotEqual(shown, fixedSuspensionMessage)
        XCTAssertFalse(shown.contains(APIError.suspensionMarker))
    }

    func testAnAccountSuspendedRefusalWithoutDetailsKeepsTheServerMessageAndTheFixedText() throws {
        let body = try decode(#"{"error":"Compte suspendu","code":"ACCOUNT_SUSPENDED"}"#)
        XCTAssertEqual(body.error, "Compte suspendu")
        XCTAssertEqual(APIError.userFacingMessage(status: 403, code: body.appCode, serverMessage: body.error ?? ""),
                       fixedSuspensionMessage)
    }

    func testOtherErrorsAreDecodedUntouched() throws {
        let body = try decode(#"{"error":"Code incorrect","code":"INVALID_2FA_CODE","requestId":"r1","details":{"x":1}}"#)
        XCTAssertEqual(body.error, "Code incorrect")
        XCTAssertEqual(body.requestId, "r1")
    }

    // MARK: CPB-2

    func testSecondStepErrorCodesHaveTheirOwnMessages() {
        let reused = APIError.userFacingMessage(status: 400, code: "TWO_FACTOR_CODE_REUSED",
                                                serverMessage: "Ce code a déjà été utilisé. Attendez le suivant.", appIsFrench: false)
        XCTAssertNotEqual(reused, APIError.statusFallback(400))
        let expired = APIError.userFacingMessage(status: 401, code: "INVALID_TEMP_TOKEN",
                                                 serverMessage: "Token expiré ou invalide", appIsFrench: false)
        XCTAssertNotEqual(expired, APIError.statusFallback(401))
        XCTAssertNotEqual(expired, "Token expiré ou invalide")
    }

    private func sessionAtSecondStep(_ service: MockAuthService) async -> AuthSessionViewModel {
        service.appleResponses = [.success(LoginResponse(user: nil, requires2FA: true, tempToken: "temporary"))]
        let session = AuthSessionViewModel(service: service)
        await session.bootstrap()
        _ = await session.signInWithApple(identityToken: "synthetic", fullName: nil)
        return session
    }

    func testExpiredTemporaryTokenBringsBackToTheFirstStepWithAMessage() async {
        let service = MockAuthService()
        let session = await sessionAtSecondStep(service)
        XCTAssertEqual(session.state, .requires2FA(tempToken: "temporary"))
        service.verifyResponses = [.failure(APIError.http(status: 401, code: "INVALID_TEMP_TOKEN", message: "Token expiré ou invalide",
                                                          requestId: nil, retryAfter: nil))]
        await session.verify2FA(proof: .app("123456"))
        XCTAssertEqual(session.state, .loggedOut)
        XCTAssertNotNil(session.errorMessage)
    }

    func testReusedCodeStaysOnTheSecondStepWithAMessage() async {
        let service = MockAuthService()
        let session = await sessionAtSecondStep(service)
        service.verifyResponses = [.failure(APIError.http(status: 400, code: "TWO_FACTOR_CODE_REUSED", message: "Ce code a déjà été utilisé.",
                                                          requestId: nil, retryAfter: nil))]
        await session.verify2FA(proof: .app("123456"))
        XCTAssertEqual(session.state, .requires2FA(tempToken: "temporary"))
        XCTAssertNotNil(session.errorMessage)
        XCTAssertNotEqual(session.errorMessage, APIError.statusFallback(400), "le code a sa propre phrase")
    }

    // MARK: CPB-3

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        let start = Date()
        while !condition(), Date().timeIntervalSince(start) < 2 { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    func testSessionClosedElsewhereExplainsItself() async {
        let service = MockAuthService()
        service.storedCredentials = true
        service.cacheUser(.mock)
        service.meResult = .failure(APIError.http(status: 401, code: nil, message: "Non authentifié", requestId: nil, retryAfter: nil))
        let session = AuthSessionViewModel(service: service)
        await session.bootstrap()
        await waitUntil { session.state == .loggedOut }
        XCTAssertEqual(session.state, .loggedOut)
        XCTAssertNotNil(session.infoMessage, "l'écran de connexion dit pourquoi")
    }

    func testAnOutageIsNotPresentedAsAClosedSession() async {
        let service = MockAuthService()
        service.storedCredentials = true
        service.cacheUser(.mock)
        service.meResult = .failure(APIError.transport("offline"))
        let session = AuthSessionViewModel(service: service)
        await session.bootstrap()
        await waitUntil { service.meCallCount >= 1 }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(session.state, .authenticated(.mock))
        XCTAssertNil(session.infoMessage)
    }

    /// Se déconnecter soi-même révoque la session : la relecture du compte partie juste avant reçoit
    /// un 401, qui ne doit pas se lire « Ta session a expiré ».
    func testSigningOutOnPurposeNeverSaysTheSessionExpired() async {
        let service = MockAuthService()
        service.storedCredentials = true
        service.cacheUser(.mock)
        service.meResult = .failure(APIError.http(status: 401, code: nil, message: "Non authentifié", requestId: nil, retryAfter: nil))
        let gate = Wave6Gate()
        service.beforeMeReturns = { await gate.wait() }
        service.beforeLogoutReturns = { await gate.open(); try? await Task.sleep(nanoseconds: 100_000_000) }
        let session = AuthSessionViewModel(service: service)
        await session.bootstrap()
        await waitUntil { service.meCallCount == 1 }
        await session.logout()
        await waitUntil { session.state == .loggedOut }
        XCTAssertEqual(session.state, .loggedOut)
        XCTAssertNil(session.infoMessage)
    }

    func testASuspendedAccountAtLaunchReadsAsSuspendedWithItsDate() async throws {
        let service = MockAuthService()
        service.storedCredentials = true
        service.cacheUser(.mock)
        let body = try decode(#"{"error":"x","code":"ACCOUNT_SUSPENDED","details":{"suspendedUntil":"2026-12-24T09:30:00Z"}}"#)
        let refusal = APIError.http(status: 403, code: body.appCode, message: body.error ?? "", requestId: nil, retryAfter: nil)
        service.meResult = .failure(refusal)
        let session = AuthSessionViewModel(service: service)
        await session.bootstrap()
        await waitUntil { session.state == .loggedOut }
        XCTAssertEqual(session.infoMessage, refusal.userFacingMessage)
        XCTAssertNotEqual(session.infoMessage, fixedSuspensionMessage)
    }

    func testTheReasonsOfAClosedSessionAreRanked() {
        let expired = AuthSessionViewModel.sessionEndedMessage(suspended: nil, removal: nil)
        let removal = E2EEAutoEnrollment.Revocation(reason: nil)
        XCTAssertNotEqual(AuthSessionViewModel.sessionEndedMessage(suspended: nil, removal: removal), expired)
        XCTAssertEqual(AuthSessionViewModel.sessionEndedMessage(suspended: "suspendu", removal: removal), "suspendu")
    }

    // MARK: NC3-1

    func testProfileBoundsMatchTheServer() {
        XCTAssertEqual(EditProfileView.bioCharacterLimit, 200)
        XCTAssertEqual(EditProfileView.nameCharacterLimit, 100)
    }

    func testTypingBeyondTheLimitIsRefusedButAnOverlongTextStaysWhole() {
        let limit = 10
        let long = String(repeating: "a", count: 15)
        // Ajout au-delà de la limite : coupé à la limite.
        XCTAssertEqual(EditProfileView.clamped(long, previous: "abc", limit: limit, loaded: "").count, limit)
        // Texte déjà plus long chargé du compte : intact, même s'il apparaît d'un coup.
        XCTAssertEqual(EditProfileView.clamped(long, previous: "", limit: limit, loaded: long), long)
        // Texte plus long gardé : un ajout est refusé, un effacement passe.
        XCTAssertEqual(EditProfileView.clamped(long + "b", previous: long, limit: limit, loaded: long), long)
        let shorter = String(long.dropLast())
        XCTAssertEqual(EditProfileView.clamped(shorter, previous: long, limit: limit, loaded: long), shorter)
        // Dans la limite : rien ne change.
        XCTAssertEqual(EditProfileView.clamped("abcd", previous: "abc", limit: limit, loaded: ""), "abcd")
    }

    func testLimitsCountLikeTheServer() {
        // Un emoji compte deux unités UTF-16, comme `length` en JavaScript, et n'est jamais coupé en deux.
        let emojis = String(repeating: "😀", count: 6)
        XCTAssertEqual(emojis.sqPrefix(utf16: 5), "😀😀")
        XCTAssertEqual(EditProfileView.clamped(emojis, previous: "", limit: 10, loaded: "").count, 5)
        XCTAssertTrue(EditProfileView.exceedsLimit(emojis, limit: 10))
        XCTAssertEqual(LivePresenceService.normalizedCustomStatus(String(repeating: "😀", count: 80))?.utf16.count, 100)
    }

    func testTheLimitIgnoresSurroundingWhitespaceLikeTheServer() {
        XCTAssertFalse(EditProfileView.exceedsLimit("  " + String(repeating: "a", count: 10) + "  ", limit: 10))
        XCTAssertTrue(EditProfileView.exceedsLimit(String(repeating: "a", count: 11), limit: 10))
    }
}

/// Porte à sens unique : `wait` attend `open`.
private actor Wave6Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}
