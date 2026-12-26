import XCTest
@testable import SignalQuest

/// Toucher une notification ouvre le bon écran (SOC-25).
@MainActor
final class NotificationRoutingTests: XCTestCase {

    func testMessageReactionOpensTheConversation() {
        let router = AppRouter()
        router.handle(type: "reaction", conversationId: "conv-1", postId: nil)
        XCTAssertEqual(router.openConversationId, "conv-1")
        XCTAssertNil(router.openPostId)
    }

    func testPostReactionStillOpensThePost() {
        let router = AppRouter()
        router.handle(type: "reaction", conversationId: nil, postId: "post-1")
        XCTAssertEqual(router.openPostId, "post-1")
        XCTAssertNil(router.openConversationId)
    }

    func testMessageMentionOpensTheConversation() {
        let router = AppRouter()
        router.handle(type: "mention", conversationId: "conv-2", postId: nil)
        XCTAssertEqual(router.openConversationId, "conv-2")
    }

    func testFriendRequestOpensTheFriendsList() {
        let router = AppRouter()
        router.handle(type: "friend_request", conversationId: nil, postId: nil, userId: "user-1")
        XCTAssertEqual(router.selectedTab, .messages)
        XCTAssertTrue(router.openFriendRequests)
        XCTAssertNil(router.openUserProfileId)
    }

    /// Types réellement émis par le serveur (préfixés).
    func testServerMessageTypesOpenTheConversation() {
        for type in ["message_new", "message_reaction", "message_mention"] {
            let router = AppRouter()
            router.handle(type: type, conversationId: "conv-9", postId: nil)
            XCTAssertEqual(router.openConversationId, "conv-9", type)
        }
    }

    /// DM-REQ-1 : une demande de message ouvre l'écran des demandes, jamais une conversation (répondre
    /// vaudrait acceptation), même si une charge portait un `conversationId`.
    func testMessageRequestOpensTheRequestsScreenAndNeverAConversation() {
        for conversationId in [nil, "conv-1"] as [String?] {
            let router = AppRouter()
            router.handle(type: "message_request", conversationId: conversationId, postId: nil, userId: "sender-1")
            XCTAssertTrue(router.openMessageRequests)
            XCTAssertTrue(router.openMessagesInbox)
            XCTAssertEqual(router.selectedTab, .messages)
            XCTAssertNil(router.openConversationId)
            XCTAssertNil(router.openUserProfileId)
            XCTAssertTrue(router.hasPendingContentRoute, "Une destination reçue prime sur le choix de fin d'introduction")
        }
    }

    func testServerSocialTypesOpenThePost() {
        for type in ["social_reaction", "social_comment", "social_repost", "social_mention"] {
            let router = AppRouter()
            router.handle(type: type, conversationId: nil, postId: "post-9")
            XCTAssertEqual(router.openPostId, "post-9", type)
        }
    }

    func testStoryMentionWithoutPostOpensCommunity() {
        let router = AppRouter()
        router.selectedTab = .map
        router.handle(type: "social_mention", conversationId: nil, postId: nil, userId: "actor-1")
        XCTAssertEqual(router.selectedTab, .community)
        XCTAssertNil(router.openPostId)
        XCTAssertNil(router.openUserProfileId)
    }

    func testFollowAndAcceptedFriendOpenTheProfile() {
        for type in ["social_follow", "friend_accepted"] {
            let router = AppRouter()
            router.handle(type: type, conversationId: nil, postId: nil, userId: "user-7")
            XCTAssertEqual(router.openUserProfileId, "user-7", type)
        }
    }

    func testStoryOpensCommunity() {
        let router = AppRouter()
        router.selectedTab = .map
        router.handle(type: "story", conversationId: nil, postId: "story-1")
        XCTAssertEqual(router.selectedTab, .community)
        XCTAssertNil(router.openPostId)
    }

