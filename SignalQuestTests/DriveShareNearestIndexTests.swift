import CoreLocation
import XCTest
@testable import SignalQuest

/// EXP-5 : l'indice du point de route le plus proche, sans `CLLocation` par comparaison.
final class DriveShareNearestIndexTests: XCTestCase {
    /// L'ancienne méthode, mot pour mot.
    private func reference(_ route: [CLLocationCoordinate2D], _ target: CLLocationCoordinate2D) -> Int? {
        func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationDistance {
            CLLocation(latitude: a.latitude, longitude: a.longitude)
                .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
        }
        return route.indices.min { distance(route[$0], target) < distance(route[$1], target) }
    }

    /// Suite pseudo-aléatoire fixe : le test ne dépend ni de l'heure ni du hasard.
    private struct Generator {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
    }

    private func check(center: CLLocationCoordinate2D, spreadDegrees: Double, count: Int, seed: UInt64,
                       file: StaticString = #filePath, line: UInt = #line) {
        var generator = Generator(state: seed)
        func wrapped(_ lon: Double) -> Double { lon > 180 ? lon - 360 : (lon < -180 ? lon + 360 : lon) }
        let route = (0..<count).map { _ in
            CLLocationCoordinate2D(latitude: center.latitude + (generator.next() - 0.5) * spreadDegrees,
                                   longitude: wrapped(center.longitude + (generator.next() - 0.5) * spreadDegrees))
        }
        for _ in 0..<60 {
            let target = CLLocationCoordinate2D(latitude: center.latitude + (generator.next() - 0.5) * spreadDegrees,
                                                longitude: wrapped(center.longitude + (generator.next() - 0.5) * spreadDegrees))
            XCTAssertEqual(DriveShareTrace.nearestIndex(to: target, in: route), reference(route, target), file: file, line: line)
        }
    }

    func testSameIndexAsTheCLLocationComparisonOnRandomRoutes() {
        check(center: .init(latitude: 48.85, longitude: 2.35), spreadDegrees: 0.2, count: 400, seed: 1)
        check(center: .init(latitude: 70.0, longitude: 25.0), spreadDegrees: 0.5, count: 400, seed: 2)
        check(center: .init(latitude: -21.1, longitude: 55.5), spreadDegrees: 0.1, count: 300, seed: 3)
        check(center: .init(latitude: 0.0, longitude: 179.9), spreadDegrees: 0.4, count: 300, seed: 4)
    }

    func testSameIndexOnDenseRoutesWhereNeighboursAlmostTie() {
        // Un point tous les ~1 m : les voisins du plus proche sont à quelques centimètres.
        let route = (0..<2_000).map { CLLocationCoordinate2D(latitude: 45.0 + Double($0) * 0.00001, longitude: 4.8) }
        for k in stride(from: 3, to: 1_990, by: 97) {
            let target = CLLocationCoordinate2D(latitude: 45.0 + (Double(k) + 0.5) * 0.00001, longitude: 4.80002)
            XCTAssertEqual(DriveShareTrace.nearestIndex(to: target, in: route), reference(route, target))
        }
    }

    func testFirstIndexWinsOnIdenticalPointsAndAnEmptyRouteHasNone() {
        let point = CLLocationCoordinate2D(latitude: 45, longitude: 5)
        let route = [CLLocationCoordinate2D(latitude: 46, longitude: 5), point, point]
        XCTAssertEqual(DriveShareTrace.nearestIndex(to: point, in: route), 1)
        XCTAssertEqual(DriveShareTrace.nearestIndex(to: point, in: route), reference(route, point))
        XCTAssertNil(DriveShareTrace.nearestIndex(to: point, in: []))
    }
}
