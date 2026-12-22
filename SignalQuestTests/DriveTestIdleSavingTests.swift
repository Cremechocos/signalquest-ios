import CoreLocation
import XCTest
@testable import SignalQuest

/// AG5-1 : Drive Test en pause « à l'arrêt », version douce.
@MainActor
final class DriveTestIdleSavingTests: XCTestCase {
    /// L'économie d'énergie ou l'échauffement de la machine de test règlent déjà la précision au plus bas.
    private func skipIfAlreadyConstrained() throws {
        let info = ProcessInfo.processInfo
        try XCTSkipIf(info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical,
                      "profil d'énergie déjà réduit sur cette machine")
    }

    func testPausedLoopWakesLessOftenThanTheMovingOne() {
        XCTAssertEqual(DriveTestCadence.pollSeconds(after: .pausedStationary), DriveTestCadence.pausedPollSeconds)
        XCTAssertGreaterThan(DriveTestCadence.pausedPollSeconds, 1)
        XCTAssertEqual(DriveTestCadence.pollSeconds(after: .testNow), 1)
        XCTAssertEqual(DriveTestCadence.pollSeconds(after: .waitForDistance(metersRemaining: 80)), 1)
    }

    /// GPS détendu : un écart plus petit que l'imprécision du fix n'est pas un départ.
    func testAnImpreciseFixDoesNotEndTheStop() {
        func fix(_ latitude: Double, accuracy: Double) -> CLLocation {
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: 4.85), altitude: 0,
                       horizontalAccuracy: accuracy, verticalAccuracy: -1, timestamp: Date(timeIntervalSince1970: 0))
        }
        var anchor = DriveTestCadence.StationaryAnchor()
        let stop = fix(45.75, accuracy: 10)
        anchor.update(with: stop)
        // Environ 70 m plus loin, à 100 m près : du bruit pendant la pause, un départ sinon.
        anchor.update(with: fix(45.75063, accuracy: 100), paused: true)
        XCTAssertTrue(anchor.location === stop)
        anchor.update(with: fix(45.7520, accuracy: 100), paused: true)
        XCTAssertFalse(anchor.location === stop, "220 m : l'appareil est parti")
        anchor.reset()
        anchor.update(with: stop)
        anchor.update(with: fix(45.75063, accuracy: 100))
        XCTAssertFalse(anchor.location === stop, "en route, la règle des 50 m ne change pas")
    }

    func testStationaryPowerSavingRelaxesTheGPSAndRestoresItImmediately() throws {
        try skipIfAlreadyConstrained()
        let driver = LocationTestDriver()
        let service = LocationService(manager: driver, makeOneShotManager: { LocationTestDriver() })
        service.startTracking()
        XCTAssertEqual(driver.desiredAccuracy, kCLLocationAccuracyNearestTenMeters)
        XCTAssertEqual(driver.distanceFilter, 8)

        service.setStationaryPowerSaving(true)
        XCTAssertEqual(driver.desiredAccuracy, kCLLocationAccuracyHundredMeters)
        XCTAssertEqual(driver.distanceFilter, 25)
        XCTAssertEqual(driver.stops, 0, "le suivi n'est pas coupé : le départ reste lu")
        XCTAssertEqual(driver.starts, 1)

        service.setStationaryPowerSaving(false)
        XCTAssertEqual(driver.desiredAccuracy, kCLLocationAccuracyNearestTenMeters)
        XCTAssertEqual(driver.distanceFilter, 8)
    }

    func testStoppingTheTripClearsThePowerSaving() throws {
        try skipIfAlreadyConstrained()
        let driver = LocationTestDriver()
        let service = LocationService(manager: driver, makeOneShotManager: { LocationTestDriver() })
        service.startTracking()
        service.setStationaryPowerSaving(true)
        service.stopTracking()
        service.startTracking()
        XCTAssertEqual(driver.desiredAccuracy, kCLLocationAccuracyNearestTenMeters, "le trajet suivant repart en précision normale")
    }

    func testAGuidanceSessionKeepsTheNormalPrecision() throws {
        try skipIfAlreadyConstrained()
        let driver = LocationTestDriver()
        let service = LocationService(manager: driver, makeOneShotManager: { LocationTestDriver() })
        service.startTracking()
        service.addLocationObserver(scope: .session) { _ in }
        service.setStationaryPowerSaving(true)
        XCTAssertEqual(driver.desiredAccuracy, kCLLocationAccuracyNearestTenMeters)
    }
}
