import XCTest
@testable import SignalQuest

/// Passage d'un résultat de speedtest au modèle de la carte de partage.
///
/// Le rendu est vérifié ailleurs (`SQShareCardRenderTests`, par pièces jointes à
/// regarder) ; ici on vérifie ce qu'aucun coup d'œil ne rattrape : les nombres
/// affichés, les échelles, et les replis quand une donnée manque.
final class SQShareCardBuilderTests: XCTestCase {

    /// Locale figée : le séparateur décimal fait partie de ce qu'on vérifie.
    private let locale = Locale(identifier: "fr_FR")

    private func result(
        downloadSeries: [Double]? = Array(repeating: 700, count: 20),
        uploadSeries: [Double]? = Array(repeating: 120, count: 20),
        pingMin: Double? = 14,
        pingMedian: Double? = 18,
        pingAverage: Double? = 24,
        loadedPings: Bool = true,
        pingDl: Double? = 42,
        pingUl: Double? = 57,
        connection: NetworkConnectionKind = .cellular,
        ssid: String? = nil,
        /// En Wi-Fi, ce champ porte le FAI résolu par IP/ASN — pas l'opérateur SIM.
        operatorName: String? = nil,
        technology: CellularRadioTechnology? = .fiveGSA,
        city: String? = "Lyon",
        address: String? = nil,
        pingHost: String? = "paris.bbr.test"
    ) -> SpeedtestRunResult {
        SpeedtestRunResult(
            id: UUID(),
            label: "test",
            downloadMbps: 770.24,
            downloadAverageMbps: 770.24,
            downloadMaxMbps: 812.4,
            uploadMbps: 126.44,
            uploadAverageMbps: 126.44,
            uploadMaxMbps: 131.0,
            pingMs: pingAverage,
            pingMedianMs: pingMedian,
            pingMinMs: pingMin,
            pingMaxMs: 30,
            jitterMs: 1.44,
            pingDlMs: loadedPings ? pingDl : nil,
            jitterDlMs: loadedPings ? 6.2 : nil,
            pingUlMs: loadedPings ? pingUl : nil,
            jitterUlMs: loadedPings ? 9.4 : nil,
            pingProtocol: "ICMP",
            durationSeconds: 14,
            connectionType: connection,
            cellularTechnology: connection == .wifi || connection == .wired ? nil : technology,
            networkOperatorName: operatorName ?? (connection == .cellular ? "Orange" : nil),
            wifiSSID: ssid,
            city: city,
            address: address,
            serverName: "Paris BBR (Bouygues)",
            downloadServerName: "Paris BBR (Bouygues)",
            downloadServerHost: "paris.bbr.test",
            createdAt: Date(timeIntervalSince1970: 1_780_000_000),
            downloadSeriesMbps: downloadSeries,
            uploadSeriesMbps: uploadSeries,
            deviceModel: "iPhone 17 Pro (iPhone18,1)",
            osVersion: "iOS 27",
            pingServerHost: pingHost
        )
    }

    private func model(
        _ result: SpeedtestRunResult,
        options: SpeedtestShareOptions = .init()
    ) -> SQShareCardModel {
        SQShareCardBuilder.model(
            for: result,
            theme: .dark,
            locale: locale,
            options: options
        )
    }

