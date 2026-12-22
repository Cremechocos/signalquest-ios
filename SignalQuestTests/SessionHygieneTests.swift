import CryptoKit
import XCTest
@testable import SignalQuest

/// Déconnexion, session expirée et appareil retiré à distance : ce qui reste, ce qui
/// part, ce que le membre lit (lot « session » de l'audit complet du 21/12).
final class SessionHygieneTests: XCTestCase {
    private static let userId = "user_alice_00000000001"
    private static let salt = Data(repeating: 7, count: 16).base64EncodedString()
    private let ownId = "ios_device_own_000000000"

    // MARK: SEC-1 : ce qui attend

    func testWarningIsNilWhenNothingWaits() {
        XCTAssertEqual(UnsentItems().total, 0)
        XCTAssertNil(UnsentItems().warning)
    }

    func testWarningNamesEveryQueueThatWaits() throws {
        let items = UnsentItems(messages: 2, posts: 1, speedtests: 3, sites: 0, reports: 1, trips: 1, media: 4)
        XCTAssertEqual(items.total, 12)
        let warning = try XCTUnwrap(items.warning)
        XCTAssertTrue(warning.contains(String(localized: "Messages : \(2)")))
        XCTAssertTrue(warning.contains(String(localized: "Publications : \(1)")))
        XCTAssertTrue(warning.contains(String(localized: "Mesures de débit : \(3)")))
        XCTAssertFalse(warning.contains(String(localized: "Sites ajoutés : \(0)")), "une file vide n'est pas listée")
        XCTAssertTrue(warning.contains(String(localized: "Signalements : \(1)")))
        XCTAssertTrue(warning.contains(String(localized: "Trajets : \(1)")))
        XCTAssertTrue(warning.contains(String(localized: "Pièces jointes chiffrées : \(4)")))
    }

    /// « Envoyer d'abord » ne se propose pas pour ce qu'aucune file n'enverra seule.
    func testSendFirstNeedsSomethingThatCanLeave() {
        XCTAssertFalse(UnsentItems().canSendFirst)
        XCTAssertFalse(UnsentItems(reports: 1, trips: 1, waitingForMember: 2).canSendFirst)
        XCTAssertNotNil(UnsentItems(reports: 1, waitingForMember: 1).warning, "la perte est annoncée quand même")
        XCTAssertTrue(UnsentItems(messages: 1, reports: 1, waitingForMember: 1).canSendFirst)
    }

    // MARK: SEC-4 : messages masqués « pour moi »

    func testHiddenMessagesSurviveALocalSessionClose() async {
        let service = AuthService(
            api: APIClient(config: .test, credentials: CredentialStore(tokenStore: InMemoryTokenStore())),
            e2ee: nil, sessionStore: InMemoryTokenStore()
        )
        service.cacheUser(.mock)
        let owner = LocalAccountScope.currentOwnerScopeId
        E2EEV2HiddenMessagesStore.hide(messageRef: "ref-session-hygiene", conversationId: "conv-session-hygiene", ownerScopeId: owner)
        defer { E2EEV2HiddenMessagesStore.purge(ownerScopeId: owner) }

        await service.clearLocalSession()

        XCTAssertEqual(
            E2EEV2HiddenMessagesStore.hiddenRefs(conversationId: "conv-session-hygiene", ownerScopeId: owner),
            ["ref-session-hygiene"], "le message masqué ne revient pas avec l'historique gardé"
        )
    }

    // MARK: ACC-11 : déconnexion voulue

    @MainActor
    func testDeliberateDeviceSignOutSaysTheDeviceIsDisconnected() async {
        LocalAccountScope.deactivate()
        let mock = MockAuthService()
        mock.storedCredentials = true
        mock.cacheUser(.mock)
        mock.meResult = .success(.mock)
        let vm = AuthSessionViewModel(service: mock)
        await vm.bootstrap()
        XCTAssertEqual(vm.state, .authenticated(.mock))

        await vm.logout(deviceDisconnected: true)

        XCTAssertEqual(vm.state, .loggedOut)
        XCTAssertEqual(vm.infoMessage, String(localized: "Cet appareil est déconnecté."))
    }

    // MARK: ACC-9 : mot de passe changé

    /// Le serveur a déjà fermé la session : l'app la quitte sans passer par la déconnexion
    /// voulue, qui effacerait brouillons et envois en attente.
    @MainActor
    func testPasswordChangeLeavesTheSessionWithoutErasingWhatWaits() async {
        LocalAccountScope.deactivate()
        let mock = MockAuthService()
        mock.storedCredentials = true
        mock.cacheUser(.mock)
        mock.meResult = .success(.mock)
        let vm = AuthSessionViewModel(service: mock)
        await vm.bootstrap()
        XCTAssertEqual(vm.state, .authenticated(.mock))

        await vm.reconnectAfterPasswordChange(message: "ok")

        XCTAssertEqual(vm.state, .loggedOut)
        XCTAssertEqual(vm.infoMessage, "ok")
        XCTAssertEqual(mock.clearLocalSessionCount, 1, "session quittée comme une session expirée, sans effacement")
    }