    /// Bugs et idées : chaque notification de l'équipe ouvre le signalement.
    func testBugNotificationsOpenTheReport() {
        for type in ["bug_status_change", "bug_response", "bug_comment", "bug_resolved_reward"] {
            let router = AppRouter()
            router.selectedTab = .map
            router.handle(type: type, conversationId: nil, postId: nil, bugId: "bug-1")
            XCTAssertTrue(router.showsAccountSpace, type)
            XCTAssertEqual(router.openBugId, "bug-1", type)
            XCTAssertTrue(router.hasPendingContentRoute, type)
        }
        let router = AppRouter()
        router.handle(type: "bug_response", conversationId: nil, postId: nil)
        XCTAssertTrue(router.showsAccountSpace)
        XCTAssertNil(router.openBugId, "Sans identifiant, la liste reste à portée dans le Profil")
    }

    /// Un nouveau bug, adressé aux administrateurs, ouvre lui aussi le signalement.
    func testNewBugOpensTheReport() {
        let router = AppRouter()
        router.handle(type: "new_bug", conversationId: nil, postId: nil, bugId: "bug-2")
        XCTAssertTrue(router.showsAccountSpace)
        XCTAssertEqual(router.openBugId, "bug-2")
    }

    /// L'alerte porte le code interne de l'opérateur, pas un numéro de site : elle ouvre la panne,
    /// jamais la recherche d'antenne, qui répondait « Site introuvable ».
    func testOperatorOutageAlertsOpenTheOutageNotTheSite() {
        let site = Coordinates(latitude: 45.62, longitude: 5.35)
        for type in ["favorite_antenna_issue", "zone_antenna_issue"] {
            let router = AppRouter()
            router.handle(type: type, conversationId: nil, postId: nil, siteId: "SI014946", market: "FR",
                          operatorKey: "SFR", outagePosition: site)
            XCTAssertEqual(router.selectedTab, .map, type)
            XCTAssertNil(router.openSiteId, type)
            XCTAssertEqual(router.pendingOperatorOutage,
                           OperatorOutageRequest(codeSiteOp: "SI014946", operatorKey: "SFR", market: "FR", position: site), type)
            XCTAssertEqual(router.pendingMapFocus, site, type)
            XCTAssertEqual(router.pendingMapLayer, .outage, type)
            XCTAssertTrue(router.hasPendingContentRoute, type)
        }
    }

    /// Alerte reçue avant le 21/12 : ni opérateur ni position, la carte s'ouvre et cherche la panne.
    func testOldOutageAlertWithoutPositionStillOpensTheMap() {
        let router = AppRouter()
        router.handle(type: "zone_antenna_issue", conversationId: nil, postId: nil, siteId: "SI014946")
        XCTAssertEqual(router.selectedTab, .map)
        XCTAssertNil(router.pendingMapFocus)
        XCTAssertNil(router.pendingMapLayer)
        XCTAssertEqual(router.pendingOperatorOutage?.codeSiteOp, "SI014946")
        XCTAssertEqual(router.pendingOperatorOutage?.feedMarket, "FR")
    }

    func testOperatorOutageFeedFollowsTheMarketAndTerritory() {
        let guadeloupe = Coordinates(latitude: 16.25, longitude: -61.55)
        let old = OperatorOutageRequest(codeSiteOp: "A1", operatorKey: nil, market: nil, position: guadeloupe)
        XCTAssertEqual(old.feedMarket, "DROM")
        XCTAssertEqual(old.feedTerritory, "971")
        let paris = OperatorOutageRequest(codeSiteOp: "A1", operatorKey: "SFR", market: "FR",
                                          position: Coordinates(latitude: 48.85, longitude: 2.35))
        XCTAssertEqual(paris.feedMarket, "FR")
        XCTAssertNil(paris.feedTerritory)
    }