    /// Couleur en hexadécimal : une `Color` SwiftUI convertie n'est pas `==` à
    /// la même teinte construite en `UIColor`.
    private func hex(_ color: UIColor?) -> UInt32? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard let color, color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return UInt32((r * 255).rounded()) << 16 | UInt32((g * 255).rounded()) << 8 | UInt32((b * 255).rounded())
    }

    // MARK: Nombres

    func testDisplayedNumbersMatchTheResult() {
        let card = model(result())
        XCTAssertEqual(card.download, .init(number: "770", unit: "Mb/s"))
        // Avec courbes, le MAX s'écrit sur elles et pas sous les chiffres.
        XCTAssertNil(card.downloadPeakText)
        XCTAssertEqual(card.downloadGraph?.maxText, "MAX 812\u{00A0}Mb/s")
        XCTAssertEqual(card.downloadGraph?.maxValue, 812.4)
        XCTAssertEqual(card.upload, .init(number: "126", unit: "Mb/s"))
        XCTAssertNil(card.uploadPeakText)
        XCTAssertEqual(card.uploadGraph?.maxText, "MAX 131\u{00A0}Mb/s")
        XCTAssertEqual(card.latencyLabel, "Latence min.")
        XCTAssertEqual(card.latency, .init(number: "14", unit: "ms"))
        XCTAssertEqual(card.latencyAverageText, "Moyenne 24 ms")
        // Valeur extrême de la planche : milliers séparés par U+202F.
        let slow = model(result(pingMin: 1_234))
        XCTAssertEqual(slow.latency, .init(number: "1\u{202F}234", unit: "ms"))
    }

    /// Sans courbe, le MAX reste sous le chiffre de sa phase.
    func testMaxStaysUnderTheFigureWithoutCurve() {
        let card = model(result(downloadSeries: nil, uploadSeries: nil))
        XCTAssertNil(card.downloadGraph)
        XCTAssertEqual(card.downloadPeakText, "MAX 812\u{00A0}Mb/s")
        XCTAssertEqual(card.uploadPeakText, "MAX 131\u{00A0}Mb/s")
    }

    /// Un pic qui s'écrit comme le débit n'apporte rien : pas de ligne.
    func testPeakEqualToTheAverageIsOmitted() {
        let sample = SpeedtestRunResult(label: "flat", downloadMbps: 84.21, downloadAverageMbps: 84.21,
            downloadMaxMbps: 84.24, uploadAverageMbps: 20, uploadMaxMbps: 20, durationSeconds: 10, connectionType: .wifi)
        let card = model(sample)
        XCTAssertNil(card.downloadPeakText)
        XCTAssertNil(card.uploadPeakText)
    }

    /// Règle du 20/10 : une décimale sous 10, entier de 10 à 999, Gb/s à trois
    /// décimales dès 1 000 — les bascules jugées sur la valeur arrondie.
    func testThroughputFollowsTheSharedNumberRule() {
        func text(_ mbps: Double) -> String? {
            SQShareCardBuilder.throughput(mbps, locale: locale).map { "\($0.number) \($0.unit)" }
        }
        XCTAssertEqual(text(7.54), "7,5 Mb/s")
        XCTAssertEqual(text(7), "7 Mb/s", "Décimale facultative : jamais « 7,0 » (02/11)")
        XCTAssertEqual(text(9.94), "9,9 Mb/s")
        XCTAssertEqual(text(12.5), "13 Mb/s", "Demi vers le haut, jamais au pair")
        XCTAssertEqual(text(9.96), "10 Mb/s")
        XCTAssertEqual(text(84.24), "84 Mb/s")
        XCTAssertEqual(text(214.4), "214 Mb/s")
        XCTAssertEqual(text(999.6), "1,000 Gb/s")
        XCTAssertEqual(text(1_722), "1,722 Gb/s")
        XCTAssertEqual(text(12_408.6), "12,409 Gb/s")
        XCTAssertNil(text(0), "Jamais de zéro : la ligne disparaît")
        XCTAssertNil(text(.nan))
    }

    /// Une valeur absente retire sa ligne : jamais de zéro ni de tiret.
    func testMissingValuesRemoveTheirLine() {
        XCTAssertNil(model(result(pingMin: nil, pingMedian: nil, pingAverage: nil)).latency)
        let noLoad = model(result(loadedPings: false))
        XCTAssertEqual(noLoad.rows.map(\.label), ["Gigue au repos", "Serveur"])
        XCTAssertNil(model(result(downloadSeries: nil)).downloadGraph)
    }

    /// Sans minimum : la médiane puis la moyenne, sous « Latence », sans ligne Moyenne.
    func testLatencyFallsBackToMedianThenAverage() {
        let median = model(result(pingMin: nil))
        XCTAssertEqual(median.latencyLabel, "Latence")
        XCTAssertEqual(median.latency?.number, "18")
        XCTAssertNil(median.latencyAverageText)
        XCTAssertEqual(model(result(pingMin: nil, pingMedian: nil)).latency?.number, "24")
    }

    /// Sous charge, un sens par ligne : latence · gigue (règle du 20/10). La note
    /// se pose sur le pire sens, à grandeur égale comme Android (choix du 24/11) :
    /// moyenne en charge 57 contre moyenne au repos 24, 33 ms → C, en envoi ici.
    func testUnderLoadRowsShowEachDirectionAndGradeTheWorst() {
        let rows = model(result()).rows
        XCTAssertEqual(rows.map(\.label), ["Sous charge", "Sous charge", "Gigue au repos", "Serveur"])
        XCTAssertEqual(rows[0].arrow, .down)
        XCTAssertEqual(rows[1].arrow, .up)
        XCTAssertEqual(rows[0].value, "42 ms · gigue 6,2 ms")
        XCTAssertNil(rows[0].grade)
        XCTAssertEqual(rows[1].value, "57 ms · gigue 9,4 ms")
        XCTAssertEqual(rows[1].grade?.letter, "C")
        XCTAssertEqual(rows[2].value, "1,4 ms")
        XCTAssertEqual(rows[3].value, "Paris BBR (Bouygues)")
        // Ping visé ailleurs que sur le serveur du test : les valeurs restent, sans note.
        XCTAssertTrue(model(result(pingHost: "1.1.1.1")).rows.allSatisfy { $0.grade == nil })
        // Un seul sens mesuré : une seule ligne, qui porte la note.
        let downloadOnly = model(result(pingUl: nil)).rows
        XCTAssertEqual(downloadOnly.first?.label, "Sous charge")
        XCTAssertEqual(downloadOnly.first?.arrow, .down)
        XCTAssertNotNil(downloadOnly.first?.grade)
        XCTAssertEqual(downloadOnly[1].label, "Gigue au repos")
        // Valeur extrême de la spec commune : milliers séparés par U+202F en français.
        XCTAssertEqual(model(result(pingDl: 2_876)).rows.first?.value, "2\u{202F}876 ms · gigue 6,2 ms")
    }

    func testLoadedLatencyGradeThresholds() {
        func grade(_ loaded: Double) -> String? {
            // À grandeur égale (choix du 24/11, comme Android) : la moyenne au repos sert de référence.
            SQShareCardBuilder.loadedLatency(for: result(pingMin: 14, pingAverage: 20, loadedPings: true, pingDl: loaded, pingUl: nil))?.grade.letter
        }
        XCTAssertEqual(grade(25), "A")
        XCTAssertEqual(grade(50), "B")
        XCTAssertEqual(grade(80), "C")
        XCTAssertEqual(grade(220), "D")
        XCTAssertEqual(grade(221), "F")
        XCTAssertEqual(grade(10), "A", "Une latence chargée plus basse n'est pas une hausse négative")
    }

    /// Latence au repos mesurée ailleurs que sur le serveur du test (ou inconnue) :
    /// l'écart ne mesure pas la charge, la ligne disparaît.
    func testUnderLoadNeedsTheIdleLatencyOnTheTestServer() {
        XCTAssertNil(SQShareCardBuilder.loadedLatency(for: result(pingHost: "1.1.1.1")))
        XCTAssertNil(SQShareCardBuilder.loadedLatency(for: result(pingHost: nil)))
        XCTAssertNotNil(SQShareCardBuilder.loadedLatency(for: result(pingHost: "PARIS.bbr.test")))
    }

    // MARK: Séries

    func testLongSeriesIsDownsampled() {
        let series = (0..<200).map { Double($0) }
        let graph = model(result(downloadSeries: series)).downloadGraph
        XCTAssertEqual(graph?.points.count, 32)
        XCTAssertGreaterThan(graph?.points.first ?? 0, 0)
        XCTAssertLessThan(graph?.points.last ?? 0, 200)
    }

    /// Le haut du tracé est le plus grand du MAX et des fenêtres tracées : le
    /// pointillé du MAX ne sort jamais du tracé (planche du 20/10).
    func testGraphScaleIncludesTheMax() {
        let graph = model(result(downloadSeries: [100, 200, 300])).downloadGraph
        XCTAssertEqual(graph?.localMax ?? 0, 812.4, accuracy: 0.001)
        let above = model(result(downloadSeries: [100, 200, 900])).downloadGraph
        XCTAssertEqual(above?.localMax ?? 0, 900, accuracy: 0.001)
    }

    /// Un échantillon aberrant est un artefact de mesure : il est borné, sinon il
    /// écrase l'échelle et aplatit toute la courbe.
    func testAbsurdSamplesAreClamped() {
        let graph = model(result(downloadSeries: [100, 999_999, 200])).downloadGraph
        XCTAssertEqual(graph?.points.max() ?? 0, 20_000, accuracy: 0.001)
    }

    func testNonFiniteSamplesAreDropped() {
        let graph = model(result(downloadSeries: [100, .nan, .infinity, -5, 300])).downloadGraph
        XCTAssertEqual(graph?.points, [100, 300])
    }

    func testCurvesUseInkForDownloadAndBrandForUpload() {
        let card = model(result())
        XCTAssertEqual(card.downloadGraph?.accentColor, UIColor(hex: 0x1C201E))
        XCTAssertEqual(card.uploadGraph?.accentColor, UIColor(hex: 0xA8123A))
    }

    // MARK: En-tête et pied

    func testHeaderCarriesOperatorThenGeneration() {
        let network = model(result()).network
        XCTAssertEqual(network?.name, "Orange")
        XCTAssertEqual(network?.detail, "5G SA")
        XCTAssertEqual(hex(network?.barColor), 0xFF7900)
    }

    /// #834 : Free s'appelle « Free Mobile » sur le réseau mobile et « Free » sur sa box,
    /// quel que soit le nom que l'IP a donné.
    func testFreeIsNamedByItsLinkType() {
        XCTAssertEqual(model(result(operatorName: "Free")).network?.name, "Free Mobile")
        XCTAssertEqual(model(result(operatorName: "Free Mobile")).network?.name, "Free Mobile")
        XCTAssertEqual(model(result(connection: .wifi, operatorName: "Free Mobile")).network?.name, "Free")
        XCTAssertEqual(model(result(connection: .wired, operatorName: "Free SAS")).network?.name, "Free")
        XCTAssertEqual(model(result(connection: .wifi, operatorName: "Orange")).network?.name, "Orange")
    }

    /// cmw8share0bouygues0001 : le nom long de la palette pour tout opérateur
    /// connu, quel que soit le nom reçu ; un nom hors palette reste tel quel.
    func testKnownOperatorsUseTheirFullName() {
        XCTAssertEqual(model(result(operatorName: "Bouygues")).network?.name, "Bouygues Telecom")
        XCTAssertEqual(model(result(connection: .wifi, operatorName: "BOUYGUES TELECOM")).network?.name, "Bouygues Telecom")
        XCTAssertEqual(model(result(operatorName: "sfr")).network?.name, "SFR")
        XCTAssertEqual(model(result(connection: .wifi, operatorName: "Sosh Réseau Local")).network?.name, "Sosh Réseau Local")
    }

    /// SA et NSA, comme l'image d'Android : iOS les distingue, l'image aussi.
    func testHeaderTellsNonStandaloneApart() {
        XCTAssertEqual(model(result(technology: .fiveGNSA)).network?.detail, "5G NSA")
        XCTAssertEqual(model(result(technology: .fourG)).network?.detail, "4G")
    }

    /// « Ville · hébergé par X » pour un POP du catalogue ; la variante de
    /// congestion, le fournisseur répété et la mire « +90 ms » ne s'y lisent pas.
    func testServerRowNamesCityThenHost() {
        func text(_ id: String?, stored: String = "Nom enregistré") -> String? {
            let run = SpeedtestRunResult(
                label: "test", downloadMbps: 100, downloadAverageMbps: 100, downloadMaxMbps: 110,
                durationSeconds: 10, connectionType: .cellular, serverName: stored,
                downloadServerName: stored, downloadServerId: id, createdAt: Date()
            )
            return SQShareCardBuilder.serverText(for: run, catalog: iperfPublicServers)
        }
        XCTAssertEqual(text("rbx"), "Roubaix · hébergé par OVH")
        XCTAssertEqual(text("bytel_paris_bbr"), "Paris · hébergé par Bouygues")
        XCTAssertEqual(text("online_net6_90ms"), "Paris · hébergé par Scaleway")
        XCTAssertEqual(text("milkywan_cbo"), "Croissy-Beaubourg · hébergé par MilkyWan")
        XCTAssertEqual(text(nil, stored: "Cloudflare · Paris"), "Cloudflare · Paris")
        XCTAssertEqual(text("inconnu", stored: "Cloudflare · Paris"), "Cloudflare · Paris")
    }

    /// Le SSID identifie un foyer et l'image est faite pour être publiée : il n'y
    /// figure jamais, sur aucune plateforme.
    func testSsidNeverReachesTheCard() {
        let card = model(result(connection: .wifi, ssid: "Maison-Germain", operatorName: "Free"))
        let rendered = [card.network?.name ?? "", card.network?.detail ?? "", card.deviceCityText]
            + card.rows.map(\.value)
        XCTAssertFalse(rendered.contains { $0.contains("Maison") })
    }

    /// C'est le FAI — résolu par IP/ASN, donc muet sur le réseau local — qui
    /// prend la place du SSID : « Free · Wi-Fi », barre à sa couleur.
    func testWifiHeaderCarriesTheIspInsteadOfTheSsid() {
        let network = model(result(connection: .wifi, ssid: "Maison-Germain", operatorName: "Free")).network
        XCTAssertEqual(network?.name, "Free")
        XCTAssertEqual(network?.detail, "Wi-Fi")
        XCTAssertEqual(hex(network?.barColor), 0x6B7280)
    }

    /// Retour d'Alexandre du 25/12 : un test Wi-Fi de l'iPhone ne portait aucun nom, l'image écrivait
    /// « Wi-Fi » seul. Le fournisseur reconnu à l'IP y figure, sans partir au serveur avec le test.
    func testAWifiTestMadeOnTheIphoneNamesTheProviderOnTheImageOnly() throws {
        var measured = result(connection: .wifi, ssid: "Maison-Germain")
        measured.accessProviderName = "Free"
        let network = model(measured).network
        XCTAssertEqual(network?.name, "Free")
        XCTAssertEqual(network?.detail, "Wi-Fi")
        XCTAssertEqual(measured.networkShareDisplayName, "Wi‑Fi · Free")
        XCTAssertNil(measured.displayOperatorName)
        // Nom complet (Alexandre, 25/12), sur l'image comme dans la fiche, même si le serveur sert le court.
        for name in ["Bouygues", "Bouygues Telecom", "BOUYGUES"] {
            var box = result(connection: .wifi)
            box.accessProviderName = name
            XCTAssertEqual(model(box).network?.name, "Bouygues Telecom")
            XCTAssertEqual(SpeedtestDetailContent.networkLine(for: box), "Wi‑Fi · Bouygues Telecom")
            XCTAssertEqual(SpeedtestDetailContent.networkLine(for: result(connection: .wifi, operatorName: name)),
                           "Wi‑Fi · Bouygues Telecom")
        }
        XCTAssertEqual(SpeedtestDetailContent.networkLine(for: result(operatorName: "Bouygues")), "Bouygues Telecom 5G SA")
        XCTAssertEqual(SQBrand.accessProviderName("Free Mobile"), "Free")
        XCTAssertEqual(SQBrand.accessProviderName("OVHcloud"), "OVHcloud")
        // L'image seulement : ni le texte, ni l'envoi, où le test compterait pour le réseau mobile de Free.
        XCTAssertFalse(SpeedtestShareImageRenderer.shareText(for: measured).contains("Free"))
        let payload = SpeedtestSubmission.iosPayload(from: measured, streams: 4, deviceModel: "iPhone18,1")
        XCTAssertNil(payload.mobileOperator)
        XCTAssertNil(payload.operatorKey)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(payload), as: UTF8.self).contains("Free"))
        // Gardé avec le test, et un ancien test sans ce champ se relit.
        let saved = try JSONEncoder().encode(measured)
        XCTAssertEqual(try JSONDecoder().decode(SpeedtestRunResult.self, from: saved).accessProviderName, "Free")
        var older = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        older["accessProviderName"] = nil
        let reread = try JSONDecoder().decode(SpeedtestRunResult.self, from: JSONSerialization.data(withJSONObject: older))
        XCTAssertNil(reread.accessProviderName)
        XCTAssertEqual(model(reread).network?.name, "Wi-Fi")
    }

    func testTheProviderIsLookedUpOnABoxOnlyAndNeverBehindAVpn() async {
        struct Slow: NetworkOperatorServicing {
            func resolve(viaVpn: Bool) async -> DetectedOperator? {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                return nil
            }
        }
        struct Lookup: NetworkOperatorServicing {
            func resolve(viaVpn: Bool) async -> DetectedOperator? {
                DetectedOperator(operatorKey: viaVpn ? nil : "FREE", label: viaVpn ? nil : "Free Mobile",
                                 shortLabel: viaVpn ? nil : "Free", color: nil, viaVpn: viaVpn)
            }
        }
        func path(_ connection: NetworkConnectionKind) -> NetworkPathStatus {
            NetworkPathStatus(connection: connection, cellularTechnology: nil, operatorName: nil, operatorMcc: nil,
                              operatorMnc: nil, isExpensive: false, isConstrained: false)
        }
        func service(vpn: Bool, lookup: NetworkOperatorServicing = Lookup()) -> SpeedtestService {
            SpeedtestService(api: APIClient(config: .test, credentials: CredentialStore(tokenStore: InMemoryTokenStore())),
                             networkOperator: lookup, vpnIsActive: { vpn })
        }
        let home = await service(vpn: false).accessProviderName(for: path(.wifi))
        let cable = await service(vpn: false).accessProviderName(for: path(.wired))
        let mobile = await service(vpn: false).accessProviderName(for: path(.cellular))
        let tunnel = await service(vpn: true).accessProviderName(for: path(.wifi))
        XCTAssertEqual(home, "Free")
        XCTAssertEqual(cable, "Free")
        XCTAssertNil(mobile, "en cellulaire, le nom suit l'autre chemin")
        XCTAssertNil(tunnel)
        // Un serveur lent ne retient pas le résultat du test.
        let began = Date()
        let late = await service(vpn: false, lookup: Slow()).accessProviderName(for: path(.wifi))
        XCTAssertNil(late)
        XCTAssertLessThan(Date().timeIntervalSince(began), 10)
    }

    /// FAI inconnu : « Wi-Fi » seul et sans barre plutôt qu'un opérateur inventé.
    func testWifiHeaderFallsBackToWifiAlone() {
        let network = model(result(connection: .wifi, ssid: "Maison-Germain")).network
        XCTAssertEqual(network?.name, "Wi-Fi")
        XCTAssertNil(network?.detail)
        XCTAssertNil(network?.barColor)
    }

    /// FAI hors palette : son nom sans barre — le gris de repli se lirait « Free ».
    func testUnknownIspKeepsItsNameWithoutABar() {
        let network = model(result(connection: .wifi, operatorName: "OVHcloud")).network
        XCTAssertEqual(network?.name, "OVHcloud")
        XCTAssertEqual(network?.detail, "Wi-Fi")
        XCTAssertNil(network?.barColor)
    }

    /// Sous VPN, l'adresse vue est celle du tunnel : la techno seule, sans barre.
    func testVpnHeaderKeepsTheTechnologyAlone() {
        let network = model(result(connection: .other, operatorName: "M247", technology: .fourG)).network
        XCTAssertEqual(network?.name, "4G")
        XCTAssertNil(network?.detail)
        XCTAssertNil(network?.barColor)
        XCTAssertNil(model(result(connection: .other, technology: nil)).network)
    }

    func testDateReadsAsASentence() {
        XCTAssertTrue(model(result()).dateText?.contains("mai 2026 à") == true, model(result()).dateText ?? "nil")
    }

    /// L'identifiant machine relève du diagnostic : la carte n'affiche que le nom
    /// commercial de l'appareil.
    func testFooterKeepsTheMarketingNameOnly() {
        let card = model(result())
        XCTAssertEqual(card.deviceCityText, "iPhone 17 Pro · Lyon")
    }

    func testCityFallsBackToTheAddress() {
        let card = model(result(city: nil, address: "12 rue des Lilas, 69003 Lyon"))
        XCTAssertTrue(card.deviceCityText.hasSuffix("· Lyon"), card.deviceCityText)
    }

    /// Rien plutôt qu'un « France » par défaut : une localisation fausse vaut
    /// moins qu'une absence.
    func testMissingLocationLeavesOnlyTheDevice() {
        let card = model(result(city: nil, address: nil))
        XCTAssertEqual(card.deviceCityText, "iPhone 17 Pro")
    }

    func testPrivacyOptionsHideOnlyContextualMetadata() {
        let sample = result()
        let full = model(sample)
        let privateCard = model(
            sample,
            options: SpeedtestShareOptions(
                includeNetworkContext: false,
                includeApproximateLocation: false,
                includeDevice: false,
                includeRadioDetails: false,
                includeServerDetails: false,
                includeTimestamp: false
            )
        )

        XCTAssertNil(privateCard.network)
        XCTAssertNil(privateCard.dateText)
        XCTAssertFalse(privateCard.rows.contains { $0.label == "Serveur" })
        XCTAssertEqual(privateCard.deviceCityText, "")

        // Le résultat lui-même reste partageable et ne change jamais avec les
        // options de confidentialité.
        XCTAssertEqual(privateCard.download, full.download)
        XCTAssertEqual(privateCard.upload, full.upload)
        XCTAssertEqual(privateCard.latency, full.latency)
        XCTAssertEqual(privateCard.downloadGraph?.points, full.downloadGraph?.points)
        XCTAssertEqual(privateCard.uploadGraph?.points, full.uploadGraph?.points)
    }

    func testDeviceAndApproximateLocationCanBeHiddenIndependently() {
        let sample = result()
        XCTAssertEqual(
            model(sample, options: .init(includeApproximateLocation: false)).deviceCityText,
            "iPhone 17 Pro"
        )
        XCTAssertEqual(
            model(sample, options: .init(includeDevice: false)).deviceCityText,
            "Lyon"
        )
    }

    /// Le texte joint est la légende chiffrée commune (#1010) : les chiffres de l'image,
    /// l'opérateur seulement sur le réseau mobile et si le contexte réseau reste coché ;
    /// jamais de lieu, de serveur ni de lien.
    func testShareTextIsTheMeasuredCaption() {
        // Unité après chaque débit (presentation-v1 sans ratePair, 815e42e1 du 15/11).
        let cellular = result(operatorName: "Bouygues")
        XCTAssertEqual(SpeedtestShareImageRenderer.shareText(for: cellular, language: .fr),
                       "↓ 770\u{00A0}Mb/s · ↑ 126\u{00A0}Mb/s · 14\u{00A0}ms de latence chez Bouygues Telecom, mesuré avec #SignalQuest")
        XCTAssertEqual(SpeedtestShareImageRenderer.shareText(for: cellular, language: .en),
                       "↓ 770\u{00A0}Mb/s · ↑ 126\u{00A0}Mb/s · 14\u{00A0}ms latency on Bouygues Telecom, measured with #SignalQuest")
        // Contexte réseau décoché, ou Wi-Fi (le FAI de l'image n'entre pas dans la légende).
        let withoutOperator = "↓ 770\u{00A0}Mb/s · ↑ 126\u{00A0}Mb/s · 14\u{00A0}ms de latence, mesuré avec #SignalQuest"
        XCTAssertEqual(SpeedtestShareImageRenderer.shareText(for: cellular, options: .init(includeNetworkContext: false), language: .fr), withoutOperator)
        XCTAssertEqual(SpeedtestShareImageRenderer.shareText(for: result(connection: .wifi, operatorName: "Free"), language: .fr), withoutOperator)
        // Latence de l'image : la médiane quand le minimum manque.
        XCTAssertTrue(SpeedtestShareImageRenderer.shareText(for: result(pingMin: nil), language: .fr).contains(" 18\u{00A0}ms "))
        for language in ExperienceShareLanguage.allCases {
            let text = SpeedtestShareImageRenderer.shareText(for: cellular, language: language)
            for leak in ["Lyon", "paris.bbr", "signalquest.fr", "\n"] {
                XCTAssertFalse(text.contains(leak), leak)
            }
        }
        // Tout ou rien : sans latence, la légende sans chiffre.
        XCTAssertEqual(SpeedtestShareImageRenderer.shareText(for: result(pingMin: nil, pingMedian: nil, pingAverage: nil), language: .fr),
                       "Débit et latence, mesurés avec #SignalQuest")
    }

    func testExportFilenameDoesNotExposeInternalResultIdentifier() throws {
        let sample = result()
        let url = try SQShareCardBuilder.renderPNG(for: sample, theme: .dark)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertFalse(url.lastPathComponent.contains(sample.id.uuidString))
        XCTAssertTrue(url.lastPathComponent.hasPrefix("sq_speedtest_share_"))
        XCTAssertEqual(url.pathExtension, "png")
    }

    // MARK: Couleurs

    /// L'échelle de qualité (Drive Test, cadran) reste saturée au-delà de 1 —
    /// l'image A ne l'emploie plus, mais le thème est partagé.
    func testQualityScaleSaturatesAboveOne() {
        let theme = SQShareCardTheme.dark
        XCTAssertEqual(theme.qualityColor(ratio: 2), theme.speedPalette.last, "saturé au-delà de 1")
    }

    /// Échelle de latence INVERSÉE : une latence basse doit tomber sur le vert.
    func testLowLatencyIsGreenAndHighLatencyIsRed() {
        let theme = SQShareCardTheme.dark
        XCTAssertEqual(theme.latencyColor(ms: 5), theme.speedPalette.last)
        XCTAssertEqual(theme.latencyColor(ms: 400), theme.speedPalette.first)
    }

    // MARK: Bout en bout

    /// L'image telle qu'un partage la produit, en pièces jointes à REGARDER à côté
    /// des références A-ios.png et A-sans-courbe-ni-radio.png.
    func testRendersFromAnActualResult() throws {
        try XCTSkipUnless(SQShareFonts.areEmbedded, "Polices absentes — carte en Helvetica")
        let sample = result(
            downloadSeries: (0..<40).map { 120 + Double($0) * 18 },
            uploadSeries: (0..<40).map { 20 + Double($0) * 2.6 }
        )
        let image = SQShareCardRenderer.render(SQShareCardBuilder.model(for: sample, theme: .dark, locale: locale))
        XCTAssertEqual(image.size.width, 2_400, accuracy: 1)
        XCTAssertEqual(image.size.height, 1_260, accuracy: 1)
        let attachment = XCTAttachment(image: image)
        attachment.name = "partage-a-cellulaire"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testRendersAWifiCardCarryingTheIspNotTheSsid() throws {
        try XCTSkipUnless(SQShareFonts.areEmbedded, "Polices absentes — carte en Helvetica")
        let sample = result(
            downloadSeries: (0..<40).map { 300 + Double($0) * 9 },
            uploadSeries: (0..<40).map { 40 + Double($0) * 1.5 },
            connection: .wifi,
            ssid: "Maison-Germain",
            operatorName: "Free"
        )
        let attachment = XCTAttachment(image: SQShareCardBuilder.renderImage(for: sample, theme: .light))
        attachment.name = "partage-a-wifi"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testRendersPrivacyReducedPreview() throws {
        try XCTSkipUnless(SQShareFonts.areEmbedded, "Polices absentes — carte en Helvetica")
        let options = SpeedtestShareOptions(
            includeNetworkContext: false,
            includeApproximateLocation: false,
            includeDevice: false,
            includeRadioDetails: false,
            includeServerDetails: false,
            includeTimestamp: false
        )
        let image = SQShareCardBuilder.renderImage(for: result(downloadSeries: nil, uploadSeries: nil), theme: .light, options: options)
        let attachment = XCTAttachment(image: image)
        attachment.name = "partage-a-confidentialite-maximale"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(image.size.width, 2_400, accuracy: 1)
        XCTAssertEqual(image.size.height, 1_260, accuracy: 1)
    }
}
