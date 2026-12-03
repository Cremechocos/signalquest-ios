import MapKit
import XCTest
@testable import SignalQuest

/// Carte des modifications : l'app regroupe elle-même les supports à tous les zooms.
/// Chacun doit être dessiné une seule fois, et aucun disque ne doit en toucher un autre,
/// sinon MapKit masque des repères et des amas entiers (03/12 : la moitié d'un relevé
/// de 3 000 supports manquait à l'ouverture).
@MainActor
final class ANFRMapClusteringTests: XCTestCase {
    /// Relevé synthétique et reproductible : des supports serrés autour de quelques
    /// centres tirés au hasard, et d'autres épars, dans une zone de 8° sur 8°.
    private func points(_ count: Int) -> [MKMapPoint] {
        var seed: UInt64 = 0x5EED
        func next() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 11) / Double(UInt64(1) << 53)
        }
        let centers = (0..<20).map { _ in (43 + next() * 8, -1 + next() * 8) }
        return (0..<count).map { _ in
            let latitude: Double, longitude: Double
            if next() < 0.6 {
                let center = centers[Int(next() * Double(centers.count)) % centers.count]
                latitude = center.0 + (next() - 0.5) * 0.3
                longitude = center.1 + (next() - 0.5) * 0.4
            } else {
                latitude = 43 + next() * 8
                longitude = -1 + next() * 8
            }
            return MKMapPoint(CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
        }
    }

    /// Les cases de la carte : environ 64 pt, calées sur une puissance de deux.
    private func cell(scale: Double) -> Double { pow(2, ceil(log2(scale * 64))) }

    /// Points de carte par point d'écran, pour `degrees` de longitude sur 402 pt.
    private func scale(degrees: Double) -> Double { MKMapSize.world.width * degrees / 360 / 402 }

    func testEverySiteIsDrawnOnceAndNoDiskTouchesAnother() {
        let points = points(3_000)
        // De la France entière à la rue.
        for degrees in [15, 6, 3, 1.5, 0.6, 0.25, 0.1, 0.02] {
            let scale = scale(degrees: degrees)
            let groups = ANFRMapClustering.groups(points, cell: cell(scale: scale), scale: scale)
            XCTAssertEqual(groups.flatMap(\.members).sorted(), Array(points.indices), "\(degrees)°")
            for group in groups {
                let x = group.members.reduce(0) { $0 + points[$1].x } / Double(group.members.count)
                XCTAssertEqual(group.center.x, x, accuracy: 0.001, "un amas est posé au barycentre de ses supports")
            }
            var touching = 0
            for i in groups.indices {
                for j in groups.indices where j > i {
                    let a = groups[i], b = groups[j]
                    let distance = hypot(a.center.x - b.center.x, a.center.y - b.center.y) / scale
                    let radii = ANFRMapClustering.diameter(count: a.members.count) / 2 + ANFRMapClustering.diameter(count: b.members.count) / 2
                    if distance < radii + ANFRMapClustering.gap - 0.001 { touching += 1 }
                }
            }
            XCTAssertEqual(touching, 0, "\(degrees)° : des disques se touchent, MapKit en masquerait")
        }
    }

    /// Deux supports à 20 pt de part et d'autre d'une limite de case : la grille seule les
    /// laissait côte à côte, et MapKit cachait l'un des deux.
    func testCloseSitesInNeighbouringCellsMergeAndAnIsolatedSiteStaysAlone() {
        let scale = scale(degrees: 3)
        let cell = cell(scale: scale)
        let border = (100 * cell).rounded()
        let points = [
            MKMapPoint(x: border - 10 * scale, y: border + 30 * scale),
            MKMapPoint(x: border + 10 * scale, y: border + 30 * scale),
            MKMapPoint(x: border + 400 * scale, y: border + 400 * scale)
        ]
        let groups = ANFRMapClustering.groups(points, cell: cell, scale: scale)
        XCTAssertEqual(groups.map { $0.members.sorted() }.sorted { $0[0] < $1[0] }, [[0, 1], [2]])
    }

    func testTheGroupsDoNotDependOnTheOrderOfTheSites() {
        let points = points(1_200)
        let scale = scale(degrees: 6)
        func memberSets(_ input: [MKMapPoint]) -> Set<Set<Int>> {
            // Indices ramenés à la position d'origine du point.
            let groups = ANFRMapClustering.groups(input, cell: cell(scale: scale), scale: scale)
            return Set(groups.map { Set($0.members.map { input[$0] }.map { point in points.firstIndex { $0.x == point.x && $0.y == point.y }! }) })
        }
        XCTAssertEqual(memberSets(points), memberSets(points.reversed()))
    }

    /// MapKit ne doit plus rien regrouper ni cacher lui-même.
    func testMarkersAndClustersAreNeverHiddenByMapKit() {
        let site = ANFRSiteAnnotationView(annotation: nil, reuseIdentifier: "anfr-site")
        XCTAssertEqual(site.displayPriority, .required)
        XCTAssertNil(site.clusteringIdentifier)
        site.prepareForReuse()
        XCTAssertEqual(site.displayPriority, .required)
        let cluster = ANFRClusterAnnotationView(annotation: nil, reuseIdentifier: "anfr-cluster")
        XCTAssertEqual(cluster.displayPriority, .required)
    }
}
