#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Démo du fil photo, isolée du compte et de la démo courante. Les JPEG viennent
/// uniquement du serveur éphémère des tests, sans ressource dans l'application.
@MainActor
enum FeedHaloFixtures {
    private static let process = ProcessInfo.processInfo
    private static var failedPhotos = false

    /// Les tests de navigation n'utilisent ni le dernier onglet ni le tri de la démo.
    static var isolated: Bool {
        guard AppEnvironment.usesDemoData, process.arguments.contains("--mock-auth"),
              let scope = process.environment["SQ_COMMUNITY_QA_SCOPE"] else { return false }
        return UUID(uuidString: scope) != nil
    }

    private static var port: UInt16? {
        guard isolated, process.environment["SQ_COMMUNITY_QA"] == "1",
              let raw = process.environment["SQ_COMMUNITY_QA_PORT"],
              let value = UInt16(raw), value > 1023 else { return nil }
        return value
    }

    /// En recette uniquement, des réponses locales remplacent le transport.
    /// Les gestes traversent le même modèle, la même mise à jour et la même annulation.
    static var discussionPort: UInt16? {
        process.environment["SQ_COMMUNITY_QA_SCENARIO"] == "discussion" ? port : nil
    }

    static var testsInteractions: Bool {
        port != nil && process.environment["SQ_COMMUNITY_QA_SCENARIO"] == "interactions"
    }

    private static var reactions = Set<String>()
    private static var saved = false
    private static var reposted = false

    static func interaction(post: UnifiedSocialFeedItem, action: String) async throws -> ReactionResponse {
        guard testsInteractions, post.id == "halo-photo-1" else { throw URLError(.unsupportedURL) }
        try await Task.sleep(for: .milliseconds(300))
        var result: [String: JSONValue] = [:]
        switch action {
        case "repost":
            reposted.toggle()
            result["reposted"] = .bool(reposted)
            result["repostsCount"] = .number(reposted ? 1 : 0)
        case "favorite":
            saved.toggle()
            result["favorited"] = .bool(saved)
            result["favoritesCount"] = .number(saved ? 1 : 0)
        default:
            guard action.hasPrefix("react|") else { throw URLError(.badURL) }
            let emoji = String(action.dropFirst(6))
            if !reactions.insert(emoji).inserted { reactions.remove(emoji) }
            result["reactions"] = .array(reactions.union(["❤️"]).sorted().map { key in
                let base = key == "❤️" ? 38 : 0
                let liked = reactions.contains(key)
                return .object(["emoji": .string(key), "count": .number(Double(base + (liked ? 1 : 0))),
                                "reactedByMe": .bool(liked)])
            })
        }
        let data = try JSONEncoder.signalQuest.encode(JSONValue.object(result))
        return try JSONDecoder.signalQuest.decode(ReactionResponse.self, from: data)
    }

    static var previewURL: URL? {
        guard let port, process.environment["SQ_COMMUNITY_QA_SCENARIO"] == "preview" else { return nil }
        return URL(string: "http://localhost:\(port)/photos-0.jpg")
    }

    /// Une seule erreur dans ce processus de démo. Le bouton Réessayer
    /// repasse ensuite par le chargement normal de la galerie.
    static func showsError(for tab: FeedTab) -> Bool {
        guard port != nil, tab == .photos, !failedPhotos,
              process.environment["SQ_COMMUNITY_QA_SCENARIO"] == "states" else { return false }
        failedPhotos = true
        return true
    }

    /// Intervalles fictifs du test illustré, 24 × 500 ms, moyenne 412 Mb/s.
    /// La carte utilise le même calcul de fenêtres et de segments qu’en production.
    static func measurementTrace(for id: String) -> SpeedtestMeasurementTrace? {
        guard isolated, ["halo-speed", "demo-speedtest"].contains(id) else { return nil }
        let rates: [Int64] = [96, 125, 117, 175, 198, 227, 297, 259, 327, 371, 397, 438,
                              384, 439, 532, 504, 542, 609, 602, 629, 661, 661, 654, 644]
        let samples = rates.enumerated().map { index, rate in
            let start = Int64(index) * 500
            return SpeedtestMeasurementInterval(startMs: start, endMs: start + 500, bytes: rate * 62_500)
        }
        let total = samples.reduce(Int64.zero) { $0 + $1.bytes }
        let phase = SpeedtestPhaseTrace(
            phase: "download", attemptId: id, startOffsetMs: 0, warmupEndOffsetMs: 0,
            measurementEndOffsetMs: 12_000, totalEndOffsetMs: 12_000, measuredBytes: total,
            totalTransferredBytes: total, byteSource: "demo", sampleByteSource: "demo",
            liveWindowMs: 1000, peakWindowMs: 1000, samples: samples)
        return SpeedtestMeasurementTrace(runId: id, phases: [phase], abandonedAttempts: [])
    }

