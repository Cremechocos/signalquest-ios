import CoreLocation
import XCTest
@testable import SignalQuest

/// AG5-1 : un trajet resté 30 minutes à l'arrêt s'arrête et s'enregistre.
final class Wave4DriveTestIdleStopTests: XCTestCase {
    private let limit = DriveTestCadence.stationarySecondsBeforeAutoStop

    func testStopsExactlyAfterThirtyMinutes() {
        XCTAssertEqual(limit, 1_800)
        XCTAssertFalse(DriveTestCadence.mustStopForInactivity(stationarySeconds: limit - 1, testRunning: false))
        XCTAssertTrue(DriveTestCadence.mustStopForInactivity(stationarySeconds: limit, testRunning: false))
        XCTAssertTrue(DriveTestCadence.mustStopForInactivity(stationarySeconds: limit * 4, testRunning: false))
    }

    func testNeverWithoutAPositionNorDuringARunningTest() {
        XCTAssertFalse(DriveTestCadence.mustStopForInactivity(stationarySeconds: nil, testRunning: false))
        XCTAssertFalse(DriveTestCadence.mustStopForInactivity(stationarySeconds: limit * 2, testRunning: true))
    }

    func testThePauseStillComesBeforeTheStop() {
        XCTAssertLessThan(DriveTestCadence.stationarySecondsBeforePause, limit)
        let decision = DriveTestCadence.decide(
            testCount: 3, secondsSinceLastTest: 100, metersMoved: 0,
            stationarySeconds: DriveTestCadence.stationarySecondsBeforePause, intervalMeters: 500
        )
        XCTAssertEqual(decision, .pausedStationary)
    }

    func testTheEndIsTheLastMovementNotTheCheck() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let lastMove = now.addingTimeInterval(-Double(limit + 20))
        let start = lastMove.addingTimeInterval(-600)
        XCTAssertEqual(DriveTestCadence.inactivityEndDate(stationarySince: lastMove, startedAt: start, now: now), lastMove)
        XCTAssertEqual(DriveTestCadence.inactivityEndDate(stationarySince: start.addingTimeInterval(-5), startedAt: start, now: now), start,
                       "Jamais avant le départ")
        XCTAssertEqual(DriveTestCadence.inactivityEndDate(stationarySince: now.addingTimeInterval(60), startedAt: start, now: now), now,
                       "Jamais dans le futur")
        XCTAssertEqual(DriveTestCadence.inactivityEndDate(stationarySince: nil, startedAt: nil, now: now), now)
    }

    func testTheAnchorMeasuresTheStillnessFromItsLastMove() {
        let origin = Date(timeIntervalSince1970: 1_800_000_000)
        var anchor = DriveTestCadence.StationaryAnchor()
        anchor.update(with: CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 48.85, longitude: 2.35), altitude: 0,
            horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: origin
        ))
        let later = origin.addingTimeInterval(Double(limit))
        XCTAssertEqual(anchor.stationarySeconds(now: later), limit)
        XCTAssertTrue(DriveTestCadence.mustStopForInactivity(stationarySeconds: anchor.stationarySeconds(now: later), testRunning: false))
        // Un départ de plus de 50 m repart de zéro.
        anchor.update(with: CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 48.86, longitude: 2.35), altitude: 0,
            horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: later
        ))
        XCTAssertEqual(anchor.stationarySeconds(now: later), 0)
    }
}
