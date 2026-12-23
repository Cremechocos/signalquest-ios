import XCTest
@testable import SignalQuest

final class MapTileAdmissionTests: XCTestCase {
    private let tile = AndroidMapTile(z: 14, x: 8299, y: 5636)

    func testRealEmptyTileIsAcceptedOnlyForItsRequestedIdentity() throws {
        let body = Data(#"{"tile":{"z":14,"x":8299,"y":5636},"points":[],"clusters":[]}"#.utf8)
        let response = try MapTileAdmission.decode(AndroidCoverageTileResponse.self, from: body, expectedTile: tile)
        XCTAssertTrue(response.points.isEmpty)
        XCTAssertThrowsError(try MapTileAdmission.decode(AndroidCoverageTileResponse.self, from: body,
                                                         expectedTile: AndroidMapTile(z: 14, x: 8300, y: 5636)))
    }

    /// `detail=grid` (N2-3a) sert `clusters: []` et ses cellules dans `grid` : une tuile de grille
    /// non vide était refusée (0 élément brut contre N clusters décodés), d'où « Données
    /// incomplètes » au dézoom. Deux cellules réelles (ORANGE, 9/260/186, 12/11).
    func testNonEmptyGridTileIsAdmitted() throws {
        let grid = AndroidMapTile(z: 9, x: 260, y: 186)
        let body = Data(#"""
        {"tile":{"z":9,"x":260,"y":186},"points":[],"clusters":[],"grid":{"version":1,"projection":"web-mercator","divisions":128,"cells":[
        {"id":"9/260/186:90:92","row":90,"col":92,"groups":[{"tech":"4G","source":"android","count":3,"observedPlmn":null,"mcc":208,"mnc":1,"lat":43.72785,"lng":3.32310,"measuredCount":3,"noServiceCount":0,"avgRsrp":-98,"earliestTimestamp":"2026-06-09T06:00:00.000Z","latestTimestamp":"2026-06-09T06:00:00.000Z"}]},
        {"id":"9/260/186:90:93","row":90,"col":93,"groups":[{"tech":"4G","source":"android","count":8,"observedPlmn":null,"mcc":208,"mnc":1,"lat":43.72840,"lng":3.32389,"measuredCount":8,"noServiceCount":0,"avgRsrp":-99.5,"earliestTimestamp":"2026-06-09T06:00:00.000Z","latestTimestamp":"2026-06-09T06:00:00.000Z"},{"tech":"5G","source":"android","count":4,"observedPlmn":null,"mcc":208,"mnc":1,"lat":43.72786,"lng":3.32415,"measuredCount":4,"noServiceCount":0,"avgRsrp":-95,"earliestTimestamp":"2026-06-09T06:00:00.000Z","latestTimestamp":"2026-06-09T06:00:00.000Z"}]}
        ]},"revision":"d172e305","stats":{"avgRsrp":null,"sampleCount":15,"returnedCount":2,"hasMore":false,"truncated":false,"representation":"grid"},"timestampPrecision":"hour"}
        """#.utf8)
        let response = try MapTileAdmission.decode(AndroidCoverageTileResponse.self, from: body, expectedTile: grid)
        XCTAssertEqual(response.clusters.map(\.tech), ["4G", "4G", "5G"])
        XCTAssertEqual(response.clusters.map(\.count), [3, 8, 4])
        XCTAssertThrowsError(try MapTileAdmission.decode(AndroidCoverageTileResponse.self, from: body,
                                                         expectedTile: AndroidMapTile(z: 9, x: 261, y: 186)))
    }

    func testMissingTileCannotBeFabricatedAsTheWorldTile() {
        let body = Data(#"{"markers":[]}"#.utf8)
        XCTAssertThrowsError(try MapTileAdmission.decode(AndroidCustomSiteTileResponse.self, from: body,
                                                         expectedTile: AndroidMapTile(z: 0, x: 0, y: 0)))
    }

    func testMalformedArraysDoNotBecomeEmptySuccessesThroughLossyDecoders() {
        for json in [
            #"{"tile":{"z":14,"x":8299,"y":5636},"markers":"unavailable"}"#,
            #"{"tile":{"z":14,"x":8299,"y":5636}}"#,
            #"{"tile":{"z":14,"x":8299,"y":5636},"markers":["not a marker"]}"#,
            #"{"tile":{"z":14,"x":8299,"y":5636},"markers":[{}]}"#,
        ] {
            XCTAssertThrowsError(try MapTileAdmission.decode(AndroidCustomSiteTileResponse.self, from: Data(json.utf8), expectedTile: tile))
        }
    }

    func testUnavailableLegacyFlagCannotBeAdmittedAsARealEmptyTile() {
        let body = Data(#"{"tile":{"z":14,"x":8299,"y":5636},"points":[],"clusters":[],"degraded":true}"#.utf8)
        XCTAssertThrowsError(try MapTileAdmission.decode(AndroidCoverageTileResponse.self, from: body, expectedTile: tile)) { error in
            guard case let APIError.http(status, code, _, _, _) = error else { return XCTFail("Expected unavailable state") }
            XCTAssertEqual(status, 503)
            XCTAssertEqual(code, "DATABASE_UNAVAILABLE")
        }
    }

    func testMissingOrInvalidCoordinatesCannotBecomeAZeroCoordinateMarker() {
        for point in [#"{"id":"p"}"#, #"{"id":"p","lat":91,"lng":2}"#, #"{"id":"p","lat":48,"lng":181}"#] {
            let body = Data("{\"tile\":{\"z\":14,\"x\":8299,\"y\":5636},\"markers\":[\(point)]}".utf8)
            XCTAssertThrowsError(try MapTileAdmission.decode(AndroidCustomSiteTileResponse.self, from: body, expectedTile: tile))
        }
    }

    func testValidPointCoordinatesAndMetricsArePreserved() throws {
        let body = Data(#"{"tile":{"z":14,"x":8299,"y":5636},"clusters":[],"markers":[{"id":"m","lat":48.8566,"lng":2.3522,"downloadMbps":123.4}]}"#.utf8)
        let response = try MapTileAdmission.decode(AndroidSpeedtestTileResponse.self, from: body, expectedTile: tile)
        XCTAssertEqual(response.markers.map(\.id), ["m"])
        XCTAssertEqual(response.markers[0].lat, 48.8566)
        XCTAssertEqual(response.markers[0].lng, 2.3522)
        XCTAssertEqual(response.markers[0].downloadMbps, 123.4)
    }
}

/// COMMUNITY-TILES r2 : les sites ajoutés par les membres comptent dans les tuiles d'antennes,
/// et le calque à part ne s'éteint que tuile par tuile, quand le serveur le dit.
@MainActor
final class CommunityInAntennaTilesTests: XCTestCase {
    private static func tileJSON(z: Int, x: Int, y: Int, community: Bool) -> String {
        let root = community ? #","community":{"included":true,"count":2,"validatedCount":1}"# : ""
        let custom = community ? #",{"recordType":"custom_site","id":"cs-1","supId":"cs-1","lat":45.76,"lng":4.83,"name":"Pylône du parc","type":"PYLONE","description":"Près du stade","operatorKey":"ORANGE","operators":["ORANGE"],"technologies":["4G","5G"],"validationStatus":"validated","photoCount":1,"radio":{"enb":"900001","operator":"ORANGE","technology":"LTE"}},{"recordType":"future_kind","id":"x-1","lat":45.7,"lng":4.8}"# : ""
        return #"{"tile":{"z":\#(z),"x":\#(x),"y":\#(y)},"market":"FR","clusters":[{"id":"c1","lat":45.75,"lng":4.84,"count":12,"communityCount":2,"communityValidatedCount":1}],"markers":[{"id":"900002","supId":"900002","lat":45.761,"lng":4.831,"operators":["SFR"],"technologies":["4G"]},{"recordType":"canada_site_proposal","id":"p-1","supId":"p-1","lat":45.762,"lng":4.832}"#
            + custom + "]" + root + "}"
    }

    func testAMergedTileSplitsAntennasFromAddedSitesAndIgnoresUnknownKinds() throws {
        let merged = try JSONDecoder.signalQuest.decode(AndroidAntennaTileResponse.self,
            from: Data(Self.tileJSON(z: 14, x: 8299, y: 5636, community: true).utf8))
        XCTAssertTrue(merged.includesCommunitySites)
        XCTAssertEqual(merged.community?.count, 2)
        XCTAssertEqual(merged.markers.map(\.id), ["900002", "p-1"], "un support, et la proposition canadienne comme avant")
        XCTAssertEqual(merged.customSites.map(\.id), ["cs-1"], "le type inconnu est ignoré")
        XCTAssertEqual(merged.customSites.first?.technologies, ["4G", "5G"])
        XCTAssertEqual(merged.customSites.first?.isValidated, true)
        XCTAssertNil(merged.customSites.first?.createdByDisplayName, "une tuile publique n'expose pas l'auteur")

        // Un serveur d'avant : ni `community`, ni `recordType`. Le calque à part reste.
        let old = try JSONDecoder.signalQuest.decode(AndroidAntennaTileResponse.self,
            from: Data(Self.tileJSON(z: 14, x: 8299, y: 5636, community: false).utf8))
        XCTAssertFalse(old.includesCommunitySites)
        XCTAssertNil(old.community)
        XCTAssertTrue(old.customSites.isEmpty)
    }

    func testTheSeparateLayerStepsAsideOnlyWhereATileCountsTheAddedSites() throws {
        func site(_ id: String) throws -> AndroidCustomSiteMarker {
            try JSONDecoder.signalQuest.decode(AndroidCustomSiteMarker.self, from: Data(#"{"id":"\#(id)","lat":45.7,"lng":4.8}"#.utf8))
        }
        let covered = try AndroidCustomSiteTileResponse.decoded(z: 14, x: 1, y: 1, ids: ["a", "b"])
        let other = try AndroidCustomSiteTileResponse.decoded(z: 14, x: 2, y: 1, ids: ["c"])
        let visible = MapExplorerViewModel.visibleCustomSites(
            merged: [try site("a")], mergedTiles: ["14/1/1"], separate: [covered, other])
        // « b » est dans une tuile qui compte déjà les sites ajoutés (dans une grappe) : pas en double.
        XCTAssertEqual(visible.map(\.id), ["a", "c"])
        XCTAssertEqual(MapExplorerViewModel.visibleCustomSites(merged: [], mergedTiles: [], separate: [covered, other]).map(\.id),
                       ["a", "b", "c"], "sans tuile fusionnée, le calque d'avant")
    }

    func testOutsideTheTilesTheAdvancedFiltersFollowTheContract() throws {
        let fourG = try JSONDecoder.signalQuest.decode(AndroidCustomSiteMarker.self,
            from: Data(#"{"id":"4","lat":45.7,"lng":4.8,"technologies":["4G"]}"#.utf8))
        let both = try JSONDecoder.signalQuest.decode(AndroidCustomSiteMarker.self,
            from: Data(#"{"id":"45","lat":45.7,"lng":4.8,"technologies":["4G","5G"]}"#.utf8))
        let unknown = try JSONDecoder.signalQuest.decode(AndroidCustomSiteMarker.self,
            from: Data(#"{"id":"0","lat":45.7,"lng":4.8}"#.utf8))
        let all = [fourG, both, unknown]
        XCTAssertEqual(MapExplorerViewModel.customSites(all, matchingTechnologies: [], bands: [], sharing: []).count, 3)
        XCTAssertEqual(MapExplorerViewModel.customSites(all, matchingTechnologies: ["5G"], bands: [], sharing: []).map(\.id), ["45"])
        XCTAssertTrue(MapExplorerViewModel.customSites(all, matchingTechnologies: [], bands: [20], sharing: []).isEmpty)
        XCTAssertTrue(MapExplorerViewModel.customSites(all, matchingTechnologies: [], bands: [], sharing: ["shared"]).isEmpty)
    }

    /// #2023 : une fois la fiche chargée, elle décide de l'auteur, absence comprise.
    func testTheSheetDecidesTheAuthorOnceLoaded() throws {
        let marker = try JSONDecoder.signalQuest.decode(AndroidCustomSiteMarker.self,
            from: Data(#"{"id":"cs-1","lat":45.7,"lng":4.8,"createdByDisplayName":"Ancien nom"}"#.utf8))
        func core(_ json: String) throws -> AntennaCoreDetails {
            try JSONDecoder.signalQuest.decode(AntennaCoreDetails.self, from: Data(json.utf8))
        }
        XCTAssertEqual(AntennaDetailSheet.contributionAuthor(core: nil, marker: marker), "Ancien nom", "en attendant la fiche")
        XCTAssertEqual(AntennaDetailSheet.contributionAuthor(
            core: try core(#"{"id":"cs-1","isCustomSite":true,"createdByDisplayName":"camille"}"#), marker: marker), "camille")
        XCTAssertNil(AntennaDetailSheet.contributionAuthor(
            core: try core(#"{"id":"cs-1","isCustomSite":true}"#), marker: marker), "zone privée : la fiche n'en donne pas, le cache non plus")
        XCTAssertNil(AntennaDetailSheet.contributionAuthor(
            core: try core(#"{"id":"cs-1","isCustomSite":true,"createdByDisplayName":"  "}"#), marker: nil))
    }

    func testTheRequestAsksForAddedSitesOnlyWhenTold() async throws {
        CommunityTileURLProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CommunityTileURLProtocol.self]
        let origin = try XCTUnwrap(URL(string: "https://api.example.invalid"))
        let api = APIClient(config: AppConfig(appBaseURL: origin, apiBaseURL: origin, debugLogsEnabled: false),
                            credentials: CredentialStore(tokenStore: InMemoryTokenStore()), session: URLSession(configuration: config))
        let folder = "CommunityTiles-\(UUID())"
        let disk = DiskCache(folderName: folder)
        defer {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            try? FileManager.default.removeItem(at: caches.appendingPathComponent(folder))
        }
        let service = MapSnapshotService(api: api, cache: disk, tileCache: TileCache(disk: disk, memoryTTL: 0, diskTTL: 0))
        let bounds = MapBounds(north: 45.765, south: 45.755, east: 4.84, west: 4.83)

        let merged = try await service.antennaTiles(bounds: bounds, zoom: 14, market: "FR", operatorName: "ALL",
                                                    withAzimuth: true, bands: [], community: .included)
        XCTAssertFalse(merged.isEmpty)
        XCTAssertTrue(merged.allSatisfy(\.includesCommunitySites))
        XCTAssertTrue(CommunityTileURLProtocol.queries.allSatisfy { $0.contains("community=1") }, "\(CommunityTileURLProtocol.queries)")

        CommunityTileURLProtocol.reset()
        let plain = try await service.antennaTiles(bounds: bounds, zoom: 14, market: "FR", operatorName: "ALL",
                                                   withAzimuth: true, bands: [])
        XCTAssertFalse(plain.isEmpty)
        XCTAssertFalse(CommunityTileURLProtocol.queries.contains { $0.contains("community") }, "la requête d'avant, sans paramètre")
        XCTAssertFalse(CommunityTileURLProtocol.queries.contains { $0.contains("operators=") })

        // Plusieurs réseaux : le serveur reçoit la liste, et compte ses groupes sur eux seuls.
        CommunityTileURLProtocol.reset()
        _ = try await service.antennaTiles(bounds: bounds, zoom: 14, market: "FR", operatorName: "ORANGE,SFR",
                                           withAzimuth: true, bands: [])
        XCTAssertFalse(CommunityTileURLProtocol.queries.isEmpty)
        XCTAssertTrue(CommunityTileURLProtocol.queries.allSatisfy {
            $0.contains("operator=ALL") && ($0.removingPercentEncoding ?? $0).contains("operators=ORANGE,SFR")
        }, "\(CommunityTileURLProtocol.queries)")
    }
}

private extension AndroidCustomSiteTileResponse {
    static func decoded(z: Int, x: Int, y: Int, ids: [String]) throws -> AndroidCustomSiteTileResponse {
        let markers = ids.map { #"{"id":"\#($0)","lat":45.7,"lng":4.8}"# }.joined(separator: ",")
        return try JSONDecoder.signalQuest.decode(AndroidCustomSiteTileResponse.self,
            from: Data(#"{"tile":{"z":\#(z),"x":\#(x),"y":\#(y)},"markers":[\#(markers)]}"#.utf8))
    }
}

private final class CommunityTileURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var queries: [String] = []
    static func reset() { queries = [] }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        Self.queries.append(url.query ?? "")
        // Renvoie la tuile demandée, fusionnée seulement si le client l'a demandé.
        let parts = url.path.split(separator: "/").suffix(3).compactMap { Int($0) }
        let community = (url.query ?? "").contains("community=1")
        var json = #"{"tile":{"z":\#(parts[0]),"x":\#(parts[1]),"y":\#(parts[2])},"market":"FR","clusters":[],"markers":[]"#
        if community { json += #","community":{"included":true,"count":0,"validatedCount":0}"# }
        json += "}"
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
