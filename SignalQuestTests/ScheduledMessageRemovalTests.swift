import XCTest
@testable import SignalQuest

/// « Retirer » un programmé en échec (choix d'Alexandre du 30/11 pour la 191) : le DELETE de
/// l'auteur retire aussi les échecs depuis le 24/11 (Backend #1571).
final class ScheduledMessageRemovalTests: XCTestCase {

    func testOnlyAFailedScheduledMessageIsRemovedRatherThanCanceled() {
        XCTAssertTrue(ScheduledMessagesView.isFailed(v3Status: .failed(reason: "MEMBER_LEFT"), status: nil))
        XCTAssertTrue(ScheduledMessagesView.isFailed(v3Status: .failed(reason: nil), status: "scheduled"),
                      "le statut chiffré prime")
        XCTAssertFalse(ScheduledMessagesView.isFailed(v3Status: .scheduled, status: nil))
        XCTAssertFalse(ScheduledMessagesView.isFailed(v3Status: .needsReencrypt, status: nil))
        for status in ["failed_membership", "failed_validation", "failed_dispatch", "failed", "FAILED_DISPATCH"] {
            XCTAssertTrue(ScheduledMessagesView.isFailed(v3Status: nil, status: status), status)
        }
        for status in ["scheduled", "dispatching", "needs_reencrypt", nil] as [String?] {
            XCTAssertFalse(ScheduledMessagesView.isFailed(v3Status: nil, status: status), status ?? "nil")
        }
    }

    func testAListedLegacyFailureIsRecognised() throws {
        let item = try JSONDecoder.signalQuest.decode(ScheduledMessage.self, from: Data(#"""
        {"id":"s1","kind":"TEXT","content":"Salut","status":"failed_dispatch","sendAt":"2026-11-30T09:00:00.000Z"}
        """#.utf8))
        XCTAssertTrue(ScheduledMessagesView.isFailed(item))
    }
}
