import CryptoKit
import XCTest
@testable import SignalQuest

/// Vecteurs `passkey-asym-v1` (contrat E2EE-AUTO, révision 24, §5.5 bis) rejoués avec CryptoKit :
/// sel PRF et entrée native, DeriveKeyPair X25519, scellement HPKE à l'octet, ouverture et ses trois
/// contrôles, refus d'encodage et de valeur DH nulle, charges signées, puis la règle du destinataire
/// déduite du journal (une entrée passkey qui ne compte pas est ignorée, jamais une erreur de journal).
final class E2EEAutoPasskeyAsymVectorTests: XCTestCase {
    private static let file = "passkey-asym-v1.json"

    private func directory() -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("contracts/e2ee-auto")
    }

    private func vectors() throws -> [String: Any] {
        let data = try Data(contentsOf: directory().appendingPathComponent(Self.file))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func object(_ parent: [String: Any], _ key: String) throws -> [String: Any] {
        try XCTUnwrap(parent[key] as? [String: Any], key)
    }

    private func string(_ parent: [String: Any], _ key: String) throws -> String {
        try XCTUnwrap(parent[key] as? String, key)
    }

    private func bytes(_ parent: [String: Any], _ key: String) throws -> Data {
        try XCTUnwrap(Data(base64Encoded: try string(parent, key)), key)
    }

    private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    private func wrap(_ parent: [String: Any]) throws -> E2EEAutoPasskeyAsym.Wrap {
        try XCTUnwrap(E2EEAutoPasskeyAsym.parseWrap(parent), "enveloppe")
    }

    func testFileMatchesItsChecksum() throws {
        let sums = try String(contentsOf: directory().appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let expected = try XCTUnwrap(sums.split(separator: "\n").first { $0.hasSuffix("  \(Self.file)") }?.prefix(64))
        let data = try Data(contentsOf: directory().appendingPathComponent(Self.file))
        XCTAssertEqual(hex(Data(SHA256.hash(data: data))), String(expected))
    }

    func testSuiteSaltAndTheInputIOSPassesToTheAuthenticator() throws {
        let all = try vectors()
        let suite = try object(all, "suite")
        XCTAssertEqual(suite["kemId"] as? Int, Int(E2EEAutoPasskeyAsym.kemId))
        XCTAssertEqual(suite["kdfId"] as? Int, Int(E2EEV2HPKE.kdfId))
        XCTAssertEqual(suite["aeadId"] as? Int, Int(E2EEV2HPKE.AEAD.aes256GCM.rawValue))
        XCTAssertEqual(suite["encBytes"] as? Int, E2EEAutoPasskeyAsym.encLength)
        XCTAssertEqual(suite["ctBytes"] as? Int, E2EEAutoPasskeyAsym.ctLength)

        let salt = try object(all, "prfSalt")
        XCTAssertEqual(Data(SHA256.hash(data: Data(try string(salt, "utf8").utf8))), E2EEAutoPasskeyAsym.salt1)
        XCTAssertEqual(E2EEAutoPasskeyAsym.salt1, try bytes(salt, "sha256B64"))
        // iOS seulement : ASAuthorization ne hache pas le sel (mesure du 16/12).
        XCTAssertEqual(E2EEAutoPasskeyAsym.hmacSecretInput, try bytes(try object(salt, "nativeHmacSecretInput"), "b64"))
        let example = try object(salt, "example")
        let exampleSalt = try XCTUnwrap(Data(hexString: try string(example, "saltHex")))
        XCTAssertEqual(hex(E2EEAutoPasskeyAuthenticator.nativeHmacSecretInput(salt: exampleSalt)),
                       try string(example, "nativeHmacSecretInputHex"))
    }

    func testDeriveKeyPairFromThePRFOutput() throws {
        let cases = try XCTUnwrap(try vectors()["deriveKeyPair"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        for item in cases {
            let name = try string(item, "name")
            let key = try E2EEAutoPasskeyAsym.deriveKeyPair(ikm: try bytes(item, "ikmB64"))
            XCTAssertEqual(key.rawRepresentation, try bytes(item, "skKB64"), name)
            XCTAssertEqual(E2EEAutoPasskeyAsym.pkKB64Url(key), try string(item, "pkKB64Url"), name)
        }
    }

    func testSealIsByteExactAndOpensUnderTheThreeChecks() throws {
        let seal = try object(try vectors(), "seal")
        let expected = try wrap(try object(seal, "envelope"))
        let userId = try string(seal, "userId")
        let journal = try XCTUnwrap(seal["journalHkPubB64s"] as? [String])
        XCTAssertEqual(E2EEAutoPasskeyAsym.infoText(userId: userId, pkKB64Url: expected.pkKB64Url), try string(seal, "infoUtf8"))
        XCTAssertEqual(expected.hkPubB64, try string(seal, "aadUtf8"), "aad = la chaîne hkPubB64, pas ses octets")

        let ephemeral = try E2EEAutoPasskeyAsym.deriveKeyPair(ikm: try bytes(seal, "ikmEB64"))
        let scalar = try bytes(seal, "plaintextB64")
        let sealed = try E2EEAutoPasskeyAsym.seal(scalar: scalar, pkKB64Url: expected.pkKB64Url, userId: userId, ephemeral: ephemeral)
        XCTAssertEqual(sealed, expected)

        let skK = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: try bytes(seal, "skKB64"))
        XCTAssertEqual(try E2EEAutoPasskeyAsym.open(expected, privateKey: skK, userId: userId, journalHkPubB64s: journal), scalar)
        // Un éphémère neuf à chaque scellement : une autre enveloppe, le même clair.
        let fresh = try E2EEAutoPasskeyAsym.seal(scalar: scalar, pkKB64Url: expected.pkKB64Url, userId: userId)
        XCTAssertNotEqual(fresh.encB64, expected.encB64)
        XCTAssertEqual(try E2EEAutoPasskeyAsym.open(fresh, privateKey: skK, userId: userId, journalHkPubB64s: journal), scalar)
    }

    func testOpeningRefusesWhatTheServerCouldForge() throws {
        let refusals = try object(try vectors(), "openRefusals")
        let skK = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: try bytes(refusals, "skKB64"))
        XCTAssertEqual(E2EEAutoPasskeyAsym.pkKB64Url(skK), try string(refusals, "pkKB64Url"))
        let journal = try XCTUnwrap(refusals["journalHkPubB64s"] as? [String])
        let cases = try XCTUnwrap(refusals["cases"] as? [[String: Any]])
        XCTAssertEqual(cases.count, 7)
        for item in cases {
            let name = try string(item, "name")
            let expected: E2EEAutoPasskeyAsym.Failure
            switch try string(item, "expected") {
            case "open-fails": expected = .openFailed
            case "a": expected = .scalar
            case "b": expected = .keyMismatch
            case "c": expected = .notInJournal
            case let other: return XCTFail("verdict inconnu \(other) pour \(name)")
            }
            XCTAssertThrowsError(try E2EEAutoPasskeyAsym.open(
                try wrap(try object(item, "envelope")), privateKey: skK, userId: try string(item, "userId"), journalHkPubB64s: journal
            ), name) { XCTAssertEqual($0 as? E2EEAutoPasskeyAsym.Failure, expected, name) }
        }
    }

    func testPkKEncodingIsCanonical() throws {
        let cases = try XCTUnwrap(try vectors()["encodingRefusals"] as? [[String: Any]])
        XCTAssertEqual(cases.count, 5)
        let valid = try wrap(try object(try object(try vectors(), "seal"), "envelope"))
        XCTAssertNotNil(E2EEAutoLog.passkeyPublicKey(valid.pkKB64Url))
        for item in cases {
            let name = try string(item, "name")
            let pkK = try string(item, "pkKB64Url")
            XCTAssertNil(E2EEAutoLog.passkeyPublicKey(pkK), name)
            var object = valid.jsonObject
            object["pkKB64Url"] = pkK
            XCTAssertNil(E2EEAutoPasskeyAsym.parseWrap(object), name)
        }
    }

    func testLowOrderPointsAreRefusedAsRecipientAndAsEnc() throws {
        let all = try vectors()
        let seal = try object(all, "seal")
        let scalar = try bytes(seal, "plaintextB64")
        let userId = try string(seal, "userId")
        let journal = try XCTUnwrap(seal["journalHkPubB64s"] as? [String])
        let valid = try wrap(try object(seal, "envelope"))
        let skK = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: try bytes(seal, "skKB64"))
        let points = try XCTUnwrap(try object(all, "lowOrder")["points"] as? [[String: Any]])
        XCTAssertEqual(points.count, 4)
        for point in points {
            let name = try string(point, "name")
            let b64url = try string(point, "b64url")
            let raw = try XCTUnwrap(E2EEAutoLog.passkeyPublicKey(b64url), name)
            XCTAssertThrowsError(try E2EEAutoPasskeyAsym.seal(scalar: scalar, pkKB64Url: b64url, userId: userId), name) {
                XCTAssertEqual($0 as? E2EEAutoPasskeyAsym.Failure, .lowOrder, name)
            }
            let forged = E2EEAutoPasskeyAsym.Wrap(
                pkKB64Url: valid.pkKB64Url, hkPubB64: valid.hkPubB64, encB64: raw.base64EncodedString(), ctB64: valid.ctB64
            )
            XCTAssertThrowsError(try E2EEAutoPasskeyAsym.open(forged, privateKey: skK, userId: userId, journalHkPubB64s: journal), name) {
                XCTAssertEqual($0 as? E2EEAutoPasskeyAsym.Failure, .lowOrder, name)
            }
        }
    }

    /// Après une rotation, l'enveloppe de la HK courante s'ouvre vers la courante ; l'ancienne, refusée
    /// au dépôt par le serveur, porte une HK plus ancienne du journal.
    func testRotationEnvelopes() throws {
        let all = try vectors()
        let rotation = try object(all, "rotation")
        let seal = try object(all, "seal")
        let skK = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: try bytes(seal, "skKB64"))
        let journal = try XCTUnwrap(rotation["journalHkPubB64s"] as? [String])
        let current = try string(rotation, "currentHkPubB64")
        XCTAssertEqual(journal.last, current)
        let accepted = try wrap(try object(rotation, "accepted"))
        let stale = try wrap(try object(rotation, "stale"))
        XCTAssertEqual(accepted.hkPubB64, current)
        XCTAssertNotEqual(stale.hkPubB64, current)
        let userId = try string(seal, "userId")
        let opened = try E2EEAutoPasskeyAsym.open(accepted, privateKey: skK, userId: userId, journalHkPubB64s: journal)
        XCTAssertEqual(E2EEAutoHistoryKey.publicKeyB64(scalar: opened), current)
    }

    func testCredentialIdHash() throws {
        let cases = try XCTUnwrap(try vectors()["credentialIdHash"] as? [[String: Any]])
        XCTAssertEqual(cases.count, 2)
        for item in cases {
            let raw = try XCTUnwrap(Data(base64URLEncoded: try string(item, "rawB64Url")))
            let hash = E2EEAutoPasskeyAsym.credentialIdHash(rawCredentialId: raw)
            let name = try string(item, "name")
            XCTAssertEqual(hash, try string(item, "credentialIdHash"), name)
            XCTAssertTrue(E2EEAutoLog.isCredentialIdHash(hash))
        }
        XCTAssertFalse(E2EEAutoLog.isCredentialIdHash(String(repeating: "A", count: 64)), "hex minuscule seulement")
    }

    func testSignedPayloadsAreRebuiltAndVerified() throws {
        let payloads = try object(try vectors(), "signedPayloads")
        let key = try object(payloads, "passkeyKey")
        let keyLines = try string(key, "payloadUtf8").components(separatedBy: "\n")
        XCTAssertEqual(keyLines.count, 7)
        XCTAssertEqual(E2EEAutoLog.Payload.passkeyKey(
            userId: keyLines[2], prevUserEntryHash: keyLines[3], signerDeviceId: keyLines[4],
            pkKB64Url: keyLines[5], credentialIdHash: keyLines[6]
        ), try string(key, "payloadUtf8"))
        XCTAssertEqual(keyLines[4], try string(key, "signerDeviceId"))
        XCTAssertTrue(E2EEAutoLog.verify(
            publicKeyB64: try string(key, "signingKeyB64"), payload: try string(key, "payloadUtf8"),
            signatureB64: try string(key, "signatureB64")
        ))

        let revoke = try object(payloads, "passkeyKeyRevoke")
        let revokeLines = try string(revoke, "payloadUtf8").components(separatedBy: "\n")
        XCTAssertEqual(revokeLines.count, 6)
        XCTAssertEqual(E2EEAutoLog.Payload.passkeyKeyRevoke(
            userId: revokeLines[2], prevUserEntryHash: revokeLines[3], signerDeviceId: revokeLines[4], pkKB64Url: revokeLines[5]
        ), try string(revoke, "payloadUtf8"))
        XCTAssertTrue(E2EEAutoLog.verify(
            publicKeyB64: try string(revoke, "signingKeyB64"), payload: try string(revoke, "payloadUtf8"),
            signatureB64: try string(revoke, "signatureB64")
        ))
        XCTAssertFalse(E2EEAutoLog.verify(
            publicKeyB64: try string(revoke, "signingKeyB64"), payload: try string(key, "payloadUtf8"),
            signatureB64: try string(revoke, "signatureB64")
        ), "une signature ne vaut que pour sa charge")
    }

    /// §5.5 bis point 4 : chaque scénario se rejoue sans faire échouer le compte ; seules les clés
    /// valides restent, les autres sont refusées au scellement.
    func testJournalScenariosGiveTheValidKeys() throws {
        let scenarios = try XCTUnwrap(try object(try vectors(), "journal")["scenarios"] as? [[String: Any]])
        XCTAssertEqual(scenarios.count, 14)
        for scenario in scenarios {
            let name = try string(scenario, "name")
            let entries = try XCTUnwrap(scenario["entries"] as? [String], name)
            XCTAssertEqual(entries.map(E2EEAutoLog.digest), try XCTUnwrap(scenario["entryHashes"] as? [String]), name)
            let userId = try XCTUnwrap(E2EEAutoLog.parseEntry(try XCTUnwrap(entries.first))?.entry.userId, name)
            let state: E2EEAutoLog.AccountState
            switch E2EEAutoLog.replay(userId: userId, accountSaltB64: Data(count: 32).base64EncodedString(), entries: entries) {
            case let .success(replayed): state = replayed
            case let .failure(failure): XCTFail("\(name) : \(failure)"); continue
            }
            XCTAssertEqual(state.validPasskeyKeys, try XCTUnwrap(scenario["validPkKB64Urls"] as? [String]), name)
            XCTAssertEqual(state.sealRefusedPasskeyKeys, try XCTUnwrap(scenario["sealRefusedPkKB64Urls"] as? [String]), name)
        }
    }

    /// Révision 24, point 8 : une `op` d'une révision plus récente garde sa raison, `ENTRY_OP_UNKNOWN`.
    func testUnknownOpIsToldApartFromABrokenEntry() throws {
        let scenarios = try XCTUnwrap(try object(try vectors(), "journal")["scenarios"] as? [[String: Any]])
        let entries = try XCTUnwrap(scenarios.first?["entries"] as? [String])
        let passkey = try XCTUnwrap(entries.first { $0.contains("\nPASSKEY_KEY\n") })
        XCTAssertNotNil(E2EEAutoLog.parseEntry(passkey))
        XCTAssertFalse(E2EEAutoLog.hasUnknownOp(passkey))
        let future = passkey.replacingOccurrences(of: "\nPASSKEY_KEY\n", with: "\nFUTURE_KEY\n")
        XCTAssertNil(E2EEAutoLog.parseEntry(future))
        XCTAssertTrue(E2EEAutoLog.hasUnknownOp(future))
        XCTAssertFalse(E2EEAutoLog.hasUnknownOp(future.replacingOccurrences(of: "SQ-E2EE-AUTO-LOG-ENTRY", with: "SQ-OTHER")))
        XCTAssertFalse(E2EEAutoLog.hasUnknownOp(future.replacingOccurrences(of: "\nFUTURE_KEY\n", with: "\nfuture\n")))
    }
}

private extension Data {
    init?(hexString: String) {
        guard hexString.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2)
            guard let byte = UInt8(hexString[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }

    init?(base64URLEncoded value: String) {
        var standard = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        standard += String(repeating: "=", count: (4 - standard.count % 4) % 4)
        self.init(base64Encoded: standard)
    }
}
