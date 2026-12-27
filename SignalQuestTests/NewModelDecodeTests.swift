import XCTest
@testable import SignalQuest

final class NewModelDecodeTests: XCTestCase {
    /// Régression BUG-A : le backend (zod) exige la clé JSON `text`. Envoyer
    /// `content` renvoyait 400 INVALID_COMMENT et l'app croyait l'envoi échoué.
    func testCreateCommentRequestEncodesTextKey() throws {
        let data = try JSONEncoder.signalQuest.encode(CreateCommentRequest(text: "salut", parentId: nil))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["text"] as? String, "salut")
        XCTAssertNil(json["content"], "Ne doit plus émettre la clé 'content'")
    }

    func testDecodeAntennaSite() throws {
        let json = """
        [{
            "id": "site-1",
            "siteId": "SFR123",
            "lat": 48.8,
            "lng": 2.35,
            "operators": ["SFR", "Orange"],
            "technologies": ["4G", "5G"],
            "address": "1 rue de Paris"
        }]
        """
        let sites = try JSONDecoder.signalQuest.decode([AntennaSite].self, from: Data(json.utf8))
        XCTAssertEqual(sites.first?.siteId, "SFR123")
        XCTAssertEqual(sites.first?.latitude, 48.8)
        XCTAssertEqual(sites.first?.operators.count, 2)
        XCTAssertTrue(sites.first?.technologies.contains("5G") ?? false)
    }

    func testDecodeSocialCommentsLenient() throws {
        let json = """
        {
            "items": [
                {"id": "c1", "author": {"id": "u1", "name": "Camille"}, "content": "Top !", "createdAt": "2026-05-11T10:00:00.000Z"},
                {"id": "c2", "author": {"id": "u2", "handle": "nora"}, "text": "👏", "likes": 4, "likedByMe": true}
            ],
            "cursor": "next"
        }
        """
        let response = try JSONDecoder.signalQuest.decode(SocialCommentsResponse.self, from: Data(json.utf8))
        XCTAssertEqual(response.comments.count, 2)
        XCTAssertEqual(response.comments[0].text, "Top !")
        XCTAssertEqual(response.comments[1].likes, 4)
        XCTAssertEqual(response.nextCursor, "next")
    }

    func testDecodeFriendsList() throws {
        let json = """
        {
            "friends": [
                {
                    "friendshipId": "f1",
                    "userId": "u1",
                    "name": "Camille",
                    "email": "c@x.fr",
                    "avatarUrl": null,
                    "presence": {"status": "online", "isOnline": true, "lastSeenAt": "2026-05-11T10:00:00.000Z"}
                }
            ]
        }
        """
        struct Response: Codable { let friends: [Friend] }
        let response = try JSONDecoder.signalQuest.decode(Response.self, from: Data(json.utf8))
        XCTAssertEqual(response.friends.first?.displayName, "Camille")
        XCTAssertEqual(response.friends.first?.presence?.isOnline, true)
    }

    func testDecodeGamificationProfile() throws {
        let json = """
        {
            "level": 5,
            "points": 1240,
            "xpToNextLevel": 500,
            "consecutiveDays": 14,
            "badges": [
                {"id": "b1", "title": "Premier speedtest", "tier": "bronze"}
            ]
        }
        """
        let profile = try JSONDecoder.signalQuest.decode(GamificationProfile.self, from: Data(json.utf8))
        XCTAssertEqual(profile.level, 5)
        // Ancien champ « taille du palier » : repli conservé s'il est seul présent.
        XCTAssertEqual(profile.xpToNextLevel, 500)
        XCTAssertEqual(profile.pointsRemaining, 500 - 1240 % 500)
        XCTAssertEqual(try XCTUnwrap(profile.levelFraction), Double(1240 % 500) / 500, accuracy: 0.0001)
        XCTAssertEqual(profile.badges.count, 1)
        XCTAssertEqual(profile.badges.first?.tier, "bronze")
    }

    /// HORS FRANCE r1 (#1202, servi le 12/11) : `badges.hiddenBadgeIds` se lit dans la
    /// forme servie (objet `badges` à la racine) ; une valeur illisible n'est pas masquée,
    /// un champ absent ou l'ancienne forme (tableau) ne masquent rien.
    func testDecodeGamificationHiddenBadgeIds() throws {
        let served = """
        {
            "profile": {"level": 3, "points": 120, "badges": [{"id": "first_test", "title": "Premier test"}]},
            "badges": {"catalog": [], "unlockedBadgeIds": ["first_test"], "hiddenBadgeIds": ["dept_75", "dept_2a", 7, ""]}
        }
        """
        let profile = try JSONDecoder.signalQuest.decode(GamificationProfile.self, from: Data(served.utf8))
        XCTAssertEqual(profile.hiddenBadgeIds, ["dept_75", "dept_2a"])
        XCTAssertEqual(profile.badges.map(\.id), ["first_test"])

        let older = """
        {"profile": {"level": 3, "badges": []}, "badges": {"catalog": []}}
        """
        XCTAssertEqual(try JSONDecoder.signalQuest.decode(GamificationProfile.self, from: Data(older.utf8)).hiddenBadgeIds, [])
        let flat = """
        {"level": 3, "badges": [{"id": "b1"}]}
        """
        XCTAssertEqual(try JSONDecoder.signalQuest.decode(GamificationProfile.self, from: Data(flat.utf8)).hiddenBadgeIds, [])
    }

    func testDecodeGamificationProfileWrappedBackendShape() throws {
        let json = """
        {
            "profile": {
                "points": 10099,
                "level": 32,
                "pointsToNextLevel": 141,
                "nextLevelAt": 10240,
                "levelProgress": 38.7,
                "consecutiveDays": 4,
                "badges": [
                    {"id": "speedtester_bronze", "name": "Testeur Débutant", "icon": "📊", "tier": "bronze"}
                ]
            },
            "events": [
                {"id": "e1", "type": "speedtest", "points": 4, "createdAt": "2026-05-11T10:00:00.000Z"}
            ]
        }
        """
        let profile = try JSONDecoder.signalQuest.decode(GamificationProfile.self, from: Data(json.utf8))
        XCTAssertEqual(profile.level, 32)
        // Le restant, le palier visé et l'avancement restent trois valeurs
        // distinctes : le restant n'est pas la taille du palier.
        XCTAssertNil(profile.xpToNextLevel)
        XCTAssertEqual(profile.pointsToNextLevel, 141)
        XCTAssertEqual(profile.nextLevelAt, 10240)
        XCTAssertEqual(profile.levelProgress, 38.7)
        XCTAssertEqual(profile.pointsRemaining, 141)
        XCTAssertEqual(try XCTUnwrap(profile.levelFraction), 0.387, accuracy: 0.0001)
        XCTAssertEqual(profile.badges.first?.title, "Testeur Débutant")
        XCTAssertEqual(profile.badges.first?.icon, "📊")
    }

    func testDecodeMessageConversationWithEmptyAvatarAndEncryptedLastMessage() throws {
        let json = """
        {
            "conversations": [{
                "id": "c1",
                "title": null,
                "isGroup": false,
                "e2eeEnabled": true,
                "groupPhotoUrl": "",
                "createdAt": "2026-04-05T17:46:25.492Z",
                "participants": [{
                    "userId": "u1",
                    "role": "member",
                    "user": {"id": "u1", "name": "Samuel", "email": "samuel@example.com", "avatarUrl": ""},
                    "presence": {"status": "online", "isOnline": false}
                }],
                "lastMessage": {
                    "id": "m1",
                    "kind": "TEXT",
                    "content": "",
                    "e2eeVersion": 1,
                    "e2eeIvB64": "ZIJBFR6bfacJYcIS",
                    "e2eeCiphertextB64": "n5rpro6IvodAv9ZyPQHF54By65g=",
                    "createdAt": "2026-04-25T20:14:00.050Z",
                    "sender": {"id": "u1", "name": "Samuel", "email": "samuel@example.com", "avatarUrl": ""}
                }
            }],
            "hasMore": false,
            "nextCursor": null
        }
        """
        let response = try JSONDecoder.signalQuest.decode(ConversationsResponse.self, from: Data(json.utf8))
        XCTAssertEqual(response.conversations.count, 1)
        XCTAssertEqual(response.conversations.first?.participants.first?.user.avatarUrl, nil)
        XCTAssertEqual(response.conversations.first?.lastMessage?.isEncrypted, true)
    }

    func testDecodeUserStatsFromBackendShape() throws {
        let json = """
        {
            "profile": {
                "name": "SQ iOS Test",
                "bio": null,
                "avatarUrl": null,
                "createdAt": "2026-06-10T09:08:14.234Z",
                "level": 3,
                "gamificationPoints": 87,
                "consecutiveDays": 0
            },
            "validations": [],
            "speedtests": [
                {
                    "id": "cmq9b71mq0qcq2frtjy2naab4",
                    "downloadSpeed": 516.936296,
                    "uploadSpeed": 260.440072,
                    "averageSpeed": 434.1565232,
                    "ping": 15.712,
                    "connectionType": "WIFI"
                },
                {
                    "id": "cmq9b4df00qbi2frte32zs6rl",
                    "downloadSpeed": 508.342104,
                    "uploadSpeed": 270.663704,
                    "averageSpeed": 445.1554664,
                    "ping": 17.227,
                    "connectionType": "WIFI"
                }
            ],
            "signalRatings": [],
            "photos": [
                {
                    "id": "cmq9jp3eo0y1v2frtowfv331f",
                    "siteId": "2987654"
                }
            ]
        }
        """
        let stats = try JSONDecoder.signalQuest.decode(UserStats.self, from: Data(json.utf8))
        XCTAssertEqual(stats.level, 3)
        XCTAssertEqual(stats.totalPoints, 87)
        XCTAssertEqual(stats.totalSpeedtests, 2)
        XCTAssertEqual(stats.totalPhotos, 1)
        XCTAssertEqual(stats.totalValidations, 0)
        XCTAssertNil(stats.totalCoverageSessions)
    }

    func testDecodeUserStatsFlatLegacy() throws {
        let json = """
        {
            "totalSpeedtests": 12,
            "totalPhotos": 5,
            "totalValidations": 3,
            "totalCoverageSessions": 2,
            "totalPoints": 1500,
            "level": 4
        }
        """
        let stats = try JSONDecoder.signalQuest.decode(UserStats.self, from: Data(json.utf8))
        XCTAssertEqual(stats.level, 4)
        XCTAssertEqual(stats.totalPoints, 1500)
        XCTAssertEqual(stats.totalSpeedtests, 12)
        XCTAssertEqual(stats.totalPhotos, 5)
        XCTAssertEqual(stats.totalValidations, 3)
        XCTAssertEqual(stats.totalCoverageSessions, 2)
    }

    // MARK: - Pannes communautaires

    /// Une panne telle que la route de DÉTAIL la rend : adresse dénormalisée, droit de fermeture
    /// arbitré par le serveur, chronologie chargée.
    private func outageJSON(timeline: String) -> Data {
        Data("""
        {
            "id": "o1",
            "targetKind": "anfr",
            "targetId": "3079254",
            "marketCode": "FR",
            "operatorKey": "SFR",
            "latitude": 45.18,
            "longitude": 5.72,
            "siteName": "Site 3079254",
            "address": "12 rue des Alpes, 38000 Grenoble",
            "state": "confirmed",
            "severity": "degraded",
            "affectsData": true,
            "affectsVoice": false,
            "affectsSms": false,
            "confirmCount": 3,
            "disputeCount": 0,
            "confirmationsRemaining": 0,
            "confirmThreshold": 3,
            "operatorConfirmed": false,
            "startedAt": "2026-08-11T09:12:00.000Z",
            "myVote": "report",
            "canVote": false,
            "canClose": true,
            "timeline": \(timeline)
        }
        """.utf8)
    }

    /// OUTAGE-MERGE r1 : le lien d'une panne vers son incident. Confiance inconnue = incertaine,
    /// et la clé se reconstruit quand seul `sourceId` + `codeSiteOp` sont servis.
    func testCommunityOutageDecodesItsOperatorIncidentLink() throws {
        let sure = try JSONDecoder.signalQuest.decode(CommunityOutage.self, from: outageJSON(timeline: """
        null, "operatorIncident": {"key": "orange-fr:LYO_0042", "matchMethod": "geo_120m", "matchDistanceMeters": 40, "matchConfidence": "near"}
        """))
        XCTAssertEqual(sure.operatorIncident?.key, "orange-fr:LYO_0042")
        XCTAssertEqual(sure.operatorIncident?.matchDistanceMeters, 40)
        XCTAssertTrue(sure.operatorIncident?.matchConfidence.isSure ?? false)

        let rebuilt = try JSONDecoder.signalQuest.decode(CommunityOutage.self, from: outageJSON(timeline: """
        null, "operatorIncident": {"sourceId": "sfr", "codeSiteOp": "38185_001", "matchConfidence": "certain"}
        """))
        XCTAssertEqual(rebuilt.operatorIncident?.key, "sfr:38185_001")
        XCTAssertEqual(rebuilt.operatorIncident?.matchConfidence, .uncertain, "valeur inconnue = incertaine")

        let none = try JSONDecoder.signalQuest.decode(CommunityOutage.self, from: outageJSON(timeline: "null"))
        XCTAssertNil(none.operatorIncident)
    }

    private func incidentJSON(_ extra: String) -> Data {
        Data("""
        {
            "sourceId": "sfr", "code_site_op": "38185_001", "lat": 45.6, "lon": 5.3,
            "raison": "INT", "issueType": "outage", "operator": "SFR", "debut": "2026-11-11T06:00:00Z",
            "region": "Auvergne-Rhône-Alpes", "departement": "Isère", "commune": "SAINT-CHEF"\(extra)
        }
        """.utf8)
    }

    /// OUTAGE-MERGE r1, r1.1, r1.2 et r1.3 côté incident : `community`, `site` et `approxAddress`.
    func testOperatorIncidentDecodesCommunitySupportAndApproxAddress() throws {
        let incident = try JSONDecoder.signalQuest.decode(OutageSiteLive.self, from: incidentJSON("""
        , "community": {"outageIds": ["o1", "o2"], "primaryOutageId": "o1", "memberCount": 5, "commentCount": 3,
          "firstReportedAt": "2026-11-11T03:00:00Z", "leadMinutes": 180, "outageCount": 12,
          "outages": [{"id": "o1", "reportedAt": "2026-11-11T05:42:00Z", "memberCount": 4}, {"id": "o2", "reportedAt": "bad", "memberCount": 0}]},
          "site": {"supId": "3115949", "address": "Route de Lyon 38890 Saint-Chef", "distanceMeters": 30, "matchConfidence": "near"},
          "approxAddress": {"label": "Route de Lyon 38890 Saint-Chef", "kind": "street", "distanceMeters": 20, "source": "reverse_geocode"}
        """))
        XCTAssertEqual(incident.incidentKey, "sfr:38185_001")
        XCTAssertEqual(incident.region, "Auvergne-Rhône-Alpes")
        let community = try XCTUnwrap(incident.community)
        XCTAssertEqual(community.primaryOutageId, "o1")
        XCTAssertEqual(community.memberCount, 5)
        XCTAssertEqual(community.leadMinutes, 180)
        XCTAssertEqual(community.totalOutages, 12)
        XCTAssertNotNil(community.details(of: "o1")?.reportedAt)
        XCTAssertNil(community.details(of: "o2")?.reportedAt, "date illisible = repli « Panne signalée n »")
        XCTAssertEqual(incident.support?.supId, "3115949")
        XCTAssertEqual(incident.support?.displayAddress, "Route de Lyon 38890 Saint-Chef")
        XCTAssertNil(incident.approxAddress, "l'adresse approchée n'existe que sans support")

        // Sans support : adresse approchée seulement si source et kind sont connus.
        let approx = try JSONDecoder.signalQuest.decode(OutageSiteLive.self, from: incidentJSON("""
        , "approxAddress": {"label": "Lieu-dit Les Vernes 38890 Saint-Chef", "kind": "locality", "distanceMeters": 90, "source": "reverse_geocode"}
        """))
        XCTAssertEqual(approx.approxAddress?.label, "Lieu-dit Les Vernes 38890 Saint-Chef")
        let unknownSource = try JSONDecoder.signalQuest.decode(OutageSiteLive.self, from: incidentJSON("""
        , "approxAddress": {"label": "Rue X", "kind": "street", "source": "ban_v2"}
        """))
        XCTAssertNil(unknownSource.approxAddress)

        // Support sans adresse : lieu-dit, code postal, commune ; confiance inconnue = incertaine.
        let bare = try JSONDecoder.signalQuest.decode(OutageSiteLive.self, from: incidentJSON("""
        , "site": {"supId": 42, "locality": "Les Vernes", "postalCode": "38890", "commune": "Saint-Chef", "matchConfidence": "maybe"}
        """))
        XCTAssertEqual(bare.support?.displayAddress, "Les Vernes 38890 Saint-Chef")
        XCTAssertEqual(bare.support?.matchConfidence, .uncertain)
        XCTAssertNil(bare.community)
    }

    /// Les libellés du bloc Communauté de la fiche d'incident.
    func testIncidentSheetCommunityTexts() {
        XCTAssertEqual(OutageDetailSheet.leadText(45), String(localized: "\(45) min"))
        XCTAssertEqual(OutageDetailSheet.leadText(180), String(localized: "\(3) h"))
        XCTAssertEqual(OutageDetailSheet.leadText(3 * 24 * 60), String(localized: "\(3) j"))
        XCTAssertEqual(OutageDetailSheet.outageRowText(nil, index: 1), String(localized: "Panne signalée \(2)"))
    }

    func testDecodeCommunityOutageAddressAndCanClose() throws {
        let outage = try JSONDecoder.signalQuest.decode(CommunityOutage.self, from: outageJSON(timeline: "null"))
        XCTAssertEqual(outage.address, "12 rue des Alpes, 38000 Grenoble")
        XCTAssertTrue(outage.canClose)
    }

    /// « Non chargée » et « aucun événement » ne sont pas la même chose : la liste paginée rend
    /// `timeline: null`, et une panne porte toujours au moins sa création. Confondre les deux
    /// ferait monter un bloc « Chronologie » vide sur la feuille.
    func testCommunityOutageDistinguishesUnloadedTimelineFromEmptyOne() throws {
        let unloaded = try JSONDecoder.signalQuest.decode(CommunityOutage.self, from: outageJSON(timeline: "null"))
        XCTAssertNil(unloaded.timeline)
        let empty = try JSONDecoder.signalQuest.decode(CommunityOutage.self, from: outageJSON(timeline: "[]"))
        XCTAssertEqual(empty.timeline, [])
    }

    /// Le contrat impose d'IGNORER en silence un genre inconnu : la liste s'allongera côté
    /// serveur, et les trois clients ne se mettent pas à jour le même jour. Une ligne perdue vaut
    /// mieux qu'une chronologie entière perdue — ou qu'un `kind` brut affiché à l'écran.
    func testCommunityOutageTimelineDropsUnknownKindsAndKeepsTheRest() throws {
        let timeline = """
        [
            {"id": "e1", "at": "2026-08-11T09:12:00.000Z", "kind": "reported", "isSelf": true, "services": ["data", "voice"]},
            {"id": "e2", "at": "2026-08-11T09:20:00.000Z", "kind": "points_awarded", "isSelf": false},
            {"id": "e3", "at": "2026-08-11T09:40:00.000Z", "kind": "state_confirmed", "isSelf": false},
            {"id": "e4", "at": "2026-08-18T09:40:00.000Z", "kind": "resolved_expired", "isSelf": false}
        ]
        """
        let outage = try JSONDecoder.signalQuest.decode(CommunityOutage.self, from: outageJSON(timeline: timeline))
        let entries = try XCTUnwrap(outage.timeline)
        XCTAssertEqual(entries.map(\.kind), [.reported, .stateConfirmed, .resolvedExpired])
        XCTAssertTrue(entries[0].isSelf)
        XCTAssertEqual(entries[0].services, ["data", "voice"])
        // Clé absente et non tableau vide : le contrat la retire quand l'événement ne porte sur
        // aucun service en particulier.
        XCTAssertEqual(entries[1].services, [])
    }

    /// L'échelon « Confirmée par l'opérateur » n'existe pas partout : c'est le serveur qui tient
    /// la liste des 5 flux (tous français), et le client doit MASQUER l'échelon ailleurs plutôt
    /// que de l'afficher « en attente ». Le défaut retenu est `false` — un serveur plus ancien
    /// qui ne rend pas le champ fait donc taire l'échelon, ce qui est la bonne moitié de l'erreur.
    func testOperatorConfirmationPossibleDefaultsToSilence() throws {
        let absent = try JSONDecoder.signalQuest.decode(CommunityOutage.self, from: outageJSON(timeline: "null"))
        XCTAssertFalse(absent.operatorConfirmationPossible)
        let json = String(decoding: outageJSON(timeline: "null"), as: UTF8.self)
            .replacingOccurrences(
                of: "\"operatorConfirmed\": false",
                with: "\"operatorConfirmed\": false, \"operatorConfirmationPossible\": true"
            )
        let present = try JSONDecoder.signalQuest.decode(CommunityOutage.self, from: Data(json.utf8))
        XCTAssertTrue(present.operatorConfirmationPossible)
    }

    // MARK: - Incidents opérateurs par site

    /// `supported` et `available` ne disent PAS la même chose, et les confondre ferait afficher
    /// « aucun incident » là où l'on ne sait rien : `supported: false` = ce marché n'a aucun flux
    /// d'opérateur, `available: false` = le flux existe mais n'a pas pu être lu.
    func testDecodeSiteOperatorIncidents() throws {
        let data = Data("""
        {
            "supported": true,
            "available": true,
            "market": "FR",
            "count": 1,
            "incidents": [
                {
                    "incidentKey": "sfr-fr:XY1234",
                    "sourceId": "sfr-fr",
                    "market": "FR",
                    "operator": "SFR",
                    "codeSiteOp": "XY1234",
                    "issueType": "degraded",
                    "latitude": 45.18,
                    "longitude": 5.72,
                    "raison": "INT",
                    "detail": "Coupure d'alimentation",
                    "startedAt": "2026-08-10",
                    "expectedEndAt": "2026-08-12",
                    "commune": "GRENOBLE",
                    "services": {},
                    "affectsVoice": false,
                    "affectsData": true,
                    "matchMethod": "geo_120m",
                    "matchDistanceMeters": 47
                }
            ]
        }
        """.utf8)
        let response = try JSONDecoder.signalQuest.decode(SiteOperatorIncidentsResponse.self, from: data)
        XCTAssertTrue(response.supported)
        XCTAssertTrue(response.available)
        let incident = try XCTUnwrap(response.incidents.first)
        XCTAssertEqual(incident.operator, "SFR")
        XCTAssertEqual(incident.issueType, "degraded")
        XCTAssertTrue(incident.affectsData)
        XCTAssertFalse(incident.affectsVoice)
        // Rapproché par la DISTANCE seule : la fiche doit pouvoir le dire, parce que le code de
        // site d'un opérateur n'est pas le `sup_id` de l'ANFR et qu'en ville le rapprochement
        // désigne parfois le pylône voisin.
        XCTAssertTrue(incident.isGeoMatch)
        XCTAssertEqual(incident.matchDistanceMeters, 47)
    }

    /// Les 47 marchés sans flux : le serveur répond `supported: false` sans réveiller le moindre
    /// chargeur de source. Le client doit lire cette réponse sans la confondre avec un échec.
    func testDecodeUnsupportedMarketIncidents() throws {
        let data = Data(#"{"supported": false, "available": false, "market": "CH", "incidents": []}"#.utf8)
        let response = try JSONDecoder.signalQuest.decode(SiteOperatorIncidentsResponse.self, from: data)
        XCTAssertFalse(response.supported)
        XCTAssertTrue(response.incidents.isEmpty)
    }

    /// MAP-DATA-01 : le serveur numérote les clusters par cellule À L'INTÉRIEUR
    /// d'une tuile (« 0:0 » … « 2:2 »), donc le même identifiant revient dans
    /// chaque tuile. Dédoublonnées par identifiant, 9 tuiles n'affichaient plus
    /// que 9 clusters sur 81 et la carte de Paris restait presque vide.
    func testTileClustersKeepDistinctIdentitiesAcrossNeighbouringTiles() throws {
        func json(x: Int, extra: String) -> Data {
            Data("""
            {"tile":{"z":12,"x":\(x),"y":1409},\(extra)
             "clusters":[{"id":"0:0","lat":48.81,"lng":2.30,"count":49},
                         {"id":"2:2","lat":48.85,"lng":2.35,"count":173}]}
            """.utf8)
        }
        let decoder = JSONDecoder.signalQuest
        let antennas = try [2074, 2075].map {
            try decoder.decode(AndroidAntennaTileResponse.self, from: json(x: $0, extra: #""markers":[],"#))
        }
        let coverage = try [2074, 2075].map {
            try decoder.decode(AndroidCoverageTileResponse.self, from: json(x: $0, extra: #""points":[],"#))
        }
        let speedtests = try [2074, 2075].map {
            try decoder.decode(AndroidSpeedtestTileResponse.self, from: json(x: $0, extra: #""markers":[],"#))
        }
        let communitySites = try [2074, 2075].map {
            try decoder.decode(AndroidCommunitySiteTileResponse.self, from: json(x: $0, extra: #""markers":[],"#))
        }

        for ids in [antennas.flatMap(\.clusters).map(\.id), coverage.flatMap(\.clusters).map(\.id),
                    speedtests.flatMap(\.clusters).map(\.id), communitySites.flatMap(\.clusters).map(\.id)] {
            XCTAssertEqual(Set(ids).count, 4, "Deux tuiles voisines ne doivent partager aucun identifiant : \(ids)")
        }
        XCTAssertEqual(antennas[0].clusters.map(\.id), ["12/2074/1409:0:0", "12/2074/1409:2:2"])
        // Seul l'identifiant change : position et effectif restent ceux du serveur.
        XCTAssertEqual(antennas[1].clusters[1].count, 173)
        XCTAssertEqual(antennas[1].clusters[1].lat, 48.85)
    }

    /// Les tuiles d'antennes servent les opérateurs de chaque grappe : ils
    /// colorent son anneau et survivent au préfixe de tuile ; une grappe sans
    /// eux (ancien serveur) les laisse absents.
    func testAntennaTileClustersKeepTheirOperatorCounts() throws {
        let json = Data("""
        {"tile":{"z":12,"x":2074,"y":1409},"markers":[],
         "clusters":[{"id":"0:0","lat":48.81,"lng":2.30,"count":49,"operatorCounts":{"ORANGE":20,"SFR":29}},
                     {"id":"1:1","lat":48.82,"lng":2.31,"count":3}]}
        """.utf8)
        let response = try JSONDecoder.signalQuest.decode(AndroidAntennaTileResponse.self, from: json)
        XCTAssertEqual(response.clusters[0].id, "12/2074/1409:0:0")
        XCTAssertEqual(response.clusters[0].operatorCounts, ["ORANGE": 20, "SFR": 29])
        XCTAssertNil(response.clusters[1].operatorCounts)
    }

    /// Le niveau de confiance d'une cellule observée est traduit ; une valeur inconnue reste telle
    /// quelle, et la casse du serveur n'y change rien.
    func testObservedCellConfidenceLevelIsLocalizedAndTolerant() {
        XCTAssertNotEqual(ObservedCellSheet.confidenceLabel("HIGH"), "HIGH")
        XCTAssertEqual(ObservedCellSheet.confidenceLabel("high"), ObservedCellSheet.confidenceLabel("HIGH"))
        XCTAssertNotEqual(ObservedCellSheet.confidenceLabel("MEDIUM"), ObservedCellSheet.confidenceLabel("LOW"))
        XCTAssertEqual(ObservedCellSheet.confidenceLabel("experimental"), "experimental")
    }
}

/// DT-POST-1 r2 : le bloc `session` d'un post de fin de trajet, d'après la fixture du serveur
/// (`apps/web/lib/social/session-post.test.ts`, trajet A : médiane 854,85 servie à 854,9).
final class SessionPostBlockDecodeTests: XCTestCase {
    // MARK: Trajet à plusieurs SIM (choix d'Alexandre du 21/12)

    /// L'aperçu sert la série et le réseau de chaque point (#2095, exemple de Backend) ;
    /// un ancien serveur n'en sert pas.
    func testPreviewPointsCarryTheirSeries() throws {
        let points = try JSONDecoder.signalQuest.decode([SocialMapPoint].self, from: Data(#"""
        [{"latitude":45.2,"longitude":5.72,"signalStrength":-90,"technology":"4G","seriesKey":"sim-free","operatorKey":"FREE"},
         {"latitude":45.3,"longitude":5.73}]
        """#.utf8))
        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(points[0].seriesKey, "sim-free")
        XCTAssertEqual(points[0].operatorKey, "FREE")
        XCTAssertEqual(points[0].signalStrength, -90)
        XCTAssertNil(points[1].seriesKey)
        XCTAssertNil(points[1].operatorKey)
    }

    /// Une ligne par série, dans l'ordre servi ; la carte en montre une, la première par défaut,
    /// jamais toutes mélangées. Une série sans point n'est pas proposée.
    func testOnlyTheShownSeriesIsDrawn() {
        func point(_ series: String?, _ network: String?) -> SocialMapPoint {
            SocialMapPoint(latitude: 45, longitude: 5, seriesKey: series, operatorKey: network)
        }
        let key = SessionSeriesSelection.key(seriesKey:operatorKey:)
        let points = [point("sim-free", "FREE"), point("sim-byt", "BOUYGUES"), point("sim-free", "FREE"), point(nil, "ORANGE"),
                      point("sim-byt", "BOUYGUES"), point(nil, "ORANGE")]
        let lines = [key("sim-free", "FREE"), key("sim-byt", "BOUYGUES"), key("sim-sfr", "SFR"), key(nil, "ORANGE")]
        let choices = SessionSeriesSelection.choices(seriesKeys: lines, pointKeys: points.map { key($0.seriesKey, $0.operatorKey) })
        // Sans clé de série, le réseau découpe, comme l'analyse du serveur.
        XCTAssertEqual(choices, ["sim-free", "sim-byt", "operator:ORANGE"])

        XCTAssertEqual(SessionSeriesSelection.shown(nil, among: choices), "sim-free")
        XCTAssertEqual(SessionSeriesSelection.shown("sim-byt", among: choices), "sim-byt")
        XCTAssertEqual(SessionSeriesSelection.shown("sim-sfr", among: choices), "sim-free", "une série sans point retombe sur la première")
        XCTAssertEqual(SessionSeriesSelection.next(after: "sim-byt", among: choices), "operator:ORANGE")
        XCTAssertEqual(SessionSeriesSelection.next(after: "operator:ORANGE", among: choices), "sim-free")

        XCTAssertEqual(SessionSeriesSelection.points(points, series: "sim-free").count, 2)
        XCTAssertEqual(SessionSeriesSelection.points(points, series: "operator:ORANGE").map(\.operatorKey), ["ORANGE", "ORANGE"])
        XCTAssertEqual(SessionSeriesSelection.points(points, series: nil).count, 6)
        // Une série d'un seul point ne se trace pas : la proposer ferait disparaître la carte.
        XCTAssertEqual(SessionSeriesSelection.choices(seriesKeys: ["a", "b", "c"], pointKeys: ["a", "a", "b", "b", "c"]), ["a", "b"])

        // Une seule série, ou un serveur qui ne sert pas encore la série des points : aucun choix,
        // la carte garde tous ses points et les lignes ne se touchent pas.
        XCTAssertEqual(SessionSeriesSelection.choices(seriesKeys: ["sim-free"], pointKeys: ["sim-free", "sim-free"]), [])
        XCTAssertEqual(SessionSeriesSelection.choices(seriesKeys: lines, pointKeys: [nil, nil]), [])
        XCTAssertNil(SessionSeriesSelection.shown("sim-free", among: []))
    }

    /// Les lignes de la publication et les points de son aperçu s'apparient par la clé servie.
    func testPublishedSeriesPairWithTheirPreviewPoints() throws {
        let block = try XCTUnwrap(item(session: """
        {"id":"s1","source":"drive_test","analysisStatus":"ready",
         "analysis":{"series":[{"seriesKey":"sim1","operatorKey":"FREE","score":46},
                               {"seriesKey":"sim2","operatorKey":"BOUYGUES","score":46}]}}
        """).session)
        let points = [SocialMapPoint(latitude: 45, longitude: 5, seriesKey: "sim2", operatorKey: "BOUYGUES"),
                      SocialMapPoint(latitude: 45.1, longitude: 5.1, seriesKey: "sim1", operatorKey: "FREE"),
                      SocialMapPoint(latitude: 45.2, longitude: 5.2, seriesKey: "sim2", operatorKey: "BOUYGUES"),
                      SocialMapPoint(latitude: 45.3, longitude: 5.3, seriesKey: "sim1", operatorKey: "FREE")]
        XCTAssertEqual(SessionSeriesSelection.choices(block: block, points: points), ["sim1", "sim2"])
        XCTAssertEqual(SessionSeriesSelection.choices(block: block, points: points.map {
            SocialMapPoint(latitude: $0.latitude, longitude: $0.longitude)
        }), [], "avant #2095, la publication reste comme avant")
        XCTAssertEqual(SessionSeriesSelection.choices(block: nil, points: points), [])
    }

    /// L'onglet Carte suit l'ordre de l'analyse et ne dessine qu'une SIM ; sans analyse,
    /// l'ordre du serveur (le plus de points d'abord), nommée par son réseau le plus fréquent.
    func testTripMapShowsOneSeriesInTheAnalysisOrder() throws {
        let points = try JSONDecoder.signalQuest.decode([CoverageSessionPoint].self, from: Data(#"""
        [{"id":"a","latitude":45.1,"longitude":5.1,"seriesKey":"sim2","operatorKey":"SFR","technology":"4G"},
         {"id":"b","latitude":45.2,"longitude":5.2,"seriesKey":"sim1","operatorKey":"ORANGE","technology":"5G"},
         {"id":"c","latitude":45.3,"longitude":5.3,"seriesKey":"sim2","operatorKey":"SFR","technology":"4G"},
         {"id":"d","latitude":45.4,"longitude":5.4,"seriesKey":"sim2","operatorKey":"FREE","technology":"3G"},
         {"id":"e","latitude":45.5,"longitude":5.5,"seriesKey":"sim1","operatorKey":"ORANGE","technology":"5G"}]
        """#.utf8))
        let analysis = try XCTUnwrap(try JSONDecoder.signalQuest.decode(SessionAnalysisResponse.self, from: Data(#"""
        {"analysis":{"status":"ready","operators":[{"seriesKey":"sim1","operatorKey":"ORANGE"},
                                                  {"seriesKey":"sim2","operatorKey":"SFR","operatorRank":null}]}}
        """#.utf8)).analysis)

        let series = MapSessionFocus.series(analysis: analysis.operators, points: points)
        XCTAssertEqual(series.map(\.key), ["sim1", "sim2"])
        XCTAssertEqual(series.map(\.label), ["Orange", "SFR"])
        XCTAssertEqual(MapSessionFocus.points(points, series: series.first?.key).map(\.id), ["b", "e"])
        XCTAssertEqual(MapSessionFocus.points(points, series: "sim2").map(\.id), ["a", "c", "d"])

        let fallback = MapSessionFocus.series(analysis: [], points: points)
        XCTAssertEqual(fallback.map(\.key), ["sim2", "sim1"], "3 points avant 2")
        XCTAssertEqual(fallback.first?.operatorKey, "SFR", "le réseau le plus fréquent de la série")

        let single = points.filter { $0.seriesKey == "sim2" }
        XCTAssertEqual(MapSessionFocus.series(analysis: analysis.operators, points: single), [])
        XCTAssertEqual(MapSessionFocus.points(single, series: nil).count, 3)
    }

    /// La carte d'un trajet place ses speedtests servis ; un test sans position
    /// ou sans débit descendant n'a pas de pastille (choix du 12/11).
    func testTripMapPlacesOnlyLocatedSpeedtests() throws {
        let json = """
        [{"id":"s1","latitude":45.6,"longitude":5.2,"averageSpeed":123.4,"uploadAvg":5.1,"ping":21,"connectionType":"5G"},
         {"id":"s2","averageSpeed":80},
         {"id":"s3","latitude":0,"longitude":0,"averageSpeed":50},
         {"id":"s4","latitude":45.7,"longitude":5.3}]
        """
        let tests = try JSONDecoder.signalQuest.decode([SessionSpeedtest].self, from: Data(json.utf8))
        let features = MapSessionFocus.speedtestFeatures(tests)
        XCTAssertEqual(features.map(\.id), ["s1"])
        XCTAssertEqual(features.first?.downloadMbps, 123.4)
        XCTAssertEqual(features.first?.uploadMbps, 5.1)
        XCTAssertEqual(features.first?.tech, "5G")
    }

    /// « 34 % » s'écrit avec une espace insécable (fine ou non) selon la langue.
    private static func plainSpaces(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
    }

    private func item(session: String) throws -> UnifiedSocialFeedItem {
        let json = """
        {"id":"p1","kind":"session","author":{"id":"u1"},"text":"Drive Test terminé","generated":true,
         "textKey":"feed.session.drive_test_completed",
         "textArgs":{"distanceMeters":12350,"durationSeconds":1500,"logicalPoints":412},
         "commentsCount":0,"repostsCount":0,"favoritesCount":0,
         "likedByMe":false,"favoritedByMe":false,"repostedByMe":false,
         "session":\(session)}
        """
        return try JSONDecoder.signalQuest.decode(UnifiedSocialFeedItem.self, from: Data(json.utf8))
    }

    /// La carte et le bouton lisent `total`, le nombre de la liste pour ce lecteur (DT-TESTS-1) ; un
    /// serveur plus ancien ne le sert pas : le texte garde `count`, sans bouton.
    func testDriveTestCountsTheTestsOfItsList() throws {
        func speedtests(_ json: String) throws -> SocialSessionPostBlock.Speedtests? {
            try item(session: #"{"id":"s1","source":"drive_test","analysisStatus":"ready","speedtests":\#(json)}"#).session?.speedtests
        }
        let listed = try XCTUnwrap(speedtests(#"{"count":13,"downloadMedianMbps":182,"uploadMedianMbps":38,"total":15}"#))
        XCTAssertEqual(listed.total, 15)
        XCTAssertTrue(try XCTUnwrap(SessionPostText.speedtests(listed)).hasPrefix("15 speedtests"))
        let older = try XCTUnwrap(speedtests(#"{"count":13,"downloadMedianMbps":182,"uploadMedianMbps":38}"#))
        XCTAssertNil(older.total)
        XCTAssertTrue(try XCTUnwrap(SessionPostText.speedtests(older)).hasPrefix("13 speedtests"))
        XCTAssertTrue(ClientProtocolContract.capabilities.contains("drive_test_speedtests_v1"))
    }

    /// Exemple du contrat : une valeur non mesurée reste absente, la page connaît sa place.
    func testDriveTestSpeedtestPageReadsTheContract() throws {
        let page = try JSONDecoder.signalQuest.decode(DriveTestSpeedtestPage.self, from: Data(#"""
        {"sessionId":"s1","total":42,"page":3,"pageSize":20,"pageCount":3,"items":[
          {"id":"a","measuredAt":"2026-12-27T13:28:05.000Z","downloadMbps":244.1,"uploadMbps":41.3,"pingMs":16,
           "technology":"5G","operator":"Orange","connectionKind":"CELLULAR_5G_NSA","canOpen":true},
          {"id":"b","measuredAt":"2026-12-27T13:29:05.000Z","downloadMbps":96,"uploadMbps":null,"pingMs":null,
           "technology":null,"operator":null,"connectionKind":"WIFI","canOpen":false}]}
        """#.utf8))
        XCTAssertEqual(page.range, 41...42)
        XCTAssertEqual(page.items.map(\.canOpen), [true, false])
        XCTAssertNil(page.items[1].uploadMbps)
        XCTAssertNil(page.items[1].pingMs)
        XCTAssertNil(DriveTestSpeedtestPage(total: 0, page: 1, pageSize: 20, pageCount: 0, items: []).range)
    }

    /// Cinq cases au plus, la première et la dernière page toujours à portée.
    func testDriveTestPagerKeepsFiveSlots() {
        XCTAssertEqual(DriveTestSpeedtestPage.slots(page: 1, pageCount: 0), [])
        XCTAssertEqual(DriveTestSpeedtestPage.slots(page: 2, pageCount: 3), [1, 2, 3])
        XCTAssertEqual(DriveTestSpeedtestPage.slots(page: 1, pageCount: 6), [1, 2, 3, nil, 6])
        XCTAssertEqual(DriveTestSpeedtestPage.slots(page: 4, pageCount: 6), [1, nil, 4, 5, 6])
        XCTAssertEqual(DriveTestSpeedtestPage.slots(page: 25, pageCount: 50), [1, nil, 25, nil, 50])
        for count in 6...12 {
            for page in 1...count {
                let slots = DriveTestSpeedtestPage.slots(page: page, pageCount: count)
                XCTAssertEqual(slots.count, 5)
                XCTAssertTrue(slots.contains(page), "\(page) sur \(count)")
            }
        }
    }

    func testReadyBlockReadsTheFrozenAnalysis() throws {
        let block = try XCTUnwrap(item(session: """
        {"id":"s1","source":"drive_test","startedAt":"2026-11-12T08:00:00.000Z","endedAt":"2026-11-12T09:00:00.000Z",
         "distanceMeters":12350,"durationSeconds":1500,"logicalPoints":412,"analysisStatus":"ready",
         "analysis":{"formulaVersion":3,"series":[
           {"seriesKey":"sim1","operatorKey":"ORANGE","marketCode":"FR","operatorRank":null,"score":82,"level":"good",
            "headlineCode":"WITH_HOLES","holes":1,"pct5g":34,"coveragePct":98,"goodSignalPct":71,"noServiceRuns":1,
            "rsrpMedianDbm":-92,"sinrMedianDb":11,"spotsTotal":3},
           {"seriesKey":"sim2","operatorKey":"SFR","score":40,"level":"poor","headlineCode":"UNRELIABLE","holes":0,
            "pct5g":140,"coveragePct":null,"goodSignalPct":12},
           "illisible"]},
         "speedtests":{"count":2,"downloadMedianMbps":854.9,"uploadMedianMbps":92.3},
         "annotations":[{"type":"tunnel","count":2},{"type":"pont","count":1},{"type":" ","count":4},{"type":"x","count":0}]}
        """).session)
        XCTAssertEqual(block.source, .driveTest)
        XCTAssertEqual(block.series.count, 2, "une série illisible ne fait pas tomber les autres")
        let orange = block.series[0]
        XCTAssertEqual(orange.operatorLabel, "Orange")
        XCTAssertEqual(SessionPostText.headline(orange), "Bon · 1 trou de couverture")
        XCTAssertEqual(SessionPostText.shares(orange).map(Self.plainSpaces),
                       "5G 34 % · couvert 98 % · bon signal 71 %")
        let sfr = block.series[1]
        XCTAssertTrue(sfr.isUnreliable)
        XCTAssertEqual(SessionPostText.headline(sfr), "Peu fiable · Trop peu de mesures")
        XCTAssertNil(sfr.pct5g, "une part hors 0–100 est écartée")
        XCTAssertEqual(SessionPostText.shares(sfr).map(Self.plainSpaces), "bon signal 12 %")
        let speed = try XCTUnwrap(SessionPostText.speedtests(block.speedtests))
        XCTAssertTrue(speed.contains("855"), speed)
        XCTAssertTrue(speed.hasPrefix("2 speedtests"), speed)
        XCTAssertEqual(SessionPostText.annotations(block.annotations), "Repères : tunnel ×2 · pont ×1")
        // Codes des repères automatiques d'Android : traduits, comparés casse comprise.
        XCTAssertEqual(SessionPostText.annotations([.init(type: "AUTO_RSRP_DROP", count: 10)]), "Repères : Chute RSRP ×10")
        XCTAssertEqual(SessionPostText.annotationLabel("AUTO_HANDOVER_STORM"), "Tempête de handovers")
        XCTAssertEqual(SessionPostText.annotationLabel("AUTO_NO_SERVICE"), "Perte de service")
        XCTAssertEqual(SessionPostText.annotationLabel("auto_rsrp_drop"), "auto_rsrp_drop")
        let metrics = SessionPostText.metrics(block)
        XCTAssertEqual(metrics.map(\.label), ["Distance", "Durée", "Relevés"])
        XCTAssertEqual(metrics[1].value, "25 min")
        XCTAssertEqual(metrics[2].value, "412")
    }

    func testHeaderOnlyStatesAndUnknownSource() throws {
        let pending = try XCTUnwrap(item(session: """
        {"id":"s2","source":"drive_test","distanceMeters":6000,"durationSeconds":659,"logicalPoints":188,
         "analysisStatus":"not_computed","analysis":null,"speedtests":{"count":0,"downloadMedianMbps":null,"uploadMedianMbps":null},
         "annotations":[]}
        """).session)
        XCTAssertTrue(pending.series.isEmpty)
        XCTAssertNil(SessionPostText.speedtests(pending.speedtests))
        XCTAssertNil(SessionPostText.annotations(pending.annotations))
        XCTAssertEqual(SessionPostText.metrics(pending)[1].value, "10 min", "minutes en floor, comme la page Trajet")
        XCTAssertEqual(SessionPostText.metrics(pending).count, 3)
        // Trajet d'un iPhone : aucun relevé radio, la case ne s'affiche pas.
        let phone = try JSONDecoder.signalQuest.decode(SocialSessionPostBlock.self, from: Data(#"""
        {"id":"ios-drive-1","source":"drive_test","distanceMeters":6000,"durationSeconds":659,"logicalPoints":0}
        """#.utf8))
        XCTAssertEqual(SessionPostText.metrics(phone).map(\.label), [String(localized: "Distance"), String(localized: "Durée")])

        // Une analyse servie hors `ready` n'est pas lue.
        let live = try XCTUnwrap(item(session: """
        {"id":"s3","source":"drive_test","analysisStatus":"live","analysis":{"series":[{"seriesKey":"a","operatorKey":"FREE"}]}}
        """).session)
        XCTAssertTrue(live.series.isEmpty)

        let coverage = try XCTUnwrap(item(session: #"{"id":"s4","source":"coverage","analysisStatus":"unavailable"}"#).session)
        XCTAssertEqual(SessionPostText.title(coverage.source), "Session de couverture terminée")

        // Source inconnue : pas de bloc, la carte générique reste.
        XCTAssertNil(try item(session: #"{"id":"s5","source":"future"}"#).session)
        XCTAssertNil(try item(session: #""texte""#).session)
    }

    /// La moitié vers le haut, comme le serveur et Android : 12 250 m s'écrit « 12,3 km ».
    func testDistanceRoundsHalfUpLikeTheServer() throws {
        try XCTSkipUnless(SQUnits.current == .metric)
        func km(_ meters: Int) -> String { SessionPostText.distance(meters: meters).replacingOccurrences(of: "\u{00A0}", with: " ") }
        XCTAssertEqual(km(12_250), "12,3 km")
        XCTAssertEqual(km(12_350), "12,4 km")
        XCTAssertEqual(km(12_249), "12,2 km")
        XCTAssertEqual(km(12_450), "12,5 km")
        XCTAssertEqual(km(1_050), "1,1 km")
        XCTAssertEqual(km(1_000), "1,0 km")
        XCTAssertEqual(km(999), "1,0 km")
        XCTAssertEqual(km(950), "1,0 km")
        XCTAssertEqual(km(949), "949 m")
        // La page Trajet lit la même distance en km : même texte que le post.
        for meters in [12_250, 12_450, 1_050, 12_345, 4_000] {
            XCTAssertEqual(SessionPostText.distance(meters: meters), SessionDetailView.formatKm(Double(meters) / 1000), "\(meters)")
        }
    }

    func testTitleKeyFollowsTheContract() throws {
        let text = try XCTUnwrap(FeedTextKey(key: "feed.session.drive_test_completed",
                                             args: ["distanceMeters": .number(12_350), "durationSeconds": .number(1_499), "logicalPoints": .number(412)])?.text)
        XCTAssertTrue(text.hasPrefix("Drive Test terminé : "), text)
        XCTAssertTrue(text.hasSuffix(", 24 min"), text)
        XCTAssertNil(FeedTextKey(key: "feed.session.coverage_completed",
                                 args: ["distanceMeters": .number(1_000), "durationSeconds": .number(600)]), "tout ou rien")
    }
}
