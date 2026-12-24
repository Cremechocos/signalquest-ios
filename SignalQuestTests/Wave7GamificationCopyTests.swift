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
            // Le serveur traduit lui-même `quests` quand `?locale=en` est demandé.
            if url.query == "locale=en" {
                json = #"{"radar":[],"quests":[{"key":"daily","title":"Daily radar","description":"Record 5 measurements","targetValue":5}]}"#
            } else {
                json = #"{"radar":[],"quests":[{"key":"daily","title":"Radar du jour","description":"Enregistre 5 mesures","targetValue":5}]}"#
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

    func testEnglishAsksForTheTranslatedHomeOnly() async throws {
        let box = Box()
        let home = try await service(box).home(language: "en")
        XCTAssertEqual(box.urls.map(\.path), ["/api/gamification/v2/home"], "plus de lecture de /quests")
        XCTAssertEqual(box.urls.first?.query, "locale=en")
        XCTAssertEqual(home.displayQuests().first?.title, "Daily radar")
        XCTAssertEqual(home.displayQuests().first?.description, "Record 5 measurements")
    }

    func testFrenchReadsTheHomeOnceWithItsLocale() async throws {
        let box = Box()
        let home = try await service(box).home(language: "fr")
        XCTAssertEqual(box.urls.map(\.path), ["/api/gamification/v2/home"])
        XCTAssertEqual(box.urls.first?.query, "locale=fr")
        XCTAssertEqual(home.displayQuests().first?.title, "Radar du jour")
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