    static func page(for tab: FeedTab) -> SocialFeedPage? {
        guard let port else { return nil }
        let scenario = process.environment["SQ_COMMUNITY_QA_SCENARIO"]
        if scenario == "states", tab == .forYou {
            return SocialFeedPage(items: [], nextCursor: nil, stories: [], trendingHashtags: [],
                                  suggestedUsers: [], requestId: nil)
        }

        let origin = "http://localhost:\(port)"
        let now = Date().timeIntervalSince1970
        let english = Locale.preferredLanguages.first?.hasPrefix("en") == true
        func text(_ fr: String, _ en: String) -> String { english ? en : fr }
        let names = ["Camille R.", "Malik D.", "Lina S.", "Sami B.", "Inès L.", "Jules P."]
        let captions = [
            text("Les toits de Paris au coucher du soleil", "Rooftops of Paris at sunset"),
            text("Montréal à la tombée de la nuit", "Montreal at dusk"),
            text("Panneaux et faisceau hertzien", "Antenna panels and microwave dish"),
            text("Les toits de l’Alfama à Lisbonne", "Rooftops of Alfama in Lisbon")
        ]
        func author(_ index: Int, story: Bool = false) -> JSONValue {
            let name = story ? String(names[index].prefix { $0 != " " }) : names[index]
            var fields: [String: JSONValue] = [
                "id": .string("halo-author-\(index)"), "name": .string(name),
                "avatarUrl": .string("\(origin)/faces-\(index).jpg")
            ]
            if !story, scenario == "premium" || scenario == "field" {
                fields["badges"] = .array([.object(["kind": .string("premium")])])
                fields["spotlight"] = .object([
                    "accent": .string("gold"),
                    "banner": .object(["kind": .string("measures"),
                        "series": .array([0.3, 0.6, 0.35, 0.85, 0.48, 0.45, 0.65, 0.95].map(JSONValue.number))])
                ])
            }
            return .object(fields)
        }

        func post(_ id: String, by index: Int, minutes: Int, likes: Int, replies: Int,
                  city: String = "Paris", area: String = "Montmartre", photos: [Int] = [],
                  kind: String = "post", video: Bool = false, body: String = "", extra: [String: JSONValue] = [:]) -> JSONValue {
            var attachments: [JSONValue] = photos.map { n in
                let url = JSONValue.string("\(origin)/photos-\(n).jpg")
                return .object([
                    "id": .string("\(id)-image-\(n)"), "kind": .string("image"),
                    "url": url, "thumbnailUrl": url, "altText": .string(captions[n])
                ])
            }
            if video {
                // Aucune vignette pour la vidéo. Ne jamais charger cette adresse en tant qu’image.
                attachments.insert(.object(["id": .string("\(id)-clip"), "kind": .string("video"),
                                            "url": .string("\(origin)/clip.mp4")]), at: 0)
            }
            var fields: [String: JSONValue] = [
                "id": .string(id), "sourceId": .string(id), "sourceType": .string("post"),
                "kind": .string(kind), "author": author(index),
                "text": .string(body), "createdAt": .number(now - Double(minutes * 60)),
                "visibility": .string("public"), "status": .string("active"), "isMine": .bool(false),
                "locationPrecision": .string("city"), "placeLabel": .string(area),
                "signal": .object(["city": .string(city)]), "attachments": .array(attachments),
                "reactions": .array([.object(["emoji": .string("❤️"), "count": .number(Double(likes)),
                                               "reactedByMe": .bool(false)])]),
                "commentsCount": .number(Double(replies))
            ]
            fields.merge(extra) { _, value in value }
            return .object(fields)
        }

        let note = post("halo-note", by: 4, minutes: 48, likes: 12, replies: 9,
                 body: text("Ça y est, j’ai du réseau sur tout le trajet. Plus aucune coupure depuis ce matin.",
                            "I finally have signal the whole way. No dropouts since this morning."))
        var items: [JSONValue] = [
            post("halo-photo-1", by: 0, minutes: 8, likes: 38, replies: 6, photos: [0, 2],
                 body: text("Nouvelle antenne sur les toits de Montmartre. Quelqu’un a pu la tester ?",
                            "New antenna over Montmartre. Has anyone tried it yet?")),
            post("halo-test", by: 3, minutes: 19, likes: 21, replies: 3, area: "Abbesses", kind: "speedtest",
                 body: text("Premier test au pied du site. Ça change de la semaine dernière !",
                            "First test at street level. Quite a change since last week!"),
                 extra: ["metadata": .object(["speedtestId": .string("halo-speed")]),
                         "signal": .object(["city": .string("Paris"), "type": .string("speedtest"),
                          "technology": .string("5G"), "operator": .string("Orange"),
                          "downloadMbps": .number(412), "uploadMbps": .number(64), "pingMs": .number(18)])]),
            post("halo-photo-2", by: 5, minutes: 34, likes: 16, replies: 4, photos: [2],
                 body: text("Je suis repassé à pied. Voici le détail des nouveaux panneaux.",
                            "Walked past again. Here’s a closer look at the new panels.")),
            note,
            post("halo-photo-3", by: 1, minutes: 63, likes: 61, replies: 11,
                 city: text("Montréal", "Montreal"), area: "Mont Royal", photos: [1],
                 body: text("Même tout en haut du mont Royal, la 5G passe enfin. Et quelle vue !",
                            "Finally getting 5G at the top of Mount Royal. What a view!")),
            post("halo-photo-4", by: 2, minutes: 181, likes: 52, replies: 7,
                 city: text("Lisbonne", "Lisbon"), area: "Alfama", photos: [3],
                 body: text("Une nouvelle antenne entre les toits de l’Alfama. Vous captez mieux aussi ?",
                            "A new site between the rooftops of Alfama. Better signal for you too?"))
        ]
        if scenario == "field" {
            // Le vrai fil peut commencer par des trajets et des tests automatiques.
            // Le tracé est fictif et distinct de toute position du compte.
            let track: [JSONValue] = [(-0.006, -0.02), (0.008, -0.013), (0.004, -0.008),
                                      (0.007, 0.001), (0.002, 0.006), (0.009, 0.012), (0.011, 0.020)]
                .enumerated().map { index, offset in
                    // Deux SIM mêlées dans l'ordre du trajet, comme l'aperçu servi par #2095.
                    .object(["latitude": .number(48.86 + offset.0), "longitude": .number(2.34 + offset.1),
                             "technology": .string("5G"), "signalStrength": .number(Double(-76 - index * 6)),
                             "seriesKey": .string(index.isMultiple(of: 2) ? "a" : "b"),
                             "operatorKey": .string(index.isMultiple(of: 2) ? "ORANGE" : "SFR")])
                }
            items = [
                post("halo-trip", by: 0, minutes: 9, likes: 0, replies: 0, kind: "drive_test",
                     extra: ["session": driveSummary, "signal": .object(["mapPoints": .array(track)])]),
                post("halo-hidden", by: 3, minutes: 25, likes: 0, replies: 0, kind: "speedtest",
                     extra: ["metadata": .object(["speedtestId": .string("halo-hidden-test"), "points": .number(6)]),
                             "signal": .object(["type": .string("speedtest"), "detailsHidden": .bool(true),
                                 "city": .string("Ville masquée"), "technology": .string("Wi-Fi"), "operator": .string("Videotron_freedom"),
                                 "downloadMbps": .number(1520), "uploadMbps": .number(545),
                                 "pingMs": .number(9), "maxDownloadMbps": .number(1657)])]),
                post("halo-site", by: 4, minutes: 35, likes: 1, replies: 0, city: "Montréal", area: "Mont Royal",
                     photos: [1], kind: "antenna_photo", extra: [
                        "metadata": .object(["marketCode": .string("CA"), "siteCommune": .string("Montréal"),
                                             "siteId": .string("DEMO-QC"), "operatorKey": .string("VIDEOTRON"),
                                             "operator": .string("Vidéotron")])]),
                post("halo-legacy", by: 2, minutes: 42, likes: 1, replies: 0, city: "Québec", kind: "speedtest",
                     extra: ["signal": .object(["city": .string("Québec"), "technology": .string("4G"),
                         "operator": .string("BELL"), "downloadMbps": .number(193), "uploadMbps": .number(38),
                         "pingMs": .number(16), "maxDownloadMbps": .number(232)]),
                         "metadata": .object(["marketCode": .string("CA"), "points": .number(3),
                                              "speedtestId": .string("halo-no-trace")])])
            ]
        }
        if scenario == "matrix" || scenario == "caption" {
            let caption = text(
                "Les deux antennes du secteur vues depuis le belvédère au coucher du soleil. J’ai repris la seconde photo depuis la rue pour mieux distinguer les panneaux et leur orientation.",
                "Both antennas seen from the lookout at sunset. I took the second photo from the street so it’s easier to see the panels and which way they face."
            )
            let album = post("halo-long", by: 2, minutes: 192, likes: 26, replies: 5, photos: [0, 2], body: caption)
            if scenario == "caption" { items = [album] } else { items.append(album) }
        }
        if scenario == "matrix" {
            let label = text("Où le réseau décroche-t-il le plus souvent ?", "Where does your connection drop most often?")
            let answers = [text("Dans le métro", "On the subway"), text("Dans le train", "On the train"),
                           text("À l’intérieur", "Indoors")]
            let options: [JSONValue] = answers.enumerated().map { index, answer in
                .object(["id": .string("choice-\(index)"), "label": .string(answer),
                         "position": .number(Double(index)), "votesCount": .number([15, 9, 6][index]),
                         "votedByMe": .bool(index == 1)])
            }
            items += [
                post("halo-mixed", by: 1, minutes: 196, likes: 4, replies: 2, photos: [2], kind: "antenna_photo", video: true,
                     body: text("Les panneaux vus depuis le quai.", "Antenna panels seen from the platform."),
                     extra: ["metadata": .object(["siteCommune": .string("Paris"), "operator": .string("Orange")])]),
                post("halo-repost", by: 3, minutes: 355, likes: 10, replies: 3, photos: [1],
                     body: text("On retrouve enfin la 5G sur les quais.", "5G is back on the platforms."),
                     extra: ["sourceId": .string("halo-original"), "repostedBy": .object([
                        "author": author(1), "repostId": .string("halo-share"), "createdAt": .number(now - 200 * 60)
                     ])]),
                post("halo-quote", by: 4, minutes: 206, likes: 8, replies: 4,
                     body: text("Même constat ce matin.", "I saw the same thing this morning."),
                     extra: ["quote": .object(["state": .string("available"), "post": note])]),
                post("halo-poll", by: 0, minutes: 226, likes: 8, replies: 7,
                     extra: ["poll": .object(["id": .string("halo-vote"), "question": .string(label),
                             "allowMultiple": .bool(false), "hasExpired": .bool(false),
                             "totalVotes": .number(30), "options": .array(options)])]),
                post("halo-test-photo", by: 4, minutes: 228, likes: 13, replies: 1, area: "Abbesses",
                     photos: [0], kind: "speedtest", body: text("Premier test du soir.", "First test this evening."),
                     extra: ["signal": .object(["city": .string("Paris"), "type": .string("speedtest"),
                          "technology": .string("5G"), "operator": .string("Free"),
                          "downloadMbps": .number(198), "uploadMbps": .number(37), "pingMs": .number(21)]),
                             "poll": .object(["id": .string("halo-attached-vote"), "question": .string(label),
                                "allowMultiple": .bool(false), "hasExpired": .bool(false),
                                "totalVotes": .number(30), "options": .array(options)])]),
                post("halo-quest", by: 5, minutes: 230, likes: 12, replies: 2, kind: "badge",
                     extra: ["metadata": .object([
                        "activityType": .string("quest_claim"), "cadence": .string("daily"),
                        "questTitle": .string(text("Explorateur du quartier", "Neighbourhood explorer")),
                        "questMetric": .string("coverage_points"), "questTargetValue": .number(50), "points": .number(120)
                     ])]),
                post("halo-level", by: 3, minutes: 247, likes: 15, replies: 3, kind: "badge",
                     extra: ["metadata": .object(["activityType": .string("level_up"), "oldLevel": .number(13),
                                                 "newLevel": .number(14), "points": .number(200)])]),
                post("halo-site-photo", by: 2, minutes: 258, likes: 19, replies: 5,
                     city: "Lyon", area: "Croix-Rousse", photos: [2], kind: "validation",
                     extra: ["targetType": .string("custom_site"), "generated": .bool(true), "metadata": .object([
                        "activityType": .string("custom_site_created"), "customSiteName": .string("Jardins de la ville"),
                        "hostedOperators": .array([.string("Orange"), .string("SFR")]), "infraOwnerOperator": .string("TDF"),
                        "customSiteDescription": .string(text("Support mutualisé en toiture.", "Shared rooftop site.")),
                        "marketCode": .string("FR"), "points": .number(80)
                     ])]),
                post("halo-validation", by: 3, minutes: 270, likes: 16, replies: 4,
                     city: "Lyon", area: "Croix-Rousse", kind: "validation",
                     extra: ["metadata": .object(["marketCode": .string("FR"), "sector": .string("150°"), "points": .number(80)]),
                             "signal": .object(["siteName": .string("Belvédère de la Croix-Rousse"), "city": .string("Lyon"),
                                 "operator": .string("ORANGE"), "technology": .string("5G"),
                                 "frequency": .string("3500"), "validationCount": .number(4)])]),
                post("halo-coverage", by: 5, minutes: 295, likes: 3, replies: 1, city: "Lyon", area: "Bellecour", kind: "coverage",
                     extra: ["signal": .object(["operator": .string("ORANGE"), "technology": .string("5G"),
                                               "rsrp": .number(-88), "city": .string("Lyon")])]),
                // Un trajet sans position ni tracé. Pas de fond de carte réseau en recette isolée.
                post("halo-drive", by: 4, minutes: 312, likes: 8, replies: 2, kind: "drive_test",
                     extra: ["signal": .null, "placeLabel": .null, "locationPrecision": .string("none"),
                             "session": driveSummary, "metadata": .object(["points": .number(65)])]),
                post("halo-outage", by: 1, minutes: 340, likes: 5, replies: 3, city: "Lyon", area: "Part-Dieu", kind: "outage",
                     extra: ["metadata": .object([
                        "outageAddress": .string("Lyon, Part-Dieu"), "marketCode": .string("FR"), "operatorKey": .string("BOUYGUES"),
                        "outageState": .string("reported"), "outageSeverity": .string("degraded"),
                        "outageAffectsData": .bool(true), "outageAffectsVoice": .bool(false), "outageAffectsSms": .bool(true),
                        "outageTechnologies": .string("4G,5G"), "outageBands": .string("b3,n78"), "outageConfirmCount": .number(3)
                     ])]),
                post("halo-partial", by: 2, minutes: 354, likes: 2, replies: 1, city: "Québec", area: "Limoilou", kind: "outage",
                     extra: ["metadata": .object([
                        "operator": .string("TELUS"), "marketCode": .string("CA"), "outageState": .string("confirmed"),
                        "outageSeverity": .string("down"), "outageAffectsData": .bool(true), "outageConfirmCount": .number(7)
                     ])]),
                post("halo-rating", by: 0, minutes: 390, likes: 7, replies: 2, city: "Montréal", area: "Le Plateau", kind: "rating",
                     extra: ["metadata": .object(["marketCode": .string("CA"), "points": .number(25)]),
                             "signal": .object(["operator": .string("BELL"), "technology": .string("4G"),
                                 "city": .string(text("Montréal", "Montreal")), "ratingStars": .number(4),
                                 "frequency": .string("2100"), "rsrp": .number(-98), "ratingTrend": .string("improved")])]),
                post("halo-unrated", by: 2, minutes: 407, likes: 2, replies: 0, city: "Québec", area: "Québec", kind: "rating",
                     extra: ["signal": .object(["operator": .string("TELUS"), "city": .string("Québec")])]),
                post("halo-experience", by: 1, minutes: 452, likes: 6, replies: 1, kind: "experience",
                     extra: ["signal": .null, "placeLabel": .null, "metadata": .object([
                        "marketCode": .string("CA"), "points": .number(25), "experience": .object([
                            "connectionType": .string("cellular"), "technology": .string("4G"), "operatorKey": .string("BELL"),
                            "highlights": .object(["videoMaxQuality": .string("1080p"), "pageMedianMs": .number(804),
                                "gameMedianMs": .number(42), "gameProbeMethod": .string("http_round_trip"),
                                "uploadPhotoMs": .number(1350)])
                        ])
                     ])])
            ]
        }
        if tab == .photos, scenario == "states" {
            items.insert(post("halo-clip", by: 3, minutes: 3, likes: 1, replies: 0, video: true), at: 0)
        }

        let stories: [JSONValue] = (0..<(scenario == "field" ? 0 : 5)).map { index in
            .object([
                "id": .string("halo-story-\(index)"), "author": author(index, story: true),
                "mediaKind": .string("text"), "text": .string(captions[index % captions.count]),
                "visibility": .string("public"), "status": .string("active"),
                "createdAt": .number(now - 3600), "durationSeconds": .number(15),
                "viewedByMe": .bool(index == 4), "isMine": .bool(false)
            ])
        }
        let payload = JSONValue.object(["items": .array(items), "stories": .array(stories)])
        guard let data = try? JSONEncoder.signalQuest.encode(payload),
              let page = try? JSONDecoder.signalQuest.decode(SocialFeedPage.self, from: data),
              page.items.count == items.count, page.stories.count == stories.count else { return nil }
        if scenario == "premium" || scenario == "field" {
            guard case .measures? = page.items.first?.author.spotlight?.banner else { return nil }
        }
        if scenario == "field" {
            guard page.items.first?.signal?.mapPoints.count == 7, page.items.first?.session != nil,
                  page.items[1].signal?.detailsHidden == true else { return nil }
        }
        // Les champs facultatifs sont décodés de façon tolérante. Un sondage ou
        // un trajet illisible ne doit pas compter comme couvert dans la matrice.
        if scenario == "matrix" {
            let cards = Dictionary(uniqueKeysWithValues: page.items.map { ($0.id, $0) })
            guard cards["halo-long"]?.imageAttachments.count == 2,
                  cards["halo-mixed"]?.imageAttachments.count == 1,
                  cards["halo-test-photo"]?.signal?.downloadMbps == 198,
                  cards["halo-repost"]?.repostedBy != nil,
                  cards["halo-quote"]?.quote?.openablePostId == "halo-note",
                  cards["halo-poll"]?.poll?.options.count == 3,
                  cards["halo-site-photo"]?.targetType == "custom_site",
                  cards["halo-drive"]?.session?.series.count == 2,
                  let item = cards["halo-experience"], let experience = FeedExperience(item: item),
                  !experience.highlights.isEmpty else { return nil }
        }
        guard tab == .photos else { return page }
        return SocialFeedPage(items: page.items.filter { !$0.attachments.isEmpty },
                              nextCursor: nil, stories: page.stories, trendingHashtags: [],
                              suggestedUsers: [], requestId: nil)
    }

