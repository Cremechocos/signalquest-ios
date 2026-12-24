import XCTest
@testable import SignalQuest

/// « Mes identifications » v2 : vecteur `contracts/identify/my-identifications-v2.json`,
/// copié à l'octet depuis le serveur (1e3859bbc, servi par 88d9988dd).
@MainActor
final class MyIdentificationsV2Tests: XCTestCase {
    private func vector() throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("contracts/identify/my-identifications-v2.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func page(_ name: String) throws -> MyIdentificationsPage {
        let examples = try XCTUnwrap(try vector()["examples"] as? [String: Any])
        let raw = try XCTUnwrap(examples[name])
        return try JSONDecoder.signalQuest.decode(MyIdentificationsPage.self, from: JSONSerialization.data(withJSONObject: raw))
    }

    // MARK: Décodage des pages d'exemple

    func testOrphanPageDecodesAsCellsWithoutNode() throws {
        let page = try page("orphanPage")
        let orphan = try XCTUnwrap(page.identifications.first)
        XCTAssertTrue(orphan.orphan)
        XCTAssertNil(page.totals, "Pages suivantes : totals vaut null")
        XCTAssertNil(page.nextCursor)
        XCTAssertEqual(orphan.sectorCheck?.status, .unknown)
        XCTAssertNil(orphan.sectorCheck?.expected)

        // Elle garde son eNB, mais aucune ligne nœud active ne la porte.
        XCTAssertEqual(orphan.enb, "1043648")
        let groups = IdentifiedNodeGroup.group(page.identifications)
        XCTAssertEqual(groups.map(\.kind), [.unassigned])
    }

    func testTruncatedNodeCarriesItsFlagAndAMismatchWithExpectedSector() throws {
        let page = try page("cellsTruncatedNode")
        XCTAssertTrue(page.truncated)
        XCTAssertEqual(page.nextCursor, "eyJwIjoibiJ9")
        let totals = try XCTUnwrap(page.totals)
        XCTAssertEqual(totals.cellRows, 4001)
        XCTAssertEqual(totals.orphanRows, 0)
        XCTAssertEqual(totals.conflicts, 0)

        let node = try XCTUnwrap(page.identifications.first { $0.kind == .enb })
        XCTAssertTrue(node.cellsTruncated)
        XCTAssertEqual(node.conflictStatus, .ok)
        let cell = try XCTUnwrap(page.identifications.first { $0.kind == .cellid })
        XCTAssertEqual(cell.sectorCheck?.status, .mismatch)
        XCTAssertEqual(cell.sectorCheck?.expected, 2)

        let group = try XCTUnwrap(IdentifiedNodeGroup.group(page.identifications).first)
        XCTAssertTrue(group.cellsTruncated)
        XCTAssertEqual(group.cells.count, 1)
    }

    func testRestartAdvisedPageHasNoTotals() throws {
        let page = try page("restartAdvisedPage")
        XCTAssertTrue(page.restartAdvised)
        XCTAssertNil(page.totals)
    }

    /// Un contrôle indisponible ne vaut jamais « aucun conflit ».
    func testUnavailableConflictCheckIsExplicit() throws {
        let page = try page("conflictUnavailablePage")
        XCTAssertEqual(page.checks.conflict, .unavailable)
        XCTAssertEqual(page.checks.sectorCheck, .ok)
        XCTAssertNil(page.totals?.conflicts)
        XCTAssertNil(page.totals?.contested)
        let node = try XCTUnwrap(page.identifications.first)
        XCTAssertTrue(node.conflictCheckUnavailable)
        XCTAssertFalse(node.conflict)
    }

    func testContestedNodeAndCellConflictDecode() throws {
        let example = try XCTUnwrap(try vector()["example"])
        let page = try JSONDecoder.signalQuest.decode(MyIdentificationsPage.self,
                                                     from: JSONSerialization.data(withJSONObject: example))
        let node = try XCTUnwrap(page.identifications.first { $0.kind == .enb })
        XCTAssertEqual(node.contested?.reason, .tie)
        XCTAssertEqual(node.contested?.otherSites.first?.siteId, "2603829")
        XCTAssertEqual(node.contested?.otherSites.first?.validations, 1)
        XCTAssertEqual(page.totals?.contested, 1)
        let mismatch = try XCTUnwrap(page.identifications.first { $0.sectorCheck?.status == .mismatch })
        XCTAssertEqual(mismatch.derivedSector, 2, "derivedSector de l'exemple servi")

        let cell = try JSONDecoder.signalQuest.decode(MyIdentification.self, from: Data("""
        {"id":"c","siteId":"1","type":"cellid","ci":"267173891","cellConflict":{"reason":"pci_mismatch","pci":"42"}}
        """.utf8))
        XCTAssertEqual(cell.cellConflict?.reason, .pciMismatch)
        XCTAssertEqual(cell.cellConflict?.pci, "42")
        let unknown = try JSONDecoder.signalQuest.decode(MyIdentification.self, from: Data("""
        {"id":"c","siteId":"1","type":"cellid","cellConflict":{"reason":"later"},"sectorCheck":{"status":"later"}}
        """.utf8))
        XCTAssertNil(unknown.cellConflict, "Une raison inconnue n'invente pas de phrase")
        XCTAssertNil(unknown.sectorCheck)
    }

