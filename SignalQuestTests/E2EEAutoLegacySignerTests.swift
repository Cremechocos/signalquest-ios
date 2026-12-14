import CryptoKit
import XCTest
@testable import SignalQuest

/// Signataires d'avant la bascule (E2EE-AUTO §12, avant l'étape 5) : une
/// genèse, sa chaîne ou une époque non marquée signées par un appareil v2
/// jamais repris au journal se vérifient par ses certificats v2, et seulement
/// lui.
final class E2EEAutoLegacySignerTests: XCTestCase {
    private static let userId = "user_alice_00000000001"
    private static let salt = Data(repeating: 7, count: 16).base64EncodedString()

    private func state(_ deviceId: String, status: E2EEAutoLog.DeviceStatus = .active) -> E2EEAutoLog.DeviceState {
        let key = P256.KeyAgreement.PrivateKey().publicKey.x963Representation.base64EncodedString()
        return E2EEAutoLog.DeviceState(
            deviceId: deviceId, platform: .ios, identityKeyB64: key,
            signingKeyB64: P256.Signing.PrivateKey().publicKey.x963Representation.base64EncodedString(),
            keyVersion: 1, status: status, addedAtMs: 1, activatedAtMs: 1,
            addEntryHash: E2EEAutoLog.digest("add-\(deviceId)"),
            identityKeys: [.init(keyVersion: 1, identityKeyB64: key, sinceMs: 1)],
            revokeReason: status == .revoked ? .user : nil, revokeSeq: status == .revoked ? 9 : nil,
            revokedAtMs: status == .revoked ? 2 : nil
        )
    }

    private func set(log devices: [E2EEAutoLog.DeviceState]?, legacy: [E2EEAutoLog.DeviceState]) -> E2EEV2CertifiedDeviceSet {
        var set = E2EEV2CertifiedDeviceSet(devicesByUser: [:], refusals: [:])
        if let devices {
            var account = E2EEAutoLog.AccountState(userId: Self.userId, accountSaltB64: Self.salt)
            for device in devices { account.devices[device.deviceId] = device }
            set = E2EEAutoDeviceDirectory.deviceSet(accounts: [Self.userId: .success(account)])
        }
        set.legacyDevicesByUser[Self.userId] = legacy.map { E2EEAutoDeviceDirectory.certifiedDevice(userId: Self.userId, device: $0) }
        return set
    }

    func testActiveDeviceSignsFromTheLog() {
        let active = state("ios_device_active_000000")
        let devices = set(log: [active], legacy: [])
        XCTAssertEqual(
            devices.priorSigningKey(userId: Self.userId, deviceId: active.deviceId)?.x963Representation.base64EncodedString(),
            active.signingKeyB64
        )
        XCTAssertFalse(devices.needsLegacySigner(userId: Self.userId, deviceId: active.deviceId))
    }

    func testDeviceAbsentFromTheLogSignsFromItsV2Certificate() {
        let old = state("ios_device_old_v2_000000")
        var devices = set(log: [state("ios_device_active_000000")], legacy: [])
        devices.legacyDevicesByUser = [:]
        XCTAssertNil(devices.signingKey(userId: Self.userId, deviceId: old.deviceId))
        XCTAssertTrue(devices.needsLegacySigner(userId: Self.userId, deviceId: old.deviceId))

        devices = set(log: [state("ios_device_active_000000")], legacy: [old])
        XCTAssertEqual(
            devices.priorSigningKey(userId: Self.userId, deviceId: old.deviceId)?.x963Representation.base64EncodedString(),
            old.signingKeyB64
        )
        // Lu une fois : plus rien à demander, même si le v2 ne l'a pas servi.
        XCTAssertFalse(set(log: [], legacy: []).needsLegacySigner(userId: Self.userId, deviceId: old.deviceId))
    }

    func testDeviceKnownToTheLogNeverComesBackFromV2() {
        let revoked = state("ios_device_revoked_00000", status: .revoked)
        let devices = set(log: [revoked], legacy: [revoked])
        XCTAssertNil(devices.priorSigningKey(userId: Self.userId, deviceId: revoked.deviceId))
        XCTAssertFalse(devices.needsLegacySigner(userId: Self.userId, deviceId: revoked.deviceId))
    }

    func testAccountWithoutVerifiedLogNeverUsesV2() {
        let old = state("ios_device_old_v2_000000")
        let devices = set(log: nil, legacy: [old])
        XCTAssertNil(devices.priorSigningKey(userId: Self.userId, deviceId: old.deviceId))
        XCTAssertFalse(devices.needsLegacySigner(userId: Self.userId, deviceId: old.deviceId))
    }
}

/// Appareil révoqué depuis (règle du 15/12, révision 18 du web) : ce qu'il a
/// signé avant sa révocation se relit, rien de ce qui suit, et seulement par
/// le journal vérifié de son propre compte.
final class E2EEAutoRevokedSignerTests: XCTestCase {
    private static let alice = "user_alice_00000000001"
    private static let bruno = "user_bruno_00000000001"
    private static let salt = Data(repeating: 7, count: 16).base64EncodedString()

