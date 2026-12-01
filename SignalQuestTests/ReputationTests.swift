import XCTest
@testable import SignalQuest

/// Réputation REP-1 sur le profil (GET /api/me/reputation), comme Android `HaloReputation`.
final class ReputationTests: XCTestCase {

    private func reputation(_ json: String) throws -> MyReputation {
        try JSONDecoder.signalQuest.decode(MyReputation.self, from: Data(json.utf8))
    }

    func testTheServedReputationIsReadWholeAndUnknownTiersShowNothing() throws {
        let full = try reputation("""
        {"level":"member","score":4,"counts":{"identifications":3,"photos":1,"outages":0,"bugs":0,"customSites":0},
         "next":{"level":"contributor","missingContributions":6,"eligibleFrom":"2026-12-08T10:00:00.000Z"},
         "capped":{"until":"2027-02-01T09:30:00.000Z","reason":"moderation"},
         "newAccount":{"dailyPosts":{"used":2,"limit":3,"liftsAt":3,"liftedLimit":20},"linksAllowed":false,"linksFrom":"2026-12-05T08:00:00.000Z"},
         "computedAt":"2026-12-01T12:00:00.000Z","requestId":"r1"}
        """)
        XCTAssertEqual(full.level, .member)
        XCTAssertEqual(full.counts, .init(identifications: 3, photos: 1, outages: 0, bugs: 0, customSites: 0))
        XCTAssertEqual(ReputationText.contributionRows(full.counts).map(\.label),
                       ["Identifications actives", "Photos approuvées", "Pannes confirmées", "Bugs résolus", "Sites communautaires"])
        XCTAssertEqual(ReputationText.contributionRows(full.counts).map(\.value), [3, 1, 0, 0, 0])
        XCTAssertEqual(full.next?.level, .contributor)
        XCTAssertEqual(full.next?.missingContributions, 6)
        XCTAssertNotNil(full.next?.eligibleFrom, "date ISO avec millisecondes")
        XCTAssertTrue(full.isCapped)
        XCTAssertNotNil(full.cappedUntil)
        XCTAssertEqual(full.newAccount?.dailyUsed, 2)
        XCTAssertEqual(full.newAccount?.dailyLimit, 3)
        XCTAssertEqual(full.newAccount?.liftedLimit, 20)
        XCTAssertEqual(full.newAccount?.linksAllowed, false)
        XCTAssertNotNil(full.newAccount?.linksFrom)

        let top = try reputation(#"{"level":"trusted","score":140,"next":null,"capped":null,"newAccount":null}"#)
        XCTAssertEqual(top.level, .trusted)
        XCTAssertNil(top.next, "au sommet, pas de palier suivant")
        XCTAssertFalse(top.isCapped)
        XCTAssertNil(top.newAccount, "limites levées : pas de « Tes premiers jours »")
        XCTAssertEqual(top.counts, .init(), "sans compteurs servis : zéro partout, sans erreur")

        let unknown = try reputation(#"{"level":"legend","next":{"level":"mythic","missingContributions":1}}"#)
        XCTAssertNil(unknown.level, "palier inconnu de l'app : aucune pastille")
        XCTAssertNil(unknown.next)
    }

    func testTheNextTierSaysWhatIsMissingAndFromWhen() {
        let from = Date(timeIntervalSince1970: 1_796_000_000)
        let day = from.formatted(.dateTime.day().month(.wide))
        XCTAssertEqual(ReputationText.nextTitle(.init(level: .contributor, missingContributions: 6, eligibleFrom: nil)),
                       "Prochain palier : Contributeur")
        XCTAssertEqual(ReputationText.nextDetail(.init(level: .contributor, missingContributions: 6, eligibleFrom: nil)),
                       "encore 6 contributions")
        XCTAssertEqual(ReputationText.nextDetail(.init(level: .member, missingContributions: 1, eligibleFrom: from)),
                       "encore 1 contribution · à partir du \(day)")
        XCTAssertEqual(ReputationText.nextDetail(.init(level: .trusted, missingContributions: 0, eligibleFrom: from)),
                       "à partir du \(day)", "l'ancienneté seule bloque : jamais « encore 0 contribution »")
        XCTAssertEqual(ReputationText.nextDetail(.init(level: .trusted, missingContributions: 0, eligibleFrom: nil)),
                       "À portée de main")
        XCTAssertEqual(ReputationText.tierLabel(.new), "Nouveau membre")
        XCTAssertEqual(ReputationText.tierLabel(.trusted), "Membre de confiance")
    }

    func testTheCapAndTheFirstDaysLimitsAreSaidPlainly() {
        let until = Date(timeIntervalSince1970: 1_801_000_000)
        XCTAssertNil(ReputationText.capNotice(MyReputation(level: .member)))
        XCTAssertEqual(ReputationText.capNotice(MyReputation(level: .member, isCapped: true)),
                       "Ton palier est plafonné à « Membre » après une décision de modération.")
        XCTAssertEqual(ReputationText.capNotice(MyReputation(level: .member, isCapped: true, cappedUntil: until)),
                       "Ton palier est plafonné à « Membre » jusqu’au \(until.formatted(.dateTime.day().month(.wide))) après une décision de modération.")

        let fresh = MyReputation.NewAccount(dailyUsed: 2, dailyLimit: 3, liftsAt: 3, liftedLimit: 20, linksAllowed: false, linksFrom: until)
        XCTAssertEqual(ReputationText.postsValue(fresh), "2 / 3")
        XCTAssertEqual(ReputationText.postsLift(fresh), "Monte à 20 par jour après 3 contributions")
        XCTAssertEqual(ReputationText.postsLift(.init(dailyUsed: 0, dailyLimit: 3, liftsAt: 1, liftedLimit: 20, linksAllowed: true, linksFrom: nil)),
                       "Monte à 20 par jour après une contribution")
        XCTAssertNil(ReputationText.postsLift(.init(dailyUsed: 4, dailyLimit: 20, liftsAt: 3, liftedLimit: 20, linksAllowed: false, linksFrom: nil)),
                     "limite déjà levée : rien à promettre")
        XCTAssertEqual(ReputationText.linksValue(fresh), "À partir du \(until.formatted(.dateTime.day().month(.wide)))")
        XCTAssertEqual(ReputationText.linksValue(.init(dailyUsed: 0, dailyLimit: 3, liftsAt: nil, liftedLimit: nil, linksAllowed: true, linksFrom: nil)),
                       "Autorisés")
        XCTAssertEqual(ReputationText.linksValue(.init(dailyUsed: 0, dailyLimit: 3, liftsAt: nil, liftedLimit: nil, linksAllowed: false, linksFrom: nil)),
                       "Plus tard")
    }

    func testServiceReadsTheConnectedMembersRoute() async throws {
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try credentials.setAccessToken("test-token")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let client = APIClient(config: .test, credentials: credentials, session: URLSession(configuration: configuration))
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(url.path, "/api/me/reputation")
            let body = #"{"level":"contributor","score":12,"next":{"level":"trusted","missingContributions":88,"eligibleFrom":null},"capped":null,"newAccount":null}"#
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        addTeardownBlock { MockURLProtocol.requestHandler = nil }
        let mine = try await ReputationService(api: client).mine()
        XCTAssertEqual(mine.level, .contributor)
        XCTAssertEqual(mine.next?.missingContributions, 88)
    }
}
