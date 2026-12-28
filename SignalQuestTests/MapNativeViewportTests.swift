import XCTest
import SwiftUI
import MapKit
@testable import SignalQuest

/// Exercises the actual representable and MKMapView inside a UIWindow.
@MainActor
final class MapNativeViewportTests: XCTestCase {
    /// Compare le rendu MapKit à un disque plein dans le même contexte.
    /// Les hachures « sans réseau constaté » ont leur propre contrat.
    func testCoverageAndSpeedtestHaveNoOutlineInEitherAppearance() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let map = try await fixture.loadedMap()
        let coordinator = try XCTUnwrap(map.delegate as? MapKitMapView.Coordinator)
        let feature = SpeedtestFeature(id: "speed", coordinate: map.centerCoordinate, downloadMbps: 75,
                                       uploadMbps: 17, pingMs: 21, tech: "5G", band: nil, frequency: nil, timestamp: nil)
        for style in [UIUserInterfaceStyle.light, .dark] {
            map.overrideUserInterfaceStyle = style
            let background: UIColor = style == .light ? .white : .black
            func check(_ layer: SQMapKitDotsOverlay?, color: UIColor, name: String) throws {
                let overlay = try XCTUnwrap(layer)
                let renderer = SQMapKitDotsRenderer(overlay: overlay)
                let center = renderer.point(for: try XCTUnwrap(overlay.dots.first).point)
                let size = CGSize(width: 20, height: 20)
                func render(reference: Bool) -> UIImage {
                    UIGraphicsImageRenderer(size: size).image { canvas in
                        background.setFill()
                        canvas.fill(CGRect(origin: .zero, size: size))
                        let context = canvas.cgContext
                        context.translateBy(x: 10 - center.x, y: 10 - center.y)
                        if reference {
                            context.setFillColor(color.cgColor)
                            context.fillEllipse(in: CGRect(x: center.x - 4.6, y: center.y - 4.6, width: 9.2, height: 9.2))
                        } else {
                            renderer.draw(overlay.boundingMapRect, zoomScale: 1, in: context)
                        }
                    }
                }
                let actual = render(reference: false)
                let shot = XCTAttachment(image: actual)
                shot.name = name + (style == .light ? "-light" : "-dark")
                shot.lifetime = .keepAlways
                add(shot)
                let pixels = try XCTUnwrap(actual.cgImage?.dataProvider?.data) as Data
                let expected = try XCTUnwrap(render(reference: true).cgImage?.dataProvider?.data) as Data
                XCTAssertTrue(pixels == expected, shot.name ?? name)
            }
            for dimmed in [false, true] {
                let hex: UInt32 = 0x71A533
                coordinator.setCoverage([CoverageHeatFeature(id: "coverage-\(dimmed)", coordinate: map.centerCoordinate,
                    weight: 1, colorKey: "signal", colorHex: hex, dimmed: dimmed)], on: map)
                try check(coordinator.coverageOverlay, color: UIColor(hex: hex).withAlphaComponent(dimmed ? 0.32 : 0.78),
                          name: dimmed ? "coverage-dim" : "coverage")
            }
            for metric in SpeedtestMapMetric.allCases {
                coordinator.speedtestMetric = metric
                coordinator.setSpeedtest([feature], on: map, force: true)
                try check(coordinator.speedtestOverlay, color: UIColor(hex: metric.hex(for: feature)).withAlphaComponent(0.9),
                          name: metric.rawValue)
            }
        }
    }


    /// Seul un doigt sur la carte annule la région de départ encore attendue : nos propres
    /// recadrages passent par le même rappel de MapKit.
    func testOnlyAGestureCountsAsTheMemberMovingTheMap() async throws {
        final class ActivePan: UIPanGestureRecognizer {
            override var state: UIGestureRecognizer.State { get { .changed } set {} }
        }
        let fixture = try Fixture()
        defer { fixture.close() }
        let map = try await fixture.loadedMap()
        let coordinator = try XCTUnwrap(map.delegate as? MapKitMapView.Coordinator)
        var moves = 0
        coordinator.onUserMove = { moves += 1 }
        coordinator.mapView(map, regionWillChangeAnimated: true)
        XCTAssertEqual(moves, 0)
        let finger = ActivePan()
        let surface = try XCTUnwrap(map.subviews.first)
        surface.addGestureRecognizer(finger)
        defer { surface.removeGestureRecognizer(finger) }
        coordinator.mapView(map, regionWillChangeAnimated: true)
        XCTAssertEqual(moves, 1)
    }

    func testAdjacentClusterCellsAcrossEquatorKeepDistinctStableAnnotationIDs() {
        func marker(_ id: String, _ latitude: Double) -> MapAnnotationPayload {
            MapAnnotationPayload(
                id: id, kind: .customSite, title: id, subtitle: "",
                coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: 0.02),
                metric: nil, backendId: nil, details: nil, antennaId: nil,
                clusterCount: nil, azimuths: [], showsAzimuths: false
            )
        }
        let points = [marker("south-1", -0.06), marker("south-2", -0.05),
                      marker("north-1", 0.02), marker("north-2", 0.03)]
        func clusters(_ values: [MapAnnotationPayload]) -> [MapAnnotationPayload] {
            MapExplorerView.clusteredPayloads(
                from: values, kind: .customSite, idPrefix: "custom-site",
                minCount: 1, zoom: 10, label: { "\($0) sites" }
            )
        }

        let initial = clusters(points)
        let ids = Set(initial.map(\.id))
        XCTAssertEqual(initial.count, 2)
        XCTAssertEqual(ids, ["custom-site-cluster--1-0", "custom-site-cluster-0-0"])
        XCTAssertEqual(initial.map(\.clusterCount).compactMap { $0 }.sorted(), [2, 2])

        // A small pan can change a cell's centroid without changing its identity.
        let moved = clusters(points + [marker("south-3", -0.07)])
        XCTAssertEqual(Set(moved.map(\.id)), ids)
        XCTAssertEqual(moved.map(\.clusterCount).compactMap { $0 }.sorted(), [2, 3])
    }

    /// Une grappe d'antennes calculée par l'app réunit les couleurs de ses sites
    /// (camembert d'un site partagé, sinon sa teinte), chacune une fois, dans
    /// l'ordre du sélecteur d'opérateurs ; les autres couches n'en ont pas.
    func testAntennaClustersGatherTheirSitesOperatorColoursInSelectorOrder() throws {
        func site(_ id: String, _ latitude: Double, kind: MapDisplayItem.Kind = .antenna,
                  tint: Color?, shared: [Color] = []) -> MapAnnotationPayload {
            var payload = MapAnnotationPayload(
                id: id, kind: kind, title: id, subtitle: "",
                coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: 0.02),
                metric: nil, backendId: nil, details: nil, antennaId: nil,
                clusterCount: nil, azimuths: [], showsAzimuths: false, tint: tint
            )
            payload.operatorTints = shared
            return payload
        }
        let palette: [Color] = [.orange, .red, .blue]
        let sites = [site("a", 0.010, tint: .blue), site("b", 0.011, tint: .orange, shared: [.red, .orange]),
                     site("c", 0.012, tint: .blue), site("d", 0.013, tint: .purple)]

        let cluster = try XCTUnwrap(MapExplorerView.clusteredPayloads(
            from: sites, kind: .antenna, idPrefix: "antenna", minCount: 1, zoom: 10,
            label: { "\($0) antennes" }, operatorPalette: palette
        ).first)
        XCTAssertEqual(cluster.clusterCount, 4)
        XCTAssertEqual(cluster.operatorTints, [.orange, .red, .blue, .purple])

        let others = sites.map { site($0.id, $0.coordinate.latitude, kind: .customSite, tint: $0.tint) }
        let custom = try XCTUnwrap(MapExplorerView.clusteredPayloads(
            from: others, kind: .customSite, idPrefix: "custom-site", minCount: 1, zoom: 10,
            label: { "\($0) sites" }, operatorPalette: palette
        ).first)
        XCTAssertEqual(custom.clusterCount, 4)
        XCTAssertTrue(custom.operatorTints.isEmpty)
    }

    func testNativeClusterUpdatesCountAndPositionWithoutReplacingAnnotation() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let map = try await fixture.loadedMap()
        let coordinator = try XCTUnwrap(map.delegate as? MapKitMapView.Coordinator)
        let center = map.centerCoordinate
        func site(_ id: String, latitude: Double) -> MapAnnotationPayload {
            MapAnnotationPayload(
                id: id, kind: .customSite, title: id, subtitle: "",
                coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: center.longitude),
                metric: nil, backendId: nil, details: nil, antennaId: nil,
                clusterCount: nil, azimuths: [], showsAzimuths: false
            )
        }
        func cluster(_ points: [MapAnnotationPayload]) throws -> MapAnnotationPayload {
            try XCTUnwrap(MapExplorerView.clusteredPayloads(
                from: points, kind: .customSite, idPrefix: "custom-site",
                minCount: 1, zoom: 10, label: { "\($0) sites ajoutés" }
            ).first)
        }
        let points = [site("one", latitude: center.latitude),
                      site("two", latitude: center.latitude + 0.002)]
        let initial = try cluster(points)
        coordinator.apply(annotations: [initial], on: map)
        let annotation = try XCTUnwrap(coordinator.annotationsById[initial.id])
        try await fixture.settle { map.view(for: annotation) is SQMapKitMarkerView }
        let view = try XCTUnwrap(map.view(for: annotation) as? SQMapKitMarkerView)
        XCTAssertEqual(view.countLabel.text, "2")

        let updated = try cluster(points + [site("three", latitude: center.latitude + 0.003)])
        XCTAssertEqual(updated.id, initial.id, "A small pan keeps the same cluster cell")
        coordinator.apply(annotations: [updated], on: map)

        XCTAssertTrue(coordinator.annotationsById[updated.id] === annotation)
        XCTAssertTrue(map.view(for: annotation) === view)
        XCTAssertEqual(map.annotations.compactMap { $0 as? SQMapKitAnnotation }.filter { $0.payload.id == updated.id }.count, 1)
        XCTAssertEqual(annotation.coordinate.latitude, updated.coordinate.latitude, accuracy: 0.000001)
        XCTAssertEqual(view.countLabel.text, "3")
        XCTAssertEqual(view.accessibilityLabel, MapAccessibility.describe(updated).label)
        coordinator.mapView(map, didSelect: view)
        XCTAssertEqual(fixture.probe.selectedPayloads.last?.clusterCount, 3)
    }

    func testRenderUpdatesDoNotAccumulateSafeAreaIntoOrnamentMargins() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let map = try await fixture.loadedMap()
        XCTAssertGreaterThan(map.safeAreaInsets.top, 0)
        let initialTop = map.layoutMargins.top
        for _ in 0..<3 { try await fixture.refresh() }
        XCTAssertEqual(map.layoutMargins.top, initialTop, accuracy: 0.5,
                       "A render update must not turn effective safe-area margins into explicit margins")
        XCTAssertLessThanOrEqual(map.layoutMargins.bottom, fixture.probe.bottom + map.safeAreaInsets.bottom + 1)
    }

    func testPublishedViewportContainsAllFourVisibleCornersDespiteOrnamentInsets() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let map = try await fixture.loadedMap()
        try await fixture.refresh()
        let snapshot = try XCTUnwrap(fixture.probe.latest)
        assertCorners(map, within: snapshot)
        XCTAssertEqual(snapshot.heightPoints, map.bounds.height, accuracy: 0.5)
    }

    func testFullVisibleViewportStaysNarrowAcrossTheAntimeridian() async throws {
        let fixture = try Fixture(center: CLLocationCoordinate2D(latitude: 0, longitude: 179.999))
        defer { fixture.close() }
        let map = try await fixture.loadedMap()
        try await fixture.refresh()
        let snapshot = try XCTUnwrap(fixture.probe.latest)
        assertCorners(map, within: snapshot)
        XCTAssertLessThan(snapshot.bounds.east - snapshot.bounds.west, 1)
    }

    func testRotatedAndPitchedViewportIncludesVisibleCornersWithoutResettingCamera() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let map = try await fixture.loadedMap()
        let before = fixture.probe.publications
        let camera = try XCTUnwrap(map.camera.copy() as? MKMapCamera)
        camera.heading = 45
        camera.pitch = 45
        map.setCamera(camera, animated: false)
        try await fixture.settle { fixture.probe.publications > before }
        // MapKit may cap the requested pitch at the current camera distance.
        // The contract is to preserve the adopted tilted camera on refresh.
        let adoptedPitch = map.camera.pitch
        XCTAssertGreaterThan(adoptedPitch, 20)
        try await fixture.refresh()
        XCTAssertEqual(map.camera.heading, 45, accuracy: 0.5)
        XCTAssertEqual(map.camera.pitch, adoptedPitch, accuracy: 0.5)
        assertCorners(map, within: try XCTUnwrap(fixture.probe.latest))
    }

    func testResizeAndChangedInsetsPublishTheNewFullSurface() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let map = try await fixture.loadedMap()
        let initialSize = map.bounds.size
        fixture.window.frame = CGRect(x: 0, y: 0, width: 874, height: 402)
        fixture.host.additionalSafeAreaInsets = UIEdgeInsets(top: 10, left: 30, bottom: 20, right: 0)
        fixture.probe.bottom = 160
        try await fixture.refresh()
        let snapshot = try XCTUnwrap(fixture.probe.latest)
        XCTAssertNotEqual(map.bounds.size, initialSize)
        XCTAssertGreaterThan(map.bounds.width, map.bounds.height)
        XCTAssertEqual(snapshot.widthPoints, map.bounds.width, accuracy: 0.5)
        XCTAssertEqual(snapshot.heightPoints, map.bounds.height, accuracy: 0.5)
        assertCorners(map, within: snapshot)
        XCTAssertLessThanOrEqual(map.layoutMargins.bottom, fixture.probe.bottom + map.safeAreaInsets.bottom + 1)
    }

    func testNativeZoomedOutViewPublishesFiniteBoundsContainingVisibleCorners() async throws {
        let fixture = try Fixture(center: CLLocationCoordinate2D(latitude: 0, longitude: 0), zoom: 0)
        defer { fixture.close() }
        let map = try await fixture.loadedMap()
        try await fixture.refresh()
        let snapshot = try XCTUnwrap(fixture.probe.latest)
        XCTAssertTrue(snapshot.zoom.isFinite)
        XCTAssertLessThan(snapshot.zoom, 3, "The fixture must exercise the native zoomed-out camera")
        XCTAssertGreaterThan(snapshot.bounds.east - snapshot.bounds.west, 60)
        XCTAssertLessThanOrEqual(snapshot.bounds.east - snapshot.bounds.west, 360)
        assertCorners(map, within: snapshot)
        let observation = XCTAttachment(string: "Requested zoom 0; adopted camera \(map.camera); region \(map.region); published \(snapshot)")
        observation.name = "native-zoom-out-adopted-geometry"
        observation.lifetime = .keepAlways
        add(observation)
    }

    func testVisibleSpeedtestsExposeAccessibleActivatableElements() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let map = try await fixture.loadedMap()
        let coordinator = try XCTUnwrap(map.delegate as? MapKitMapView.Coordinator)
        let feature = SpeedtestFeature(id: "visible-measure", coordinate: map.centerCoordinate,
                                      downloadMbps: 120, uploadMbps: 30, pingMs: 12,
                                      tech: "4G", band: 3, frequency: nil, timestamp: nil)
        coordinator.setSpeedtest([feature], on: map)
        let container = try XCTUnwrap(coordinator.speedtestAccessibilityContainer)
        let elements = try XCTUnwrap(container.accessibilityElements as? [UIAccessibilityElement])
        XCTAssertEqual(elements.count, 1)
        let element = try XCTUnwrap(elements.first)
        XCTAssertTrue(element.isAccessibilityElement, "A generated description must actually be exposed to accessibility")
        XCTAssertTrue(element.accessibilityTraits.contains(.button))
        XCTAssertTrue(element.accessibilityActivate())
        XCTAssertEqual(fixture.probe.selectedIDs, ["visible-measure"])
        let screenPoint = map.convert(map.centerCoordinate, toPointTo: fixture.host.view)
        let hit = try XCTUnwrap(fixture.host.view.hitTest(screenPoint, with: nil))
        XCTAssertTrue(hit === map || hit.isDescendant(of: map),
                      "The accessibility sibling must not intercept the map's touch routing")
    }

    /// Régression du 12/11 (iPhone d'Alexandre) : la pastille d'un speedtest de trajet
    /// passait par un identifiant non enregistré, et MapKit levait une exception à
    /// l'ouverture du tracé.
    func testTripSpeedDotViewIsRegisteredAndTouchable() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let map = try await fixture.loadedMap()
        let coordinator = try XCTUnwrap(map.delegate as? MapKitMapView.Coordinator)
        let feature = SpeedtestFeature(id: "trip-measure", coordinate: map.centerCoordinate,
                                      downloadMbps: 1_200, uploadMbps: 40, pingMs: 15,
                                      tech: "5G", band: nil, frequency: nil, timestamp: nil)
        var payload = MapKitMapView.Coordinator.speedtestPayload(from: feature)
        payload.isTripSpeedDot = true
        let annotation = SQMapKitAnnotation(payload: payload)
        let view = try XCTUnwrap(coordinator.mapView(map, viewFor: annotation) as? SQSpeedDotMarkerView)
        XCTAssertEqual(view.bounds.size, CGSize(width: 18, height: 18))
        XCTAssertEqual(view.displayPriority, .required)
        XCTAssertTrue(view.isAccessibilityElement)
    }

    /// Choix du 12/11 : un point de couverture du trajet ouvre la fiche « Couverture »,
    /// comme un speedtest ouvre la sienne. Une mesure Android arrive en lignes sœurs
    /// (servante, autres bandes, NR en NSA) : un seul point, servante en tête, génération 5G.
    func testTripCoveragePointOpensTheCoverageSheetOfTheWholeMeasurement() throws {
        // Lignes réelles d'une mesure du 12/11 (identifiants remplacés), dans l'ordre servi.
        let json = #"""
        [{"id":"r1","pointGroupId":"g1","latitude":45.76,"longitude":4.85,"signalStrength":-81,"technology":"5G","pci":580,"bands":[78],"rsrq":-10},
         {"id":"r2","pointGroupId":"g1","latitude":45.76,"longitude":4.85,"signalStrength":-116,"technology":"4G","enb":"632423","cellId":"29","pci":234,"bands":[1],"rsrq":-17,"snr":-1,"accuracy":46.9,"operatorKey":"SFR"},
         {"id":"r3","pointGroupId":"g1","latitude":45.76,"longitude":4.85,"signalStrength":-81,"technology":"4G","pci":236,"bands":[3]},
         {"id":"r4","pointGroupId":"g1","latitude":45.76,"longitude":4.85,"signalStrength":-77,"technology":"4G","pci":236,"bands":[20]},
         {"id":"r5","pointGroupId":"g2","latitude":45.77,"longitude":4.86,"signalStrength":-101,"technology":"4G","enb":"632423","pci":234,"bands":[1]},
         {"id":"r6","latitude":45.78,"longitude":4.87,"signalStrength":-95,"technology":"4G"}]
        """#
        let rows = try JSONDecoder.signalQuest.decode([CoverageSessionPoint].self, from: Data(json.utf8))
        let measurements = SessionMeasurement.group(rows)
        XCTAssertEqual(measurements.map(\.primary.id), ["r2", "r5", "r6"])
        XCTAssertEqual(measurements.map(\.generation), ["5G", "4G", "4G"])
        XCTAssertEqual(measurements[0].nr?.id, "r1")
        XCTAssertNil(measurements[1].nr)
        // Le tracé dessine la servante (son signal) à la génération de la mesure.
        XCTAssertEqual(measurements[0].drawPoint.signalStrength, -116)
        XCTAssertEqual(measurements[0].drawPoint.tech, "5G")
        XCTAssertEqual(measurements[0].primary.primaryBand, 1)

        let payload = MapKitMapView.Coordinator.coveragePayload(from: measurements[0], deviceModel: "Pixel 9 Pro")
        XCTAssertEqual(payload.kind, .coverage)
        XCTAssertNil(payload.backendId)
        XCTAssertEqual(payload.details?.rsrp, -116)
        XCTAssertEqual(payload.details?.operatorName, "SFR")
        XCTAssertEqual(payload.tripPoint?.deviceModel, "Pixel 9 Pro")
        XCTAssertEqual(payload.tripPoint?.measurement.nr?.id, "r1")
        XCTAssertEqual(MapItemSheet.cellText(measurements[0].primary), "eNB 632423 · PCI 234")
        XCTAssertEqual(MapItemSheet.nrCellText(rows[0]), "n78 · -81 dBm · PCI 580")
    }

    /// DEVICE-1 (22/11) : le modèle n'est servi qu'à l'auteur ; un autre membre lit
    /// la plateforme seule, jamais le code d'outil MCP ni une ligne vide.
    func testSpeedtestDeviceRowReadsTheModelThenThePlatform() {
        XCTAssertEqual(MapItemSheet.speedtestDeviceLabel(type: "iPhone", model: "iPhone 17 Pro"), "iPhone 17 Pro",
                       "plus de « iPhone iPhone 17 Pro »")
        XCTAssertEqual(MapItemSheet.speedtestDeviceLabel(type: "Android", model: nil), "Android")
        XCTAssertEqual(MapItemSheet.speedtestDeviceLabel(type: "android", model: " "), "Android")
        XCTAssertEqual(MapItemSheet.speedtestDeviceLabel(type: "iPhone", model: nil), "iPhone")
        XCTAssertNil(MapItemSheet.speedtestDeviceLabel(type: "mcp_submission", model: nil))
        XCTAssertNil(MapItemSheet.speedtestDeviceLabel(type: nil, model: nil))
    }

    func testVisibleSpeedtestBeyondOrnamentMarginRemainsAccessible() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let map = try await fixture.loadedMap()
        let coordinator = try XCTUnwrap(map.delegate as? MapKitMapView.Coordinator)
        let coordinate = map.convert(CGPoint(x: map.bounds.midX, y: map.bounds.maxY - 32), toCoordinateFrom: map)
        XCTAssertFalse(map.visibleMapRect.contains(MKMapPoint(coordinate)),
                       "The fixture must exercise the visible strip outside the ornament-adjusted map rect")
        let feature = SpeedtestFeature(id: "edge-measure", coordinate: coordinate,
                                      downloadMbps: 120, uploadMbps: nil, pingMs: nil,
                                      tech: "4G", band: nil, frequency: nil, timestamp: nil)
        coordinator.setSpeedtest([feature], on: map)
        let container = try XCTUnwrap(coordinator.speedtestAccessibilityContainer)
        let elements = try XCTUnwrap(container.accessibilityElements as? [UIAccessibilityElement])
        XCTAssertEqual(elements.count, 1, "A measurement inside the drawn map must not be removed by ornament margins")
    }

    private func assertCorners(_ map: MKMapView, within snapshot: MapViewportSnapshot,
                               file: StaticString = #filePath, line: UInt = #line) {
        let expanded = MapBounds(north: min(90, snapshot.bounds.north + 0.000001),
                                 south: max(-90, snapshot.bounds.south - 0.000001),
                                 east: snapshot.bounds.east + 0.000001, west: snapshot.bounds.west - 0.000001)
        for point in [CGPoint.zero, CGPoint(x: map.bounds.maxX, y: 0),
                      CGPoint(x: map.bounds.maxX, y: map.bounds.maxY), CGPoint(x: 0, y: map.bounds.maxY)] {
            let coordinate = map.convert(point, toCoordinateFrom: map)
            XCTAssertTrue(expanded.contains(lat: coordinate.latitude, lon: coordinate.longitude),
                          "Visible corner \(coordinate.latitude),\(coordinate.longitude) outside \(snapshot.bounds); current region \(map.convert(map.bounds, toRegionFrom: map))", file: file, line: line)
        }
    }

    @MainActor private final class Probe: ObservableObject {
        @Published var center: CLLocationCoordinate2D
        @Published var zoom = 14.5
        @Published var revision = 0
        var bottom: CGFloat = 80
        var publications = 0
        var latest: MapViewportSnapshot?
        var selectedIDs: [String] = []
        var selectedPayloads: [MapAnnotationPayload] = []
        init(center: CLLocationCoordinate2D, zoom: Double) { self.center = center; self.zoom = zoom }
    }

    @MainActor private struct Harness: View {
        @ObservedObject var probe: Probe
        var body: some View {
            MapKitMapView(annotations: [], coverageHeatFeatures: [], speedtestFeatures: [],
                          renderVersion: probe.revision, viewportRefreshID: probe.revision,
                          colorScheme: .light, ornamentBottomInset: probe.bottom,
                          center: $probe.center, zoom: $probe.zoom,
                          onMoveEnd: { snapshot, _ in probe.latest = snapshot; probe.publications += 1 },
                          onSelect: { payload in
                              probe.selectedIDs.append(payload.backendId ?? payload.id)
                              probe.selectedPayloads.append(payload)
                          })
                .ignoresSafeArea()
        }
    }

    @MainActor private final class Fixture {
        let probe: Probe
        let window: UIWindow
        let host: UIHostingController<Harness>
        weak var previousKey: UIWindow?

        init(center: CLLocationCoordinate2D = CLLocationCoordinate2D(latitude: 45.188, longitude: 5.724),
             zoom: Double = 14.5) throws {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previousKey = scene.windows.first { $0.isKeyWindow }
            probe = Probe(center: center, zoom: zoom)
            host = UIHostingController(rootView: Harness(probe: probe))
            host.additionalSafeAreaInsets.top = 20
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()
        }

        func loadedMap() async throws -> SQViewportMapView {
            try await settle { self.findMap(self.host.view) != nil && self.probe.publications > 0 }
            return try XCTUnwrap(findMap(host.view))
        }

        func refresh() async throws {
            let before = probe.publications
            probe.revision += 1
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try await settle { self.probe.publications > before }
        }

        func settle(_ predicate: @MainActor () -> Bool) async throws {
            let end = ContinuousClock.now.advanced(by: .seconds(5))
            while !predicate(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
            guard predicate() else {
                XCTFail("The native map did not deliver a settled viewport")
                throw NSError(domain: "MapNativeViewportTests", code: 1)
            }
        }

        func findMap(_ view: UIView) -> SQViewportMapView? {
            if let map = view as? SQViewportMapView { return map }
            return view.subviews.lazy.compactMap { self.findMap($0) }.first
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
            previousKey?.makeKeyAndVisible()
        }
    }
}
