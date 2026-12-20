import XCTest
@testable import SignalQuest

/// Citations et repartages dans le fil (contrat social-quotes r3, servi le 30/11 à 19:32 ;
/// planche validée par Alexandre le 30/11).
final class SocialQuotesTests: XCTestCase {

    private func item(_ json: String) throws -> UnifiedSocialFeedItem {
        try JSONDecoder.signalQuest.decode(UnifiedSocialFeedItem.self, from: Data(json.utf8))
    }

    private func post(_ id: String, extra: String = "") -> String {
        #"{"id":"post-\#(id)","kind":"post","sourceType":"post","sourceId":"\#(id)","author":{"id":"a-\#(id)","name":"Auteur \#(id)"},"text":"texte \#(id)","visibility":"public","status":"active"\#(extra)}"#
    }

    // MARK: §A-3, l'encart

    func testTheQuoteStatesFollowTheOpeningRule() throws {
        XCTAssertNil(try item(post("1")).quote, "sans champ : le post ne cite rien")
        XCTAssertNil(try item(post("1", extra: #","quote":null"#)).quote)

        let available = try item(post("2", extra: #","quote":{"state":"available","post":\#(post("1", extra: #","quote":{"state":"omitted","post":null}"#))}"#))
        guard case .available(let quoted)? = available.quote else { return XCTFail("encart disponible attendu") }
        XCTAssertEqual(quoted.sourceId, "1")
        XCTAssertEqual(available.quote?.openablePostId, "1", "toucher l'encart ouvre sourceId")
        XCTAssertEqual(quoted.quote, .omitted, "un seul niveau : le post cité qui cite montre « Cite une publication »")

        XCTAssertEqual(try item(post("3", extra: #","quote":{"state":"unavailable","post":null}"#)).quote, .unavailable)
        XCTAssertEqual(try item(post("4", extra: #","quote":{"state":"archived","post":null}"#)).quote, .unavailable,
                       "état inconnu de l'app : indisponible, sans erreur")
        XCTAssertEqual(try item(post("5", extra: #","quote":{"state":"available"}"#)).quote, .unavailable, "post absent")
        XCTAssertEqual(try item(post("6", extra: #","quote":"oops""#)).quote, .unavailable, "forme inattendue")
        XCTAssertNil(try item(post("7", extra: #","quote":{"state":"available","post":{"id":"post-x","author":{"id":"z"},"text":"x"}}"#)).quote,
                     "invariant iOS : sans sourceId, pas d'encart")
    }

    func testTheInsetReadsWhoThenTheText() throws {
        let quoted = try item(post("1"))
        XCTAssertEqual(FeedQuoteText.insetLabel(quoted), SQAddress.appIsFrench ? "Publication citée d’Auteur 1 : texte 1" : "Quoted post by Auteur 1: texte 1")
        let elided = try item(#"{"id":"post-9","kind":"post","sourceType":"post","sourceId":"9","author":{"id":"a","name":"Alexandre"},"text":""}"#)
        XCTAssertEqual(FeedQuoteText.insetLabel(elided), SQAddress.appIsFrench ? "Publication citée d’Alexandre" : "Quoted post by Alexandre", "élision, et rien après sans texte")
    }

    // MARK: §B, repartages

    func testARepostEntryIsTheOriginalWithItsBanner() throws {
        let repost = try item(#"""
        {"id":"repost-r1","kind":"post","sourceType":"post","sourceId":"42","createdAt":"2026-11-28T10:00:00Z",
         "author":{"id":"karim","name":"Karim"},"text":"Trois secteurs Free",
         "repostedBy":{"repostId":"r1","author":{"id":"lea","name":"Léa"},"createdAt":"2026-11-30T18:00:00Z"}}
        """#)
        XCTAssertTrue(repost.isRepostEntry)
        XCTAssertEqual(repost.backendPostId, "42", "les actions visent sourceId, jamais l'id de l'élément")
        XCTAssertEqual(repost.orderDate, repost.repostedBy?.createdAt, "date de rang : celle du repartage")
        XCTAssertNotEqual(repost.orderDate, repost.createdAt)
        let attribution = try XCTUnwrap(repost.repostedBy)
        XCTAssertEqual(FeedQuoteText.repostLine(attribution, currentUserId: "moi"), SQAddress.appIsFrench ? "Léa a repartagé" : "Léa reposted")
        XCTAssertEqual(FeedQuoteText.repostLine(attribution, currentUserId: "lea"), SQAddress.appIsFrench ? "Tu as repartagé" : "You reposted")
        XCTAssertNil(try item(post("1")).repostedBy)
    }

    func testAPostIsShownOnceAndARepostWithoutSourceIsDropped() throws {
        let original = try item(post("42"))
        let repost = try item(#"{"id":"repost-r1","kind":"post","sourceType":"post","sourceId":"42","author":{"id":"k"},"text":"t","repostedBy":{"repostId":"r1","author":{"id":"lea"}}}"#)
        let orphan = try item(#"{"id":"repost-r2","kind":"post","sourceType":"post","author":{"id":"k"},"text":"t","repostedBy":{"repostId":"r2","author":{"id":"lea"}}}"#)
        let other = try item(post("7"))
        XCTAssertEqual(SocialFeedPage.displayable([repost, original, orphan, other]).map(\.id), ["repost-r1", "post-7"],
                       "la première carte d'un même post reste ; un repartage sans sourceId n'est pas affiché")
        XCTAssertEqual(SocialFeedPage.displayable([original, original]).map(\.id), ["post-42", "post-42"],
                       "deux cartes ordinaires : comportement d'avant, rien n'est retiré")
        XCTAssertEqual(SocialFeedPage.appendable([repost, other], after: [original]).map(\.id), ["post-7"],
                       "d'une page à l'autre, le post déjà montré ne revient pas par un repartage")

        let page = try JSONDecoder.signalQuest.decode(SocialFeedPage.self, from: Data(#"""
        {"items":[\#(post("42")),{"id":"repost-r1","kind":"post","sourceType":"post","sourceId":"42","author":{"id":"k"},"text":"t","repostedBy":{"repostId":"r1","author":{"id":"lea"}}}]}
        """#.utf8))
        XCTAssertEqual(page.items.map(\.id), ["post-42"], "le décodage de la page applique la règle")
    }

    func testRepostsAreAskedOnlyForForYouAndFollowing() {
        XCTAssertTrue(SocialFeedService.servesReposts(tab: .forYou, hashtag: nil))
        XCTAssertTrue(SocialFeedService.servesReposts(tab: .following, hashtag: ""))
        XCTAssertFalse(SocialFeedService.servesReposts(tab: .nearby, hashtag: nil))
        XCTAssertFalse(SocialFeedService.servesReposts(tab: .photos, hashtag: nil))
        XCTAssertFalse(SocialFeedService.servesReposts(tab: .forYou, hashtag: "5g"))
        XCTAssertFalse(SocialFeedService.servesReposts(tab: nil, hashtag: nil))
    }

    // MARK: Citer, dans le menu ⋯

    @MainActor
    func testQuoteFollowsShareOnlyWhenAllowed() throws {
        func entries(_ item: UnifiedSocialFeedItem, canQuote: Bool = true) -> [PostOptionsMenu.Entry] {
            PostOptionsMenu.entries(for: item, canShare: true, canQuote: canQuote, canEdit: false, canSetVisibility: false,
                                    canPin: false, canMute: false, canDelete: false, canReport: false)
        }
        let open = try item(post("1", extra: #","permissions":{"canQuote":true}"#))
        let list = entries(open)
        let share = try XCTUnwrap(list.firstIndex(of: .share))
        XCTAssertEqual(list.firstIndex(of: .quote), share + 1, "Citer suit Partager")
        XCTAssertFalse(entries(open, canQuote: false).contains(.quote), "sans action posée par l'écran, pas d'entrée")
        let closed = try item(post("2", extra: #","permissions":{"canQuote":false}"#))
        XCTAssertFalse(entries(closed).contains(.quote), "le serveur refuse : pas d'entrée")
    }

    // MARK: §C, droits

    func testRepostAndQuoteFollowThePermissions() throws {
        let open = try item(post("1", extra: #","permissions":{"canQuote":true,"canRepost":true}"#))
        XCTAssertTrue(open.allowsQuote)
        XCTAssertTrue(open.allowsRepost)
        let friends = try item(post("2", extra: #","permissions":{"canQuote":false,"canRepost":false}"#))
        XCTAssertFalse(friends.allowsQuote)
        XCTAssertFalse(friends.allowsRepost)
        let undoOnly = try item(post("3", extra: #","repostedByMe":true,"permissions":{"canQuote":false,"canRepost":true}"#))
        XCTAssertTrue(undoOnly.allowsRepost, "un repartage déjà fait reste retirable")
        XCTAssertFalse(undoOnly.allowsQuote)

        let speedtest = try item(#"{"id":"speedtest-1","kind":"speedtest","sourceType":"post","sourceId":"s1","author":{"id":"a"},"text":"","visibility":"public","permissions":{"canQuote":true,"canRepost":true}}"#)
        XCTAssertFalse(speedtest.allowsRepost, "P2-18 : pas de bouton Repartager sur un speedtest")
        XCTAssertTrue(speedtest.allowsQuote, "Citer reste")
        let outage = try item(#"{"id":"outage-1","kind":"outage","author":{"id":"a"},"text":"","permissions":{"canRepost":true}}"#)
        XCTAssertFalse(outage.allowsRepost, "ni sur une panne")

        // Serveur antérieur : la règle locale.
        let legacyPublic = try item(post("4"))
        XCTAssertTrue(legacyPublic.allowsQuote)
        XCTAssertTrue(legacyPublic.allowsRepost)
        let legacyFriends = try item(#"{"id":"post-5","kind":"post","sourceType":"post","sourceId":"5","author":{"id":"a"},"text":"t","visibility":"friends"}"#)
        XCTAssertFalse(legacyFriends.allowsQuote, "posts publics seulement")
        XCTAssertFalse(legacyFriends.allowsRepost)
        var hidden = try item(post("6", extra: #","metadata":{"authorOnlyReason":"private_zone"}"#))
        XCTAssertFalse(hidden.allowsRepost)
        XCTAssertFalse(hidden.allowsQuote)
        hidden.repostedByMe = true
        XCTAssertTrue(hidden.allowsRepost, "un repartage existant peut être retiré après masquage")
        var changed = open
        changed.visibility = "private"
        XCTAssertFalse(changed.allowsRepost)
        XCTAssertFalse(changed.allowsQuote)
    }
}