    func testOperatorOutageMatchesTheOperatorCode() throws {
        let feed = try JSONDecoder().decode(OutageSitesResponse.self, from: Data("""
        {"sites":[
          {"sourceId":"orange-fr","code_site_op":"42","operator":"ORANGE","lat":43.30,"lon":5.37,"issueType":"down"},
          {"sourceId":"sfr-fr","code_site_op":"42","operator":"SFR","lat":45.62,"lon":5.35,"issueType":"down"},
          {"sourceId":"sfr-fr","code_site_op":"SI014946","operator":"SFR","lat":45.70,"lon":5.30,"issueType":"down"}
        ]}
        """.utf8)).sites
        let near = Coordinates(latitude: 45.61, longitude: 5.34)
        func request(_ code: String?, _ key: String?, _ position: Coordinates?) -> OperatorOutageRequest {
            OperatorOutageRequest(codeSiteOp: code, operatorKey: key, market: nil, position: position)
        }
        XCTAssertEqual(request("SI014946", "SFR", nil).match(in: feed)?.siteId, "SI014946")
        // Le même code chez deux opérateurs : la panne voisine, ou aucune si rien ne départage.
        XCTAssertEqual(request("42", nil, near).match(in: feed)?.operator, "SFR")
        XCTAssertNil(request("42", nil, nil).match(in: feed))
        // Sans opérateur, une panne du même code à l'autre bout du pays n'est pas la bonne.
        XCTAssertNil(request("SI014946", nil, Coordinates(latitude: 48.85, longitude: 2.35)).match(in: feed))
        XCTAssertNil(request("ABSENT", "SFR", near).match(in: feed))
        XCTAssertNil(request(nil, "SFR", near).match(in: feed))
    }

    /// Le centre de notifications : le site (metadata ou lien de la ligne) avant la zone.
    func testOutagePositionFromTheNotificationCenter() {
        let zone: [String: JSONValue] = ["zoneLatitude": .number(45.61), "zoneLongitude": .number(5.34)]
        XCTAssertEqual(NotificationsCenterView.outagePosition(zone, link: "/carte?lat=45.62&lng=5.35&operator=SFR"),
                       Coordinates(latitude: 45.62, longitude: 5.35))
        XCTAssertEqual(NotificationsCenterView.outagePosition(zone, link: "/"), Coordinates(latitude: 45.61, longitude: 5.34))
        XCTAssertEqual(NotificationsCenterView.outagePosition(["lat": .number(45.7), "lon": .number(5.3)], link: nil),
                       Coordinates(latitude: 45.7, longitude: 5.3))
        XCTAssertNil(NotificationsCenterView.outagePosition(["lat": .number(0), "lon": .number(0)], link: nil))
        XCTAssertNil(NotificationsCenterView.outagePosition(nil, link: nil))
    }

    func testSiteFollowOpensTheSiteInItsMarket() {
        let router = AppRouter()
        router.handle(type: "site_follow", conversationId: nil, postId: nil, siteId: "DROM:97100001", market: "DROM",
                      operatorKey: "FREE_CARAIBES")
        XCTAssertEqual(router.selectedTab, .map)
        XCTAssertEqual(router.openSiteId, "DROM:97100001")
        XCTAssertEqual(router.openSiteMarket, "DROM")
        // Le fil d'un support partagé est celui de l'opérateur suivi.
        XCTAssertEqual(router.openSiteOperator, "FREE_CARAIBES")
    }

    /// Nouveau message sur un site suivi : la fiche s'ouvre sur sa discussion, au message.
    func testSiteFollowMessageCarriesItsComment() {
        let router = AppRouter()
        router.handle(type: "site_follow", conversationId: nil, postId: nil, siteId: "123", market: "FR",
                      operatorKey: "ORANGE", commentId: "c42")
        XCTAssertEqual(router.openSiteCommentId, "c42")
        // Les autres événements du site suivi (activation, bande, panne) n'en portent pas.
        let other = AppRouter()
        other.handle(type: "site_follow", conversationId: nil, postId: nil, siteId: "123", market: "FR", operatorKey: "ORANGE")
        XCTAssertNil(other.openSiteCommentId)
        // Une alerte de zone n'ouvre jamais la discussion.
        let zone = AppRouter()
        zone.handle(type: "zone_new_antenna", conversationId: nil, postId: nil, siteId: "123", market: "FR", commentId: "c42")
        XCTAssertNil(zone.openSiteCommentId)
    }

    /// Réponse à son message dans le fil d'un site (site-thread-v2, Q5) : la fiche sur l'opérateur du
    /// fil, ouverte sur la réponse (le fil la cherche sous son message).
    func testSiteThreadReplyOpensTheReply() {
        let router = AppRouter()
        router.handle(type: "site_thread_reply", conversationId: nil, postId: nil, siteId: "DROM:97100001", market: "DROM",
                      operatorKey: "ORANGE", commentId: "reply-7")
        XCTAssertEqual(router.selectedTab, .map)
        XCTAssertEqual(router.openSiteId, "DROM:97100001")
        XCTAssertEqual(router.openSiteMarket, "DROM")
        XCTAssertEqual(router.openSiteOperator, "ORANGE")
        XCTAssertEqual(router.openSiteCommentId, "reply-7")
    }