    private static var driveSummary: JSONValue {
        .object([
            "id": .string("halo-ride"), "source": .string("drive_test"), "distanceMeters": .number(12450),
            "durationSeconds": .number(1376), "logicalPoints": .number(864), "analysisStatus": .string("ready"),
            "analysis": .object(["series": .array([
                .object(["seriesKey": .string("a"), "operatorKey": .string("ORANGE"), "score": .number(86),
                         "headlineCode": .string("OK"), "holes": .number(0), "pct5g": .number(55),
                         "coveragePct": .number(98), "goodSignalPct": .number(67)]),
                .object(["seriesKey": .string("b"), "operatorKey": .string("SFR"), "score": .number(64),
                         "headlineCode": .string("WITH_HOLES"), "holes": .number(2), "pct5g": .number(18),
                         "coveragePct": .number(82), "goodSignalPct": .number(36)])
            ])]),
            "speedtests": .object(["count": .number(42), "downloadMedianMbps": .number(284), "uploadMedianMbps": .number(32),
                                   "total": .number(42)]),
            "annotations": .array([.object(["type": .string("tunnel"), "count": .number(1)])])
        ])
    }
}

extension DriveTestSpeedtestPage {
    /// 42 tests de démonstration, dont un au détail privé et un sans latence.
    static func demo(page: Int, total: Int = 42) -> DriveTestSpeedtestPage {
        let start = Date(timeIntervalSince1970: 1_798_377_300)
        let all = (0..<total).map { index in
            let down = [244.0, 298, 312, 1_040, 281, 36, 96, 274, 7.4, 262][index % 10]
            return Item(id: index == 0 ? "demo-a" : "demo-ride-\(index)", measuredAt: start.addingTimeInterval(Double(index) * 34),
                        downloadMbps: down, uploadMbps: down / 6, pingMs: index == 4 ? nil : Double(16 + index % 9), canOpen: index != 6)
        }
        let first = (max(page, 1) - 1) * 20
        return DriveTestSpeedtestPage(total: total, page: page, pageSize: 20, pageCount: (total + 19) / 20,
                                      items: Array(all.dropFirst(first).prefix(20)))
    }
}
#endif
