import XCTest
@testable import SignalQuest

/// Le profil d'un membre dit si une demande d'ami attend, et dans quel sens (`hasPendingRequest`,
/// `pendingRequestSentByMe`) : le menu proposait « Ajouter en ami » alors qu'elle était déjà partie.
final class Wave9FriendRequestTests: XCTestCase {
    private func profile(_ fields: String) throws -> SocialUserProfile {
        try JSONDecoder().decode(SocialUserProfile.self, from: Data("{\"id\":\"member-1\"\(fields)}".utf8))
    }

    func testTheProfileTellsWhichWayTheRequestGoes() throws {
        XCTAssertEqual(try profile("").friendRequest, .none, "Serveur plus ancien : champs absents")
        XCTAssertEqual(try profile(",\"hasPendingRequest\":false,\"pendingRequestSentByMe\":false").friendRequest, .none)
        XCTAssertEqual(try profile(",\"hasPendingRequest\":true,\"pendingRequestSentByMe\":true").friendRequest, .sent)
        XCTAssertEqual(try profile(",\"hasPendingRequest\":true,\"pendingRequestSentByMe\":false").friendRequest, .received)
    }

    func testAFriendOrOneselfHasNoPendingRequest() throws {
        XCTAssertEqual(try profile(",\"isFriend\":true,\"hasPendingRequest\":true").friendRequest, .none)
        XCTAssertEqual(try profile(",\"isSelf\":true,\"hasPendingRequest\":true").friendRequest, .none)
    }
}