    /// Une alerte de zone ne vise aucun opérateur : la fiche suit le filtre de la carte.
    func testSiteAlertWithoutFollowKeepsTheMapOperator() {
        let router = AppRouter()
        router.handle(type: "zone_new_antenna", conversationId: nil, postId: nil, siteId: "123", market: "FR",
                      operatorKey: "ORANGE")
        XCTAssertNil(router.openSiteOperator)
    }

    /// Nouvelle antenne ou montée de génération près d'un lieu : le site s'ouvre dans le marché de la charge.
    func testZoneAntennaAlertsOpenTheSiteInTheirMarket() {
        for type in ["zone_new_antenna", "zone_antenna_upgrade"] {
            let router = AppRouter()
            router.handle(type: type, conversationId: nil, postId: nil, siteId: "DROM:97100001", market: "DROM")
            XCTAssertEqual(router.selectedTab, .map, type)
            XCTAssertEqual(router.openSiteId, "DROM:97100001", type)
            XCTAssertEqual(router.openSiteMarket, "DROM", type)
        }
    }

    /// Une panne sans identifiant retombe sur le site, dans son marché.
    func testCommunityOutageWithoutIdFallsBackToTheSiteInItsMarket() {
        let router = AppRouter()
        router.handle(type: "community_outage", conversationId: nil, postId: nil,
                      siteId: "DROM:97100001", market: "DROM")
        XCTAssertEqual(router.selectedTab, .map)
        XCTAssertEqual(router.openSiteId, "DROM:97100001")
        XCTAssertEqual(router.openSiteMarket, "DROM")
        XCTAssertNil(router.openCommunityOutageId)

        let withId = AppRouter()
        withId.handle(type: "community_outage", conversationId: nil, postId: nil,
                      siteId: "0382203", outageId: "outage-1", market: "FR")
        XCTAssertEqual(withId.openCommunityOutageId, "outage-1")
        XCTAssertNil(withId.openSiteId)
    }

    func testLiveShareAlertsOpenTheMapOnTheFriendWhenKnown() {
        for type in ["live_share_accepted", "live_share_declined", "live_share_stopped",
                     "live_share_follower_start", "live_share_tracking"] {
            let router = AppRouter()
            router.handle(type: type, conversationId: "conv-1", postId: nil, userId: "friend-1")
            XCTAssertEqual(router.selectedTab, .map, type)
            XCTAssertEqual(router.pendingLiveFriendId, "friend-1", type)
            XCTAssertNil(router.openConversationId, type)
            XCTAssertTrue(router.hasPendingContentRoute, type)

            // Le vrai push n'envoie jamais `userId` : la conversation porte la position (NC4-1).
            let anonymous = AppRouter()
            anonymous.handle(type: type, conversationId: "conv-1", postId: nil)
            XCTAssertEqual(anonymous.selectedTab, .messages, type)
            XCTAssertEqual(anonymous.openConversationId, "conv-1", type)
            XCTAssertNil(anonymous.pendingLiveFriendId, type)

            // Ni ami ni conversation : la carte reste le repli.
            let bare = AppRouter()
            bare.handle(type: type, conversationId: nil, postId: nil)
            XCTAssertEqual(bare.selectedTab, .map, type)
        }
    }

    /// Une mention ou une réaction mène au message visé, un rappel aussi (MSG-6, MSG-3).
    func testMentionReactionAndReminderOpenTheTargetMessage() {
        for type in ["message_mention", "message_reaction", "message_reminder", "mention", "reaction"] {
            let router = AppRouter()
            router.handle(type: type, conversationId: "conv-3", postId: nil, messageId: "msg-9")
            XCTAssertEqual(router.openConversationId, "conv-3", type)
            XCTAssertEqual(router.openMessageId, "msg-9", type)
        }
        let plain = AppRouter()
        plain.handle(type: "message_new", conversationId: "conv-3", postId: nil, messageId: "msg-9")
        XCTAssertEqual(plain.openConversationId, "conv-3")
        XCTAssertNil(plain.openMessageId, "Un nouveau message ouvre le fil à sa place habituelle")
    }

