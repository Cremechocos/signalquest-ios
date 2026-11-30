import XCTest
@testable import SignalQuest

/// OP-DECL-1 lot 2 : « Le déclarer ? » quand identify/direct refuse un relevé dont l'opérateur
/// manque au support (contrat docs/operator-declaration-contract.md §3, servi le 25/11).
@MainActor
final class OperatorDeclarationTests: XCTestCase {

    override func tearDown() {
        DeclarationURLProtocol.reset()
        super.tearDown()
    }

    // MARK: Lecture des refus

    func testOnlyADeclarableRefusalOffersADeclaration() {
        XCTAssertEqual(
            OperatorDeclarationOffer(refusalBody: Data(#"{"code":"IDENTIFY_OPERATOR_MISMATCH","declarable":true,"declarableOperator":"sfr"}"#.utf8)),
            OperatorDeclarationOffer(operatorKey: "SFR")
        )
        XCTAssertNil(OperatorDeclarationOffer(refusalBody: Data(#"{"declarable":false,"declarableOperator":"SFR"}"#.utf8)))
        XCTAssertNil(OperatorDeclarationOffer(refusalBody: Data(#"{"code":"IDENTIFY_OPERATOR_MISMATCH"}"#.utf8)), "ancien serveur")
        XCTAssertNil(OperatorDeclarationOffer(refusalBody: Data(#"{"declarable":true,"declarableOperator":" "}"#.utf8)))
        XCTAssertNil(OperatorDeclarationOffer(refusalBody: Data("<html>".utf8)))
    }

    func testProofRefusalsAreNamedAndANewReasonKeepsTheTitleAlone() {
        func reason(_ value: String) -> OperatorDeclarationRefusal? {
            OperatorDeclarationRefusal(proofRefusalBody: Data(#"{"code":"DECLARATION_PROOF_INVALID","reason":"\#(value)"}"#.utf8))
        }
        XCTAssertEqual(reason("PLMN_MISMATCH"), .plmnMismatch)
        XCTAssertEqual(reason("ROAMING"), .roaming)
        XCTAssertEqual(reason("NODE_NOT_ON_SITE"), .nodeNotOnSite)
        XCTAssertEqual(reason("TOO_FAR"), .tooFar)
        XCTAssertEqual(reason("POSITION_MISSING"), .positionMissing)
        XCTAssertEqual(reason("SITE_UNAVAILABLE"), .siteUnavailable)
        XCTAssertEqual(reason("SOMETHING_NEW"), .unknown)

        let name = "SFR"
        let title = RadioLogIdentifyPicker.refusalMessage(.unknown, operatorName: name)
        XCTAssertEqual(title, String(localized: "\(name) n’a pas pu être déclaré."))
        let roaming = RadioLogIdentifyPicker.refusalMessage(.roaming, operatorName: "SFR")
        XCTAssertTrue(roaming.hasPrefix(title + "\n"))
        XCTAssertGreaterThan(roaming.count, title.count + 10)
    }

    func testTheDeclarationSendsTheSameMeasurementWithTheDeclaredOperator() throws {
        let request = RadioLogIdentifyPicker.request(for: site(), candidate: candidate())
        let identify = try json(IdentifyDirectBody(request))
        let declare = try json(IdentifyDirectBody(request, declaring: "SFR"))
        XCTAssertEqual(identify["operator"] as? String, "BOUYGUES")
        XCTAssertEqual(declare["operator"] as? String, "SFR")
        for key in ["siteId", "enb", "tech", "mobileCountryCode", "mobileNetworkCode", "observedPlmn", "isRoaming", "userLat", "userLng"] {
            XCTAssertNotNil(declare[key], key)
            XCTAssertEqual(declare[key] as? NSObject, identify[key] as? NSObject, key)
        }
        XCTAssertEqual(declare["mobileCountryCode"] as? String, "208")
        XCTAssertEqual(declare["mobileNetworkCode"] as? String, "10")
    }

    // MARK: Service, réponses réelles

    func testA409DeclarableIsReadFromTheRefusedResponse() async throws {
        DeclarationURLProtocol.responses = [(409, #"{"error":"Opérateur différent","code":"IDENTIFY_OPERATOR_MISMATCH","declarable":true,"declarableOperator":"SFR"}"#)]
        let outcome = try await service().identifyOfferingDeclaration(RadioLogIdentifyPicker.request(for: site(), candidate: candidate()))
        XCTAssertEqual(outcome, .declarable(OperatorDeclarationOffer(operatorKey: "SFR")))
        XCTAssertEqual(DeclarationURLProtocol.paths, ["/api/android/map/identify/direct"])
    }

    func testAPlainMismatchStaysAnError() async throws {
        DeclarationURLProtocol.responses = [(409, #"{"error":"Opérateur différent","code":"IDENTIFY_OPERATOR_MISMATCH"}"#)]
        do {
            _ = try await service().identifyOfferingDeclaration(RadioLogIdentifyPicker.request(for: site(), candidate: candidate()))
            XCTFail("un refus sans declarable reste une erreur")
        } catch APIError.http(409, "IDENTIFY_OPERATOR_MISMATCH", _, _, _) {}
    }

    func testTheDeclarationRouteAndItsRefusals() async throws {
        let request = RadioLogIdentifyPicker.request(for: site(), candidate: candidate())
        DeclarationURLProtocol.responses = [
            (201, #"{"success":true,"siteId":"0381522","declaration":{"id":"cm1","operator":"SFR","status":"active"}}"#),
            (409, #"{"error":"Preuve","code":"DECLARATION_PROOF_INVALID","reason":"TOO_FAR"}"#),
            (409, #"{"error":"Déjà","code":"ALREADY_DECLARED","declaration":{"id":"cm1"}}"#),
            (409, #"{"error":"Officiel","code":"OPERATOR_ALREADY_ON_SITE"}"#),
        ]
        let api = service()
        let declared = try await api.declareOperator("SFR", request: request, idempotencyKey: "k1")
        let refused = try await api.declareOperator("SFR", request: request, idempotencyKey: "k2")
        let already = try await api.declareOperator("SFR", request: request, idempotencyKey: "k3")
        let official = try await api.declareOperator("SFR", request: request, idempotencyKey: "k4")
        XCTAssertEqual(declared, .declared(siteId: "0381522"))
        XCTAssertEqual(refused, .refused(.tooFar))
        XCTAssertEqual(already, .alreadyDeclared)
        XCTAssertEqual(official, .refused(.alreadyOnSite))
        XCTAssertEqual(Set(DeclarationURLProtocol.paths), ["/api/sites/0381522/operator-declarations"])
        XCTAssertEqual(DeclarationURLProtocol.idempotencyKeys, ["k1", "k2", "k3", "k4"])
        let body = try XCTUnwrap(DeclarationURLProtocol.bodies.first)
        XCTAssertEqual(body["operator"] as? String, "SFR")
    }

    // MARK: Parcours du sélecteur

    func testADeclarableRefusalAsksInsteadOfFailing() async throws {
        let identify = ScriptedIdentify(outcome: .declarable(OperatorDeclarationOffer(operatorKey: "SFR")))
        let picker = try await loadedPicker(identify)
        let siteId = await picker.submit(site: site())
        XCTAssertNil(siteId)
        XCTAssertNil(picker.errorMessage, "pas d'échec affiché : on propose")
        XCTAssertEqual(picker.declarationPrompt, OperatorDeclarationPrompt(siteId: "0381522", operatorKey: "SFR", operatorName: "SFR"))
    }

    func testDeclaringIdentifiesAndSaysSo() async throws {
        let identify = ScriptedIdentify(outcome: .declarable(OperatorDeclarationOffer(operatorKey: "BOUYGUES")))
        identify.declarations = [.success(.declared(siteId: "0381522"))]
        let picker = try await loadedPicker(identify)
        _ = await picker.submit(site: site())
        let prompt = try XCTUnwrap(picker.declarationPrompt)
        XCTAssertEqual(prompt.operatorName, "Bouygues Telecom")
        let siteId = await picker.declare(prompt)
        XCTAssertEqual(siteId, "0381522")
        XCTAssertNil(picker.declarationPrompt)
        XCTAssertNil(picker.errorMessage)
        XCTAssertNotNil(picker.declarationNotice)
        XCTAssertEqual(identify.declaredOperators, ["BOUYGUES"])
    }

    func testChoosingAnotherAntennaSendsNothing() async throws {
        let identify = ScriptedIdentify(outcome: .declarable(OperatorDeclarationOffer(operatorKey: "SFR")))
        let picker = try await loadedPicker(identify)
        _ = await picker.submit(site: site())
        let prompt = try XCTUnwrap(picker.declarationPrompt)
        picker.dismissDeclaration()
        let siteId = await picker.declare(prompt)
        XCTAssertNil(siteId)
        XCTAssertTrue(identify.declaredOperators.isEmpty)
    }

    func testANetworkCutKeepsTheKeyAndARefusalDoesNot() async throws {
        let identify = ScriptedIdentify(outcome: .declarable(OperatorDeclarationOffer(operatorKey: "SFR")))
        identify.declarations = [
            .failure(APIError.transport("offline")),
            .success(.refused(.roaming)),
            .success(.declared(siteId: "0381522")),
        ]
        let picker = try await loadedPicker(identify)
        let name = "SFR"
        for _ in 0..<3 {
            _ = await picker.submit(site: site())
            _ = await picker.declare(try XCTUnwrap(picker.declarationPrompt))
            if identify.declaredOperators.count == 2 {
                XCTAssertTrue(try XCTUnwrap(picker.errorMessage).contains(String(localized: "\(name) n’a pas pu être déclaré.")))
            }
        }
        XCTAssertEqual(identify.keys.count, 3)
        XCTAssertEqual(identify.keys[0], identify.keys[1], "même clé après une coupure : rien en double")
        XCTAssertNotEqual(identify.keys[1], identify.keys[2], "nouveau geste après un refus")
    }

    func testAlreadyDeclaredRetriesTheIdentificationOnce() async throws {
        let identify = ScriptedIdentify(outcome: .declarable(OperatorDeclarationOffer(operatorKey: "SFR")))
        identify.declarations = [.success(.alreadyDeclared), .success(.alreadyDeclared)]
        identify.retries = [
            .failure(APIError.http(status: 409, code: "IDENTIFY_OPERATOR_MISMATCH", message: "", requestId: nil, retryAfter: nil)),
            .success(try JSONDecoder().decode(IdentifyResult.self, from: Data(#"{"success":true,"siteId":"0381522"}"#.utf8))),
        ]
        let picker = try await loadedPicker(identify)

        _ = await picker.submit(site: site())
        let stale = await picker.declare(try XCTUnwrap(picker.declarationPrompt))
        XCTAssertNil(stale, "le serveur n'a pas encore la déclaration : on le dit, sans boucler")
        XCTAssertNotNil(picker.errorMessage)
        XCTAssertEqual(identify.retryCount, 1)

        _ = await picker.submit(site: site())
        let saved = await picker.declare(try XCTUnwrap(picker.declarationPrompt))
        XCTAssertEqual(saved, "0381522")
        XCTAssertEqual(identify.retryCount, 2)
        XCTAssertNotNil(picker.declarationNotice)
    }

    // MARK: Supports à déclarer (IOS-098)

    func testDeclarableCandidatesAreReadFromBothRoutes() throws {
        let ta = try JSONDecoder.signalQuest.decode(RadioLogTaCandidates.self, from: Data(Self.rankedWithDeclarable.utf8))
        XCTAssertEqual(ta.candidates.map(\.siteId), ["0381522"], "jamais mêlés aux candidats")
        XCTAssertEqual(ta.declarableCandidates, [
            RadioLogDeclarableCandidate(siteId: "813525", declarableOperator: "SFR", identifiedOperators: ["ORANGE"],
                                        label: "Le Fontanil · rue du Moulin", latitude: 45.26, longitude: 5.67, distanceMeters: 420),
        ], "l'élément sans opérateur à déclarer est écarté")

        let quick = try JSONDecoder.signalQuest.decode(RadioLogDeclarableQuickResponse.self, from: Data(#"""
        {"found":true,"siteId":"1014115","declarableCandidates":[
          {"siteId":"813525","operator":"SFR","declarableOperator":"SFR","identifiedOperators":["ORANGE"],
           "address":"12 rue du Moulin","commune":"Le Fontanil","latitude":45.26,"longitude":5.67,"distanceMeters":380},
          {"siteId":"","declarableOperator":"SFR"}]}
        """#.utf8))
        XCTAssertEqual(quick.declarableCandidates.map(\.siteId), ["813525"])
        XCTAssertEqual(quick.declarableCandidates.first?.label, "12 rue du Moulin, Le Fontanil")
        XCTAssertEqual(quick.declarableCandidates.first?.distanceMeters, 380)
    }

    func testBothRoutesAskForDeclarableCandidates() async throws {
        DeclarationURLProtocol.responses = [
            (200, Self.rankedWithDeclarable),
            (200, #"{"found":false,"declarableCandidates":[{"siteId":"813525","declarableOperator":"SFR","identifiedOperators":["ORANGE"]}]}"#),
        ]
        let service = RadioLogsService(api: api())
        let ta = try await service.taCandidates(for: site())
        let quick = try await service.declarableCandidates(for: site())
        XCTAssertEqual(ta.declarableCandidates.map(\.siteId), ["813525"])
        XCTAssertEqual(quick.map(\.siteId), ["813525"])
        XCTAssertTrue(try XCTUnwrap(DeclarationURLProtocol.queries.first).contains("includeDeclarable=1"))
        XCTAssertEqual(DeclarationURLProtocol.paths.last, "/api/android/map/identify/quick")
        XCTAssertEqual(DeclarationURLProtocol.bodies.last?["includeDeclarable"] as? String, "1")
    }

    func testTheServedRankingBringsTheDeclarableSitesWithoutSelectingThem() async throws {
        let response = try JSONDecoder.signalQuest.decode(RadioLogTaCandidates.self, from: Data(Self.rankedWithDeclarable.utf8))
        let picker = RadioLogIdentifyPicker(service: RankedRadioLogs(response: response), identify: ScriptedIdentify(outcome: .identified(try identified())), antennas: NoAntennas())
        await picker.load(for: site())
        XCTAssertEqual(picker.declarables.map(\.siteId), ["813525"])
        XCTAssertEqual(picker.selectedId, "0381522", "aucune présélection d'un support à déclarer")
        XCTAssertFalse(picker.candidates.contains { $0.siteId == "813525" })
    }

    func testWithoutPremiumTheDeclarableSitesComeFromQuick() async throws {
        let declarable = RadioLogDeclarableCandidate(siteId: "813525", declarableOperator: "SFR", identifiedOperators: ["ORANGE"])
        let service = PremiumLockedRadioLogs(declarables: [declarable])
        let picker = RadioLogIdentifyPicker(service: service, identify: ScriptedIdentify(outcome: .identified(try identified())), antennas: NoAntennas())
        await picker.load(for: site())
        XCTAssertEqual(picker.declarables, [declarable])
        XCTAssertEqual(service.declarableCalls.value, 1)
    }

    func testPickingADeclarableSiteProposesWithoutIdentifyingFirst() async throws {
        let identify = ScriptedIdentify(outcome: .identified(try identified()))
        identify.declarations = [.success(.declared(siteId: "813525"))]
        let picker = try await loadedPicker(identify)
        let candidate = RadioLogDeclarableCandidate(siteId: "813525", declarableOperator: "SFR", identifiedOperators: ["ORANGE"])
        picker.offerDeclaration(for: candidate, site: site())
        let prompt = try XCTUnwrap(picker.declarationPrompt)
        XCTAssertEqual(prompt, OperatorDeclarationPrompt(siteId: "813525", operatorKey: "SFR", operatorName: "SFR"))
        XCTAssertEqual(identify.identifyCalls, 0, "rien n'est identifié avant « Déclarer »")
        let siteId = await picker.declare(prompt)
        XCTAssertEqual(siteId, "813525")
        XCTAssertEqual(identify.declaredOperators, ["SFR"])
        XCTAssertEqual(identify.declaredSites, ["813525"])
    }

    // MARK: Aides

    private func loadedPicker(_ identify: ScriptedIdentify) async throws -> RadioLogIdentifyPicker {
        let response = try JSONDecoder.signalQuest.decode(RadioLogTaCandidates.self, from: Data(Self.rankedBody.utf8))
        let picker = RadioLogIdentifyPicker(service: RankedRadioLogs(response: response), identify: identify, antennas: NoAntennas())
        await picker.load(for: site())
        XCTAssertEqual(picker.selectedCandidate?.siteId, "0381522")
        return picker
    }

    private func service() -> IdentifyService {
        IdentifyService(api: api())
    }

    private func api() -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DeclarationURLProtocol.self]
        let credentials = CredentialStore(tokenStore: InMemoryTokenStore())
        try? credentials.setAccessToken("test-token")
        return APIClient(config: .test, credentials: credentials, session: URLSession(configuration: config))
    }

    private func identified() throws -> IdentifyResult {
        try JSONDecoder().decode(IdentifyResult.self, from: Data(#"{"success":true,"siteId":"0381522"}"#.utf8))
    }

    private func json<T: Encodable>(_ value: T) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder.signalQuest.encode(value)) as? [String: Any])
    }

    private func site() -> RadioLogSite {
        RadioLogSite(
            id: "bouygues|208|10|eNB|812777", kind: .enb, node: "812777", operatorName: "Bouygues Telecom",
            rawOperatorName: "Bouygues Telecom", operatorKey: "BOUYGUES", marketCode: "FR", countryCode: "FR",
            isRoaming: false, mcc: "208", mnc: "10", cells: [],
            logCount: 6, firstSeenAt: Date(timeIntervalSince1970: 1_790_000_000),
            lastSeenAt: Date(timeIntervalSince1970: 1_790_050_000), latitude: 45.252, longitude: 5.672, band: 3, earfcn: 1_501
        )
    }

    private func candidate() -> RadioLogCandidate {
        RadioLogCandidate(id: "0381522", siteId: "0381522", latitude: 45.255, longitude: 5.668, operators: ["Orange"],
                          technologies: ["4G"], address: nil, distanceMeters: 300, confidenceScore: nil,
                          isServerHypothesis: false)
    }

    private static let rankedWithDeclarable = #"""
    {"contractVersion":1,"market":"FR","observedPlmn":"20810","nodeKind":"enb","node":"812777","readings":[],
     "readingCounts":{"kept":0,"discarded":0,"near":0,"total":0},"readingsTruncated":false,
     "assessment":"unusable","ranking":"ranked","rankingReason":null,
     "candidates":[
      {"siteId":"0381522","supId":"0381522","confirmable":true,"kind":"official","operatorKey":"ORANGE",
       "label":"Le Fontanil","generations":["4G"],"bands":["B3"],"latitude":45.255,"longitude":5.668,
       "rank":1,"plausible":true,"confidence":"high","score":90,"matchedRings":0,"totalRings":0,"reasons":[]}
     ],
     "declarableCandidates":[
      {"siteId":"813525","supId":"813525","confirmable":false,"kind":"official","operatorKey":"SFR","declarableOperator":"SFR",
       "identifiedOperators":["ORANGE"],"label":"Le Fontanil · rue du Moulin","latitude":45.26,"longitude":5.67,
       "rank":0,"plausible":false,"matchedRings":0,"totalRings":0,"nearestReadingMeters":420,"reasons":[]},
      {"siteId":"999","confirmable":false,"kind":"official","label":"Sans opérateur"}
     ]}
    """#

    private static let rankedBody = #"""
    {"contractVersion":1,"market":"FR","observedPlmn":"20810","nodeKind":"enb","node":"812777","readings":[],
     "readingCounts":{"kept":0,"discarded":0,"near":0,"total":0},"readingsTruncated":false,
     "assessment":"unusable","ranking":"ranked","rankingReason":null,
     "candidates":[
      {"siteId":"0381522","supId":"0381522","confirmable":true,"kind":"official","operatorKey":"ORANGE",
       "label":"Le Fontanil","generations":["4G"],"bands":["B3"],"latitude":45.255,"longitude":5.668,
       "rank":1,"plausible":true,"confidence":"high","score":90,"matchedRings":0,"totalRings":0,"reasons":[]}
     ]}
    """#
}

// MARK: - Doublures

/// identify/direct propose de déclarer ; les déclarations et les nouveaux essais suivent leur script.
private final class ScriptedIdentify: IdentifyServicing, @unchecked Sendable {
    let outcome: IdentifyDirectOutcome
    var declarations: [Result<OperatorDeclarationOutcome, Error>] = []
    var retries: [Result<IdentifyResult, Error>] = []
    private(set) var declaredOperators: [String] = []
    private(set) var declaredSites: [String] = []
    private(set) var keys: [String] = []
    private(set) var retryCount = 0
    private(set) var identifyCalls = 0

    init(outcome: IdentifyDirectOutcome) { self.outcome = outcome }

    func identifyOfferingDeclaration(_ request: IdentifyDirectRequest) async throws -> IdentifyDirectOutcome {
        identifyCalls += 1
        return outcome
    }

    func declareOperator(_ operatorKey: String, request: IdentifyDirectRequest, idempotencyKey: String) async throws -> OperatorDeclarationOutcome {
        declaredOperators.append(operatorKey)
        declaredSites.append(request.siteId)
        keys.append(idempotencyKey)
        return try declarations.removeFirst().get()
    }

    func identify(_ request: IdentifyDirectRequest) async throws -> IdentifyResult {
        retryCount += 1
        return try retries.removeFirst().get()
    }

    func mine(includeRelated: Bool) async throws -> [MyIdentification] { [] }
    func withdraw(siteId: String, enb: String?, gnb: String?, pci: String?, cellId: String?, ci: String?, tech: String?, reason: String?) async throws -> WithdrawResult { throw APIError.cancelled }
    func delete(siteId: String, enb: String?, gnb: String?, pci: String?, cellId: String?, ci: String?, tech: String?, reason: String?) async throws -> DeleteResult { throw APIError.cancelled }
    func editSite(fromSiteId: String, toSiteId: String, enb: String?, gnb: String?, reason: String?) async throws -> EditSiteResult { throw APIError.cancelled }
    func editSectors(siteId: String, enb: String?, gnb: String?, pci: String?, cellId: String?, ci: String?, tech: String?, operatorName: String, marketCode: String?, sectors: [Int]) async throws -> EditSectorsResult { throw APIError.cancelled }
}

private struct RankedRadioLogs: RadioLogsServicing {
    let response: RadioLogTaCandidates
    func cachedSnapshot() -> RadioLogSnapshot { RadioLogSnapshot() }
    func syncStream() -> AsyncStream<RadioLogSyncProgress> { AsyncStream { $0.finish() } }
    func cachedSiteStates() -> [String: RadioLogSiteState] { [:] }
    func cachedSiteProposals() -> [String: RadioLogSiteHypothesis] { [:] }
    func scanStream(sites: [RadioLogSite]) -> AsyncStream<RadioLogScanUpdate> { AsyncStream { $0.finish() } }
    func hypothesis(for site: RadioLogSite) async -> RadioLogSiteHypothesis? { nil }
    func taCandidates(for site: RadioLogSite) async throws -> RadioLogTaCandidates { response }
    func markIdentified(siteKey: String, siteId: String) {}
    func markWithdrawn(siteKey: String) {}
    func purge() async throws {}
    func clearLocalCache() {}
}

/// Compte sans Premium : la route TA répond 403, les supports à déclarer viennent d'identify/quick.
private struct PremiumLockedRadioLogs: RadioLogsServicing {
    let declarables: [RadioLogDeclarableCandidate]
    let declarableCalls = Counter()
    func cachedSnapshot() -> RadioLogSnapshot { RadioLogSnapshot() }
    func syncStream() -> AsyncStream<RadioLogSyncProgress> { AsyncStream { $0.finish() } }
    func cachedSiteStates() -> [String: RadioLogSiteState] { [:] }
    func cachedSiteProposals() -> [String: RadioLogSiteHypothesis] { [:] }
    func scanStream(sites: [RadioLogSite]) -> AsyncStream<RadioLogScanUpdate> { AsyncStream { $0.finish() } }
    func hypothesis(for site: RadioLogSite) async -> RadioLogSiteHypothesis? { nil }
    func taCandidates(for site: RadioLogSite) async throws -> RadioLogTaCandidates {
        throw RadioLogSyncError.premiumRequired("Premium")
    }
    func declarableCandidates(for site: RadioLogSite) async throws -> [RadioLogDeclarableCandidate] {
        declarableCalls.increment()
        return declarables
    }
    func markIdentified(siteKey: String, siteId: String) {}
    func markWithdrawn(siteKey: String) {}
    func purge() async throws {}
    func clearLocalCache() {}
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func increment() { lock.lock(); count += 1; lock.unlock() }
}

private struct NoAntennas: AntennasServicing {
    func list(bbox: BoundingBox) async throws -> [AntennaSite] { [] }
    func list(bbox: BoundingBox, market: String, operatorName: String, technologies: Set<String>) async throws -> [AntennaSite] { [] }
    func list(bbox: BoundingBox, market: String, operatorName: String, technologies: Set<String>, bands: Set<Int>, sharing: Set<String>) async throws -> [AntennaSite] { [] }
    func list(bbox: BoundingBox, market: String, operatorName: String, technologies: Set<String>, bands: Set<Int>, bandMatch: BandMatchMode, sharing: Set<String>) async throws -> [AntennaSite] { [] }
    func details(id: String) async throws -> AntennaDetails { throw APIError.cancelled }
    func details(id: String, market: String, operatorName: String) async throws -> AntennaDetails { throw APIError.cancelled }
    func details(id: String, market: String, operatorName: String, anfrCode: String?) async throws -> AntennaDetails { throw APIError.cancelled }
    func search(query: String) async throws -> [AntennaSite] { [] }
    func quickSearch(query: String, market: String, department: String?) async throws -> [AntennaSite] { [] }
    func listCommunitySites(bbox: BoundingBox, market: String, operatorName: String?) async throws -> [AntennaSite] { [] }
}

/// Sert les réponses dans l'ordre et garde ce que l'app a envoyé.
private final class DeclarationURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var responses: [(Int, String)] = []
    nonisolated(unsafe) static var paths: [String] = []
    nonisolated(unsafe) static var idempotencyKeys: [String] = []
    nonisolated(unsafe) static var bodies: [[String: Any]] = []
    nonisolated(unsafe) static var queries: [String] = []

    static func reset() {
        responses = []
        paths = []
        queries = []
        idempotencyKeys = []
        bodies = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.paths.append(request.url?.path ?? "")
        Self.queries.append(request.url?.query ?? "")
        if let key = request.value(forHTTPHeaderField: "Idempotency-Key") { Self.idempotencyKeys.append(key) }
        if let data = request.httpBody ?? request.httpBodyStream.map(Self.read),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            Self.bodies.append(object)
        }
        let (status, body) = Self.responses.isEmpty ? (500, "{}") : Self.responses.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
