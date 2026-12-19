import CarPlay
import Combine
import XCTest
@testable import SignalQuest

/// Verrouille l'écran Speedtest CarPlay (Lot 5).
///
/// Les enjeux ici ne sont pas la justesse de la mesure — le moteur est celui de
/// l'app, déjà couvert ailleurs — mais ce qu'on montre à quelqu'un qui conduit :
/// une seule valeur qui bouge, un seul test à la fois, et des chiffres qui ne
/// défilent pas trop vite pour être lus.
@MainActor
final class CarPlaySpeedtestTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    // MARK: - Cadence d'affichage

    /// Le moteur émet plusieurs fois par seconde. Rejouer chaque émission ferait
    /// défiler des chiffres illisibles et malmènerait CarPlay.
    func testRefreshIsThrottled() {
        var throttle = SpeedtestRefreshThrottle()
        XCTAssertTrue(throttle.shouldEmit(now: t0, phaseChanged: false))
        XCTAssertFalse(throttle.shouldEmit(now: t0.addingTimeInterval(0.1), phaseChanged: false))
        XCTAssertTrue(throttle.shouldEmit(now: t0.addingTimeInterval(0.6), phaseChanged: false))
    }

    /// Un changement de phase passe TOUJOURS : « Envoi » qui succède à
    /// « Réception » est l'information la plus utile du test, la retarder d'une
    /// demi-seconde n'a aucun sens.
    func testPhaseChangeAlwaysPassesThroughTheThrottle() {
        var throttle = SpeedtestRefreshThrottle()
        _ = throttle.shouldEmit(now: t0, phaseChanged: false)
        XCTAssertTrue(throttle.shouldEmit(now: t0.addingTimeInterval(0.05), phaseChanged: true))
    }

    // MARK: - Un seul test à la fois

    func testAccessChangeCancelsTheCarPlayMeasurementOnceInEitherDirection() {
        for start in [NetworkConnectionKind.wifi, .cellular] {
            let changes = CurrentValueSubject<NetworkConnectionKind, Never>(start)
            var cancellations = 0
            let observer = CarPlayCoordinator.observeSpeedtestNetwork(changes, from: start) { cancellations += 1 }
            defer { observer.cancel() }
            changes.send(.other)
            changes.send(start)
            XCTAssertEqual(cancellations, 0)
            let next: NetworkConnectionKind = start == .wifi ? .cellular : .wifi
            changes.send(next)
            changes.send(start)
            changes.send(next)
            XCTAssertEqual(cancellations, 1)
        }
    }

    func testChangingDownloadPortClearsPreviousStreamHandshakeTimes() {
        let stream = SpeedtestLiveProgress(
            phase: .download, pingLiveMs: 18, pingFinalMs: 18, jitterMs: 4,
            pingProtocol: "TCP", pingSampleCount: 4, pingSampleTarget: 8, serverName: "A"
        )
        let retry = stream.merging(.init(phase: .download, serverName: "A", stage: "portChange"))
        XCTAssertNil(retry.pingLiveMs)
        XCTAssertNil(retry.pingFinalMs)
        XCTAssertNil(retry.jitterMs)
        XCTAssertNil(retry.pingProtocol)
        XCTAssertEqual(retry.pingSampleCount, 0)
        XCTAssertEqual(retry.pingSampleTarget, 0)
        XCTAssertEqual(stream.merging(.init(phase: .upload, stage: "portChange")).pingFinalMs, 18)
    }

    /// Pendant la mesure, aucun bouton : deux tests concurrents se fausseraient
    /// mutuellement, et le conducteur n'a pas à deviner lequel il regarde.
    func testNoButtonWhileRunning() {
        let template = SpeedtestTemplateBuilder.make(
            state: .running(SpeedtestLiveProgress(phase: .download, currentMbps: 87)),
            actions: .init(start: {})
        )
        XCTAssertTrue(template.actions.isEmpty)
    }

    /// Au repos, une seule pression suffit à lancer — pas de réglage, pas de
    /// saisie : c'est une contrainte de revue autant que d'ergonomie.
    func testSingleTapToStart() {
        let template = SpeedtestTemplateBuilder.make(state: .idle(last: nil), actions: .init(start: {}))
        XCTAssertEqual(template.actions.count, 1)
    }

    func testFailureOffersARetry() {
        let template = SpeedtestTemplateBuilder.make(state: .failed("Réseau indisponible"),
                                                     actions: .init(start: {}))
        XCTAssertEqual(template.actions.count, 1)
        XCTAssertEqual(template.items.first?.detail, "Réseau indisponible")
    }

    // MARK: - Ce qui s'affiche

    func testPreparationAndFallbackDoNotDisplayAPingOrZeroRate() {
        let preparing = SpeedtestTemplateBuilder.items(for: .running(.init(phase: .ping, stage: "preparation")))
        XCTAssertEqual(preparing.first?.detail, String(localized: "Préparation"))
        XCTAssertEqual(preparing.count, 1)

        let server = SpeedtestTemplateBuilder.items(for: .running(.init(phase: .ping, serverName: "B", stage: "serverChange")))
        XCTAssertEqual(server.first?.detail, String(localized: "Changement de serveur"))
        XCTAssertEqual(server.last?.detail, "B")

        let port = SpeedtestTemplateBuilder.items(for: .running(.init(phase: .download, serverName: "A", stage: "portChange")))
        XCTAssertEqual(port.first?.detail, String(localized: "Changement de port"))
        XCTAssertFalse(port.contains { $0.title == String(localized: "Débit") })

        let warmup = SpeedtestTemplateBuilder.items(for: .running(.init(phase: .upload, uploadLiveMbps: 0, stage: "warmup")))
        XCTAssertFalse(warmup.contains { $0.title == String(localized: "Débit") })
    }

    /// Une seule valeur qui bouge à la fois : afficher les trois métriques
    /// ferait défiler trois nombres simultanément devant quelqu'un qui conduit.
    func testOnlyTheActivePhaseMetricIsShown() {
        let download = SpeedtestTemplateBuilder.items(
            for: .running(SpeedtestLiveProgress(phase: .download, currentMbps: 87, pingLiveMs: 24)))
        XCTAssertTrue(download.contains { $0.title == String(localized: "Débit") })
        XCTAssertFalse(download.contains { $0.title == String(localized: "Latence") })

        let ping = SpeedtestTemplateBuilder.items(
            for: .running(SpeedtestLiveProgress(phase: .ping, currentMbps: 0, pingLiveMs: 24)))
        XCTAssertTrue(ping.contains { $0.title == String(localized: "Latence") })
        XCTAssertFalse(ping.contains { $0.title == String(localized: "Débit") })
    }

    /// Sans mesure passée, on explique quoi faire plutôt que d'afficher un vide.
    func testEmptyStateExplainsWhatToDo() {
        let items = SpeedtestTemplateBuilder.items(for: .idle(last: nil))
        XCTAssertEqual(items.count, 1)
        XCTAssertFalse(items[0].detail?.isEmpty ?? true)
    }

    /// Toutes les phases doivent avoir un libellé : un état sans nom laisserait
    /// l'écran figé sur une valeur vide au milieu du test.
    func testEveryPhaseHasALabel() {
        let phases: [SpeedtestPhase] = [.idle, .ping, .download, .upload, .saving, .finished]
        for phase in phases {
            XCTAssertFalse(SpeedtestTemplateBuilder.phaseLabel(phase).isEmpty, "Phase sans libellé : \(phase)")
        }
        XCTAssertEqual(SpeedtestTemplateBuilder.phaseLabel(.failed("Timeout")), "Timeout")
    }

    /// Au-dessus de 10 Mbit/s, la décimale n'apporte rien et allonge le nombre à
    /// lire ; en dessous, elle distingue 0,8 de 8. L'unité et le séparateur
    /// décimal sont ceux de l'app (`SQUnits`).
    func testThroughputRoundingFavoursReadability() {
        XCTAssertEqual(SpeedtestTemplateBuilder.mbps(187.4), "187 \(SQUnits.throughputUnit(mbps: 187.4))")
        // 8.26 et non 8.25 : ce dernier n'est pas représentable exactement en
        // binaire et `%.1f` l'arrondit à 8.2, ce qui testerait la norme IEEE 754
        // plutôt que notre règle d'affichage.
        XCTAssertEqual(SpeedtestTemplateBuilder.mbps(8.26), SQUnits.throughput(mbps: 8.26))
        XCTAssertEqual(SpeedtestTemplateBuilder.mbps(0.8), SQUnits.throughput(mbps: 0.8))
    }

    /// Plafonds CarPlay, y compris dans l'état le plus chargé.
    func testTemplateStaysWithinCarPlayLimits() {
        let template = SpeedtestTemplateBuilder.make(
            state: .running(SpeedtestLiveProgress(phase: .download, currentMbps: 87,
                                                  serverName: "Paris — OVH")),
            actions: .init(start: {})
        )
        XCTAssertLessThanOrEqual(template.items.count, CarPlayDetailTemplateBuilder.maxItems)
    }

    // MARK: - Verdict, date et réseau (lot 3, maquette du 12/11)

    private func result(download: Double, createdAt: Date, connection: NetworkConnectionKind = .cellular,
                        technology: CellularRadioTechnology? = .fiveGNSA,
                        operatorKey: String? = "bouygues") -> SpeedtestRunResult {
        SpeedtestRunResult(label: "iOS speedtest", downloadMbps: download, downloadAverageMbps: download,
                           downloadMaxMbps: download, uploadMbps: 75, pingMs: 25, durationSeconds: 10,
                           connectionType: connection, cellularTechnology: technology,
                           operatorKey: operatorKey, createdAt: createdAt)
    }

    /// Des chiffres seuls ne disent pas si c'est bien, ni s'ils valent encore :
    /// le titre porte le verdict de l'échelle de l'app et la date.
    func testTitleCarriesTheVerdictAndTheDate() {
        let now = Date()
        let twoHoursAgo = now.addingTimeInterval(-2 * 3_600)
        let title = SpeedtestTemplateBuilder.title(for: .idle(last: result(download: 323, createdAt: twoHoursAgo)),
                                                   now: now)

        XCTAssertEqual(title, "\(SQQualityScale.Throughput.veryGood.label) · "
                       + SpeedtestTemplateBuilder.relativeDate(twoHoursAgo, now: now))
        XCTAssertTrue(SpeedtestTemplateBuilder.relativeDate(twoHoursAgo, now: now).contains("2"))
        XCTAssertEqual(SpeedtestTemplateBuilder.relativeDate(now.addingTimeInterval(-20), now: now),
                       SpeedtestTemplateBuilder.relativeDate(now, now: now),
                       "juste après la mesure : « maintenant », pas « il y a 20 secondes »")
        XCTAssertEqual(SpeedtestTemplateBuilder.title(for: .idle(last: nil)), String(localized: "Speedtest"))
    }

    /// Le libellé interne « iOS speedtest » ne s'affiche plus : quatre valeurs,
    /// dans l'ordre de la maquette.
    func testResultShowsFourValuesWithoutTheInternalLabel() {
        let items = SpeedtestTemplateBuilder.items(for: .idle(last: result(download: 323, createdAt: Date())))

        XCTAssertEqual(items.map(\.title), [String(localized: "Descendant"), String(localized: "Montant"),
                                            String(localized: "Latence"), String(localized: "Réseau")])
        XCTAssertFalse(items.contains { $0.detail == "iOS speedtest" })
        XCTAssertEqual(items.last?.detail, "Bouygues 5G")
    }

    func testNetworkReadsShortCarrierAndGenerationOrWiFi() {
        XCTAssertEqual(SpeedtestTemplateBuilder.networkLabel(result(download: 50, createdAt: Date(),
                                                                    technology: .fourG, operatorKey: "free")),
                       "Free 4G")
        XCTAssertEqual(SpeedtestTemplateBuilder.networkLabel(result(download: 50, createdAt: Date(),
                                                                    connection: .wifi)), "Wi-Fi")
        XCTAssertNil(SpeedtestTemplateBuilder.networkLabel(result(download: 50, createdAt: Date(),
                                                                  technology: nil, operatorKey: nil)))
    }

    /// Au repos, même avec un ancien résultat, on lance un NOUVEAU test.
    func testIdleWithAnOldResultStartsANewTest() {
        let template = SpeedtestTemplateBuilder.make(
            state: .idle(last: result(download: 323, createdAt: Date().addingTimeInterval(-7_200))),
            actions: .init(start: {})
        )
        XCTAssertEqual(template.actions.first?.title, String(localized: "Lancer le test"))
    }
}
