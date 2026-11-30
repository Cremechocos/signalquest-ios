import XCTest
@testable import SignalQuest

/// IOS-102 (OP-DECL-1 lot 2, choix d'Alexandre du 30/11 « Fiche + Mes déclarations ») : la fiche
/// lit `communityOperators` et « Mes identifications » liste les déclarations du membre.
final class CommunityOperatorsTests: XCTestCase {

    private func core(_ community: String?) throws -> AntennaCoreDetails {
        let field = community.map { #", "communityOperators": \#($0)"# } ?? ""
        let json = """
        {
          "antenna": {
            "id": "900001", "supId": "900001", "anfrCode": "0690000001", "lat": 45.76, "lng": 4.83,
            "operators": ["ORANGE"], "technologies": ["4G"], "azimuts": [40]\(field)
          }
        }
        """
        return try XCTUnwrap(try JSONDecoder.signalQuest.decode(AntennaDetails.self, from: Data(json.utf8)).core)
    }

    func testTheSheetReadsTheCommunityOperators() throws {
        let decoded = try core("""
        [ { "id": "cm1", "operator": "sfr", "source": "radio", "declaredAt": "2026-11-26T10:00:00.000Z",
            "nodes": [{ "tech": "4G", "enb": "1044071" }, { "tech": "5G", "gnb": 2051 }, { "tech": "4G" }],
            "zoneBlanche": null },
          { "id": "cm2", "operator": "FREE", "source": "moderator", "declaredAt": "2026-11-27T08:00:00Z",
            "nodes": [], "zoneBlanche": { "leader": "ORANGE" } },
          { "id": "cm3", "operator": "SFR", "nodes": [] },
          { "id": "cm4", "nodes": [] },
          { "id": "cm5", "operator": "BOUYGUES", "zoneBlanche": { "leader": null } } ]
        """).communityOperators
        XCTAssertEqual(decoded.map(\.operatorKey), ["SFR", "FREE", "BOUYGUES"],
                       "clé en majuscules, doublon et élément sans opérateur écartés")
        let sfr = decoded[0]
        XCTAssertEqual(sfr.id, "cm1")
        XCTAssertNotNil(sfr.declaredAt)
        XCTAssertEqual(sfr.nodes, [OperatorDeclarationNode(tech: "4G", enb: "1044071"), OperatorDeclarationNode(tech: "5G", gnb: "2051")],
                       "un nœud sans identifiant n'est pas affiché")
        XCTAssertFalse(sfr.isZoneBlanche)
        XCTAssertTrue(decoded[1].isZoneBlanche)
        XCTAssertEqual(decoded[1].zoneBlancheLeader, "ORANGE")
        XCTAssertTrue(decoded[2].isZoneBlanche)
        XCTAssertNil(decoded[2].zoneBlancheLeader)
    }

    func testNoDeclarationMeansNoRow() throws {
        XCTAssertEqual(try core(nil).communityOperators, [], "serveur antérieur")
        XCTAssertEqual(try core("[]").communityOperators, [])
        XCTAssertEqual(try core("null").communityOperators, [])
        XCTAssertEqual(try core(#""SFR""#).communityOperators, [], "forme inattendue : la fiche reste lisible")
    }

    func testTheRowSaysCommunityReportedNeverOfficial() {
        let plain = CommunityOperator(id: "a", operatorKey: "SFR")
        XCTAssertEqual(CommunityOperatorRow.badge(plain, leaderLabel: nil), "Déclaré par la communauté")
        let zbOrange = CommunityOperator(id: "b", operatorKey: "SFR", isZoneBlanche: true, zoneBlancheLeader: "ORANGE")
        XCTAssertEqual(CommunityOperatorRow.badge(zbOrange, leaderLabel: "Orange"),
                       "Zone blanche · antennes d’Orange · Déclaré par la communauté")
        XCTAssertEqual(CommunityOperatorRow.badge(zbOrange, leaderLabel: "Bouygues Telecom"),
                       "Zone blanche · antennes de Bouygues Telecom · Déclaré par la communauté")
        let zbNoLeader = CommunityOperator(id: "c", operatorKey: "SFR", isZoneBlanche: true)
        XCTAssertEqual(CommunityOperatorRow.badge(zbNoLeader, leaderLabel: nil), "Zone blanche · Déclaré par la communauté")

        XCTAssertEqual(CommunityOperatorRow.nodeLine(OperatorDeclarationNode(tech: "4G", enb: "1044071"), declaredAt: nil),
                       "Nœud 4G eNB 1044071")
        let line = CommunityOperatorRow.nodeLine(OperatorDeclarationNode(tech: "5G", gnb: "2051"), declaredAt: Date(timeIntervalSince1970: 1_795_000_000))
        XCTAssertTrue(line.hasPrefix("Nœud 5G gNB 2051 · déclaré le "), line)
    }

    func testMyDeclarationsAreDecodedLineByLine() throws {
        let json = """
        { "declarations": [
          { "id": "d1", "siteId": "900001", "commune": "Lyon", "operator": "sfr", "source": "radio", "status": "active",
            "declaredAt": "2026-11-30T09:00:00.000Z", "reviewedAt": null, "nodes": [{ "tech": "4G", "enb": "812777" }] },
          { "id": "d2", "siteId": "24763", "commune": null, "operator": "FREE", "status": "rejected",
            "declaredAt": "2026-11-20T09:00:00Z", "reviewedAt": "2026-11-21T09:00:00Z", "nodes": [] },
          { "id": "d3", "siteId": "1", "operator": "ORANGE", "status": "superseded_official" },
          { "id": "d4", "siteId": "2", "operator": "SFR", "status": "withdrawn" },
          { "id": "d5", "siteId": "3", "operator": "SFR", "status": "archived" },
          { "id": "d6", "operator": "SFR", "status": "active" } ] }
        """
        let rows = try JSONDecoder.signalQuest.decode(MyOperatorDeclarationsResponse.self, from: Data(json.utf8)).declarations
        XCTAssertEqual(rows.map(\.id), ["d1", "d2", "d3", "d4", "d5"], "une ligne sans support est ignorée, pas la liste")
        XCTAssertEqual(rows.map(\.status), [.active, .rejected, .supersededOfficial, .withdrawn, .unknown])
        XCTAssertEqual(rows[0].operatorKey, "SFR")
        XCTAssertEqual(MyOperatorDeclarationText.siteLine(rows[0]), "Support 900001 · Lyon")
        XCTAssertEqual(MyOperatorDeclarationText.siteLine(rows[1]), "Support 24763")
        XCTAssertEqual(MyOperatorDeclarationText.nodesLine(rows[0]), "4G · eNB 812777")
        XCTAssertNil(MyOperatorDeclarationText.nodesLine(rows[1]))
        XCTAssertTrue(MyOperatorDeclarationText.statusLine(rows[0]).hasPrefix("Active · déclarée le "))
        let rejected = MyOperatorDeclarationText.statusLine(rows[1])
        XCTAssertTrue(rejected.hasPrefix("Rejetée par la modération · déclarée le "), rejected)
        XCTAssertTrue(rejected.contains(" · relue le "), rejected)
        XCTAssertEqual(MyOperatorDeclarationText.statusLine(rows[2]), "Inscrite officiellement")
        XCTAssertEqual(MyOperatorDeclarationText.statusLine(rows[3]), "Retirée")
        XCTAssertEqual(MyOperatorDeclarationText.statusLine(rows[4]), "", "statut inconnu : rien d'inventé")
    }

    @MainActor
    func testWithdrawingADeclarationRereadsTheList() async {
        let active = MyOperatorDeclaration(id: "d1", siteId: "900001", operatorKey: "SFR", status: .active)
        let service = DeclarationsService()
        service.lists = [.success([active]), .success([MyOperatorDeclaration(id: "d1", siteId: "900001", operatorKey: "SFR", status: .withdrawn)])]
        service.withdrawals = [.success(true)]
        let model = MyIdentificationsViewModel(service: service)
        await model.loadDeclarations()
        XCTAssertEqual(model.declarations.map(\.status), [.active])

        await model.withdrawDeclaration(active)
        XCTAssertEqual(service.withdrawn, ["900001/d1"], "DELETE avec le siteId servi tel quel")
        XCTAssertEqual(model.toast, "SFR est retiré de ce support.")
        XCTAssertEqual(model.declarations.map(\.status), [.withdrawn], "la liste est relue")
        XCTAssertNil(model.withdrawingDeclarationId)
    }

    @MainActor
    func testAWithdrawalThatNoLongerAppliesOrFailsSaysSo() async {
        let active = MyOperatorDeclaration(id: "d1", siteId: "900001", operatorKey: "SFR", status: .active)
        let service = DeclarationsService()
        service.lists = [.success([active]), .success([active]), .failure(APIError.transport("offline"))]
        service.withdrawals = [.success(false), .failure(APIError.transport("offline"))]
        let model = MyIdentificationsViewModel(service: service)
        await model.loadDeclarations()

        await model.withdrawDeclaration(active)
        XCTAssertEqual(model.toast, "Cette déclaration n’est plus active.", "404 : plus active ou pas à lui")

        await model.withdrawDeclaration(active)
        XCTAssertEqual(model.toast, "Le retrait n’a pas abouti. Réessaie.")
        XCTAssertEqual(model.declarations, [active], "un échec ne fait pas disparaître la ligne")

        await model.loadDeclarations()
        XCTAssertTrue(model.declarationsUnavailable)
        XCTAssertEqual(model.declarations, [active], "une relecture ratée garde la liste reçue")
    }
}

private final class DeclarationsService: IdentifyServicing, @unchecked Sendable {
    var lists: [Result<[MyOperatorDeclaration], Error>] = []
    var withdrawals: [Result<Bool, Error>] = []
    private(set) var withdrawn: [String] = []

    func myOperatorDeclarations() async throws -> [MyOperatorDeclaration] { try lists.removeFirst().get() }

    func withdrawOperatorDeclaration(siteId: String, id: String) async throws -> Bool {
        withdrawn.append("\(siteId)/\(id)")
        return try withdrawals.removeFirst().get()
    }

    func identify(_ request: IdentifyDirectRequest) async throws -> IdentifyResult { throw APIError.cancelled }
    func mine(includeRelated: Bool) async throws -> [MyIdentification] { [] }
    func withdraw(siteId: String, enb: String?, gnb: String?, pci: String?, cellId: String?, ci: String?, tech: String?, reason: String?) async throws -> WithdrawResult { throw APIError.cancelled }
    func delete(siteId: String, enb: String?, gnb: String?, pci: String?, cellId: String?, ci: String?, tech: String?, reason: String?) async throws -> DeleteResult { throw APIError.cancelled }
    func editSite(fromSiteId: String, toSiteId: String, enb: String?, gnb: String?, reason: String?) async throws -> EditSiteResult { throw APIError.cancelled }
    func editSectors(siteId: String, enb: String?, gnb: String?, pci: String?, cellId: String?, ci: String?, tech: String?, operatorName: String, marketCode: String?, sectors: [Int]) async throws -> EditSectorsResult { throw APIError.cancelled }
}
