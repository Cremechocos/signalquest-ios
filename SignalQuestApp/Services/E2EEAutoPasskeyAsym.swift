import CryptoKit
import Foundation

/// Clé passkey asymétrique (contrat E2EE-AUTO, révision 24, §5.5 bis) : la passkey porte une paire
/// X25519 tirée de sa sortie PRF ; tout appareil approuvé chiffre la HK courante vers sa clé publique
/// `pkK`, sans geste. HPKE en mode base, DHKEM(X25519, HKDF-SHA256), HKDF-SHA256, AES-256-GCM,
/// composé à la main (l'HPKE de CryptoKit exige iOS 17). Vecteurs : `passkey-asym-v1`.
///
/// La sortie PRF et `skK` ne vivent qu'en mémoire : jamais au trousseau, sur disque ni dans un journal.
enum E2EEAutoPasskeyAsym {
    /// DHKEM(X25519, HKDF-SHA256) (RFC 9180 §7.1).
    static let kemId: UInt16 = 0x0020
    static let encLength = 32
    /// 32 octets de scalaire HK + 16 d'étiquette GCM.
    static let ctLength = 48

    /// `salt1`, fixe par version (§5.5 bis point 1) : une connexion découvrable n'a que `prf.eval`.
    static let salt1 = Data(SHA256.hash(data: Data("SignalQuest e2ee-auto passkey-asym-v1".utf8)))

    /// Ce qu'iOS passe à ASAuthorization : l'API native ne hache pas le sel comme le fait le client
    /// WebAuthn (mesuré sur appareil le 16/12). Android et le Web passent `salt1` tel quel.
    static var hmacSecretInput: Data { E2EEAutoPasskeyAuthenticator.nativeHmacSecretInput(salt: salt1) }

    enum Failure: Error, Equatable {
        case invalidField
        /// Valeur DH tout à zéro (RFC 9180 §7.1.4) : `pkK` ou `enc` d'ordre faible.
        case lowOrder
        case openFailed
        /// Contrôle a : le clair n'est pas un scalaire P-256 dans [1, n − 1].
        case scalar
        /// Contrôle b : la clé publique du scalaire diffère de `hkPubB64`.
        case keyMismatch
        /// Contrôle c : `hkPubB64` n'est aucune `HISTORY_KEY` du journal vérifié.
        case notInJournal
    }

    /// Enveloppe `passkey-asym-wrap-v1`.
    struct Wrap: Equatable, Sendable {
        let pkKB64Url: String
        let hkPubB64: String
        let encB64: String
        let ctB64: String

        var jsonObject: [String: Any] {
            ["pkKB64Url": pkKB64Url, "hkPubB64": hkPubB64, "encB64": encB64, "ctB64": ctB64]
        }
    }

    /// Champs exacts, `pkKB64Url` canonique, `encB64` (32 octets) et `ctB64` (48) en `b64` canonique.
    static func parseWrap(_ object: [String: Any]) -> Wrap? {
        guard Set(object.keys) == ["pkKB64Url", "hkPubB64", "encB64", "ctB64"],
              let pkKB64Url = object["pkKB64Url"] as? String, E2EEAutoLog.passkeyPublicKey(pkKB64Url) != nil,
              let hkPubB64 = object["hkPubB64"] as? String, E2EEAutoLog.isPublicKey(hkPubB64),
              let encB64 = object["encB64"] as? String, E2EEAutoLog.canonicalBase64(encB64)?.count == encLength,
              let ctB64 = object["ctB64"] as? String, E2EEAutoLog.canonicalBase64(ctB64)?.count == ctLength else { return nil }
        return Wrap(pkKB64Url: pkKB64Url, hkPubB64: hkPubB64, encB64: encB64, ctB64: ctB64)
    }

    // MARK: Paire de la passkey (§5.5 bis point 1)

    static var kemSuiteId: Data { Data("KEM".utf8) + E2EEV2HPKE.i2osp(Int(kemId), 2) }

