import XCTest
@testable import SignalQuest

/// Vague 8 : le symbole de panne du centre de notifications.
final class Wave8PageHeaderTests: XCTestCase {
    /// Toute panne porte le symbole de panne de la carte, quel que soit le type envoyé par le serveur
    /// (« favorite_antenna_issue » tombait sur le cœur des favoris, « incident » sur la cloche).
    func testEveryOutageTypeUsesTheMapOutageSymbol() {
        for type in ["community_outage", "favorite_antenna_issue", "zone_antenna_issue", "incident", "Community_Outage"] {
            XCTAssertTrue(NotificationsCenterView.isOutage(type), type)
            XCTAssertEqual(NotificationsCenterView.icon(for: type), "exclamationmark.triangle.fill", type)
        }
    }

    func testOtherTypesKeepTheirOwnSymbol() {
        XCTAssertFalse(NotificationsCenterView.isOutage(nil))
        XCTAssertFalse(NotificationsCenterView.isOutage("social_reaction"))
        XCTAssertEqual(NotificationsCenterView.icon(for: "social_reaction"), "heart.fill")
        XCTAssertEqual(NotificationsCenterView.icon(for: "site_follow"), "antenna.radiowaves.left.and.right")
        XCTAssertEqual(NotificationsCenterView.icon(for: nil), "bell.fill")
    }
}
