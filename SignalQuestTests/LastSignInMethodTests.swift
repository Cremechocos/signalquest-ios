import XCTest
@testable import SignalQuest

/// Garde-fou du dernier moyen de connexion (contrat last-sign-in-method v1, #1692 servie le
/// 03/12) : « Dissocier Apple » est refusé par un 409 quand il ne resterait aucun moyen de se
/// connecter, et `/api/auth/me` dit si un mot de passe a été choisi.
final class LastSignInMethodTests: XCTestCase {
    private func user(_ json: String) throws -> AuthUser {
        try JSONDecoder().decode(AuthUser.self, from: Data(json.utf8))
    }

    func testMeTellsWhetherAPasswordWasChosenAndAnOlderServerLeavesItUnknown() throws {
        XCTAssertEqual(try user(#"{"id":"u1","appleLinked":true,"passwordSet":false}"#).passwordSet, false)
        XCTAssertEqual(try user(#"{"id":"u1","appleLinked":true,"passwordSet":true}"#).passwordSet, true)
        // Serveur d'avant #1692 : inconnu, jamais « sans mot de passe ».
        XCTAssertNil(try user(#"{"id":"u1","appleLinked":true}"#).passwordSet)
        // Valeur d'un autre type : la connexion n'échoue pas, le champ reste inconnu.
        XCTAssertNil(try user(#"{"id":"u1","passwordSet":"non"}"#).passwordSet)
    }

    /// Le corps servi : la phrase neutre dans `error`, le code dans `code`.
    func testTheRefusalIsRecognisedAndReadsInTheAppsOwnWords() throws {
        let body = #"{"error":"Dernier moyen de connexion du compte : définir d'abord un mot de passe avec « Mot de passe oublié ».","code":"LAST_SIGN_IN_METHOD","requestId":"req-1"}"#
        let decoded = try JSONDecoder().decode(BackendErrorResponse.self, from: Data(body.utf8))
        XCTAssertEqual(decoded.appCode, "LAST_SIGN_IN_METHOD")

        let refusal = APIError.http(status: 409, code: decoded.appCode, message: decoded.error ?? "", requestId: nil, retryAfter: nil)
        XCTAssertTrue(refusal.isLastSignInMethod)
        // En français comme en anglais, le texte de l'app, et jamais le repli « Conflit » du 409.
        let expected = String(localized: "C’est ton dernier moyen de connexion : choisis d’abord un mot de passe.")
        XCTAssertEqual(refusal.userFacingMessage, expected)
        XCTAssertNotEqual(refusal.userFacingMessage, APIError.statusFallback(409))

        // Un autre 409, ou ce code sur un autre statut, n'est pas ce refus.
        XCTAssertFalse(APIError.http(status: 409, code: "E2EE_AUTO_REQUIRED", message: "", requestId: nil, retryAfter: nil).isLastSignInMethod)
        XCTAssertFalse(APIError.http(status: 400, code: "LAST_SIGN_IN_METHOD", message: "", requestId: nil, retryAfter: nil).isLastSignInMethod)
        XCTAssertFalse(URLError(.timedOut).isLastSignInMethod)
    }
}
