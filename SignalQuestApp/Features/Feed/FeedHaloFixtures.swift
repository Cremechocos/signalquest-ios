#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Démo du fil photo, isolée du compte et de la démo courante. Les JPEG viennent
/// uniquement du serveur éphémère des tests, sans ressource dans l'application.
@MainActor
enum FeedHaloFixtures {
    static func page(for tab: FeedTab) -> SocialFeedPage? {
        let process = ProcessInfo.processInfo
        guard AppEnvironment.usesDemoData, process.arguments.contains("--mock-auth"),
              process.environment["SQ_COMMUNITY_QA"] == "1",
              let raw = process.environment["SQ_COMMUNITY_QA_PORT"],
              let port = UInt16(raw), port > 1023 else { return nil }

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
            return .object([
                "id": .string("halo-author-\(index)"), "name": .string(name),
                "avatarUrl": .string("\(origin)/faces-\(index).jpg")
            ])
        }

        func post(_ id: String, by index: Int, minutes: Int, likes: Int, replies: Int,
                  city: String = "Paris", area: String = "Montmartre", photos: [Int] = [],
                  speed: Double? = nil, body: String) -> JSONValue {
            var signal: [String: JSONValue] = ["city": .string(city)]
            if let speed {
                signal["type"] = .string("speedtest")
                signal["technology"] = .string("5G")
                signal["operator"] = .string("Orange")
                signal["downloadMbps"] = .number(speed)
                signal["uploadMbps"] = .number(64)
                signal["pingMs"] = .number(18)
            }
            let attachments: [JSONValue] = photos.map { n in
                let url = JSONValue.string("\(origin)/photos-\(n).jpg")
                return .object([
                    "id": .string("\(id)-image-\(n)"), "kind": .string("image"),
                    "url": url, "thumbnailUrl": url, "altText": .string(captions[n])
                ])
            }
            return .object([
                "id": .string(id), "sourceId": .string(id), "sourceType": .string("post"),
                "kind": .string(speed == nil ? "post" : "speedtest"), "author": author(index),
                "text": .string(body), "createdAt": .number(now - Double(minutes * 60)),
                "visibility": .string("public"), "status": .string("active"), "isMine": .bool(false),
                "locationPrecision": .string("city"), "placeLabel": .string(area),
                "signal": .object(signal), "attachments": .array(attachments),
                "reactions": .array([.object(["emoji": .string("❤️"), "count": .number(Double(likes)),
                                               "reactedByMe": .bool(false)])]),
                "commentsCount": .number(Double(replies))
            ])
        }

        let items: [JSONValue] = [
            post("halo-photo-1", by: 0, minutes: 8, likes: 38, replies: 6, photos: [0, 2],
                 body: text("Nouvelle antenne sur les toits de Montmartre. Quelqu’un a pu la tester ?",
                            "New antenna over Montmartre. Has anyone tried it yet?")),
            post("halo-test", by: 3, minutes: 19, likes: 21, replies: 3, area: "Abbesses", speed: 412,
                 body: text("Premier test au pied du site. Ça change de la semaine dernière !",
                            "First test at street level. Quite a change since last week!")),
            post("halo-photo-2", by: 5, minutes: 34, likes: 16, replies: 4, photos: [2],
                 body: text("Je suis repassé à pied. Voici le détail des nouveaux panneaux.",
                            "Walked past again. Here’s a closer look at the new panels.")),
            post("halo-note", by: 4, minutes: 48, likes: 12, replies: 9,
                 body: text("Ça y est, j’ai du réseau sur tout le trajet. Plus aucune coupure depuis ce matin.",
                            "I finally have signal the whole way. No dropouts since this morning.")),
            post("halo-photo-3", by: 1, minutes: 63, likes: 61, replies: 11,
                 city: text("Montréal", "Montreal"), area: "Mont Royal", photos: [1],
                 body: text("Même tout en haut du mont Royal, la 5G passe enfin. Et quelle vue !",
                            "Finally getting 5G at the top of Mount Royal. What a view!")),
            post("halo-photo-4", by: 2, minutes: 181, likes: 52, replies: 7,
                 city: text("Lisbonne", "Lisbon"), area: "Alfama", photos: [3],
                 body: text("Une nouvelle antenne entre les toits de l’Alfama. Vous captez mieux aussi ?",
                            "A new site between the rooftops of Alfama. Better signal for you too?"))
        ]
        let stories: [JSONValue] = (0..<5).map { index in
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
        guard tab == .photos else { return page }
        return SocialFeedPage(items: page.items.filter { !$0.imageAttachments.isEmpty },
                              nextCursor: nil, stories: page.stories, trendingHashtags: [],
                              suggestedUsers: [], requestId: nil)
    }
}
#endif