    private func device(
        _ deviceId: String, status: E2EEAutoLog.DeviceStatus, activatedAtMs: Int64?, revokedAtMs: Int64?
    ) -> E2EEAutoLog.DeviceState {
        let key = P256.KeyAgreement.PrivateKey().publicKey.x963Representation.base64EncodedString()
        return E2EEAutoLog.DeviceState(
            deviceId: deviceId, platform: .ios, identityKeyB64: key,
            signingKeyB64: P256.Signing.PrivateKey().publicKey.x963Representation.base64EncodedString(),
            keyVersion: 1, status: status, addedAtMs: 1_000, activatedAtMs: activatedAtMs,
            addEntryHash: E2EEAutoLog.digest("add-\(deviceId)"),
            identityKeys: [.init(keyVersion: 1, identityKeyB64: key, sinceMs: 1_000)],
            revokeReason: status == .revoked ? .user : nil, revokeSeq: status == .revoked ? 9 : nil,
            revokedAtMs: revokedAtMs
        )
    }

    private func set(_ devices: [E2EEAutoLog.DeviceState]) -> E2EEV2CertifiedDeviceSet {
        var account = E2EEAutoLog.AccountState(userId: Self.alice, accountSaltB64: Self.salt)
        for device in devices { account.devices[device.deviceId] = device }
        return E2EEAutoDeviceDirectory.deviceSet(accounts: [Self.alice: .success(account)])
    }

    private func key(
        _ set: E2EEV2CertifiedDeviceSet, _ deviceId: String, at signedAtMs: Int64, userId: String = alice
    ) -> String? {
        set.signer(userId: userId, deviceId: deviceId, signedAtMs: signedAtMs)?.signingKey?.x963Representation.base64EncodedString()
    }

    func testARevokedDeviceSignsOnlyBetweenItsActivationAndItsRevocation() {
        let old = device("ios_device_revoked_00000", status: .revoked, activatedAtMs: 2_000, revokedAtMs: 5_000)
        let devices = set([old])
        XCTAssertNil(devices.signingKey(userId: Self.alice, deviceId: old.deviceId), "Jamais destinataire d'une époque")
        XCTAssertEqual(key(devices, old.deviceId, at: 2_000), old.signingKeyB64, "Dès son activation")
        XCTAssertEqual(key(devices, old.deviceId, at: 4_999), old.signingKeyB64, "Juste avant sa révocation")
        XCTAssertNil(key(devices, old.deviceId, at: 5_000), "À l'heure de la révocation, il est déjà révoqué")
        XCTAssertNil(key(devices, old.deviceId, at: 9_000), "Après sa révocation")
        XCTAssertNil(key(devices, old.deviceId, at: 1_999), "Avant son activation")
    }

    func testADeviceNeverActivatedOrWithoutRevocationTimeSignsNothing() {
        let pending = device("ios_device_pending_00000", status: .pending, activatedAtMs: nil, revokedAtMs: nil)
        let refused = device("ios_device_refused_00000", status: .revoked, activatedAtMs: nil, revokedAtMs: 5_000)
        let undated = device("ios_device_undated_00000", status: .revoked, activatedAtMs: 2_000, revokedAtMs: nil)
        let devices = set([pending, refused, undated])
        XCTAssertNil(key(devices, pending.deviceId, at: 3_000), "Une attente ADD_PENDING ne signe rien")
        XCTAssertNil(key(devices, refused.deviceId, at: 3_000), "Révoqué sans avoir été activé")
        XCTAssertNil(key(devices, undated.deviceId, at: 3_000), "Révoqué sans heure de révocation")
    }

    func testAnActiveDeviceIsReadAsBefore() {
        let active = device("ios_device_active_000000", status: .active, activatedAtMs: 2_000, revokedAtMs: nil)
        XCTAssertEqual(key(set([active]), active.deviceId, at: 1), active.signingKeyB64, "Le chemin d'un appareil actif ne lit pas l'heure")
    }

    func testOnlyTheVerifiedLogOfTheAnnouncedAccountCounts() {
        let old = device("ios_device_revoked_00000", status: .revoked, activatedAtMs: 2_000, revokedAtMs: 5_000)
        XCTAssertNil(key(set([old]), old.deviceId, at: 3_000, userId: Self.bruno), "Appareil d'Alice annoncé pour Bruno")
        var misfiled = set([old])
        misfiled.logAccounts[Self.bruno] = misfiled.logAccounts[Self.alice]
        XCTAssertNil(key(misfiled, old.deviceId, at: 3_000, userId: Self.bruno), "Journal d'Alice rangé sous Bruno")
        var unverified = set([old])
        unverified.logAccounts = [:]
        XCTAssertNil(key(unverified, old.deviceId, at: 3_000), "Journal non vérifié")
    }
}
