import CoreLocation
import XCTest
@testable import SignalQuest

/// Vague 5 : positions fiables (TRJ-3), GPS introuvable (TRJ-4), batterie faible (TRJ-8)
/// et bilan montré une seule fois (AG4-2).
@MainActor
final class Wave5DriveTripTests: XCTestCase {
    private let epoch = Date(timeIntervalSince1970: 2_000_000_000)

    private func fix(latitude: Double = 48.85, accuracy: Double = 10, at seconds: TimeInterval = 0) -> CLLocation {
        CLLocation(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: 2.35), altitude: 0,
                   horizontalAccuracy: accuracy, verticalAccuracy: -1,
                   timestamp: epoch.addingTimeInterval(seconds))
    }

    /// Degrés de latitude pour parcourir `meters` mètres.
    private func degrees(_ meters: Double) -> Double { meters / 111_195 }

    // MARK: TRJ-3

    func testImpreciseFixesAreIgnoredAndDoNotBecomeTheReference() {
        var filter = DriveTripFixFilter()
        XCTAssertEqual(filter.evaluate(fix(accuracy: 101)), .ignored)
        XCTAssertNil(filter.reference)
        XCTAssertEqual(filter.evaluate(fix(accuracy: -1)), .ignored)
        XCTAssertEqual(filter.evaluate(fix(accuracy: 100)), .accepted)
        XCTAssertEqual(filter.evaluate(fix(latitude: 48.9, accuracy: 300, at: 5)), .ignored)
        XCTAssertEqual(filter.reference?.coordinate.latitude, 48.85)
    }

    func testAnImpossibleJumpIsDroppedButHighSpeedIsNot() {
        var filter = DriveTripFixFilter()
        _ = filter.evaluate(fix(at: 0))
        // 20 km en 2 s : saut impossible.
        XCTAssertEqual(filter.evaluate(fix(latitude: 48.85 + degrees(20_000), at: 2)), .jump)
        // TGV à 320 km/h (89 m/s) pendant 10 s.
        XCTAssertEqual(filter.evaluate(fix(latitude: 48.85 + degrees(890), at: 10)), .accepted)
        // Avion au décollage, 80 m/s.
        XCTAssertEqual(filter.evaluate(fix(latitude: 48.85 + degrees(890 + 800), at: 20)), .accepted)
    }

    func testFixesOlderThanTheReferenceAreIgnored() {
        var filter = DriveTripFixFilter()
        _ = filter.evaluate(fix(at: 10))
        XCTAssertEqual(filter.evaluate(fix(latitude: 48.8501, at: 10)), .ignored)
        XCTAssertEqual(filter.evaluate(fix(latitude: 48.8501, at: 9)), .ignored)
    }

    func testAJumpIsNotAJumpWhenThePositionsAreTooUncertain() {
        let a = fix(accuracy: 90, at: 0)
        let b = fix(latitude: 48.85 + degrees(150), accuracy: 90, at: 1)
        XCTAssertFalse(DriveTripFixFilter.isImpossibleJump(from: a, to: b), "150 m < 90 + 90 : dans le bruit")
    }

    func testAfterThreeConsistentJumpsTheNewPlaceBecomesTheStart() {
        var filter = DriveTripFixFilter()
        _ = filter.evaluate(fix(at: 0))
        let far = 48.85 + degrees(50_000)
        XCTAssertEqual(filter.evaluate(fix(latitude: far, at: 2)), .jump)
        XCTAssertEqual(filter.evaluate(fix(latitude: far + degrees(10), at: 3)), .jump)
        XCTAssertEqual(filter.evaluate(fix(latitude: far + degrees(20), at: 4)), .rebased)
        XCTAssertEqual(filter.reference?.coordinate.latitude ?? 0, far + degrees(20), accuracy: 1e-9)
        XCTAssertEqual(filter.evaluate(fix(latitude: far + degrees(30), at: 5)), .accepted)
    }

    func testScatteredJumpsNeverChangeTheStart() {
        var filter = DriveTripFixFilter()
        _ = filter.evaluate(fix(at: 0))
        for (index, meters) in [20_000.0, 40_000, 60_000, 80_000].enumerated() {
            XCTAssertEqual(filter.evaluate(fix(latitude: 48.85 + degrees(meters), at: Double(index + 2))), .jump)
        }
        XCTAssertEqual(filter.reference?.coordinate.latitude, 48.85)
    }

    func testStationaryNoiseAddsNoDistance() {
        XCTAssertEqual(DriveTripFixFilter.countedDistance(5, accuracy: 5), 0)
        XCTAssertEqual(DriveTripFixFilter.countedDistance(7.9, accuracy: 3), 0)
        XCTAssertEqual(DriveTripFixFilter.countedDistance(25, accuracy: 40), 0, "sous l'imprécision de la position")
        XCTAssertEqual(DriveTripFixFilter.countedDistance(60, accuracy: 40), 60)
        XCTAssertEqual(DriveTripFixFilter.countedDistance(9, accuracy: 5), 9)
        XCTAssertEqual(DriveTripFixFilter.countedDistance(.nan, accuracy: 5), 0)
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date: Date
        init(_ date: Date) { self.date = date }
        var value: Date { lock.withLock { date } }
        func advance(_ seconds: TimeInterval) { lock.withLock { date.addTimeInterval(seconds) } }
    }

    private func makeModel() -> (DriveTestViewModel, LocationService, Clock) {
        let clock = Clock(epoch)
        let service = LocationService(manager: LocationTestDriver(), makeOneShotManager: { LocationTestDriver() },
                                      now: { clock.value }, sleep: { _ in })
        service.receiveLocations([fix()])
        return (DriveTestViewModel(services: AppServices(config: .test, location: service)), service, clock)
    }

    func testTheTripDistanceIgnoresImpreciseFixesAndJumps() {
        let (model, service, clock) = makeModel()
        model.onAppear()
        model.start()
        func send(_ latitude: Double, accuracy: Double = 10) {
            clock.advance(1)
            service.receiveLocations([fix(latitude: latitude, accuracy: accuracy, at: clock.value.timeIntervalSince(epoch))])
        }
        send(48.85)
        send(48.85 + degrees(100))
        XCTAssertEqual(model.distanceMeters, 100, accuracy: 1)
        let trace = model.trace.count

        send(48.85 + degrees(1_500), accuracy: 400)
        XCTAssertEqual(model.distanceMeters, 100, accuracy: 1, "position imprécise")
        send(48.85 + degrees(60_000))
        XCTAssertEqual(model.distanceMeters, 100, accuracy: 1, "saut impossible")
        XCTAssertEqual(model.trace.count, trace)

        send(48.85 + degrees(200))
        XCTAssertEqual(model.distanceMeters, 200, accuracy: 2, "le trajet reprend depuis la dernière bonne position")
        send(48.85 + degrees(203))
        XCTAssertEqual(model.distanceMeters, 200, accuracy: 2, "le bruit à l'arrêt n'ajoute rien")
        model.stop()
        model.onDisappear(isLeavingScreen: true)
    }

    // MARK: TRJ-4

    func testGPSIsLostAfterThreeTestsWithoutPosition() {
        XCTAssertFalse(DriveTestCadence.isGPSLost(testsWithoutFix: 0))
        XCTAssertFalse(DriveTestCadence.isGPSLost(testsWithoutFix: DriveTestCadence.testsWithoutFixBeforePause - 1))
        XCTAssertTrue(DriveTestCadence.isGPSLost(testsWithoutFix: DriveTestCadence.testsWithoutFixBeforePause))
    }

    func testLostGPSPausesWithItsOwnReasonNotTheStationaryOne() {
        // Ancre vieille de 10 minutes : sans le GPS perdu, ce serait la pause « à l'arrêt ».
        let stale = DriveTestCadence.stationarySecondsBeforePause * 3
        XCTAssertEqual(DriveTestCadence.decide(testCount: 3, secondsSinceLastTest: 100, metersMoved: nil,
                                               stationarySeconds: stale, intervalMeters: 500, gpsLost: true),
                       .pausedNoGPS)
        XCTAssertEqual(DriveTestCadence.decide(testCount: 3, secondsSinceLastTest: 100, metersMoved: nil,
                                               stationarySeconds: nil, intervalMeters: 500, gpsLost: true),
                       .pausedNoGPS, "sans aucune position depuis le départ non plus")
        XCTAssertEqual(DriveTestCadence.decide(testCount: 3, secondsSinceLastTest: 100, metersMoved: nil,
                                               stationarySeconds: nil, intervalMeters: 500, gpsLost: false),
                       .testNow)
        XCTAssertEqual(DriveTestCadence.decide(testCount: 0, secondsSinceLastTest: 0, metersMoved: nil,
                                               stationarySeconds: nil, intervalMeters: 500, gpsLost: true),
                       .testNow, "le premier test part toujours")
        XCTAssertEqual(DriveTestCadence.pollSeconds(after: .pausedNoGPS), DriveTestCadence.pausedPollSeconds)
    }

    func testLostGPSNeverTriggersTheThirtyMinuteStop() {
        let limit = DriveTestCadence.stationarySecondsBeforeAutoStop
        XCTAssertTrue(DriveTestCadence.mustStopForInactivity(stationarySeconds: limit, testRunning: false))
        XCTAssertFalse(DriveTestCadence.mustStopForInactivity(stationarySeconds: limit * 3, testRunning: false, gpsLost: true))
    }

    // MARK: TRJ-8

    func testBatteryWarnsOnceAtTenThenStopsAtFive() {
        var watch = DriveTestBatteryWatch(startPercent: 80)
        XCTAssertEqual(watch.evaluate(percent: 11, isCharging: false), .none)
        XCTAssertEqual(watch.evaluate(percent: 10, isCharging: false), .warn)
        XCTAssertEqual(watch.evaluate(percent: 9, isCharging: false), .none)
        XCTAssertEqual(watch.evaluate(percent: 6, isCharging: false), .none)
        XCTAssertEqual(watch.evaluate(percent: 5, isCharging: false), .stop)
        XCTAssertEqual(watch.evaluate(percent: 4, isCharging: false), .none, "un seul arrêt")
    }

    func testBatteryWarningIsNotRepeatedWhenTheLevelOscillates() {
        var watch = DriveTestBatteryWatch(startPercent: 40)
        XCTAssertEqual(watch.evaluate(percent: 10, isCharging: false), .warn)
        XCTAssertEqual(watch.evaluate(percent: 11, isCharging: false), .none)
        XCTAssertEqual(watch.evaluate(percent: 10, isCharging: false), .none)
        XCTAssertEqual(watch.evaluate(percent: 9, isCharging: true), .none)
        XCTAssertEqual(watch.evaluate(percent: 10, isCharging: false), .none)
    }

    func testBatteryDoesNothingWhileChargingOrWhenTheLevelIsUnknown() {
        var watch = DriveTestBatteryWatch(startPercent: 50)
        XCTAssertEqual(watch.evaluate(percent: 3, isCharging: true), .none)
        XCTAssertEqual(watch.evaluate(percent: 8, isCharging: true), .none)
        XCTAssertEqual(watch.evaluate(percent: nil, isCharging: false), .none)
        XCTAssertEqual(watch.evaluate(percent: 4, isCharging: false), .stop, "débranché, il s'arrête")
    }

    func testBatteryJumpingStraightBelowFiveStillStops() {
        var watch = DriveTestBatteryWatch(startPercent: 30)
        XCTAssertEqual(watch.evaluate(percent: 4, isCharging: false), .stop)
    }

    func testATripStartedBelowFiveIsNotStoppedAtOnce() {
        var watch = DriveTestBatteryWatch(startPercent: 4)
        XCTAssertEqual(watch.evaluate(percent: 4, isCharging: false), .none)
        XCTAssertEqual(watch.evaluate(percent: 3, isCharging: false), .stop)
    }

    func testTheStopMessageSaysWhetherTheTripWasKept() {
        XCTAssertNotEqual(DriveTestBatteryNotification.stoppedMessage(kept: true),
                          DriveTestBatteryNotification.stoppedMessage(kept: false))
    }

    // MARK: AG4-2

    func testTheFinishedTripIsShownOnceEvenIfTheScreenWasAway() {
        let (model, service, clock) = makeModel()
        model.onAppear()
        model.start()
        XCTAssertFalse(model.finishedTripUnseen)
        clock.advance(1)
        service.receiveLocations([fix(at: 1)])
        // 150 m en 10 s, l'allure d'une voiture en ville.
        clock.advance(10)
        service.receiveLocations([fix(latitude: 48.85 + degrees(150), at: 11)])
        model.stop()

        XCTAssertTrue(model.finishedTripUnseen, "arrêté écran fermé : le bilan attend")
        XCTAssertTrue(model.consumeFinishedTrip())
        XCTAssertFalse(model.consumeFinishedTrip(), "une seule fois")
        model.onDisappear(isLeavingScreen: true)
    }

    func testANewTripErasesTheUnseenSummaryAndNeverShowsItOverTheNewTrip() {
        let (model, service, clock) = makeModel()
        model.onAppear()
        model.start()
        clock.advance(1)
        service.receiveLocations([fix(at: 1)])
        // 150 m en 10 s, l'allure d'une voiture en ville.
        clock.advance(10)
        service.receiveLocations([fix(latitude: 48.85 + degrees(150), at: 11)])
        model.stop()
        XCTAssertTrue(model.finishedTripUnseen)

        model.start()
        XCTAssertFalse(model.finishedTripUnseen)
        XCTAssertFalse(model.consumeFinishedTrip())
        model.stop()
        XCTAssertFalse(model.finishedTripUnseen, "un trajet vide ne laisse aucun bilan")
        model.onDisappear(isLeavingScreen: true)
    }
}