    /// L'alerte d'un message programmé qui n'est pas parti ne porte que son identifiant : Messages
    /// demande ensuite sa conversation. Un identifiant qui n'en est pas un ne part dans aucune adresse.
    func testScheduledMessageAttentionAsksForItsConversation() {
        let router = AppRouter()
        router.handle(type: "scheduled_message_attention", conversationId: nil, postId: nil, scheduledId: "cm9sched01")
        XCTAssertEqual(router.selectedTab, .messages)
        XCTAssertEqual(router.pendingScheduledMessageId, "cm9sched01")
        XCTAssertNil(router.openConversationId)
        XCTAssertTrue(router.hasPendingContentRoute)
        for invalid in [nil, "", "../users/me", "a b"] as [String?] {
            let bare = AppRouter()
            bare.handle(type: "scheduled_message_attention", conversationId: nil, postId: nil, scheduledId: invalid)
            XCTAssertEqual(bare.selectedTab, .messages)
            XCTAssertNil(bare.pendingScheduledMessageId)
        }
    }

    /// La demande de suivi se traite dans la conversation, où se trouve le bouton Accepter.
    func testLiveShareRequestKeepsOpeningItsConversation() {
        let router = AppRouter()
        router.handle(type: "live_share_request", conversationId: "conv-2", postId: nil)
        XCTAssertEqual(router.selectedTab, .messages)
        XCTAssertEqual(router.openConversationId, "conv-2")

        let withoutConversation = AppRouter()
        withoutConversation.handle(type: "live_share_request", conversationId: nil, postId: nil)
        XCTAssertEqual(withoutConversation.selectedTab, .map)
    }

    func testTestPushOpensNothing() {
        let router = AppRouter()
        router.handle(type: "test_push", conversationId: nil, postId: nil, siteId: "0382203")
        XCTAssertEqual(router.selectedTab, .home)
        XCTAssertNil(router.openSiteId)
        XCTAssertFalse(router.hasPendingContentRoute)
    }

    /// Une demande d'ami reçue à froid garde la priorité sur l'onglet d'arrivée de l'introduction.
    func testFriendRequestCountsAsAPendingContentRoute() {
        let router = AppRouter()
        router.handle(type: "friend_request", conversationId: nil, postId: nil)
        XCTAssertTrue(router.hasPendingContentRoute)
        XCTAssertFalse(router.routeFromOnboarding(to: .map))
        XCTAssertEqual(router.selectedTab, .messages)
    }

    func testANFRUpdateOpensTheANFRScreen() {
        let router = AppRouter()
        router.handle(type: "anfr_update", conversationId: nil, postId: nil)
        XCTAssertEqual(router.selectedTab, .map)
        XCTAssertTrue(router.openANFRMap)
        XCTAssertTrue(router.hasPendingContentRoute)
    }

    func testANFRUpdateWithoutDetailsKeepsTheCurrentBehaviour() {
        let router = AppRouter()
        router.handle(type: "anfr_update", conversationId: nil, postId: nil)
        XCTAssertNil(router.pendingANFRFocus)
    }

    func testANFRUpdateCarriesTheWeekAndTheWatchedZone() {
        let focus = ANFRFocus.parse(date: "2026-10-08", latitude: "45.7578", longitude: "4.832", radiusMeters: "1500")
        let router = AppRouter()
        router.handle(type: "anfr_update", conversationId: nil, postId: nil, anfrFocus: focus)
        XCTAssertTrue(router.openANFRMap)
        XCTAssertEqual(router.pendingANFRFocus?.date, "2026-10-08")
        XCTAssertEqual(router.pendingANFRFocus?.zoneLatitude, 45.7578)
        XCTAssertEqual(router.pendingANFRFocus?.zoneLongitude, 4.832)
        XCTAssertEqual(router.pendingANFRFocus?.radiusMeters, 1500)
    }