    /// `DeriveKeyPair(ikm)` de la RFC 9180 §7.1.3 pour X25519 : `ikm` = la sortie PRF.
    static func deriveKeyPair(ikm: Data) throws -> Curve25519.KeyAgreement.PrivateKey {
        guard ikm.count >= 32 else { throw Failure.invalidField }
        let prk = E2EEV2HPKE.labeledExtract(salt: Data(), label: "dkp_prk", ikm: ikm, suiteId: kemSuiteId)
        let sk = E2EEV2HPKE.labeledExpand(prk: prk, label: "sk", info: Data(), length: 32, suiteId: kemSuiteId)
        return try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: sk)
    }

    static func pkKB64Url(_ privateKey: Curve25519.KeyAgreement.PrivateKey) -> String {
        privateKey.publicKey.rawRepresentation.base64URLEncodedNoPadding()
    }

    /// SHA-256 de l'identifiant brut du credential, hex minuscule (l'identifiant n'est pas publié).
    static func credentialIdHash(rawCredentialId: Data) -> String {
        SHA256.hash(data: rawCredentialId).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: HPKE en mode base (§5.5 bis point 2)

    /// `info` : LF entre les champs, sans LF final.
    static func infoText(userId: String, pkKB64Url: String) -> String {
        ["SQ-E2EE-AUTO-PASSKEY-HK", "1", userId, pkKB64Url].joined(separator: "\n")
    }

    /// Scelle le scalaire HK vers `pkK`. `ephemeral` n'est fixé que par les vecteurs.
    static func seal(
        scalar: Data, pkKB64Url: String, userId: String,
        ephemeral: Curve25519.KeyAgreement.PrivateKey = Curve25519.KeyAgreement.PrivateKey()
    ) throws -> Wrap {
        guard let hkPubB64 = E2EEAutoHistoryKey.publicKeyB64(scalar: scalar), E2EEV2Canonical.isOpaque(userId),
              let recipient = E2EEAutoLog.passkeyPublicKey(pkKB64Url) else { throw Failure.invalidField }
        let enc = ephemeral.publicKey.rawRepresentation
        let context = try keySchedule(
            dh: sharedDH(ephemeral, recipient), enc: enc, recipient: recipient, userId: userId, pkKB64Url: pkKB64Url
        )
        let sealed = try AES.GCM.seal(
            scalar, using: SymmetricKey(data: context.key), nonce: AES.GCM.Nonce(data: context.baseNonce),
            authenticating: Data(hkPubB64.utf8)
        )
        // `Data(...)` : la concaténation garderait l'index de départ d'une tranche.
        return Wrap(
            pkKB64Url: pkKB64Url, hkPubB64: hkPubB64,
            encB64: enc.base64EncodedString(), ctB64: Data(sealed.ciphertext + sealed.tag).base64EncodedString()
        )
    }

    /// Ouvre l'enveloppe avec `skK`, puis ne rend le scalaire qu'après les contrôles a, b et c : l'enveloppe
    /// ne porte ni émetteur ni signature, le serveur pourrait chiffrer n'importe quel scalaire vers K.
    /// `journalHkPubB64s` : les `HISTORY_KEY` du journal VÉRIFIÉ ; le `current` servi n'est jamais cru.
    static func open(
        _ wrap: Wrap, privateKey: Curve25519.KeyAgreement.PrivateKey, userId: String, journalHkPubB64s: [String]
    ) throws -> Data {
        let recipient = privateKey.publicKey.rawRepresentation
        guard wrap.pkKB64Url == recipient.base64URLEncodedNoPadding(), E2EEV2Canonical.isOpaque(userId),
              let enc = E2EEAutoLog.canonicalBase64(wrap.encB64), enc.count == encLength,
              let ct = E2EEAutoLog.canonicalBase64(wrap.ctB64), ct.count == ctLength else { throw Failure.invalidField }
        let context = try keySchedule(
            dh: sharedDH(privateKey, enc), enc: enc, recipient: recipient, userId: userId, pkKB64Url: wrap.pkKB64Url
        )
        let scalar: Data
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: context.baseNonce), ciphertext: ct.prefix(32), tag: ct.suffix(16)
            )
            scalar = try AES.GCM.open(box, using: SymmetricKey(data: context.key), authenticating: Data(wrap.hkPubB64.utf8))
        } catch {
            throw Failure.openFailed
        }
        guard scalar.count == 32, let publicKeyB64 = E2EEAutoHistoryKey.publicKeyB64(scalar: scalar) else { throw Failure.scalar }
        guard publicKeyB64 == wrap.hkPubB64 else { throw Failure.keyMismatch }
        guard journalHkPubB64s.contains(wrap.hkPubB64) else { throw Failure.notInJournal }
        return scalar
    }

    /// X25519 avec refus de la valeur nulle (RFC 9180 §7.1.4), que CryptoKit ne garantit pas.
    private static func sharedDH(_ privateKey: Curve25519.KeyAgreement.PrivateKey, _ publicKey: Data) throws -> Data {
        guard publicKey.count == 32,
              let peer = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey),
              let shared = try? privateKey.sharedSecretFromKeyAgreement(with: peer) else { throw Failure.lowOrder }
        let bytes = shared.withUnsafeBytes { Data($0) }
        guard bytes.contains(where: { $0 != 0 }) else { throw Failure.lowOrder }
        return bytes
    }

    private static func keySchedule(
        dh: Data, enc: Data, recipient: Data, userId: String, pkKB64Url: String
    ) throws -> E2EEV2HPKE.Context {
        let prk = E2EEV2HPKE.labeledExtract(salt: Data(), label: "eae_prk", ikm: dh, suiteId: kemSuiteId)
        let sharedSecret = E2EEV2HPKE.labeledExpand(
            prk: prk, label: "shared_secret", info: enc + recipient, length: E2EEV2HPKE.secretLength, suiteId: kemSuiteId
        )
        return E2EEV2HPKE.keySchedule(
            sharedSecret: sharedSecret, info: Data(infoText(userId: userId, pkKB64Url: pkKB64Url).utf8),
            aead: .aes256GCM, kem: kemId
        )
    }
}
