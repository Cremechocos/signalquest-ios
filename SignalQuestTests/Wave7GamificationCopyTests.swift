import XCTest
@testable import SignalQuest

/// Vague 7 : badges et quêtes dans la langue de l'app, accords du bilan de la semaine.
/// Aucun test ne dépend de la langue de l'appareil.
@MainActor
final class Wave7GamificationCopyTests: XCTestCase {
    // MARK: Badges et titres de niveau (FIN-11)

    func testEnglishBadgeNamesAndDescriptionsCoverTheSameBadges() {
        XCTAssertEqual(Set(GamificationCopy.badgeNamesEN.keys), Set(GamificationCopy.badgeDescriptionsEN.keys))
        XCTAssertEqual(GamificationCopy.badgeNamesEN.count, 41)
    }

    func testABadgeIsTranslatedByIdentifierOnlyInEnglish() {
        XCTAssertEqual(GamificationCopy.badgeName(id: "explorer_bronze", served: "Explorateur Débutant", language: "en"),
                       "Novice Explorer")
        XCTAssertEqual(GamificationCopy.badgeName(id: "explorer_bronze", served: "Explorateur Débutant", language: "fr"),
                       "Explorateur Débutant")
        XCTAssertEqual(GamificationCopy.badgeDescription(id: "explorer_bronze", served: "Visiter 5 sites différents", language: "en"),
                       "Visit 5 different sites")
        XCTAssertEqual(GamificationCopy.badgeDescription(id: "explorer_bronze", served: "Visiter 5 sites différents", language: "fr"),
                       "Visiter 5 sites différents")
    }

    func testAnUnknownBadgeKeepsTheServedText() {
        XCTAssertEqual(GamificationCopy.badgeName(id: "badge_de_demain", served: "Badge du futur", language: "en"), "Badge du futur")
        XCTAssertEqual(GamificationCopy.badgeName(id: nil, served: "Sans identifiant", language: "en"), "Sans identifiant")
        XCTAssertNil(GamificationCopy.badgeDescription(id: "badge_de_demain", served: nil, language: "en"))
    }

    func testTheSpeedBadgeUsesTheAppSpeedUnit() throws {
        let text = try XCTUnwrap(GamificationCopy.badgeDescription(id: "speed_demon", served: "x", language: "en"))
        XCTAssertFalse(text.contains("Mbps"))
        XCTAssertTrue(text.contains(SQUnits.throughputUnit(mbps: 500)), text)
    }

    func testLevelTitlesAreReadWithOrWithoutAccents() {
        XCTAssertEqual(GamificationCopy.levelTitle("Éclaireur RF", language: "en"), "RF Scout")
        XCTAssertEqual(GamificationCopy.levelTitle("Eclaireur RF", language: "en"), "RF Scout")
        XCTAssertEqual(GamificationCopy.levelTitle("Legende Terrain", language: "en"), "Field Legend")
        XCTAssertEqual(GamificationCopy.levelTitle("Légende Vivante", language: "en"), "Living Legend")
        XCTAssertEqual(GamificationCopy.levelTitle("Éclaireur RF", language: "fr"), "Éclaireur RF")
        XCTAssertEqual(GamificationCopy.levelTitle("Titre inconnu", language: "en"), "Titre inconnu")
    }

    // MARK: Quêtes (CMC-2)

    func testTheQuestLocaleIsTheAppLanguage() {
        XCTAssertEqual(GamificationV2Service.localeQuery(language: "fr").map(\.value), ["fr"])
        XCTAssertEqual(GamificationV2Service.localeQuery(language: "en").map(\.value), ["en"])
        XCTAssertEqual(GamificationV2Service.localeQuery(language: "en-GB").map(\.value), ["en"])
        XCTAssertEqual(GamificationV2Service.localeQuery(language: "fr-CA").map(\.value), ["fr"])
    }