    /// ANFR-MONTHLY §7 : la carte mensuelle ouvre la carte ANFR, sans relevé visé.
    func testMonthlyANFRMapUpdateOpensTheANFRScreenWithoutFocus() {
        let router = AppRouter()
        router.pendingANFRFocus = ANFRFocus.parse(date: "2026-10-08", latitude: nil, longitude: nil, radiusMeters: nil)
        router.handle(type: "anfr_map_update", conversationId: nil, postId: nil)
        XCTAssertEqual(router.selectedTab, .map)
        XCTAssertTrue(router.openANFRMap)
        XCTAssertNil(router.pendingANFRFocus)
        XCTAssertEqual(NotificationsCenterView.title(for: "anfr_map_update"), String(localized: "Carte des antennes mise à jour"))
    }

    /// Le push de la carte mensuelle arrive en `data_update` + `updateType: "anfr"`.
    func testMonthlyANFRDataUpdatePushRoutesLikeTheMapUpdate() {
        XCTAssertEqual(PushNotificationService.routedType(["type": "data_update", "updateType": "anfr"]), "anfr_map_update")
        XCTAssertEqual(PushNotificationService.routedType(["type": "data_update", "updateType": "coverage"]), "data_update")
        XCTAssertEqual(PushNotificationService.routedType(["type": "data_update"]), "data_update")
        XCTAssertEqual(PushNotificationService.routedType(["type": "anfr_update"]), "anfr_update")
    }

    /// ISED-ANNOUNCE v1 §3 : le lien d'annonce, relatif (cloche) ou absolu (lien universel).
    /// `province:QC` porte un `:` dans la requête, que la lecture Android perdait.
    func testStatsLinkReadsTheCanadaTerritoryRelativeAndAbsolute() {
        let origin = URL(string: "https://signalquest.fr")!
        for link in [
            "/stats?tab=anfr&territoire=canada",
            "/stats?tab=anfr&territoire=province:QC",
            "https://signalquest.fr/stats?tab=anfr&territoire=province:QC",
            "https://SignalQuest.fr/stats?territoire=province%3AON&tab=anfr",
        ] {
            XCTAssertEqual(ANFRStatsLink.market(from: link, appOrigin: origin), .ca, link)
        }
        // Un autre territoire, ou aucun, garde la France, comme le Web.
        XCTAssertEqual(ANFRStatsLink.market(from: "/stats?tab=anfr", appOrigin: origin), .fr)
        XCTAssertEqual(ANFRStatsLink.market(from: "/stats?tab=anfr&territoire=region:84", appOrigin: origin), .fr)
        // Pas les statistiques des antennes, ou pas le site.
        for link in [
            "/stats", "/stats?tab=speed&territoire=canada", "/carte?market=CA",
            "https://example.com/stats?tab=anfr&territoire=canada",
            "http://signalquest.fr/stats?tab=anfr&territoire=canada",
            "https://signalquest.fr:8443/stats?tab=anfr&territoire=canada",
        ] {
            XCTAssertNil(ANFRStatsLink.market(from: link, appOrigin: origin), link)
        }
        XCTAssertNil(ANFRStatsLink.market(from: nil, appOrigin: origin))
    }

    /// Ligne de cloche `ised_map_update` et push `data_update` + `updateType: "ised"` : les statistiques du Canada.
    func testISEDMapUpdateOpensTheCanadaStatistics() {
        let router = AppRouter()
        router.handle(type: "ised_map_update", conversationId: nil, postId: nil)
        XCTAssertEqual(router.selectedTab, .map)
        XCTAssertEqual(router.openANFRStats, .ca)
        XCTAssertFalse(router.openANFRMap)
        XCTAssertEqual(PushNotificationService.routedType(["type": "data_update", "updateType": "ised"]), "ised_map_update")
    }

