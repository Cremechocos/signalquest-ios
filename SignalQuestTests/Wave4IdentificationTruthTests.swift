import XCTest
@testable import SignalQuest

/// Vague 4 de l'audit : l'écran dit juste (zone vide, réseau du relevé, onglet par défaut,
/// confirmation de secteur après fermeture de la fiche).
@MainActor
final class Wave4IdentificationTruthTests: XCTestCase {
    // MARK: RID-8 : une recherche ratée n'est pas une zone vide

    func testAnEmptyZoneIsOnlyConcludedAfterAnAnswerForThatZone() {
        func empty(visible: Bool = true, loading: Bool = false, error: String? = nil,
                   loaded: String? = "z", region: String = "z") -> Bool {
            RadioLogSiteMapPicker.isEmptyAnswer(
                visibleIsEmpty: visible, isLoading: loading, loadError: error, loadedKey: loaded, regionKey: region
            )
        }
        XCTAssertTrue(empty(), "réponse reçue pour la zone affichée, sans antenne")
        XCTAssertFalse(empty(error: "Réseau indisponible"), "un échec n'est pas une réponse")
        XCTAssertFalse(empty(loaded: nil), "rien n'a encore répondu")
        XCTAssertFalse(empty(region: "autre"), "la carte a bougé depuis la dernière réponse")
        XCTAssertFalse(empty(loading: true))
        XCTAssertFalse(empty(visible: false))
    }

    // MARK: RID-6 : le réseau du relevé

    private func entry(id: String, mccMnc: String, enb: String = "812777") throws -> RadioLogEntry {
        let json = #"{"id":"\#(id)","dedupeKey":"\#(id)","scope":"cap","technology":"LTE","operator":"X","mccMnc":"\#(mccMnc)","enb":"\#(enb)","rsrp":-90,"latitude":45.25,"longitude":5.67,"observedAt":"2026-07-01T08:00:00.000Z","updatedAt":"2026-07-01T08:00:00.000Z"}"#
        return try JSONDecoder.signalQuest.decode(RadioLogEntry.self, from: Data(json.utf8))
    }

    func testTheSameNodeNumberOnAnotherNetworkIsNotThisSite() throws {
        let orange = try entry(id: "o1", mccMnc: "208-01")
        let sfr = try entry(id: "s1", mccMnc: "208-10")
        let sites = RadioLogSiteBuilder.build(from: [orange, sfr])
        XCTAssertEqual(sites.count, 2, "deux réseaux, deux sites")
        let site = try XCTUnwrap(sites.first { $0.mnc == "01" })
        XCTAssertTrue(RadioLogSiteBuilder.isOnNetwork(orange, of: site))
        XCTAssertFalse(RadioLogSiteBuilder.isOnNetwork(sfr, of: site))

        let readings = RadioLogSiteDetailView.readings(
            from: [orange, sfr], kind: .enb, node: "812777", onNetworkOf: site
        )
        XCTAssertEqual(readings.map(\.id), ["o1"])
    }

    // MARK: MAP-3 / RID-4 : l'onglet par défaut ne change plus

    func testTheDefaultTabStaysOnceDecided() {
        var counts = IdentificationReview.Counts()
        counts.priority = 3
        XCTAssertEqual(IdentificationReview.effectiveFilter(chosen: nil, counts: counts, supported: true), .priority)
        XCTAssertEqual(
            IdentificationReview.effectiveFilter(chosen: nil, counts: counts, supported: true, defaultFilter: .all),
            .all, "une page suivante ne bascule pas l'onglet"
        )
        XCTAssertEqual(
            IdentificationReview.effectiveFilter(chosen: .verified, counts: counts, supported: true, defaultFilter: .all),
            .verified, "le choix du membre l'emporte"
        )
    }

    // MARK: RID-9 : fermer la fiche n'annule pas la confirmation

    func testTheConfirmationStillGoesOutWhenTheSheetIsGone() async throws {
        let sent = expectation(description: "confirmation envoyée")
        let service = Wave4ConfirmSpy(sent: sent)
        var model: SectorConfirmModel? = SectorConfirmModel(service: service, sleep: { _ in })
        let target = SectorConfirmTarget(
            id: "t", label: "PCI 215", siteId: "0381522", enb: "610423", gnb: nil, pci: "215", cellId: nil, ci: nil,
            tech: "4G", operatorName: "ORANGE", marketCode: "FR", sectors: [2], status: .operatorRule, own: nil
        )
        model?.start(target) { _ in nil }
        model = nil // la fiche se ferme : plus personne ne tient le modèle
        await fulfillment(of: [sent], timeout: 5)
        XCTAssertEqual(service.callCount, 1)
    }
}

private final class Wave4ConfirmSpy: IdentifyServicing, @unchecked Sendable {
    let sent: XCTestExpectation
    private let lock = NSLock()
    private var calls = 0
    var callCount: Int { lock.withLock { calls } }

    init(sent: XCTestExpectation) { self.sent = sent }

    func confirmSector(siteId: String, enb: String?, gnb: String?, pci: String?, cellId: String?, ci: String?,
                       tech: String?, operatorName: String, marketCode: String?, sectors: [Int]) async throws -> ConfirmSectorResult {
        lock.withLock { calls += 1 }
        sent.fulfill()
        return ConfirmSectorResult(confirmed: 1, sectorStatus: .confirmed, proof: nil)
    }

    func identify(_ request: IdentifyDirectRequest) async throws -> IdentifyResult { throw APIError.cancelled }
    func mine(includeRelated: Bool) async throws -> [MyIdentification] { [] }
    func withdraw(siteId: String, enb: String?, gnb: String?, pci: String?, cellId: String?, ci: String?, tech: String?, reason: String?) async throws -> WithdrawResult { throw APIError.cancelled }
    func delete(siteId: String, enb: String?, gnb: String?, pci: String?, cellId: String?, ci: String?, tech: String?, reason: String?) async throws -> DeleteResult { throw APIError.cancelled }
    func editSite(fromSiteId: String, toSiteId: String, enb: String?, gnb: String?, reason: String?) async throws -> EditSiteResult { throw APIError.cancelled }
    func editSectors(siteId: String, enb: String?, gnb: String?, pci: String?, cellId: String?, ci: String?, tech: String?, operatorName: String, marketCode: String?, sectors: [Int]) async throws -> EditSectorsResult { throw APIError.cancelled }
}
