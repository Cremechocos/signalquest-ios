import XCTest
@testable import SignalQuest

/// Vague 5 : verrou entre mesures (SPD-3), quantité de données annoncée (SPD-9), commune du
/// partage (EXP-3), période de l'Accueil (ACC-5) et mesures du verdict (ACC-7).
@MainActor
final class Wave5SpeedtestHomeTests: XCTestCase {
    private final class Box: @unchecked Sendable {
        var busy: String?
        var engines = 0
    }

    private func model(_ box: Box) -> ExperienceTestsModel {
        ExperienceTestsModel(environment: .init(
            makeEngine: { _, _ in
                box.engines += 1
                return ExperienceTestsModelTests.FakeSuite(
                    result: ExperienceRun(tests: ExperienceTestsResult(), bytesUsed: 0, durationMs: 0, stop: nil,
                                          failures: [:], usage: [:]),
                    reuse: nil)
            },
            context: { _ in .init(operatorKey: nil, marketCode: nil) },
            save: { _, _ in .nothingMeasured },
            localItems: { [] },
            recentLatency: { nil },
            appVersion: "1.0",
            busyReason: { box.busy }
        ))
    }

    // MARK: SPD-3

    func testExperienceRefusesToStartWhileAnotherMeasurementRuns() async {
        let box = Box()
        box.busy = "occupé"
        let model = model(box)
        await model.start()
        XCTAssertEqual(model.blockedMessage, "occupé")
        XCTAssertFalse(model.running)
        XCTAssertEqual(box.engines, 0, "rien n'est lancé, donc rien n'est consommé")
        box.busy = nil
        await model.start()
        XCTAssertNil(model.blockedMessage)
        XCTAssertEqual(box.engines, 1)
        XCTAssertFalse(model.running, "le verrou est relâché à la fin du test")
    }

    func testBusyReasonUsesTheMessagesAlreadyShownElsewhere() {
        XCTAssertNil(ExperienceBusyReason.message(driveTestRunning: false, speedtestRunning: false))
        XCTAssertEqual(ExperienceBusyReason.message(driveTestRunning: true, speedtestRunning: true),
                       String(localized: "Un Drive Test est en cours : ouvre-le pour suivre ses mesures, ou arrête-le avant un test simple."))
        XCTAssertEqual(ExperienceBusyReason.message(driveTestRunning: false, speedtestRunning: true),
                       SpeedtestBusyError.alreadyRunning.errorDescription)
    }

    // MARK: SPD-9

    func testAnnouncedDataFollowsTheChosenDuration() {
        // Chauffe de 2 à 3 s en plus de la durée, à 125 Mo/s (1 Gb/s).
        XCTAssertEqual(SpeedtestDataNotice.maxMegabytes(durationSeconds: 10), 1_700)
        XCTAssertEqual(SpeedtestDataNotice.maxMegabytes(durationSeconds: 5), 1_000)
        XCTAssertEqual(SpeedtestDataNotice.maxMegabytes(durationSeconds: 30), 4_600)
        XCTAssertGreaterThan(SpeedtestDataNotice.maxMegabytes(durationSeconds: 10), 1_000,
                             "plus « plusieurs centaines de Mo » en très haut débit")
    }

    // MARK: EXP-3

    func testApproximateCityNeverFallsBackToAStreet() {
        XCTAssertEqual(SQShareCardBuilder.city(fromAddress: "12 rue des Lilas, 69003 Lyon"), "Lyon")
        XCTAssertEqual(SQShareCardBuilder.city(fromAddress: "3 place Dorian, 42000 St Étienne"), "St Étienne")
        XCTAssertEqual(SQShareCardBuilder.city(fromAddress: "Rue de Rivoli, Paris"), "")
        XCTAssertEqual(SQShareCardBuilder.city(fromAddress: "12 rue des Lilas"), "")
        XCTAssertEqual(SQShareCardBuilder.city(fromAddress: "221B Baker Street, London"), "")
        XCTAssertEqual(SQShareCardBuilder.city(fromAddress: "12345 Rue de la Paix"), "")
    }

    // MARK: ACC-5

    func testComparisonOpensOnThePeriodItIsGiven() {
        XCTAssertEqual(ZoneMetricsModel(period: .all).period, .all)
        XCTAssertEqual(ZoneMetricsModel().period, .default)
    }

    // MARK: ACC-7

    func testVerdictCountsSignalAndSpeedtestsSeparatelyAndOnlyWhenUsed() {
        XCTAssertEqual(NearbyNetworkQualityService.usedSampleCounts(signal: 10, speed: 3).signal, 10)
        XCTAssertEqual(NearbyNetworkQualityService.usedSampleCounts(signal: 10, speed: 3).speed, 3)
        let sparse = NearbyNetworkQualityService.usedSampleCounts(signal: 10, speed: 2)
        XCTAssertEqual(sparse.signal, 10)
        XCTAssertEqual(sparse.speed, 0, "deux speedtests ne font pas de médiane : ils ne comptent pas")
    }
}