    func testANFRFocusIgnoresUnusableFields() {
        XCTAssertNil(ANFRFocus.parse(date: "", latitude: nil, longitude: nil, radiusMeters: nil))
        XCTAssertNil(ANFRFocus.parse(date: "not-a-date", latitude: "x", longitude: "y", radiusMeters: "z"))
        // Une latitude sans longitude, ou hors bornes, ou 0/0 : pas de zone, mais le relevé reste.
        XCTAssertNil(ANFRFocus.parse(date: nil, latitude: "45.7", longitude: nil, radiusMeters: "500"))
        XCTAssertNil(ANFRFocus.parse(date: nil, latitude: "95", longitude: "4", radiusMeters: nil))
        XCTAssertNil(ANFRFocus.parse(date: nil, latitude: "0", longitude: "0", radiusMeters: nil))
        let dateOnly = ANFRFocus.parse(date: "2026-10-08", latitude: "999", longitude: "4", radiusMeters: nil)
        XCTAssertEqual(dateOnly?.date, "2026-10-08")
        XCTAssertFalse(dateOnly?.hasZone ?? true)
        // Décimale à la virgule et rayon borné.
        let comma = ANFRFocus.parse(date: nil, latitude: "45,5", longitude: "4,5", radiusMeters: "5")
        XCTAssertEqual(comma?.zoneLatitude, 45.5)
        XCTAssertEqual(comma?.radiusMeters, 200)
    }

    func testSentinelleNotificationsOpenTheBox() {
        for type in ["sentinelle", "sentinelle_incident"] {
            let router = AppRouter()
            router.handle(type: type, conversationId: nil, postId: nil, targetId: "box-1")
            XCTAssertTrue(router.openSentinelle, type)
            XCTAssertEqual(router.openSentinelleTargetId, "box-1", type)
        }
        let router = AppRouter()
        router.handle(type: "sentinelle_follower", conversationId: nil, postId: nil)
        XCTAssertTrue(router.openSentinelle)
        XCTAssertNil(router.openSentinelleTargetId)
    }

    func testProfileScreensFromNotifications() {
        let cases: [(String, AppRouter.ProfileScreen)] = [
            ("improvement", .photos), ("status_change", .photos), ("photo_comment", .photos),
            ("badge", .progression), ("badge_unlocked", .progression), ("level_up", .progression),
            ("streak_milestone", .progression), ("coverage_session_auto_closed", .sessions),
            ("supporter_granted", .subscription),
            // Revue des identifications (21/12) : sans identifiant dans la charge, jamais une fiche.
            ("identification_review", .identifications),
        ]
        for (type, screen) in cases {
            let router = AppRouter()
            router.handle(type: type, conversationId: nil, postId: nil)
            XCTAssertTrue(router.showsAccountSpace, type)
            XCTAssertEqual(router.openProfileScreen, screen, type)
        }
    }

    /// Retiré d'un groupe : la boîte de réception, pas la conversation quittée.
    func testGroupRemovalOpensTheInbox() {
        let router = AppRouter()
        router.handle(type: "GROUP_MEMBER_REMOVED", conversationId: "conv-3", postId: nil)
        XCTAssertTrue(router.openMessagesInbox)
        XCTAssertNil(router.openConversationId)
    }

    /// Un message signalé ne doit jamais ouvrir la conversation d'un autre membre.
    func testModerationReportsDoNotOpenTheConversation() {
        let router = AppRouter()
        router.handle(type: "message_report", conversationId: "conv-4", postId: nil)
        XCTAssertNil(router.openConversationId)
        XCTAssertFalse(router.hasPendingContentRoute)
    }

    func testModerationNotificationsOpenTheAdminWebPage() {
        let base = URL(string: "https://signalquest.fr")!
        XCTAssertEqual(
            NotificationsCenterView.adminWebURL(type: "photo_reported", link: "/admin/moderation", base: base)?.absoluteString,
            "https://signalquest.fr/admin/moderation"
        )
        XCTAssertEqual(
            NotificationsCenterView.adminWebURL(type: "message_report", link: "/admin?tab=reports&sub=messages", base: base)?.absoluteString,
            "https://signalquest.fr/admin?tab=reports&sub=messages"
        )
        XCTAssertNil(NotificationsCenterView.adminWebURL(type: "photo_reported", link: "//example.com/admin", base: base))
        XCTAssertNil(NotificationsCenterView.adminWebURL(type: "message_new", link: "/admin/moderation", base: base))
        XCTAssertNil(NotificationsCenterView.adminWebURL(type: "photo_appeal", link: nil, base: base))
    }
}
