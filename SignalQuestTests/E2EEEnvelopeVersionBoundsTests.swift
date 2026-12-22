import XCTest
@testable import SignalQuest

/// REC-4 : un entier hors limites dans une enveloppe reçue est refusé, jamais converti
/// (la conversion d'un nombre à 2^63 interrompait l'app).
final class E2EEEnvelopeVersionBoundsTests: XCTestCase {
    private func envelope(version: String) -> Data {
        Data("""
        {"envelopeVersion":\(version),"epochNumber":1,"clientRequestId":"request-00000001",
        "algorithm":"x","contentType":"y","keyCommitmentB64":"AA==","ttlSeconds":0,
        "encryptedBlobIds":[],"nonceB64":"AA==","aadB64":"AA==","ciphertextB64":"AA==","senderSignatureB64":"AA=="}
        """.utf8)
    }

    func testOutOfRangeEnvelopeVersionIsRefusedWithoutCrashing() {
        let owner = "owner-scope-0001"
        let opaque = "AAAAAAAAAAAAAAAAAAAA"
        let epoch = E2EEV2StoredEpochKey(
            conversationId: opaque, epochId: "e", epochNumber: 1, keyCommitmentB64: "AA==", epochKey: Data(count: 32)
        )
        for version in ["9223372036854775807", "9223372036854775808", "1e30", "-9223372036854775809"] {
            let input = E2EEV2IncomingMessageInput(
                ownerScopeId: owner, conversationId: opaque, senderDeviceId: opaque,
                senderPublicSigningKeyB64: "AA==", envelopeData: envelope(version: version)
            )
            XCTAssertThrowsError(try E2EEV2MessageReceiver.decryptContractPreview(input: input, epoch: epoch), version)
        }
    }
}