    /// Un 401 arrivé avant a déjà quitté la session : le membre lit quand même la vraie raison.
    @MainActor
    func testPasswordChangeMessageReplacesAnEarlierExpiration() async {
        LocalAccountScope.deactivate()
        let vm = AuthSessionViewModel(service: MockAuthService())
        await vm.bootstrap()
        XCTAssertEqual(vm.state, .loggedOut)
        vm.infoMessage = "expirée"
        await vm.reconnectAfterPasswordChange(message: "ok")
        XCTAssertEqual(vm.infoMessage, "ok")
    }

    // MARK: REC-1 : appareil retiré à distance

    func testRemovedDeviceMessageGivesTheReasonWhenKnown() {
        let withReason = E2EEAutoRemovedDevice.loginMessage(reason: .notMe)
        XCTAssertTrue(withReason.hasPrefix(E2EEAutoRemovedDevice.title))
        XCTAssertTrue(withReason.contains(String(localized: "Retiré : « Ce n’est pas moi »")))
        XCTAssertTrue(E2EEAutoRemovedDevice.loginMessage(reason: .admin).contains(String(localized: "Retiré par l’équipe SignalQuest")))
        XCTAssertEqual(
            E2EEAutoRemovedDevice.loginMessage(reason: nil), "\(E2EEAutoRemovedDevice.title) \(E2EEAutoRemovedDevice.hint)"
        )
    }

    @MainActor
    func testDevicesScreenSaysTheDeviceWasRemovedInsteadOfComeBackInAMoment() async {
        // Identité déjà purgée, marqueur posé : aucun réseau, la raison vient du marqueur.
        let purged = E2EEAutoDevicesViewModel(dependencies: .init(
            ownDeviceId: { nil }, readOwnAccount: { .inconclusive }, revoke: { _, _ in .reauthenticate },
            revocation: { E2EEAutoEnrollment.Revocation(reason: .notMe) }
        ))
        await purged.load()
        XCTAssertEqual(purged.phase, .removed(.notMe))
        XCTAssertTrue(purged.rows.isEmpty)

        // Retiré mais pas encore purgé : le journal vérifié le dit.
        let logged = E2EEAutoDevicesViewModel(dependencies: .init(
            ownDeviceId: { self.ownId },
            readOwnAccount: { .verified(self.account([self.device(self.ownId, status: .revoked, reason: .admin)])) },
            revoke: { _, _ in .reauthenticate }
        ))
        await logged.load()
        XCTAssertEqual(logged.phase, .removed(.admin))

        // Retrait pour inactivité : l'appareil se réinscrit seul, ce n'est pas une impasse.
        let inactive = E2EEAutoDevicesViewModel(dependencies: .init(
            ownDeviceId: { self.ownId },
            readOwnAccount: { .verified(self.account([self.device(self.ownId, status: .revoked, reason: .inactive)])) },
            revoke: { _, _ in .reauthenticate }
        ))
        await inactive.load()
        XCTAssertEqual(inactive.phase, .notEnrolled)

        // Ni marqueur ni identité : l'inscription est simplement en cours.
        let enrolling = E2EEAutoDevicesViewModel(dependencies: .init(
            ownDeviceId: { nil }, readOwnAccount: { .verified(self.account([])) }, revoke: { _, _ in .reauthenticate }
        ))
        await enrolling.load()
        XCTAssertEqual(enrolling.phase, .notEnrolled)
    }

    // MARK: Aides

    private func device(
        _ id: String, status: E2EEAutoLog.DeviceStatus, reason: E2EEAutoLog.RevokeReason?
    ) -> E2EEAutoLog.DeviceState {
        let key = P256.KeyAgreement.PrivateKey().publicKey.x963Representation.base64EncodedString()
        return E2EEAutoLog.DeviceState(
            deviceId: id, platform: .ios, identityKeyB64: key,
            signingKeyB64: P256.Signing.PrivateKey().publicKey.x963Representation.base64EncodedString(),
            keyVersion: 1, status: status, addedAtMs: 1, activatedAtMs: 1,
            addEntryHash: E2EEAutoLog.digest("add-\(id)"),
            identityKeys: [.init(keyVersion: 1, identityKeyB64: key, sinceMs: 1)],
            revokeReason: reason, revokeSeq: reason == nil ? nil : 9, revokedAtMs: reason == nil ? nil : 50
        )
    }

    private func account(_ devices: [E2EEAutoLog.DeviceState]) -> E2EEAutoLog.AccountState {
        var account = E2EEAutoLog.AccountState(userId: Self.userId, accountSaltB64: Self.salt)
        for device in devices { account.devices[device.deviceId] = device }
        account.lastEntryHash = E2EEAutoLog.digest("last")
        return account
    }
}
