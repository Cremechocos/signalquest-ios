import XCTest
@testable import SignalQuest

/// UI-12 : l'onglet Tester montre les tests du compte absents du téléphone,
/// sans répéter ceux qui y sont déjà.
final class SpeedtestAccountHistoryTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_790_703_600)

    private func local(_ mbps: Double, at date: Date) -> SpeedtestRunResult {
        SpeedtestRunResult(label: "local", downloadMbps: mbps, downloadAverageMbps: mbps,
                           downloadMaxMbps: mbps, durationSeconds: 10, connectionType: .cellular,
                           createdAt: date)
    }

    private func account(_ id: String, average: Double, at date: Date) -> SocialShareableSpeedtest {
        var test = SocialShareableSpeedtest(id: id, downloadSpeed: average * 1.2, uploadSpeed: nil, ping: 20,
                                            networkType: "LTE", mobileOperator: "Orange", timestamp: date)
        test.averageSpeed = average
        return test
    }

    func testTestsAlreadyOnThePhoneAreNotRepeated() {
        let phone = [local(64.3, at: t0)]
        let server = [account("same", average: 64.3, at: t0.addingTimeInterval(30)),
                      account("older", average: 120, at: t0.addingTimeInterval(-3 * 86_400))]
        XCTAssertEqual(SpeedtestAccountHistory.accountOnly(server, local: phone).map(\.id), ["older"])
    }

    func testDelayedUploadIsRecognisedByItsSpeed() {
        let phone = [local(64.34, at: t0)]
        let server = [account("delayed", average: 64.34, at: t0.addingTimeInterval(5 * 3600)),
                      account("other", average: 90, at: t0.addingTimeInterval(5 * 3600))]
        XCTAssertEqual(SpeedtestAccountHistory.accountOnly(server, local: phone).map(\.id), ["other"])
    }

    /// MEASURED-AT-1 : l'heure de mesure servie reconnaît un envoi différé de plus
    /// de 24 h, que la fenêtre d'avant laissait en double ; une autre heure de
    /// mesure n'est jamais confondue, même à la même seconde d'arrivée.
    func testServedMeasurementTimeMatchesADelayedUpload() {
        let phone = [local(64.34, at: t0)]
        var late = account("late", average: 80, at: t0.addingTimeInterval(3 * 86_400))
        late.measuredAt = t0.addingTimeInterval(0.0004)
        var other = account("other", average: 64.34, at: t0.addingTimeInterval(10))
        other.measuredAt = t0.addingTimeInterval(-600)
        XCTAssertEqual(SpeedtestAccountHistory.accountOnly([late, other], local: phone).map(\.id), ["other"])
        XCTAssertEqual(late.displayedDate, late.measuredAt)
        XCTAssertEqual(account("old", average: 1, at: t0).displayedDate, t0, "Sans heure de mesure : l'heure d'arrivée")
    }

    /// MEASURED-AT-1 : on envoie la fin de mesure (début + durée), et un test
    /// servi avec la fin comme avec le début (envois du 09/11) reste reconnu.
    func testMeasuredAtIsTheEndOfTheMeasurement() {
        let result = local(64.34, at: t0)
        XCTAssertEqual(result.measurementEndedAt, t0.addingTimeInterval(10))
        XCTAssertEqual(SpeedtestSubmission.iosPayload(from: result, streams: 1, deviceModel: "iPhone").measuredAt,
                       SpeedtestSubmission.measuredAtString(t0.addingTimeInterval(10)))
        var end = account("end", average: 80, at: t0.addingTimeInterval(3 * 86_400))
        end.measuredAt = t0.addingTimeInterval(10)
        var start = account("start", average: 80, at: t0.addingTimeInterval(3 * 86_400))
        start.measuredAt = t0
        var between = account("between", average: 64.34, at: t0.addingTimeInterval(12))
        between.measuredAt = t0.addingTimeInterval(5)
        XCTAssertEqual(SpeedtestAccountHistory.accountOnly([end, start, between], local: [result]).map(\.id), ["between"])
    }

    func testLatestComparesMeasurementEndsAcrossDevicesAndIgnoresDelayedDuplicates() {
        let phone = local(80, at: t0)
        let older = local(10, at: t0.addingTimeInterval(-300))
        var duplicate = account("retry", average: 80, at: t0.addingTimeInterval(3600))
        duplicate.measuredAt = phone.measurementEndedAt
        var other = account("other", average: 40, at: t0.addingTimeInterval(200))
        other.measuredAt = t0.addingTimeInterval(5)
        XCTAssertEqual(SpeedtestAccountHistory.latest(local: [older, phone], account: [duplicate, other]), .local(phone))
        other.measuredAt = t0.addingTimeInterval(15)
        XCTAssertEqual(SpeedtestAccountHistory.latest(local: [phone], account: [duplicate, other]), .account(other))
        XCTAssertEqual(SpeedtestAccountHistory.latest(local: [], account: [other]), .account(other))
        XCTAssertNil(SpeedtestAccountHistory.latest(local: [], account: []))
    }

    /// Tester sur l'iPhone Duo déplié : les derniers tests des deux sources, sans doublon, du plus récent au plus ancien.
    func testRecentTestsMergeThePhoneAndTheAccount() {
        let phone = local(80, at: t0), older = local(10, at: t0.addingTimeInterval(-900))
        var duplicate = account("retry", average: 80, at: t0.addingTimeInterval(3600))
        duplicate.measuredAt = phone.measurementEndedAt
        var other = account("other", average: 40, at: t0.addingTimeInterval(-300))
        other.measuredAt = t0.addingTimeInterval(-300)
        let all = SpeedtestAccountHistory.recent(local: [older, phone], account: [duplicate, other], limit: 5)
        XCTAssertEqual(all, [.local(phone), .account(other), .local(older)])
        XCTAssertEqual(Set(all.map(\.id)).count, 3)
        XCTAssertEqual(SpeedtestAccountHistory.recent(local: [older, phone], account: [other], limit: 2), [.local(phone), .account(other)])
        XCTAssertTrue(SpeedtestAccountHistory.recent(local: [], account: [], limit: 5).isEmpty)
    }

    func testMeasuredAtIsSentInUTCWithMilliseconds() throws {
        let date = Date(timeIntervalSince1970: 1_794_227_696.7896)
        XCTAssertEqual(SpeedtestSubmission.measuredAtString(date), "2026-11-09T12:34:56.789Z")
        let decoded = try JSONDecoder.signalQuest.decode(
            SocialShareableSpeedtest.self,
            from: Data(#"{"id":"x","timestamp":"2026-11-12T08:00:00.000Z","measuredAt":"2026-11-09T12:34:56.789Z"}"#.utf8)
        )
        XCTAssertEqual(try XCTUnwrap(decoded.measuredAt).timeIntervalSince1970, 1_794_227_696.789, accuracy: 0.001)
        let legacy = try JSONDecoder.signalQuest.decode(
            SocialShareableSpeedtest.self, from: Data(#"{"id":"y","timestamp":"2026-11-12T08:00:00.000Z","measuredAt":null}"#.utf8)
        )
        XCTAssertNil(legacy.measuredAt)
    }

    func testEveryAccountTestShowsOnAFreshInstall() {
        let server = [account("a", average: 10, at: t0), account("b", average: 20, at: t0.addingTimeInterval(-60))]
        XCTAssertEqual(SpeedtestAccountHistory.accountOnly(server, local: []).count, 2)
    }

    /// IOS-071 : le widget prend le dernier test du compte quand il est vide ou plus
    /// ancien, et garde celui de ce téléphone quand c'est le même ou un plus récent.
    func testWidgetShowsTheAccountTestWhenItsOwnIsMissingOrOlder() {
        var latest = account("latest", average: 249, at: t0)
        latest.measuredAt = t0.addingTimeInterval(-20)
        func widget(_ mbps: Double, at date: Date) -> SpeedtestWidgetSnapshot {
            SpeedtestWidgetSnapshot(downloadMbps: mbps, uploadMbps: nil, pingMs: nil, network: "SFR", label: "local", date: date)
        }

        let empty = SpeedtestAccountHistory.widgetSnapshot(for: latest, replacing: nil)
        XCTAssertEqual(empty?.downloadMbps, 249, "Widget vide : le test du compte s'affiche")
        XCTAssertEqual(empty?.date, t0.addingTimeInterval(-20), "Heure de mesure, comme à l'écran")
        XCTAssertEqual(empty?.network, "Orange")
        XCTAssertEqual(empty?.pingMs, 20)
        XCTAssertEqual(SpeedtestAccountHistory.widgetSnapshot(for: latest, replacing: widget(50, at: t0.addingTimeInterval(-86_400)))?.downloadMbps,
                       249, "Widget plus ancien : remplacé")
        XCTAssertNil(SpeedtestAccountHistory.widgetSnapshot(for: latest, replacing: widget(249, at: t0.addingTimeInterval(-45))),
                     "Le même test, envoyé de ce téléphone : le local reste")
        XCTAssertNil(SpeedtestAccountHistory.widgetSnapshot(for: latest, replacing: widget(80, at: t0.addingTimeInterval(3_600))),
                     "Widget plus récent : gardé")
    }

    func testAverageIsPreferredOverAPeakDownloadSpeed() {
        let test = account("x", average: 50, at: t0)
        XCTAssertEqual(test.downloadAverageMbps, 50, "downloadSpeed may carry the peak for non-iOS sources")
        XCTAssertEqual(AccountSpeedtestRow(test: test).subtitleLine, "4G · Orange")
    }

    /// cmw9share0nonoperateur01 : un nom qui n'est pas un opérateur n'est pas affiché.
    func testAnUnknownOperatorNameIsNotShownInTheRow() {
        let test = SocialShareableSpeedtest(id: "x", downloadSpeed: 60, uploadSpeed: nil, ping: 20,
                                            networkType: "LTE", mobileOperator: "Cloudflare, Inc.", timestamp: t0)
        XCTAssertEqual(AccountSpeedtestRow(test: test).subtitleLine, "4G")
        XCTAssertNil(SpeedtestAccountHistory.knownOperatorName("Cloudflare, Inc."))
        XCTAssertEqual(SpeedtestAccountHistory.knownOperatorName(" Rogers "), "Rogers")
    }

    /// Démo (`--demo-data`) : chaque test « Sur ton compte » ouvre un vrai détail, aux mêmes valeurs
    /// que la ligne, daté comme elle ; un id inconnu n'en a pas (le serveur reste interrogé).
    func testDemoAccountTestsOpenADetailWithTheValuesOfTheirRow() throws {
        let tests = SpeedtestDemoHistory.tests(now: t0)
        XCTAssertEqual(tests.map(\.id), ["demo-a", "demo-b", "demo-c"])
        for test in tests {
            let detail = try XCTUnwrap(SpeedtestDemoHistory.detail(id: test.id, now: t0), test.id)
            let result = SpeedtestAccountHistory.runResult(from: detail)
            XCTAssertEqual(result.downloadMbps, test.downloadSpeed ?? 0, accuracy: 0.01, test.id)
            XCTAssertEqual(result.uploadMbps ?? 0, test.uploadSpeed ?? 0, accuracy: 0.01, test.id)
            XCTAssertEqual(result.pingMs ?? 0, test.ping ?? 0, accuracy: 0.01, test.id)
            XCTAssertEqual(result.connectionType, .cellular, test.id)
            XCTAssertEqual(result.cellularTechnology, test.networkType == "NR" ? .fiveGNSA : .fourG, test.id)
            XCTAssertEqual(result.networkOperatorName, "Orange", test.id)
            XCTAssertEqual(result.city, "Lyon", test.id)
            XCTAssertEqual(detail.timestamp.map { Int($0.timeIntervalSince1970) }, test.timestamp.map { Int($0.timeIntervalSince1970) }, test.id)
        }
        XCTAssertNil(SpeedtestDemoHistory.detail(id: "cmabc123"))
    }

    /// Démo : un iPhone en 5G chez Orange plutôt que l'Ethernet du Mac.
    func testTheDemoNetworkIsAFiveGPhoneOnOrange() {
        let demo = NetworkPathStatus.demoCellular
        XCTAssertEqual(demo.connection, .cellular)
        XCTAssertEqual(demo.cellularTechnology, .fiveGNSA)
        XCTAssertEqual(demo.operatorName, "Orange")
        XCTAssertFalse(AppEnvironment.usesDemoData, "les tests unitaires ne tournent pas en démo")
    }

    /// Démo : le fil part de l'heure du lancement (« il y a 2 h », plus « il y a 7 mois »).
    func testTheDemoFeedIsRecent() throws {
        let page = SocialFeedPage.demo
        let first = try XCTUnwrap(page.items.first)
        XCTAssertEqual(first.text, "412 Mb/s en 5G à Lyon ce midi, pas mal du tout.")
        let age = Date().timeIntervalSince(try XCTUnwrap(first.createdAt))
        XCTAssertGreaterThan(age, 3_000)
        XCTAssertLessThan(age, 3 * 3_600)
    }
}

/// Ticket du 26/10 : un test fait ailleurs s'ouvre avec la même fiche qu'un
/// test du téléphone, à partir du détail renvoyé par le serveur.
final class AccountSpeedtestDetailTests: XCTestCase {
    private func detail(_ json: String) throws -> SpeedtestDetail {
        try JSONDecoder.signalQuest.decode(SpeedtestDetail.self, from: Data(json.utf8))
    }

    /// Un test de Drive Test sans envoi ni latence : le serveur rend 0, la fiche n'en fait ni
    /// « 0 ms » ni « Jeu en ligne : Oui » (essai du 27/12).
    func testZeroUploadAndLatencyMeanNotMeasured() throws {
        let result = SpeedtestAccountHistory.runResult(from: try detail(
            #"{"id":"x","averageSpeed":134,"uploadSpeed":0,"uploadAvg":0,"ping":0,"pingMedian":0,"jitter":0}"#))
        XCTAssertEqual(result.downloadMbps, 134)
        XCTAssertNil(result.uploadMbps)
        XCTAssertNil(result.pingMs)
        XCTAssertNil(result.pingMedianMs)
        XCTAssertEqual(result.jitterMs, 0)
        let measured = SpeedtestAccountHistory.runResult(from: try detail(#"{"id":"y","uploadSpeed":12,"pingAvg":0,"ping":18}"#))
        XCTAssertEqual(measured.uploadMbps, 12)
        XCTAssertEqual(measured.pingMs, 18)
    }

    func testFallbackAndZeroJitterSurviveHistoryWhenProvided() throws {
        let test = try detail(#"{"id":"x","engineFallbackReason":"dl_incomplete","requestedServerId":"a","downloadServerId":"b","jitter":0,"jitterDl":0}"#)
        let result = SpeedtestAccountHistory.runResult(from: test)
        XCTAssertEqual(result.requestedServerId, "a")
        XCTAssertEqual(result.engineFallbackReason, "dl_incomplete")
        XCTAssertEqual(result.downloadServerId, "b")
        XCTAssertEqual(result.jitterMs, 0)
        XCTAssertEqual(result.jitterDlMs, 0)
        XCTAssertNil(result.jitterUlMs)
        let old = SpeedtestAccountHistory.runResult(from: try detail(#"{"id":"old"}"#))
        XCTAssertNil(old.requestedServerId)
        XCTAssertNil(old.engineFallbackReason)
    }

    /// IOS-037 lot 2 : la fiche relit ce que le serveur sert en plus (test Android compris), le nom du
    /// Wi-Fi seulement pour son propriétaire ; l'envoi iOS porte la même note, à grandeur égale.
    /// Séance iPhone du 24/11 : la fiche d'un test tout juste mesuré n'avait pas ses connexions
    /// parallèles, et l'envoi transmettait le réglage (2 ou 3) quand iPerf3 en ouvre au moins 4.
    func testSubmittedStreamCountIsTheOneTheEngineOpened() throws {
        var measured = SpeedtestRunResult(label: "local", downloadMbps: 80, downloadAverageMbps: 80, downloadMaxMbps: 90,
                                          durationSeconds: 24.6, connectionType: .cellular, cellularTechnology: .fourG,
                                          createdAt: Date(timeIntervalSince1970: 1_795_190_000))
        XCTAssertEqual(SpeedtestSubmission.iosPayload(from: measured, streams: 2, deviceModel: "iPhone").testDuration, 25,
                       "arrondie comme la fiche locale, que la colonne entière du serveur ne tronque plus à 24")
        measured.streamCount = 4
        XCTAssertEqual(SpeedtestSubmission.iosPayload(from: measured, streams: 2, deviceModel: "iPhone").streams, 4,
                       "le nombre réellement ouvert, pas le réglage")
        let stored = try JSONDecoder().decode(SpeedtestRunResult.self, from: JSONEncoder().encode(measured))
        XCTAssertEqual(stored.streamCount, 4, "l'historique local le garde pour la fiche")
        measured.streamCount = nil
        XCTAssertEqual(SpeedtestSubmission.iosPayload(from: measured, streams: 2, deviceModel: "iPhone").streams, 2,
                       "un ancien résultat garde le réglage")
    }

    /// Même séance : « Bouygues Telecom · SIM Bouygues Telecom Telecom 5G SA ». Le réseau servi
    /// (« Bouygues ») et la SIM (« Bouygues Telecom ») sont le même opérateur, et tout « Bouygues »
    /// de la ligne prenait le nom complet.
    func testNetworkLineNamesTheOperatorOnce() {
        func cellular(network: String, sim: String) -> SpeedtestRunResult {
            SpeedtestRunResult(label: "local", downloadMbps: 80, downloadAverageMbps: 80, downloadMaxMbps: 90,
                               durationSeconds: 10, connectionType: .cellular, cellularTechnology: .fiveGSA,
                               networkOperatorName: network, carrierName: sim, createdAt: Date(timeIntervalSince1970: 1_795_190_000))
        }
        let same = cellular(network: "Bouygues", sim: "Bouygues Telecom")
        XCTAssertEqual(same.networkShareDisplayName, "Bouygues 5G SA")
        XCTAssertEqual(SpeedtestDetailContent.networkLine(same.networkShareDisplayName, served: "Bouygues", label: "Bouygues Telecom"),
                       "Bouygues Telecom 5G SA")
        XCTAssertEqual(cellular(network: "Free", sim: "Free Mobile").networkShareDisplayName, "Free 5G SA")
        XCTAssertEqual(cellular(network: "SFR", sim: "RED by SFR").networkShareDisplayName, "SFR · SIM RED by SFR 5G SA",
                       "une autre marque reste une autre SIM")
        XCTAssertEqual(SpeedtestDetailContent.networkLine("Bouygues · SIM Bouygues Telecom 5G SA", served: "Bouygues", label: "Bouygues Telecom"),
                       "Bouygues Telecom · SIM Bouygues Telecom 5G SA", "seul le nom du réseau change")
    }

    func testServedSpeedtestExtrasAndTheSubmittedLoadedLatencyGrade() throws {
        let served = try detail("""
        {"id":"cksp2","timestamp":"2026-11-24T10:00:00.000Z","averageSpeed":300,"connectionType":"wifi","connectionKind":"wifi",
         "uploadServerName":"Paris BBR","wifiSsid":"Maison-5G","radioTechChangedDuringTest":true,
         "bufferbloatGrade":"B","bufferbloatDeltaMs":21,"packetLossPct":12.5,"pingSampleCount":8,"streams":16}
        """)
        let owner = SpeedtestAccountHistory.runResult(from: served)
        XCTAssertEqual(owner.uploadServerName, "Paris BBR")
        XCTAssertEqual(owner.wifiSSID, "Maison-5G")
        XCTAssertEqual(owner.networkChangedDuringTest, true)
        XCTAssertEqual(owner.servedBufferbloatGrade, "B")
        XCTAssertEqual(owner.packetLossPct, 12.5)
        XCTAssertEqual(owner.pingSampleCount, 8)
        XCTAssertEqual(owner.streamCount, 16)
        let loss = Locale.current.decimalSeparator == "," ? "12,5" : "12.5"
        XCTAssertEqual(SpeedtestDetailContent.packetLossText(12.5, pings: 8),
                       SQAddress.appIsFrench ? "\(loss) % sur 8 pings" : "\(loss) % over 8 pings")
        XCTAssertNil(SpeedtestAccountHistory.runResult(from: served, includesPrivateDetails: false).wifiSSID)
        let bogus = try detail(#"{"id":"x","bufferbloatGrade":"Z","packetLossPct":140}"#)
        XCTAssertNil(bogus.bufferbloatGrade)
        XCTAssertNil(bogus.packetLossPct)

        // Envoi : moyenne en charge du pire sens (57) contre moyenne au repos (24) → 33 ms, C.
        var local = SpeedtestRunResult(label: "t", downloadMbps: 300, downloadAverageMbps: 300, downloadMaxMbps: 310,
                                       pingMs: 24, pingMinMs: 14, pingDlMs: 42, pingUlMs: 57,
                                       durationSeconds: 20, connectionType: .wifi, wifiSSID: " Maison-5G ",
                                       serverName: "Paris BBR", downloadServerName: "Paris BBR",
                                       downloadServerHost: "paris.bbr.test", pingServerHost: "paris.bbr.test",
                                       uploadServerHost: "paris.bbr.test")
        local.packetLossPct = 0
        local.pingSampleCount = 7
        var payload = SpeedtestSubmission.iosPayload(from: local, streams: 16, deviceModel: "test")
        XCTAssertEqual(payload.bufferbloatGrade, "C")
        XCTAssertEqual(payload.bufferbloatDeltaMs, 33)
        XCTAssertEqual(payload.pingMeasuredOnTestServer, true)
        XCTAssertEqual(payload.uploadServerName, "Paris BBR")
        XCTAssertEqual(payload.wifiSsid, "Maison-5G")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        XCTAssertEqual((json["wifi"] as? [String: Any])?["ssid"] as? String, "Maison-5G")
        XCTAssertEqual(json["packetLossPct"] as? Double, 0)
        XCTAssertEqual(json["pingSampleCount"] as? Int, 7)
        // Latence visée ailleurs que sur le serveur du test : pas de note ; jamais de nom de Wi-Fi en cellulaire.
        let elsewhere = SpeedtestRunResult(label: "t", downloadMbps: 300, downloadAverageMbps: 300, downloadMaxMbps: 310,
                                           pingMs: 24, pingDlMs: 42, durationSeconds: 20, connectionType: .cellular,
                                           wifiSSID: "Maison-5G", downloadServerHost: "paris.bbr.test", pingServerHost: "1.1.1.1")
        payload = SpeedtestSubmission.iosPayload(from: elsewhere, streams: 16, deviceModel: "test")
        XCTAssertNil(payload.bufferbloatGrade)
        XCTAssertEqual(payload.pingMeasuredOnTestServer, false)
        XCTAssertNil(payload.wifiSsid)

        // Perte de paquets, comme Android : échos sans réponse sur échos envoyés, chauffe exclue.
        XCTAssertEqual(speedtestPacketLoss(sent: 7, received: 7), SpeedtestPingLoss(percent: 0, samples: 7))
        XCTAssertEqual(speedtestPacketLoss(sent: 7, received: 6), SpeedtestPingLoss(percent: 14.3, samples: 7))
        XCTAssertEqual(speedtestPacketLoss(sent: 7, received: 9)?.percent, 0, "jamais de perte négative")
        XCTAssertNil(speedtestPacketLoss(sent: 0, received: 0), "rien envoyé : perte inconnue, pas 0 %")
    }

    func testServerDetailBecomesTheSameCardAsALocalTest() throws {
        let result = SpeedtestAccountHistory.runResult(from: try detail("""
        {"id":"cksp1","timestamp":"2026-10-20T10:00:00.000Z","downloadSpeed":410,"averageSpeed":312.4,
         "downloadMax":401,"uploadAvg":48.2,"uploadMax":60,"pingMin":18,"ping":21,"jitter":3.4,
         "testDuration":15,"connectionType":"CELLULAR","networkType":"5G NSA","mobileOperator":"Orange",
         "latitude":45.76,"longitude":4.83,"downloadServerName":"Cloudflare Paris","deviceModel":"iPhone 16"}
        """))
        XCTAssertEqual(result.downloadAverageMbps, 312.4, "the average leads, never the raw peak")
        XCTAssertEqual(result.downloadMaxMbps, 401)
        XCTAssertEqual(result.uploadAverageMbps, 48.2)
        XCTAssertEqual(result.pingMinMs, 18)
        XCTAssertEqual(result.connectionType, .cellular)
        XCTAssertEqual(result.cellularTechnology, .fiveGNSA)
        XCTAssertEqual(result.networkOperatorName, "Orange")
        XCTAssertEqual(result.coordinate?.latitude, 45.76)
        XCTAssertEqual(result.downloadServerName, "Cloudflare Paris")
        XCTAssertEqual(result.durationSeconds, 15)
    }

    /// cmw9share0nonoperateur01 : un nom qui n'est pas un opérateur n'atteint ni la fiche,
    /// ni l'image, ni la légende de partage.
    func testANameThatIsNotAnOperatorIsDropped() throws {
        let base = #""id":"x","timestamp":"2026-03-11T10:00:00.000Z","averageSpeed":80,"connectionType":"CELLULAR","networkType":"LTE""#
        // Serveur antérieur à MVNO-1 r3 : seul un nom de la palette est gardé.
        let legacy = SpeedtestAccountHistory.runResult(from: try detail("{\(base),\"mobileOperator\":\"Cloudflare, Inc.\"}"))
        XCTAssertNil(legacy.networkOperatorName)
        XCTAssertNil(SpeedtestShareImageRenderer.shareText(for: legacy).range(of: "Cloudflare"))
        XCTAssertEqual(SpeedtestAccountHistory.runResult(from: try detail("{\(base),\"mobileOperator\":\"Orange\"}")).networkOperatorName, "Orange")
        // MVNO-1 r3 : le serveur dit s'il a reconnu le réseau.
        let unknown = try detail("{\(base),\"mobileOperator\":\"Cloudflare, Inc.\",\"operatorDisplay\":{\"brand\":null,\"brandSource\":null,\"network\":\"Cloudflare, Inc.\",\"networkKey\":null}}")
        XCTAssertNil(SpeedtestAccountHistory.runResult(from: unknown).networkOperatorName)
        let known = try detail("{\(base),\"mobileOperator\":\"Bouygues\",\"operatorDisplay\":{\"brand\":null,\"brandSource\":null,\"network\":\"Bouygues Telecom\",\"networkKey\":\"BOUYGUES\"}}")
        XCTAssertEqual(SpeedtestAccountHistory.runResult(from: known).networkOperatorName, "Bouygues Telecom")
        // Une forme inattendue ne fait pas échouer le détail.
        XCTAssertNil(try detail("{\(base),\"operatorDisplay\":\"x\"}").operatorDisplay)
    }

    /// MVNO-1 r3 (servi le 10/11) : « <marque> · réseau <réseau> » quand l'API sert une
    /// marque (vrai MVNO, test Android), sinon le réseau reconnu seul.
    func testServedBrandReadsBrandThenNetwork() throws {
        let display = SpeedtestServedOperatorDisplay(brand: "La Poste Mobile", network: "Bouygues Telecom", networkKey: "BOUYGUES")
        let brand = SQAddress.appIsFrench
            ? "La Poste Mobile · réseau Bouygues Telecom" : "La Poste Mobile · Bouygues Telecom network"
        XCTAssertEqual(SpeedtestAccountHistory.operatorLabel(display: display, raw: "La Poste Mobile"), brand)
        XCTAssertEqual(SpeedtestAccountHistory.operatorLabel(display: .init(brand: nil, network: "Orange", networkKey: "ORANGE"), raw: "Sosh"), "Orange")
        XCTAssertEqual(SpeedtestAccountHistory.operatorLabel(display: .init(brand: "La Poste Mobile", network: "Cloudflare, Inc.", networkKey: nil), raw: nil), "La Poste Mobile")
        XCTAssertNil(SpeedtestAccountHistory.operatorLabel(display: .init(brand: nil, network: "Cloudflare, Inc.", networkKey: nil), raw: "Cloudflare, Inc."))
        XCTAssertEqual(SpeedtestAccountHistory.operatorLabel(display: nil, raw: "Orange"), "Orange")

        let base = #""id":"x","timestamp":"2026-11-10T10:00:00.000Z","averageSpeed":80,"connectionType":"CELLULAR","networkType":"LTE""#
        let result = SpeedtestAccountHistory.runResult(from: try detail("{\(base),\"mobileOperator\":\"Bouygues Telecom\",\"operatorDisplay\":{\"brand\":\"La Poste Mobile\",\"brandSource\":\"sim-column\",\"network\":\"Bouygues Telecom\",\"networkKey\":\"BOUYGUES\"}}"))
        XCTAssertEqual(result.networkOperatorName, "Bouygues Telecom", "le partage nomme le réseau")
        XCTAssertEqual(result.networkShareDisplayName, "\(brand) 4G")

        let listed = try JSONDecoder.signalQuest.decode(SocialShareableSpeedtest.self, from: Data("""
        {"id":"y","averageSpeed":50,"networkType":"LTE","mobileOperator":"Bouygues Telecom",
         "operatorDisplay":{"brand":"La Poste Mobile","brandSource":"sim-column","network":"Bouygues Telecom","networkKey":"BOUYGUES"}}
        """.utf8))
        XCTAssertEqual(AccountSpeedtestRow(test: listed).subtitleLine, "4G · \(brand)")
    }

    /// iPhone à l'étranger (choix d'Alexandre du 25/12) : l'opérateur de la SIM et la mention
    /// « itinérance », partout où le nom s'affiche. Avec un réseau connu (Android), rien ne change.
    func testRoamingWithoutANetworkNamesTheSIMAndSaysRoaming() throws {
        let label = String(localized: "\("Free Mobile") · itinérance")
        let served = #""operatorDisplay":{"brand":"Free Mobile","brandSource":"sim-roaming","network":null,"networkKey":null}"#
        let reread = SpeedtestAccountHistory.runResult(from: try detail(
            #"{"id":"tr","timestamp":"2026-12-25T10:00:00.000Z","averageSpeed":1156,"uploadSpeed":103,"ping":109,"connectionType":"5G NSA","networkType":"CELLULAR","marketCode":"TR","# + served + "}"))
        XCTAssertNil(reread.networkOperatorName, "aucun réseau attribué")
        XCTAssertEqual(SpeedtestDetailContent.operatorLabel(for: reread), label)
        XCTAssertEqual(SpeedtestDetailContent.networkLine(for: reread), String(localized: "\("Free Mobile 5G NSA") · itinérance"))
        XCTAssertEqual(SpeedtestHistoryRow(result: reread).subtitleLine, "5G NSA · \(label)")
        let line = try XCTUnwrap(SQShareCardBuilder.networkLine(for: reread))
        XCTAssertEqual([line.name, line.detail], [label, "5G NSA"])
        XCTAssertNotNil(line.barColor, "la couleur de Free")

        // Le même test, encore dans l'historique de l'iPhone sous son nom court.
        var local = SpeedtestRunResult(label: "local", downloadMbps: 80, downloadAverageMbps: 80, downloadMaxMbps: 90,
                                       durationSeconds: 10, connectionType: .cellular, cellularTechnology: .fiveGNSA, networkOperatorName: "Free")
        XCTAssertEqual(SpeedtestDetailContent.operatorLabel(for: local), "Free Mobile")
        local.roamsWithoutNetwork = true
        XCTAssertEqual(SpeedtestDetailContent.operatorLabel(for: local), label)
        XCTAssertEqual(SpeedtestDetailContent.networkLine(for: local), String(localized: "\("Free Mobile 5G NSA") · itinérance"))

        let listed = try JSONDecoder.signalQuest.decode(SocialShareableSpeedtest.self, from: Data(
            (#"{"id":"y","averageSpeed":50,"networkType":"5G NSA","mobileOperator":null,"# + served + "}").utf8))
        XCTAssertTrue(AccountSpeedtestRow(test: listed).subtitleLine.hasSuffix(label), AccountSpeedtestRow(test: listed).subtitleLine)
        XCTAssertEqual(SpeedtestAccountHistory.operatorLabel(
            display: .init(brand: "Free", network: "Orange", networkKey: "ORANGE", brandSource: "sim-roaming"), raw: nil),
                       String(localized: "\("Free") · réseau \("Orange")"))
    }

    /// AIRMOB-1 (servi le 20/11) : un MVNO multi-réseaux reconnu à son AS s'affiche par sa
    /// marque seule, sans réseau ni couleur, et cette marque ne part jamais à l'envoi.
    func testAirmobBrandIsShownWithoutANetworkAndNeverSent() throws {
        func detected(_ json: String) throws -> DetectedOperator {
            try JSONDecoder.signalQuest.decode(DetectedOperator.self, from: Data(json.utf8))
        }
        let airmob = try detected(#"{"operatorKey":null,"label":null,"shortLabel":null,"color":null,"viaVpn":false,"source":"ip-asn","mvnoKey":"AIRMOB","mvnoLabel":"Airmob","networkKnown":false}"#)
        XCTAssertEqual(airmob.brandWithoutNetwork, "Airmob")
        XCTAssertNil(try detected(#"{"operatorKey":"ORANGE","label":"Orange","shortLabel":"Orange","viaVpn":false,"mvnoKey":null,"mvnoLabel":null,"networkKnown":true}"#).brandWithoutNetwork)
        XCTAssertNil(try detected(#"{"operatorKey":null,"viaVpn":true,"mvnoLabel":"Airmob","networkKnown":false}"#).brandWithoutNetwork, "sous VPN, rien")
        XCTAssertNil(try detected(#"{"operatorKey":null,"label":null,"viaVpn":false}"#).brandWithoutNetwork, "serveur antérieur")

        // Test relu : la marque servie, aucun réseau.
        let base = #""id":"x","timestamp":"2026-11-20T10:00:00.000Z","averageSpeed":80,"uploadSpeed":20,"ping":24,"connectionType":"CELLULAR","networkType":"LTE""#
        let reread = SpeedtestAccountHistory.runResult(from: try detail("{\(base),\"operatorDisplay\":{\"brand\":\"Airmob\",\"brandSource\":\"ip-asn\",\"network\":null,\"networkKey\":null}}"))
        XCTAssertNil(reread.networkOperatorName)
        XCTAssertEqual(reread.displayOperatorName, "Airmob")
        XCTAssertEqual(reread.networkShareDisplayName, "Airmob 4G")
        XCTAssertEqual(SQShareCardBuilder.operatorDisplayName(for: reread), "Airmob")
        let line = try XCTUnwrap(SQShareCardBuilder.networkLine(for: reread))
        XCTAssertEqual(line.name, "Airmob")
        XCTAssertNil(line.barColor, "aucune couleur de réseau")
        XCTAssertNotNil(SpeedtestShareImageRenderer.shareText(for: reread).range(of: "Airmob"))

        // Mesure de l'iPhone : la marque vient de /api/speedtest/operator, l'envoi l'ignore.
        func local(_ connection: NetworkConnectionKind) -> SpeedtestRunResult {
            SpeedtestRunResult(label: "local", downloadMbps: 80, downloadAverageMbps: 80, downloadMaxMbps: 90,
                               durationSeconds: 10, connectionType: connection, cellularTechnology: .fourG,
                               createdAt: Date(timeIntervalSince1970: 1_795_190_000), servedBrand: airmob.brandWithoutNetwork)
        }
        let measured = local(.cellular)
        XCTAssertEqual(measured.displayOperatorName, "Airmob")
        XCTAssertEqual(SpeedtestHistoryRow(result: measured).subtitleLine, "4G · Airmob")
        let payload = SpeedtestSubmission.iosPayload(from: measured, streams: 4, deviceModel: "iPhone")
        XCTAssertNil(payload.mobileOperator, "la marque n'est pas un réseau")
        XCTAssertNil(payload.operatorKey)
        XCTAssertNil(payload.mvnoKey, "le serveur relit l'AS lui-même")
        XCTAssertNil(payload.mvnoName)
        XCTAssertNil(local(.wifi).displayOperatorName, "jamais en Wi-Fi : l'IP décrit la box")
    }

    /// CONN-KIND v2 (A6) : la génération affichée est celle que le serveur a corrigée par preuve
    /// radio ; une réponse plus ancienne garde la lecture brute.
    func testServedGenerationWinsOverTheRawOne() throws {
        let corrected = try detail(#"{"id":"ck1","timestamp":"2026-11-24T10:00:00.000Z","averageSpeed":208,"connectionType":"4G","connectionKind":"CELLULAR_5G_NSA","networkType":"CELLULAR"}"#)
        XCTAssertEqual(SpeedtestAccountHistory.runResult(from: corrected).cellularTechnology, .fiveGNSA)
        XCTAssertEqual(SpeedtestAccountHistory.runResult(from: corrected).connectionType, .cellular)
        XCTAssertEqual(SpeedtestAccountHistory.servedTechnology(corrected), "5G NSA")
        let wifi = try detail(#"{"id":"ck2","timestamp":"2026-11-24T10:00:00.000Z","averageSpeed":300,"connectionType":"4G","connectionKind":"WIFI","networkType":"WIFI"}"#)
        XCTAssertEqual(SpeedtestAccountHistory.runResult(from: wifi).connectionType, .wifi)
        XCTAssertNil(SpeedtestAccountHistory.runResult(from: wifi).cellularTechnology, "R3 : un test Wi-Fi n'a pas de génération")
        let older = try detail(#"{"id":"ck3","timestamp":"2026-11-24T10:00:00.000Z","averageSpeed":80,"connectionType":"4G"}"#)
        XCTAssertEqual(SpeedtestAccountHistory.runResult(from: older).cellularTechnology, .fourG)
        let vague = try detail(#"{"id":"ck4","timestamp":"2026-11-24T10:00:00.000Z","averageSpeed":80,"connectionType":"5G SA","connectionKind":"CELLULAR_5G"}"#)
        XCTAssertEqual(SpeedtestAccountHistory.runResult(from: vague).cellularTechnology, .fiveGSA, "« CELLULAR_5G » rend la main au brut")
        let vagueOverFourG = try detail(#"{"id":"ck5","timestamp":"2026-11-24T10:00:00.000Z","averageSpeed":208,"connectionType":"4G","connectionKind":"CELLULAR_5G"}"#)
        XCTAssertNil(SpeedtestAccountHistory.runResult(from: vagueOverFourG).cellularTechnology, "R1 sans LTE : jamais la 4G corrigée")
        XCTAssertEqual(SpeedtestAccountHistory.runResult(from: vagueOverFourG).connectionType, .cellular)
        let desktop = try detail(#"{"id":"ck6","timestamp":"2026-11-24T10:00:00.000Z","averageSpeed":50,"connectionType":"4G","connectionKind":"UNKNOWN"}"#)
        XCTAssertNil(SpeedtestAccountHistory.runResult(from: desktop).cellularTechnology, "R4 : aucune génération")
        XCTAssertEqual(SpeedtestAccountHistory.runResult(from: desktop).connectionType, .other)
    }

    func testNetworkKindIsReadWithoutGuessing() {
        XCTAssertEqual(SpeedtestAccountHistory.cellularTechnology("LTE"), .fourG)
        XCTAssertNil(SpeedtestAccountHistory.cellularTechnology("5G"), "5G alone is neither NSA nor SA")
        XCTAssertEqual(SpeedtestAccountHistory.connectionKind("wifi", technology: nil), .wifi)
        XCTAssertEqual(SpeedtestAccountHistory.connectionKind(nil, technology: .fourG), .cellular)
        XCTAssertEqual(SpeedtestAccountHistory.connectionKind(nil, technology: nil), .other)
    }

    /// CONN-KIND v1 : le classement du serveur l'emporte, `UNKNOWN` ou une valeur
    /// d'une future v2 rendent la main à la lecture brute.
    func testServedConnectionKindIsPreferred() {
        XCTAssertEqual(SpeedtestAccountHistory.connectionKind(served: "CELLULAR_5G"), .cellular)
        XCTAssertEqual(SpeedtestAccountHistory.connectionKind(served: "CELLULAR"), .cellular)
        XCTAssertEqual(SpeedtestAccountHistory.connectionKind(served: "ETHERNET"), .wired)
        XCTAssertEqual(SpeedtestAccountHistory.connectionKind(served: "WIFI"), .wifi)
        XCTAssertNil(SpeedtestAccountHistory.connectionKind(served: "UNKNOWN"))
        XCTAssertNil(SpeedtestAccountHistory.connectionKind(served: "SATELLITE"))
        XCTAssertNil(SpeedtestAccountHistory.connectionKind(served: nil))
    }

    /// Revue du détail (choix d'Alexandre du 22/11) : la commune, l'adresse, le moteur
    /// et le serveur de réception servis remplissent la fiche de l'auteur ; les bandes
    /// (QA-045) et le signal d'un test Android forment le bloc « Signal ».
    func testServedPlaceBandsAndSignalFillTheAuthorsDetail() throws {
        let served = try detail("""
        {"id":"cksp2","timestamp":"2026-11-20T10:00:00.000Z","averageSpeed":212,"connectionType":"CELLULAR",
         "networkType":"5G NSA","mobileOperator":"Orange","latitude":46.159,"longitude":-1.152,
         "city":"La Rochelle","address":"Rue du Minage, 17000 La Rochelle","engine":"iperf3",
         "downloadServerHost":"par.example.net","downloadServerPort":9210,
         "rsrp":-95.4,"rsrq":-11,"snr":14,
         "carriers":[{"tech":"LTE","band":3,"role":"primary"},{"tech":"LTE","band":7,"role":"secondary"},
                     {"tech":"LTE","band":3,"role":"secondary"},{"tech":"NR","band":78,"role":"secondary"},
                     {"tech":"GSM","band":900,"role":"secondary"},{"tech":"NR","band":2000,"role":"secondary"}]}
        """)
        let mine = SpeedtestAccountHistory.runResult(from: served)
        XCTAssertEqual(mine.city, "La Rochelle")
        XCTAssertEqual(mine.address, "Rue du Minage, 17000 La Rochelle")
        XCTAssertEqual(mine.engine, "iperf3")
        XCTAssertEqual(mine.downloadServerHost, "par.example.net")
        XCTAssertEqual(mine.downloadServerPort, 9210)
        let theirs = SpeedtestAccountHistory.runResult(from: served, includesPrivateDetails: false)
        XCTAssertNil(theirs.city, "ni commune ni adresse pour le test d'un autre membre")
        XCTAssertNil(theirs.address)

        let radio = SpeedtestAccountHistory.servedRadio(from: served)
        XCTAssertEqual(radio.bands, "B3 + B7 · n78", "principale d'abord, B3 une seule fois, GSM et n2000 écartés")
        XCTAssertEqual(radio.readings.map(\.label), ["RSRP", "RSRQ", "SINR"])
        XCTAssertEqual(radio.readings.map(\.value), ["-95 dBm", "-11 dB", "14 dB"])
        XCTAssertEqual(radio.readings.map(\.level), [.fair, .good, .good], "seuils SS-RSRP, SS-RSRQ et SINR de l'échelle v3")

        // Une 5G principale passe devant ; un ancien serveur ou un test Wi-Fi n'a pas de bandes.
        XCTAssertEqual(SpeedtestAccountHistory.bandsLine([
            SpeedtestServingCarrier(tech: "NR", band: 78, role: "primary"),
            SpeedtestServingCarrier(tech: "LTE", band: 20, role: "secondary"),
        ]), "n78 · B20")
        XCTAssertNil(SpeedtestAccountHistory.bandsLine([]))
        let base = #""id":"w","timestamp":"2026-11-20T10:00:00.000Z","averageSpeed":90"#
        XCTAssertNil(try detail("{\(base),\"connectionType\":\"WIFI\",\"carriers\":[]}").carriers?.first)
        XCTAssertNil(try detail("{\(base),\"carriers\":{\"tech\":\"LTE\"}}").carriers, "une forme inattendue ne casse pas le détail")

        // Un test iOS (ni bandes ni signal) n'a pas de bloc ; une sentinelle ou une valeur
        // hors plage ne donne pas de ligne.
        XCTAssertTrue(SpeedtestAccountHistory.servedRadio(from: try detail("{\(base),\"networkType\":\"4G\"}")).isEmpty)
        let sentinel = SpeedtestAccountHistory.servedRadio(from: try detail("{\(base),\"networkType\":\"LTE\",\"rsrp\":0,\"rsrq\":-60,\"snr\":8}"))
        XCTAssertEqual(sentinel.readings.map(\.label), ["SINR"])
        XCTAssertEqual(SpeedtestAccountHistory.servedRadio(from: try detail("{\(base),\"networkType\":\"5G SA\",\"rsrp\":-85}")).readings.first?.level,
                       .good, "« 5G SA » se lit en SS-RSRP")

        // La forme lue sur la prod le 22/11 (test Android public) : la technologie est dans
        // `connectionType`, `networkType` vaut « CELLULAR ». Le bloc garde ses trois mesures
        // et la ligne Réseau sa technologie.
        let production = try detail("""
        {\(base),"connectionType":"5G SA","networkType":"CELLULAR","connectionKind":"CELLULAR_5G_SA",
         "rsrp":-94,"rsrq":-10,"snr":12,"carriers":[{"tech":"NR","band":78,"role":"primary"}]}
        """)
        let productionRadio = SpeedtestAccountHistory.servedRadio(from: production)
        XCTAssertEqual(productionRadio.bands, "n78")
        XCTAssertEqual(productionRadio.readings.map(\.label), ["RSRP", "RSRQ", "SINR"])
        XCTAssertEqual(productionRadio.readings.map(\.level), [.fair, .good, .fair])
        XCTAssertEqual(SpeedtestAccountHistory.runResult(from: production).cellularTechnology, .fiveGSA)
    }
}