    func testTranslationsReplaceTextsByKeyAndKeepTheRest() {
        func quest(_ key: String, _ title: String?, _ description: String?) -> GamificationV2Quest {
            GamificationV2Quest(key: key, scopeKey: "2026-12-22", title: title, description: description,
                                cadence: "daily", progressValue: 2, targetValue: 5, status: "active", rewardXp: 10)
        }
        let home = GamificationV2Home(season: nil,
                                      quests: [quest("a", "Radar du jour", "Enregistre 5 mesures"), quest("b", "Seule", "Texte b")],
                                      radar: [quest("a", "Radar du jour", "Enregistre 5 mesures")])
        let translated = home.translated(by: [quest("a", "Daily radar", "Record 5 reliable measurements"), quest("c", "Autre", "Autre")])
        XCTAssertEqual(translated.quests.map(\.title), ["Daily radar", "Seule"])
        XCTAssertEqual(translated.quests.map(\.description), ["Record 5 reliable measurements", "Texte b"])
        XCTAssertEqual(translated.radar.map(\.title), ["Daily radar"])
        XCTAssertEqual(translated.quests.map(\.progressValue), [2, 2], "la progression ne change pas")
        XCTAssertEqual(translated.quests.first?.id, home.quests.first?.id)
        let empty = home.translated(by: [quest("a", "", nil)])
        XCTAssertEqual(empty.quests.first?.title, "Radar du jour", "un texte vide ne remplace rien")
    }

    private final class Box: @unchecked Sendable {
        var urls: [URL] = []
    }

    private func service(_ box: Box) -> GamificationV2Service {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        MockURLProtocol.requestHandler = { request in
            let url = request.url!
            box.urls.append(url)
            let json: String
            if url.path.hasSuffix("/quests") {
                json = #"{"quests":[{"key":"daily","title":"Daily radar","description":"Record 5 measurements"}]}"#
            } else {
                json = #"{"radar":[],"quests":[{"key":"daily","scopeKey":"d","title":"Radar du jour","description":"Enregistre 5 mesures","targetValue":5}]}"#
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            return (response, Data(json.utf8))
        }
        return GamificationV2Service(api: APIClient(config: .test, credentials: CredentialStore(tokenStore: InMemoryTokenStore()),
                                                    session: URLSession(configuration: config)))
    }

    override func tearDown() {
        MockURLProtocol.requestHandler = nil
        super.tearDown()
    }

    func testEnglishAsksForTheTranslatedHomeAndQuests() async throws {
        let box = Box()
        let home = try await service(box).home(language: "en")
        XCTAssertEqual(box.urls.map(\.path), ["/api/gamification/v2/home", "/api/gamification/v2/quests"])
        XCTAssertTrue(box.urls.allSatisfy { $0.query == "locale=en" }, "\(box.urls)")
        XCTAssertEqual(home.displayQuests.first?.title, "Daily radar")
        XCTAssertEqual(home.displayQuests.first?.description, "Record 5 measurements")
    }

    func testFrenchReadsTheHomeOnceWithItsLocale() async throws {
        let box = Box()
        let home = try await service(box).home(language: "fr")
        XCTAssertEqual(box.urls.map(\.path), ["/api/gamification/v2/home"])
        XCTAssertEqual(box.urls.first?.query, "locale=fr")
        XCTAssertEqual(home.displayQuests.first?.title, "Radar du jour")
    }

    // MARK: Bilan de la semaine (CMC-5)

    func testTheWeeklyHeroAgreesWithItsCount() throws {
        typealias Headline = WeeklyRecapStats.RecapHeadline
        for (one, many) in [(Headline.coverage(1), Headline.coverage(2)),
                            (.validations(1), .validations(2)),
                            (.photos(1), .photos(2))] {
            let singular = try XCTUnwrap(one.countCopy)
            let plural = try XCTUnwrap(many.countCopy)
            XCTAssertNotEqual(singular.unit, plural.unit, "\(one)")
            XCTAssertNotEqual(singular.caption, plural.caption, "\(one)")
        }
        XCTAssertEqual(Headline.validations(5).countCopy?.unit, Headline.validations(2).countCopy?.unit)
        XCTAssertNil(Headline.topSpeed(100).countCopy)
        XCTAssertNil(Headline.none.countCopy)
    }
}
