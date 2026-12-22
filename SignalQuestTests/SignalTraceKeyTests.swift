import CoreLocation
import UIKit
import XCTest
@testable import SignalQuest

/// FIN-9 : la mini-carte d'un trajet ne se redessine que si le tracé change.
final class SignalTraceKeyTests: XCTestCase {
    private let trace = [CLLocationCoordinate2D(latitude: 45, longitude: 5), CLLocationCoordinate2D(latitude: 45.1, longitude: 5.1)]

    func testSameTraceGivesTheSameKey() {
        let a = SignalTraceKey(coordinates: trace, states: nil, color: .red)
        let b = SignalTraceKey(coordinates: trace, states: nil, color: .red)
        XCTAssertEqual(a, b)
    }

    func testAChangedPointStateOrColorChangesTheKey() {
        let base = SignalTraceKey(coordinates: trace, states: nil, color: .red)
        var moved = trace
        moved[1].longitude += 0.0001
        XCTAssertNotEqual(base, SignalTraceKey(coordinates: moved, states: nil, color: .red))
        XCTAssertNotEqual(base, SignalTraceKey(coordinates: trace + trace, states: nil, color: .red))
        let state = SQQualityScale.Signal.allCases[0]
        XCTAssertNotEqual(base, SignalTraceKey(coordinates: trace, states: [state, state], color: .red))
        XCTAssertNotEqual(base, SignalTraceKey(coordinates: trace, states: nil, color: .blue))
    }
}
