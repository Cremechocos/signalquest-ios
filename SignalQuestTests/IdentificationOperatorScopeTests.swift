import XCTest
@testable import SignalQuest

/// RID-1 / RID-7 : le déplacement et l'adoption visent le dossier d'UN opérateur, et « Corriger »
/// retrouve le bon dossier quand deux opérateurs portent le même numéro sur un support.
@MainActor
final class IdentificationOperatorScopeTests: XCTestCase {
    private static func mockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    private static func requestBody(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            result.append(buffer, count: count)
        }
        return result
    }

    private func sentBodies(_ call: (IdentifyService) async throws -> Void) async throws -> [String: Any] {
        let client = APIClient(
            config: .test,
            credentials: CredentialStore(tokenStore: InMemoryTokenStore()),
            session: Self.mockSession()
        )
        var body: [String: Any] = [:]
        MockURLProtocol.requestHandler = { request in
            if let data = Self.requestBody(request) {
                body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"success":true,"moved":1,"toSiteId":"2"}"#.utf8))
        }
        try await call(IdentifyService(api: client))
        return body
    }

    func testEditSiteSendsTheOperator() async throws {
        let body = try await sentBodies { service in
            _ = try await service.editSite(fromSiteId: "1", toSiteId: "2", enb: "12345", gnb: nil, reason: nil, operatorName: "BOUYGUES")
        }
        XCTAssertEqual(body["operator"] as? String, "BOUYGUES")
        XCTAssertEqual(body["enb"] as? String, "12345")
    }

    func testEditSiteWithoutOperatorKeepsTheOldBody() async throws {
        let body = try await sentBodies { service in
            _ = try await service.editSite(fromSiteId: "1", toSiteId: "2", enb: "12345", gnb: nil, reason: nil, operatorName: "  ")
        }
        XCTAssertNil(body["operator"], "opérateur vide : le champ n'est pas envoyé")
    }

    func testAdoptConsensusSendsTheOperator() async throws {
        let body = try await sentBodies { service in
            _ = try await service.adoptConsensus(fromSiteId: "1", toSiteId: "2", enb: "12345", gnb: nil, operatorName: "SFR")
        }
        XCTAssertEqual(body["operator"] as? String, "SFR")
        XCTAssertEqual(body["adoptConsensus"] as? Bool, true)
    }

    private func line(_ json: String) throws -> MyIdentification {
        try JSONDecoder.signalQuest.decode(MyIdentification.self, from: Data(json.utf8))
    }

    private func twoOperators() throws -> [MyIdentification] {
        try ["SFR", "BOUYGUES"].enumerated().map { index, op in
            try line(#"{"id":"n\#(index)","siteId":"799050","type":"enb","enb":"608665","tech":"4G","operator":"\#(op)","marketCode":"FR"}"#)
        }
    }

    func testSharedSupportGivesOneTargetPerOperator() throws {
        let targets = SiteIdentificationsModel.targets(siteId: "799050", in: try twoOperators())
        XCTAssertEqual(targets.count, 2)
        XCTAssertEqual(Set(targets.compactMap(\.operatorName)), ["SFR", "BOUYGUES"])
    }

    func testMatchPicksTheFolderOfTheTargetOperator() throws {
        let items = try twoOperators()
        let target = IdentificationCorrectionTarget(siteId: "799050", kind: .enb, node: "608665", operatorName: "bouygues")
        let match = IdentificationCorrectionModel.match(target, in: items)
        XCTAssertEqual(match?.node.operatorName, "BOUYGUES")
        let any = IdentificationCorrectionTarget(siteId: "799050", kind: .enb, node: "608665")
        XCTAssertNotNil(IdentificationCorrectionModel.match(any, in: items), "sans opérateur : le premier dossier, comme avant")
        let stranger = IdentificationCorrectionTarget(siteId: "799050", kind: .enb, node: "608665", operatorName: "FREE")
        XCTAssertNil(IdentificationCorrectionModel.match(stranger, in: items), "deux dossiers, aucun de cet opérateur")
    }

    /// Un seul dossier sur ce support : il reste corrigeable même si son opérateur s'écrit autrement
    /// que celui du réseau observé.
    func testASingleFolderIsFoundWhateverItsOperatorName() throws {
        let only = try line(#"{"id":"n0","siteId":"41","type":"enb","enb":"700","tech":"4G","operator":"VIRGIN PLUS","marketCode":"CA"}"#)
        let target = IdentificationCorrectionTarget(siteId: "41", kind: .enb, node: "700", operatorName: "BELL")
        XCTAssertEqual(IdentificationCorrectionModel.match(target, in: [only])?.node.operatorName, "VIRGIN PLUS")
    }
}