    /// `expected` n'existe que pour `mismatch` ; un écart sans secteur attendu n'a rien à proposer.
    func testExpectedSectorOnlyComesWithAMismatch() throws {
        func check(_ json: String) throws -> IdentificationSectorCheck {
            try JSONDecoder.signalQuest.decode(IdentificationSectorCheck.self, from: Data(json.utf8))
        }
        XCTAssertNil(try check(#"{"status":"match","expected":2}"#).expected)
        XCTAssertEqual(try check(#"{"status":"mismatch","expected":0}"#).expected, 0, "SFR en base 0")
        XCTAssertEqual(try check(#"{"status":"mismatch","expected":null}"#).status, .unknown)
    }

    /// Sans `checks`, rien n'est conclu ; plusieurs pages gardent le pire état.
    func testMissingChecksAreUnavailableAndMergeKeepsTheWorst() throws {
        let page = try JSONDecoder.signalQuest.decode(MyIdentificationsPage.self, from: Data(#"{"identifications":[]}"#.utf8))
        XCTAssertEqual(page.checks, .unavailable)
        XCTAssertFalse(page.truncated)
        let ok = IdentificationChecks(conflict: .ok, cellConflict: .ok, sectorCheck: .ok)
        let merged = ok.merged(with: IdentificationChecks(conflict: .ok, cellConflict: .unavailable, sectorCheck: .ok))
        XCTAssertEqual(merged.cellConflict, .unavailable)
        XCTAssertEqual(merged.conflict, .ok)
    }

    /// L'ordre du serveur (createdAt décroissant) est gardé : pas de retri sur
    /// lastValidated, qui ferait sauter les nœuds pendant le défilement.
    func testGroupsKeepServerOrder() throws {
        let items = try JSONDecoder.signalQuest.decode([MyIdentification].self, from: Data("""
        [{"id":"a","siteId":"1","type":"enb","enb":"2","lastValidated":"2026-10-01T00:00:00.000Z"},
         {"id":"b","siteId":"1","type":"enb","enb":"1","lastValidated":"2026-10-27T00:00:00.000Z"}]
        """.utf8))
        XCTAssertEqual(IdentifiedNodeGroup.group(items).map(\.nodeValue), ["2", "1"])
    }

    /// Un nœud est (support, opérateur, eNB) comme côté serveur : le même numéro chez deux
    /// opérateurs n'en cache plus un, et chaque cellule reste avec le sien. Une page sert
    /// ses nœuds puis leurs cellules : l'ordre des nœuds reste celui du serveur.
    func testSameNodeNumberOnTwoOperatorsMakesTwoNodes() throws {
        let items = try JSONDecoder.signalQuest.decode([MyIdentification].self, from: Data("""
        [{"id":"n1","siteId":"7","operator":"ORANGE","type":"enb","enb":"81234"},
         {"id":"n2","siteId":"9","operator":"SFR","type":"enb","enb":"81234"},
         {"id":"c1","siteId":"9","operator":"SFR","type":"pci","enb":"81234","pciValue":"214","sectors":[2]},
         {"id":"c2","siteId":"7","operator":"ORANGE","type":"pci","enb":"81234","pciValue":"11","sectors":[1]}]
        """.utf8))
        let groups = IdentifiedNodeGroup.group(items)
        XCTAssertEqual(groups.map(\.representative.id), ["n1", "n2"])
        XCTAssertEqual(groups.map { $0.cells.map(\.source.id) }, [["c2"], ["c1"]])
    }

    // MARK: Pagination

    func testPagesAppendKeepFirstTotalsAndRestartOnInvalidCursor() async throws {
        let service = PagedIdentifyService()
        let first = try page("cellsTruncatedNode")
        let next = try page("restartAdvisedPage")
        service.pages = [nil: first, "eyJwIjoibiJ9": next]
        let model = MyIdentificationsViewModel(service: service)

        await model.load()
        XCTAssertTrue(model.hasMore)
        XCTAssertNil(model.counts[.all], "Onglet « À vérifier » : pas de nombre avant la dernière page, il serait faux")
        model.chosenReviewFilter = .all
        XCTAssertEqual(model.counts[.all], 3, "Compteurs pris dans les totaux, avant la dernière page")
        model.chosenReviewFilter = nil
        XCTAssertEqual(model.conflictCount, 0)

        await model.loadMore()
        XCTAssertFalse(model.hasMore)
        XCTAssertTrue(model.restartAdvised)
        XCTAssertEqual(model.totals?.cellRows, 4001, "Les totaux de la première page restent")
        XCTAssertEqual(Set(model.items.map(\.id)), ["ex-big", "ex-big-c1", "ex-next"])

        // Curseur refusé : retour à la première page, sans message.
        service.invalidCursor = true
        await model.load()
        await model.loadMore()
        XCTAssertNil(model.loadMoreError)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(service.requests.suffix(3).map(\.cursor), [nil, "eyJwIjoibiJ9", nil])

        // Un second refus juste après la reprise s'affiche au lieu de boucler.
        service.invalidCursor = true
        await model.loadMore()
        XCTAssertEqual(model.loadMoreError, String(localized: "Impossible de charger la suite"))
        XCTAssertEqual(service.requests.last?.cursor, "eyJwIjoibiJ9", "Pas de nouvelle première page")
    }

    func testConflictBannerFiltersOnTheServer() async throws {
        let service = PagedIdentifyService()
        service.pages = [nil: try page("conflictUnavailablePage")]
        let model = MyIdentificationsViewModel(service: service)
        await model.load()
        XCTAssertNil(model.conflictCount, "Indisponible : on ne compte rien")
        XCTAssertTrue(model.conflictCheckUnavailable)

        await model.setConflictOnly(true)
        XCTAssertEqual(service.requests.last?.conflictOnly, true)
        XCTAssertTrue(model.conflictOnly)
        await model.setConflictOnly(false)
        XCTAssertEqual(service.requests.last?.conflictOnly, false)
    }

    /// Écart de secteur : « Corriger le secteur » part du secteur de la règle
    /// (numérotation stockée, Orange en base 1), le membre restant libre.
    func testSectorSheetPreselectsTheExpectedSector() async throws {
        let cell = try JSONDecoder.signalQuest.decode(MyIdentification.self, from: Data("""
        {"id":"c","siteId":"799050","type":"cellid","ci":"267173891","operator":"ORANGE","operatorMcc":208,
         "operatorMnc":1,"marketCode":"FR","sectors":[1],"sectorCheck":{"status":"mismatch","expected":2}}
        """.utf8))
        let antennas = AzimuthAntennasService()
        let prefilled = SectorEditViewModel(item: cell, antennas: antennas, identify: PagedIdentifyService(),
                                            prefilledSector: cell.sectorCheck?.expected)
        await prefilled.load()
        XCTAssertEqual(prefilled.selectedIndex, 1, "Secteur 2 d'Orange = deuxième azimut")
        let plain = SectorEditViewModel(item: cell, antennas: antennas, identify: PagedIdentifyService())
        await plain.load()
        XCTAssertEqual(plain.selectedIndex, 0, "Sans écart : le secteur enregistré")
    }

    // MARK: Corriger juste après l'identification (ticket ck2uk3vwvd2p5b8sd6y9p4zvl)

    func testCorrectionFindsTheNodeJustIdentifiedWithItsCells() async throws {
        let first = try page("cellsTruncatedNode")
        let node = try XCTUnwrap(first.identifications.first { $0.kind == .enb })
        let service = PagedIdentifyService()
        service.pages[nil] = first
        service.pages["eyJwIjoibiJ9"] = try page("orphanPage")
        let model = IdentificationCorrectionModel(
            target: IdentificationCorrectionTarget(siteId: node.siteId, kind: .enb, node: try XCTUnwrap(node.enb)),
            service: service
        )
        await model.load()
        guard case let .found(found, cells) = model.state else { return XCTFail("\(model.state)") }
        XCTAssertEqual(found.id, node.id)
        XCTAssertEqual(cells.map(\.kind), [.cellid], "les cellules du nœud viennent avec lui, pour corriger leur secteur")
        XCTAssertEqual(service.requests.map(\.cursor), [nil, "eyJwIjoibiJ9"], "filtre refusé : lecture complète, jusqu'au bout")
    }

    func testCorrectionReadsTheNextPagesThenSaysWhenTheNodeIsNotThere() async throws {
        let service = PagedIdentifyService()
        service.pages[nil] = try page("cellsTruncatedNode")
        service.pages["eyJwIjoibiJ9"] = try page("orphanPage")
        let model = IdentificationCorrectionModel(
            target: IdentificationCorrectionTarget(siteId: "000", kind: .enb, node: "1"),
            service: service
        )
        await model.load()
        XCTAssertEqual(model.state, .notFound)
        XCTAssertEqual(service.requests.map(\.cursor), [nil, "eyJwIjoibiJ9"])
    }

    /// Filtre `/mine` (#854) : le support tel qu'écrit et le nœud, puis tout le curseur avant
    /// de conclure. Une page sans la ligne ne dit pas qu'elle n'existe pas.
    func testCorrectionFiltersOnTheNodeAndReadsTheCursorToTheEnd() async throws {
        let node = try XCTUnwrap(try page("cellsTruncatedNode").identifications.first { $0.kind == .enb })
        let empty = try JSONDecoder.signalQuest.decode(MyIdentificationsPage.self,
                                                       from: Data(#"{"identifications":[],"nextCursor":"n2"}"#.utf8))
        let service = PagedIdentifyService()
        service.filteredPages = [nil: empty, "n2": try page("cellsTruncatedNode"), "eyJwIjoibiJ9": try page("orphanPage")]
        let model = IdentificationCorrectionModel(
            target: IdentificationCorrectionTarget(siteId: node.siteId, kind: .enb, node: try XCTUnwrap(node.enb)),
            service: service
        )
        await model.load()
        guard case let .found(found, _) = model.state else { return XCTFail("\(model.state)") }
        XCTAssertEqual(found.id, node.id)
        XCTAssertEqual(service.filters.map(\.cursor), [nil, "n2", "eyJwIjoibiJ9"], "le curseur est suivi jusqu'au bout")
        XCTAssertEqual(service.filters.first?.siteId, node.siteId)
        XCTAssertEqual(service.filters.first?.enb, node.enb)
        XCTAssertNil(service.filters.first?.gnb)
        XCTAssertTrue(service.requests.isEmpty, "aucune lecture complète quand le filtre répond")

        // Un curseur qui ne s'épuise pas : ni « trouvée » ni « absente ».
        let endless = try JSONDecoder.signalQuest.decode(MyIdentificationsPage.self,
                                                         from: Data(#"{"identifications":[],"nextCursor":"again"}"#.utf8))
        service.filteredPages = [nil: endless, "again": endless]
        await model.load()
        XCTAssertEqual(model.state, .failed(String(localized: "Tes identifications n’ont pas pu être lues en entier. Réessaie.")))
    }

    func testAWithdrawalThatMatchedNothingKeepsTheSheetOpenWithTheReason() async throws {
        let first = try page("cellsTruncatedNode")
        let node = try XCTUnwrap(first.identifications.first { $0.kind == .enb })
        let service = PagedIdentifyService()
        service.withdrawAnswer = #"{"success":true,"withdrawn":0}"#
        let model = IdentificationCorrectionModel(
            target: IdentificationCorrectionTarget(siteId: node.siteId, kind: .enb, node: "1"),
            service: service
        )
        let withdrawn = await model.withdraw(node)
        XCTAssertNil(withdrawn)
        XCTAssertEqual(model.actionError, IdentificationCorrectionText.nothingChanged)

        service.withdrawAnswer = #"{"success":true,"withdrawn":2}"#
        let again = await model.withdraw(node)
        XCTAssertEqual(again, String(localized: "Identification retirée."))
        XCTAssertNil(model.actionError)

        // Raison facultative (planche 3) : vide, rien n'est envoyé ; sinon nettoyée et bornée à 280.
        _ = await model.withdraw(node, reason: "  ")
        _ = await model.withdraw(node, reason: " Mauvais support \n")
        _ = await model.withdraw(node, reason: String(repeating: "a", count: 400))
        XCTAssertNil(service.sentReasons[service.sentReasons.count - 3] ?? nil)
        XCTAssertEqual(service.sentReasons[service.sentReasons.count - 2], "Mauvais support")
        XCTAssertEqual(service.sentReasons.last??.count, 280)
    }

    /// Planche 6 : chaque refus a son texte, jamais un code brut ; seuls les refus qui se
    /// règlent en relisant proposent « Recharger mes identifications ».
    func testCorrectionFailuresSpeakLikeTheSharedMockup() {
        typealias T = IdentificationCorrectionText
        func http(_ status: Int, _ code: String? = nil, _ message: String = "") -> APIError {
            .http(status: status, code: code, message: message, requestId: nil, retryAfter: nil)
        }
        XCTAssertEqual(T.failure(http(401)), String(localized: "Ta session a expiré. Reconnecte-toi, puis refais la correction."))
        XCTAssertEqual(T.failure(http(404, "TARGET_SITE_NOT_FOUND", "Site cible introuvable")),
                       String(localized: "Ce support n’est plus sur la carte. Il a pu être retiré entre-temps : choisis-en un autre."))
        XCTAssertEqual(T.failure(http(409, "CONSENSUS_TARGET_CHANGED")), T.consensusChanged)
        XCTAssertEqual(T.failure(http(409, "NO_CONSENSUS_CONFLICT")), T.noConsensus)
        XCTAssertEqual(T.failure(http(500, nil, "Invalid `prisma.$queryRaw()` invocation")),
                       String(localized: "La correction n’a pas pu être enregistrée."))
        XCTAssertEqual(T.failure(http(400, "SOMETHING_ODD")), String(localized: "La correction n’a pas pu être enregistrée."))
        XCTAssertEqual(T.failure(APIError.transport(from: URLError(.notConnectedToInternet))),
                       String(localized: "Erreur réseau. Ta correction n’est pas partie. Elle reste ici : réessaie quand le réseau revient."))
        XCTAssertEqual(T.failure(APIError.transport(from: URLError(.cannotConnectToHost))), SQOfflineText.serverUnreachable)

        XCTAssertTrue(T.needsReload(T.nothingChanged))
        XCTAssertTrue(T.needsReload(T.consensusChanged))
        XCTAssertTrue(T.needsReload(T.noConsensus))
        XCTAssertFalse(T.needsReload(T.failure(http(500))))
        XCTAssertFalse(T.needsReload(nil))
    }

    func testADeletionOfASharedLineSaysItWasOnlyWithdrawnForTheMember() async throws {
        let node = try XCTUnwrap(try page("cellsTruncatedNode").identifications.first { $0.kind == .enb })
        let service = PagedIdentifyService()
        let model = IdentificationCorrectionModel(
            target: IdentificationCorrectionTarget(siteId: node.siteId, kind: .enb, node: "1"),
            service: service
        )
        service.deleteAnswer = #"{"success":true,"deleted":0,"softWithdrawn":1}"#
        let shared = await model.delete(node)
        XCTAssertEqual(shared, String(localized: "Identification retirée pour toi. D’autres l’ont confirmée, leur travail reste."))
        service.deleteAnswer = #"{"success":true,"deleted":2,"softWithdrawn":0}"#
        let own = await model.delete(node)
        XCTAssertEqual(own, String(localized: "Identification supprimée."))
    }

    /// « Corriger » s'ouvre sur la cellule que le membre a vue, pas sur la première de la liste.
    func testCorrectionOpensOnTheObservedCell() throws {
        let cells = try ["11", "214", "216"].map { pci in
            try JSONDecoder.signalQuest.decode(MyIdentification.self, from: Data("""
            {"id":"\(pci)","siteId":"799050","type":"pci","pci":\(pci),"pciValue":"\(pci)","enb":"81234","sectors":[1]}
            """.utf8))
        }
        XCTAssertEqual(IdentificationCorrectionModel.observedCell(in: cells, observedPcis: [999, 216, 214])?.id, "216")
        XCTAssertEqual(IdentificationCorrectionModel.observedCell(in: cells, observedPcis: [])?.id, "11")
    }

    /// Sans PCI vu, « Corriger » s'ouvre sur la cellule validée le plus récemment (règle du Web, #866).
    func testCorrectionFallsBackToTheMostRecentlyValidatedCell() throws {
        let cells = try [("11", "2026-10-01T08:00:00.000Z"), ("214", "2026-11-09T18:30:00.000Z"), ("216", "2026-10-20T12:00:00.000Z")]
            .map { pci, validated in
                try JSONDecoder.signalQuest.decode(MyIdentification.self, from: Data("""
                {"id":"\(pci)","siteId":"799050","type":"pci","pci":\(pci),"pciValue":"\(pci)","enb":"81234","sectors":[1],"lastValidated":"\(validated)"}
                """.utf8))
            }
        XCTAssertEqual(IdentificationCorrectionModel.observedCell(in: cells, observedPcis: [])?.id, "214")
        XCTAssertEqual(IdentificationCorrectionModel.observedCell(in: cells, observedPcis: [216])?.id, "216", "Le PCI vu prime")
    }

    /// Sur un écart, le secteur du PCI est la référence en pointillés ; le choix reste le
    /// secteur enregistré. Changer de cellule repart du secteur de la nouvelle cellule.
    func testSectorSheetShowsThePciReferenceAndSwitchesCells() async throws {
        let mismatch = try JSONDecoder.signalQuest.decode(MyIdentification.self, from: Data("""
        {"id":"a","siteId":"799050","type":"cellid","ci":"267173891","operator":"ORANGE","operatorMcc":208,
         "operatorMnc":1,"marketCode":"FR","sectors":[1],"sectorCheck":{"status":"mismatch","expected":2}}
        """.utf8))
        let match = try JSONDecoder.signalQuest.decode(MyIdentification.self, from: Data("""
        {"id":"b","siteId":"799050","type":"cellid","ci":"267173892","operator":"ORANGE","operatorMcc":208,
         "operatorMnc":1,"marketCode":"FR","sectors":[2],"sectorCheck":{"status":"match"}}
        """.utf8))
        let model = SectorEditViewModel(item: mismatch, cells: [mismatch, match], antennas: AzimuthAntennasService(),
                                        identify: PagedIdentifyService())
        await model.load()
        XCTAssertEqual(model.selectedIndex, 0)
        XCTAssertEqual(model.referenceIndex, 1, "secteur 2 d'Orange = deuxième azimut")
        XCTAssertFalse(model.selectionMatchesPci)

        model.select(row: try XCTUnwrap(model.rows.first { $0.members.contains(match) }))
        XCTAssertEqual(model.selectedIndex, 1)
        XCTAssertNil(model.referenceIndex)
        XCTAssertTrue(model.selectionMatchesPci)

        let untrusted = SectorEditViewModel(item: mismatch, antennas: AzimuthAntennasService(),
                                            identify: PagedIdentifyService(), trustsSectorCheck: false)
        await untrusted.load()
        XCTAssertNil(untrusted.referenceIndex, "contrôle indisponible : aucune référence montrée")
        XCTAssertTrue(untrusted.rows.isEmpty)
    }

    /// Support sans schéma (au plus un azimut) : une liste de trois secteurs, extensible, dans
    /// la convention de l'opérateur. Pour SFR : 0, 1, 2 puis 3, et le numéro envoyé est le même.
    func testASiteWithoutAzimuthsOffersAListInTheOperatorsNumbering() async throws {
        let sfr = try JSONDecoder.signalQuest.decode(MyIdentification.self, from: Data("""
        {"id":"s","siteId":"799050","type":"pci","pci":214,"pciValue":"214","operator":"SFR","operatorMcc":208,
         "operatorMnc":10,"marketCode":"FR","sectors":[0]}
        """.utf8))
        let service = PagedIdentifyService()
        for azimuts: [Double] in [[], [140]] {
            let model = SectorEditViewModel(item: sfr, antennas: AzimuthAntennasService(azimuts: azimuts), identify: service)
            await model.load()
            XCTAssertTrue(model.usesList, "\(azimuts.count) azimut(s) : pas de schéma")
            XCTAssertEqual(model.slotCount, 3)
            // Base 1 (SECTOR-BASE-1) : SFR numérote S1..S3 ; un 0 d'avant la base 1 reste lu.
            XCTAssertEqual((0..<3).map(model.sectorLabel(forIndex:)), [1, 2, 3])
            XCTAssertEqual(model.selectedIndex, 0, "le secteur 0 enregistré par SFR en base 0 est retrouvé")
        }
        let model = SectorEditViewModel(item: sfr, antennas: AzimuthAntennasService(azimuts: []), identify: service)
        await model.load()
        model.addListSlot()
        XCTAssertEqual(model.sectorLabel(forIndex: 3), 4)
        model.selectedIndex = 3
        await model.submit()
        XCTAssertEqual(service.sentSectors.last, [4])

        // Borne commune de 6 lignes ; un secteur enregistré au-delà reste affiché et choisi.
        for _ in 0..<10 { model.addListSlot() }
        XCTAssertEqual(model.slotCount, SectorEditViewModel.maxListCount)
        let beyond = try JSONDecoder.signalQuest.decode(MyIdentification.self, from: Data("""
        {"id":"t","siteId":"799050","type":"pci","pci":214,"pciValue":"214","operator":"SFR","operatorMcc":208,
         "operatorMnc":10,"marketCode":"FR","sectors":[9]}
        """.utf8))
        let wide = SectorEditViewModel(item: beyond, antennas: AzimuthAntennasService(azimuts: []), identify: service)
        await wide.load()
        XCTAssertEqual(wide.slotCount, 9, "S9 en base 1 : neuf lignes")
        XCTAssertEqual(wide.selectedIndex, 8)
        wide.addListSlot()
        XCTAssertEqual(wide.slotCount, 9, "« Ajouter » ne raccourcit jamais la liste")
    }

    /// `derivedSector` (02/11) : la référence du PCI se montre avant tout choix, même sans
    /// secteur enregistré ; absent, rien n'est deviné.
    /// SECTOR-NORTH-2 : sur un Crozon mené par Bouygues, le radar de SFR part du cône le plus
    /// proche du nord, comme le serveur ; S1 désigne alors 330°, pas 90°.
    func testSfrRadarStartsNorthOnABouyguesLedCrozon() async throws {
        let sfr = try JSONDecoder.signalQuest.decode(MyIdentification.self, from: Data("""
        {"id":"n","siteId":"799050","type":"pci","pci":214,"pciValue":"214","operator":"SFR","operatorMcc":208,
         "operatorMnc":10,"marketCode":"FR","sectors":[1]}
        """.utf8))
        let service = PagedIdentifyService()
        let crozon = SectorEditViewModel(item: sfr, antennas: AzimuthAntennasService(azimuts: [90, 200, 330], sharing: "\"crozon\""),
                                         identify: service)
        await crozon.load()
        XCTAssertEqual(crozon.azimuths.map { Int($0.rounded()) }, [330, 90, 200])
        XCTAssertEqual(crozon.selectedIndex, 0, "S1 enregistré = 330°")
        await crozon.submit()
        XCTAssertEqual(service.sentSectors.last, [1])
        // Hors Crozon mené par Bouygues : ordre croissant.
        let plain = SectorEditViewModel(item: sfr, antennas: AzimuthAntennasService(azimuts: [90, 200, 330]), identify: service)
        await plain.load()
        XCTAssertEqual(plain.azimuths.map { Int($0.rounded()) }, [90, 200, 330])
    }

    func testDerivedSectorIsShownBeforeTheChoiceAndNeverGuessed() async throws {
        let derived = try JSONDecoder.signalQuest.decode(MyIdentification.self, from: Data("""
        {"id":"c","siteId":"799050","type":"cellid","ci":"267173893","operator":"SFR","operatorMcc":208,
         "operatorMnc":10,"marketCode":"FR","sectors":[],"sectorCheck":{"status":"not_applicable"},"derivedSector":1}
        """.utf8))
        XCTAssertEqual(derived.derivedSector, 1)
        let model = SectorEditViewModel(item: derived, antennas: AzimuthAntennasService(), identify: PagedIdentifyService())
        await model.load()
        XCTAssertNil(model.selectedIndex)
        XCTAssertEqual(model.referenceIndex, 0, "SFR en base 1 : secteur 1 = premier azimut")
        model.selectedIndex = 0
        XCTAssertNil(model.referenceIndex)
        XCTAssertTrue(model.selectionMatchesPci)

        let absent = try JSONDecoder.signalQuest.decode(MyIdentification.self, from: Data("""
        {"id":"d","siteId":"799050","type":"cellid","ci":"267173894","operator":"SFR","operatorMcc":208,
         "operatorMnc":10,"marketCode":"FR","sectors":[],"sectorCheck":{"status":"not_applicable"}}
        """.utf8))
        XCTAssertNil(absent.derivedSector)
        let none = SectorEditViewModel(item: absent, antennas: AzimuthAntennasService(), identify: PagedIdentifyService())
        await none.load()
        none.selectedIndex = 0
        XCTAssertNil(none.referenceIndex)
        XCTAssertFalse(none.selectionMatchesPci)
    }

    // MARK: SECTOR-PCI r1 (11/11)

    private func line(_ json: String) throws -> MyIdentification {
        try JSONDecoder.signalQuest.decode(MyIdentification.self, from: Data(json.utf8))
    }

    /// Une rangée par PCI : la ligne pci, les cellules et la ligne du nœud du même PCI n'en font
    /// qu'une ; PCI croissant, puis « Sans PCI ». Désaccord des secteurs stockés et des références.
    func testSectorRowsGroupTheLinesOfAPci() throws {
        let base = #""siteId":"799050","enb":"608665","operator":"BOUYGUES","marketCode":"FR""#
        let lines = try [
            line(#"{"id":"c2",\#(base),"type":"cellid","cellId":"155812098","pci":181,"band":20,"sectors":[2],"derivedSector":2}"#),
            line(#"{"id":"p",\#(base),"type":"pci","pci":181,"sectors":[1]}"#),
            line(#"{"id":"c1",\#(base),"type":"cellid","cellId":"155812097","pci":181,"band":3,"sectors":[2],"derivedSector":1}"#),
            line(#"{"id":"n",\#(base),"type":"enb","pci":12,"sectors":[3],"derivedSector":3}"#),
            line(#"{"id":"x",\#(base),"type":"cellid","cellId":"155812099","sectors":[]}"#),
        ]
        let rows = SectorRow.rows(lines)
        XCTAssertEqual(rows.map(\.label), ["PCI 12", "PCI 181", String(localized: "Cellule \("155812099")")])
        XCTAssertEqual(rows[1].members.map(\.id), ["p", "c1", "c2"], "ligne pci d'abord, puis les cellules")
        XCTAssertEqual(rows[1].cells.map(\.id), ["c1", "c2"])
        XCTAssertTrue(rows[1].isMisaligned)
        XCTAssertEqual(rows[1].storedSectors, [1, 2])
        XCTAssertEqual(rows[1].commonSectors, [])
        XCTAssertEqual(rows[1].reference, .disagreement, "références 1 et 2 : aucune valeur")
        XCTAssertTrue(rows[1].usesPciScope)
        XCTAssertEqual(rows[0].reference, .sector(3))
        XCTAssertEqual(rows[0].commonSectors, [3])
        XCTAssertNil(rows[2].pci)
        XCTAssertFalse(rows[2].usesPciScope, "sans PCI : correction cellule par cellule")
        XCTAssertEqual(rows[2].reference, .none)
        // Le sous-titre du nœud compte 4 cellules, pas 5 : la ligne pci 181 a ses cellules.
        let group = try XCTUnwrap(IdentifiedNodeGroup.group(lines).first)
        XCTAssertEqual(group.cells.count, 5)
        XCTAssertEqual(group.cellCount, 4)
    }

    /// La correction d'un PCI part en une requête, sans cellId ni CI ; un serveur qui ne
    /// répond pas `scope` reçoit ensuite une requête par cellule. Sans PCI : portée cellule.
    func testSectorEditSendsThePciScopeAndFallsBackPerCell() async throws {
        let base = #""siteId":"799050","enb":"608665","operator":"ORANGE","operatorMcc":208,"operatorMnc":1,"marketCode":"FR""#
        let cells = try [
            line(#"{"id":"p",\#(base),"type":"pci","pci":181,"sectors":[1]}"#),
            line(#"{"id":"c1",\#(base),"type":"cellid","cellId":"11","pci":181,"sectors":[1]}"#),
            line(#"{"id":"c2",\#(base),"type":"cellid","cellId":"12","pci":181,"sectors":[2]}"#),
            line(#"{"id":"x",\#(base),"type":"cellid","cellId":"13","sectors":[1]}"#),
        ]
        let service = PagedIdentifyService()
        let model = SectorEditViewModel(item: cells[1], cells: cells, antennas: AzimuthAntennasService(), identify: service)
        await model.load()
        XCTAssertEqual(model.row.pci, 181)
        XCTAssertEqual(model.rows.count, 2)
        XCTAssertNil(model.selectedIndex, "secteurs en désaccord : aucun choix présélectionné")
        model.selectedIndex = 1
        await model.submit()
        XCTAssertEqual(service.sectorEdits, [.init(enb: "608665", pci: "181", cellId: nil, ci: nil)])
        XCTAssertTrue(model.done)

        let old = PagedIdentifyService()
        old.pciScopeAnswer = #"{"success":true,"applied":true,"updated":1}"#
        let fallback = SectorEditViewModel(item: cells[0], cells: cells, antennas: AzimuthAntennasService(), identify: old)
        await fallback.load()
        fallback.selectedIndex = 1
        await fallback.submit()
        XCTAssertEqual(old.sectorEdits, [
            .init(enb: "608665", pci: "181", cellId: nil, ci: nil),
            .init(enb: "608665", pci: "181", cellId: "11", ci: nil),
            .init(enb: "608665", pci: "181", cellId: "12", ci: nil),
        ])

        let loose = PagedIdentifyService()
        let single = SectorEditViewModel(item: cells[3], cells: cells, antennas: AzimuthAntennasService(), identify: loose)
        await single.load()
        XCTAssertEqual(single.selectedIndex, 0)
        await single.submit()
        XCTAssertEqual(loose.sectorEdits, [.init(enb: "608665", pci: nil, cellId: "13", ci: nil)])
    }

    /// Déplacer (planche 4) : la cible du conflit est présélectionnée une fois, la vue
    /// l'englobe, et la distance au support actuel est donnée.
    @MainActor
    func testMoveSelectsTheConflictTargetAndKnowsTheDistance() async throws {
        let node = try JSONDecoder.signalQuest.decode(MyIdentification.self, from: Data("""
        {"id":"n","siteId":"799050","type":"enb","enb":"80977","operator":"ORANGE","marketCode":"FR","conflict":true,
         "conflictSiteId":"799051","conflictSiteValidations":3,"conflictSiteLat":45.009,"conflictSiteLng":5.0}
        """.utf8))
        func site(_ id: String, _ lat: Double) -> AntennaSite {
            AntennaSite(id: id, siteId: id, latitude: lat, longitude: 5.0, operators: ["ORANGE"], technologies: ["4G"],
                        bands: [], azimuths: [], sharingType: nil, crozonLeader: nil, address: nil, height: nil, owner: nil)
        }
        var antennas = AzimuthAntennasService()
        antennas.sites = [site("799050", 45.0), site("799051", 45.009), site("799052", 45.02)]
        let model = SiteRemapViewModel(item: node, antennas: antennas, identify: PagedIdentifyService(), location: LocationService())
        await model.prepareCenter()
        XCTAssertGreaterThan(model.initialSpanMeters, 1_000)
        XCTAssertEqual(model.initialCenter?.latitude ?? 0, 45.0045, accuracy: 0.0001, "la vue englobe les deux supports")

        model.load(bbox: BoundingBox(north: 45.05, south: 44.95, east: 5.05, west: 4.95))
        for _ in 0..<50 where model.selected == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(model.selected?.siteId, "799051")
        XCTAssertEqual(try XCTUnwrap(model.distanceFromCurrent(to: site("799051", 45.009))), 1_000, accuracy: 15)

        // Un autre choix du membre n'est pas écrasé au rechargement suivant.
        model.selected = site("799052", 45.02)
        model.load(bbox: BoundingBox(north: 45.05, south: 44.95, east: 5.05, west: 4.95))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(model.selected?.siteId, "799052")
    }

    /// Les lignes du log que le membre a identifiées : nœud et support, jamais la seule cellule.
    func testLogRowsKnowWhichNodesTheMemberIdentified() throws {
        let items = try page("cellsTruncatedNode").identifications
        let keys = RadioLogsViewModel.nodeKeys(items)
        let node = try XCTUnwrap(items.first { $0.kind == .enb })
        XCTAssertTrue(keys.contains(RadioLogsViewModel.nodeKey(kind: .enb, node: try XCTUnwrap(node.enb), siteId: node.siteId)))
        XCTAssertEqual(keys.count, 1, "les cellules ne font pas de clé à elles seules")
    }

    // MARK: Requêtes

    func testMinePageQueryAndAdoptConsensusBody() async throws {
        let client = APIClient(
            config: .test,
            credentials: CredentialStore(tokenStore: InMemoryTokenStore()),
            session: Self.mockSession()
        )
        var query: String?
        var body: [String: Any] = [:]
        MockURLProtocol.requestHandler = { request in
            if request.httpMethod == "POST", let data = Self.requestBody(request) {
                body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"success":true,"moved":3,"toSiteId":"2603829"}"#.utf8))
            }
            query = request.url?.query
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"identifications":[],"nextCursor":null,"truncated":false,"restartAdvised":false,"checks":{"conflict":"ok","cellConflict":"ok","sectorCheck":"ok"},"totals":{"nodes":0,"enb":0,"gnb":0,"cellRows":0,"orphanRows":0,"conflicts":0,"contested":0}}"#.utf8))
        }
        let service = IdentifyService(api: client)

        _ = try await service.minePage(cursor: "abc", conflictOnly: true, includeRelated: true, limit: nil)
        XCTAssertEqual(query, "v=2&include=related&conflict=only&cursor=abc")
        let first = try await service.minePage(cursor: nil, conflictOnly: false, includeRelated: false, limit: 1)
        XCTAssertEqual(query, "v=2&limit=1")
        XCTAssertEqual(first.totals?.nodes, 0)

        let moved = try await service.adoptConsensus(fromSiteId: "799050", toSiteId: "2603829", enb: "1043648", gnb: nil)
        XCTAssertEqual(moved.moved, 3)
        XCTAssertEqual(body as NSDictionary, [
            "fromSiteId": "799050", "toSiteId": "2603829", "enb": "1043648", "adoptConsensus": true
        ] as NSDictionary, "toSiteId est toujours le support affiché")
    }

    // MARK: Revue des identifications (contrat identification-review-apps-v1, 21/12)

    private func reviewLine(_ id: String, site: String, type: String = "enb", enb: String, extra: String = "") throws -> MyIdentification {
        try line(#"{"id":"\#(id)","siteId":"\#(site)","type":"\#(type)","enb":"\#(enb)","tech":"4G","operator":"FREE","reviewedAt":null\#(extra)}"#)
    }

    /// La règle du web et d'Android, cas par cas : une ligne d'audit de niveau 1 ou 2 l'emporte
    /// toujours ; sinon une revue vaut « Vérifiée », même avec un conflit vivant ; un niveau 3 seul
    /// ne met jamais « À vérifier » ; un secteur confirmé par le membre ne demande plus rien.
    func testReviewStateFollowsTheSharedRule() throws {
        let reviewed = #","reviewedAt":"2026-12-21T10:00:00.000Z""#
        let items = [
            try reviewLine("a", site: "S1", enb: "1"),
            try reviewLine("b", site: "S2", enb: "2", extra: #","conflict":true,"conflictSiteId":"S9""#),
            try line(#"{"id":"c","siteId":"S3","type":"enb","enb":"3","tech":"4G","operator":"FREE","conflict":true\#(reviewed)}"#),
            try line(#"{"id":"d","siteId":"S4","type":"enb","enb":"4","tech":"4G","operator":"FREE"\#(reviewed)}"#),
            try reviewLine("e", site: "S5", enb: "5"),
            try reviewLine("f", site: "S6", enb: "6"),
            try reviewLine("f1", site: "S6", type: "pci", enb: "6",
                           extra: #","pci":"336","sectors":[1],"sectorCheck":{"status":"mismatch","expected":2}"#),
            try reviewLine("g", site: "S7", enb: "7"),
            try reviewLine("g1", site: "S7", type: "pci", enb: "7",
                           extra: #","pci":"12","sectors":[1],"sectorCheck":{"status":"mismatch","expected":2},"myConfirmation":"confirmed""#),
        ]
        let flags = [
            IdentificationReviewFlag(id: "r1", validationId: "d", priority: 1, reason: "PCI incohérent", siteId: "S4"),
            IdentificationReviewFlag(id: "r2", validationId: "e", priority: 3, reason: "À relire"),
            IdentificationReviewFlag(id: "r3", validationId: "inconnue", priority: 1, reason: "Ligne absente de la page"),
            IdentificationReviewFlag(id: "r4", validationId: "a", priority: 1, reason: "Autre support", siteId: "S-autre"),
        ]
        let groups = IdentifiedNodeGroup.group(items)
        let review = IdentificationReview.review(groups, items: items, flags: flags)
        func state(_ site: String) -> IdentificationReview.State? {
            review[groups.first { $0.representative.siteId == site }!.id]?.state
        }
        XCTAssertEqual(state("S1"), .unchecked, "une ligne d'audit d'un autre support ne s'y rattache pas")
        XCTAssertEqual(state("S2"), .priority, "conflit non revu")
        XCTAssertEqual(state("S3"), .verified, "« Je garde mon support » est une réponse")
        XCTAssertEqual(state("S4"), .priority, "l'audit de niveau 1 l'emporte sur la revue")
        XCTAssertEqual(state("S5"), .unchecked, "un niveau 3 seul ne met pas à vérifier")
        XCTAssertEqual(state("S6"), .priority, "secteur contredit par le PCI")
        XCTAssertEqual(state("S7"), .unchecked, "secteur confirmé par le membre")

        let s6 = try XCTUnwrap(review[groups.first { $0.representative.siteId == "S6" }!.id])
        guard case .sector(_, let pci, let current, let expected)? = s6.issues.first else { return XCTFail("\(s6.issues)") }
        XCTAssertEqual(pci, "336"); XCTAssertEqual(current, [1]); XCTAssertEqual(expected, 2)
        let s5 = try XCTUnwrap(review[groups.first { $0.representative.siteId == "S5" }!.id])
        XCTAssertEqual(s5.issues, [.audit(reason: "À relire", priority: 3, cellId: nil)], "le niveau 3 se lit dans le dossier")

        let counts = IdentificationReview.counts(Array(review.values))
        XCTAssertEqual(counts, IdentificationReview.Counts(priority: 3, unchecked: 3, verified: 1))
        XCTAssertEqual(IdentificationReview.supportCount(groups), 7)
        XCTAssertTrue(IdentificationReview.reviewSupported(groups))
        XCTAssertEqual(IdentificationReview.effectiveFilter(chosen: nil, counts: counts, supported: true), .priority)
        XCTAssertEqual(IdentificationReview.effectiveFilter(chosen: nil, counts: .init(unchecked: 2), supported: true), .all)
        XCTAssertEqual(IdentificationReview.effectiveFilter(chosen: .verified, counts: counts, supported: false), .all)
        // À vérifier d'abord, l'ordre du serveur dans chaque état.
        let ordered = IdentificationReview.ordered(groups, reviewed: review, filter: .all).map(\.representative.siteId)
        XCTAssertEqual(ordered, ["S2", "S4", "S6", "S1", "S5", "S7", "S3"])
        XCTAssertEqual(IdentificationReview.ordered(groups, reviewed: review, filter: .priority).count, 3)
    }

    /// Un secteur contredit se corrige depuis la fiche du dossier : les cellules d'un même PCI ne font
    /// qu'une ligne et partent ensemble, une cellule sans PCI part seule, un autre PCI n'est jamais touché.
    func testSectorIssuesOpenTheCorrectionOfTheirPci() throws {
        func cell(_ id: String, _ extra: String) throws -> MyIdentification {
            try reviewLine(id, site: "S", type: "cellid", enb: "6",
                           extra: extra + #","sectors":[1],"sectorCheck":{"status":"mismatch","expected":2}"#)
        }
        let items = [
            try reviewLine("n", site: "S", enb: "6"),
            try cell("a", #","pci":"336","ci":"1537","cellId":"1""#),
            try cell("b", #","pci":"336","ci":"1540","cellId":"4""#),
            try cell("c", #","pci":"12","ci":"1543","cellId":"7""#),
            try cell("d", #","ci":"1546","cellId":"10""#),
        ]
        let groups = IdentifiedNodeGroup.group(items)
        let group = try XCTUnwrap(groups.first); XCTAssertEqual(groups.count, 1)
        let issues = IdentificationReview.issues(of: group, flags: [])
        XCTAssertEqual(issues.count, 4, "l'état du dossier lit chaque cellule")
        let shown = IdentificationReview.shown(issues)
        XCTAssertEqual(shown.count, 3, "PCI 336 ne fait qu'une ligne")

        let corrections = shown.compactMap { issue -> (item: MyIdentification, cells: [MyIdentification])? in
            guard case .sector(let cellId, _, _, _) = issue else { return nil }
            return IdentificationReview.sectorCorrection(cellId: cellId, in: group.cells)
        }
        XCTAssertEqual(Set(corrections.map { Set($0.cells.map(\.id)) }), [["a", "b"], ["c"], ["d"]])
        for correction in corrections {
            XCTAssertTrue(correction.cells.contains { $0.id == correction.item.id })
            XCTAssertEqual(SectorRow.rows(correction.cells).count, 1, "la feuille s'ouvre sur ce seul PCI")
        }
        XCTAssertNil(IdentificationReview.sectorCorrection(cellId: "inconnue", in: group.cells))

        // Ouverte depuis une cellule, la fiche commence par la sienne, même repliée sous une autre du PCI.
        for id in ["a", "b", "c", "d"] {
            let ordered = IdentificationReview.shown(issues, openedOn: id, in: group.cells)
            XCTAssertEqual(ordered.count, 3)
            XCTAssertEqual(ordered.map { IdentificationReview.corrects($0, itemId: id, in: group.cells) }, [true, false, false], id)
        }
        XCTAssertEqual(IdentificationReview.shown(issues, openedOn: "n", in: group.cells), shown, "depuis le nœud, l'ordre ne change pas")
    }

    /// Une ligne illisible est écartée sans faire tomber les autres ; sans tableau `reviews`, la
    /// réponse est une erreur, jamais « plus rien à vérifier ».
    func testReviewFlagsDecodeLossilyAndNeverReadEmptyFromABrokenAnswer() throws {
        let response = try JSONDecoder.signalQuest.decode(IdentificationReviewResponse.self, from: Data(#"""
        {"reviews":[{"id":"r1","validationId":"v1","priority":2,"reason":"Secteur à vérifier","siteId":"S","operator":"FREE","tech":"4G","type":"pci","value":"336"},
                    {"id":"r2","validationId":"v2","priority":4,"reason":"x"},
                    {"id":"r3","priority":1,"reason":"x"}]}
        """#.utf8))
        XCTAssertEqual(response.reviews.map(\.id), ["r1"])
        XCTAssertEqual(response.reviews.first?.operatorName, "FREE")
        XCTAssertThrowsError(try JSONDecoder.signalQuest.decode(IdentificationReviewResponse.self, from: Data(#"{"items":[]}"#.utf8)))
        let row = try reviewLine("n", site: "S", enb: "1")
        XCTAssertTrue(row.servesReviewedAt)
        XCTAssertFalse(try line(#"{"id":"o","siteId":"S","type":"enb","enb":"1"}"#).servesReviewedAt)
    }

    /// À l'arrivée, « À vérifier » ; « Tout est correct » garde le nœud puis relit la liste ;
    /// un 404 relit la liste ; une liste à vérifier illisible est signalée.
    func testReviewOpensOnToCheckAndKeepReloads() async throws {
        let service = PagedIdentifyService()
        service.pages = [nil: try JSONDecoder.signalQuest.decode(MyIdentificationsPage.self, from: Data(#"""
        {"identifications":[
          {"id":"a","siteId":"S1","type":"enb","enb":"1","tech":"4G","operator":"FREE","reviewedAt":null},
          {"id":"b","siteId":"S2","type":"enb","enb":"2","tech":"4G","operator":"FREE","reviewedAt":null,"conflict":true}],
         "nextCursor":null,"truncated":false,"restartAdvised":false,
         "checks":{"conflict":"ok","cellConflict":"ok","sectorCheck":"ok"}}
        """#.utf8))]
        service.flags = .success([])
        let model = MyIdentificationsViewModel(service: service)
        await model.load()
        XCTAssertTrue(model.showsReview)
        XCTAssertEqual(model.reviewFilter, .priority)
        XCTAssertEqual(model.filteredGroups.map(\.representative.id), ["b"])
        XCTAssertEqual(model.supportCount, 2)
        let conflicted = try XCTUnwrap(model.items.first { $0.id == "b" })
        XCTAssertTrue(model.canKeep(conflicted))

        let kept = await model.keep(conflicted)
        XCTAssertTrue(kept)
        XCTAssertEqual(service.keeps.first, PagedIdentifyService.Keep(siteId: "S2", operatorName: "FREE", enb: "2", gnb: nil))
        XCTAssertEqual(model.toast, String(localized: "Dossier vérifié"))

        service.keepError = APIError.http(status: 404, code: "IDENTIFICATION_NOT_FOUND", message: "", requestId: nil, retryAfter: nil)
        let loadsBefore = service.requests.count
        let refused = await model.keep(conflicted)
        XCTAssertFalse(refused)
        XCTAssertEqual(model.toast, String(localized: "Cette identification a changé : la liste est relue."))
        XCTAssertEqual(service.requests.count, loadsBefore + 1, "la liste est relue")

        model.chosenReviewFilter = .all
        XCTAssertEqual(model.filteredGroups.map(\.representative.id), ["b", "a"])

        service.flags = .failure(APIError.http(status: 500, code: nil, message: "", requestId: nil, retryAfter: nil))
        await model.loadReviewFlags()
        XCTAssertTrue(model.reviewFlagsFailed)
    }

    /// Requêtes servies : la liste à vérifier dans la langue de l'app ; « Tout est correct » avec
    /// exactement un nœud.
    func testReviewRequestsFollowTheContract() async throws {
        let client = APIClient(
            config: .test,
            credentials: CredentialStore(tokenStore: InMemoryTokenStore()),
            session: Self.mockSession()
        )
        var paths: [String] = []
        var language: String?
        var body: [String: Any] = [:]
        MockURLProtocol.requestHandler = { request in
            paths.append(request.url?.path ?? "")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if request.httpMethod == "POST", let data = Self.requestBody(request) {
                body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
                return (response, Data(#"{"ok":true,"reviewedAt":"2026-12-21T10:00:00.000Z","kept":3,"closedReviews":1}"#.utf8))
            }
            language = request.value(forHTTPHeaderField: "Accept-Language")
            return (response, Data(#"{"reviews":[{"id":"r","validationId":"v","priority":1,"reason":"x"}]}"#.utf8))
        }
        let service = IdentifyService(api: client)
        let flags = try await service.reviewFlags()
        XCTAssertEqual(flags.map(\.id), ["r"])
        XCTAssertEqual(language, APIError.appLanguageIsFrench ? "fr" : "en")
        let kept = try await service.keepReview(siteId: "S2", operatorName: "FREE", enb: "2", gnb: nil)
        XCTAssertEqual(kept.kept, 3)
        XCTAssertEqual(body as NSDictionary, ["siteId": "S2", "operator": "FREE", "enb": "2"] as NSDictionary)
        XCTAssertEqual(paths, ["/api/android/map/identify/review", "/api/android/map/identify/review/keep"])
    }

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
}

// MARK: - Doublure

private final class PagedIdentifyService: IdentifyServicing, @unchecked Sendable {
    struct Request { let cursor: String?; let conflictOnly: Bool }
    struct Keep: Equatable { let siteId: String; let operatorName: String; let enb: String?; let gnb: String? }
    /// Liste à vérifier ; l'annulation par défaut vaut « service sans revue ».
    var flags: Result<[IdentificationReviewFlag], Error> = .failure(APIError.cancelled)
    var keeps: [Keep] = []
    var keepError: Error?

    func reviewFlags() async throws -> [IdentificationReviewFlag] { try flags.get() }

    func keepReview(siteId: String, operatorName: String, enb: String?, gnb: String?) async throws -> IdentificationReviewKeep {
        if let keepError { throw keepError }
        keeps.append(Keep(siteId: siteId, operatorName: operatorName, enb: enb, gnb: gnb))
        return IdentificationReviewKeep(reviewedAt: Date(), kept: 1, closedReviews: 1)
    }
    var pages: [String?: MyIdentificationsPage] = [:]
    var invalidCursor = false
    var requests: [Request] = []
    struct Filter { let cursor: String?; let siteId: String; let enb: String?; let gnb: String? }
    /// nil : le serveur refuse le filtre (`INVALID_FILTER`), comme avant #854.
    var filteredPages: [String?: MyIdentificationsPage]?
    var filters: [Filter] = []

    func minePage(cursor: String?, siteId: String, enb: String?, gnb: String?) async throws -> MyIdentificationsPage {
        filters.append(Filter(cursor: cursor, siteId: siteId, enb: enb, gnb: gnb))
        guard let filteredPages else {
            throw APIError.http(status: 400, code: "INVALID_FILTER", message: "", requestId: nil, retryAfter: nil)
        }
        guard let page = filteredPages[cursor] else { throw APIError.cancelled }
        return page
    }

    func minePage(cursor: String?, conflictOnly: Bool, includeRelated: Bool, limit: Int?) async throws -> MyIdentificationsPage {
        requests.append(Request(cursor: cursor, conflictOnly: conflictOnly))
        if cursor != nil, invalidCursor {
            invalidCursor = false
            throw APIError.http(status: 400, code: "INVALID_CURSOR", message: "", requestId: nil, retryAfter: nil)
        }
        guard let page = pages[cursor] else { throw APIError.cancelled }
        return page
    }

    func identify(_ request: IdentifyDirectRequest) async throws -> IdentifyResult { throw APIError.cancelled }
    func mine(includeRelated: Bool) async throws -> [MyIdentification] { [] }
    var withdrawAnswer = #"{"success":true,"withdrawn":1}"#
    var sentReasons: [String?] = []
    func withdraw(siteId: String, enb: String?, gnb: String?, pci: String?, cellId: String?, ci: String?, tech: String?, reason: String?) async throws -> WithdrawResult {
        sentReasons.append(reason)
        return try JSONDecoder().decode(WithdrawResult.self, from: Data(withdrawAnswer.utf8))
    }
    var deleteAnswer = #"{"success":true,"deleted":1,"softWithdrawn":0}"#
    func delete(siteId: String, enb: String?, gnb: String?, pci: String?, cellId: String?, ci: String?, tech: String?, reason: String?) async throws -> DeleteResult {
        try JSONDecoder().decode(DeleteResult.self, from: Data(deleteAnswer.utf8))
    }
    func editSite(fromSiteId: String, toSiteId: String, enb: String?, gnb: String?, reason: String?) async throws -> EditSiteResult { throw APIError.cancelled }
    var sentSectors: [[Int]] = []
    struct SectorEdit: Equatable { let enb: String?; let pci: String?; let cellId: String?; let ci: String? }
    var sectorEdits: [SectorEdit] = []
    /// Réponse d'une requête en portée PCI : `scope` absent = serveur d'avant SECTOR-PCI r1.
    var pciScopeAnswer = #"{"success":true,"applied":true,"updated":3,"scope":"pci"}"#
    func editSectors(siteId: String, enb: String?, gnb: String?, pci: String?, cellId: String?, ci: String?, tech: String?, operatorName: String, marketCode: String?, sectors: [Int]) async throws -> EditSectorsResult {
        sentSectors.append(sectors)
        sectorEdits.append(SectorEdit(enb: enb, pci: pci, cellId: cellId, ci: ci))
        let isPciScope = pci != nil && (enb != nil || gnb != nil) && cellId == nil && ci == nil
        let answer = isPciScope ? pciScopeAnswer : #"{"success":true,"applied":true,"updated":1}"#
        return try JSONDecoder().decode(EditSectorsResult.self, from: Data(answer.utf8))
    }
}

private struct AzimuthAntennasService: AntennasServicing {
    var azimuts: [Double] = [0, 120, 240]
    /// Partage servi par le détail (`sharingKind`, `crozonLeader`), « null » par défaut.
    var sharing = "null"
    var sites: [AntennaSite] = []
    func list(bbox: BoundingBox) async throws -> [AntennaSite] { [] }
    func list(bbox: BoundingBox, market: String, operatorName: String, technologies: Set<String>) async throws -> [AntennaSite] { sites }
    func list(bbox: BoundingBox, market: String, operatorName: String, technologies: Set<String>, bands: Set<Int>, sharing: Set<String>) async throws -> [AntennaSite] { [] }
    func list(bbox: BoundingBox, market: String, operatorName: String, technologies: Set<String>, bands: Set<Int>, bandMatch: BandMatchMode, sharing: Set<String>) async throws -> [AntennaSite] { [] }
    func details(id: String) async throws -> AntennaDetails { try await details(id: id, market: "FR", operatorName: "ORANGE") }
    func details(id: String, market: String, operatorName: String) async throws -> AntennaDetails {
        try JSONDecoder.signalQuest.decode(AntennaDetails.self, from: Data("""
        {"antenna":{"id":"799050","supId":"799050","lat":45.0,"lng":5.0,"operators":["ORANGE"],"technologies":["4G"],"azimuts":\(azimuts),"sharingKind":\(sharing),"crozonLeader":\(sharing == "null" ? "null" : "\"BOUYGUES\"")}}
        """.utf8))
    }
    func details(id: String, market: String, operatorName: String, anfrCode: String?) async throws -> AntennaDetails {
        try await details(id: id, market: market, operatorName: operatorName)
    }
    func search(query: String) async throws -> [AntennaSite] { [] }
    func quickSearch(query: String, market: String, department: String?) async throws -> [AntennaSite] { [] }
    func listCommunitySites(bbox: BoundingBox, market: String, operatorName: String?) async throws -> [AntennaSite] { [] }

    // MARK: Corrections qui n'ont rien changé

    /// Retrait : 200 avec `withdrawn: 0` n'est jamais un succès (07ccc689, ticket ck2uk3).
    func testWithdrawWithZeroCountIsNotASuccess() throws {
        let decode = { (json: String) in try JSONDecoder.signalQuest.decode(WithdrawResult.self, from: Data(json.utf8)) }
        XCTAssertFalse(try decode(#"{"success":true,"siteId":"S1","withdrawn":0}"#).changed)
        XCTAssertFalse(try decode(#"{"success":true,"siteId":"S1"}"#).changed)
        XCTAssertTrue(try decode(#"{"success":true,"siteId":"S1","withdrawn":2}"#).changed)
    }

    /// edit-site après #954 : 404 IDENTIFICATION_NOT_FOUND dit la même chose que l'ancien 200
    /// « moved: 0 » et propose de recharger ses identifications.
    func testMoveOfAMissingIdentificationOffersAReload() {
        let error = APIError.http(status: 404, code: "IDENTIFICATION_NOT_FOUND", message: "", requestId: nil, retryAfter: nil)
        let text = IdentificationCorrectionText.failure(error)
        XCTAssertEqual(text, IdentificationCorrectionText.nothingChanged)
        XCTAssertTrue(IdentificationCorrectionText.needsReload(text))
    }
}
