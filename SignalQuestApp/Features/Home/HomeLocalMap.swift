import MapKit
import SwiftUI

/// Un plan fixe ne capte ni le défilement de l'accueil ni l'appui long du module.
/// Comme les cartes du fil, il est rendu à sa taille finale, sans recadrer les crédits.
/// Aucun accès à Core Location ni cache disque de la position de l'utilisateur.
struct HomeLocalMap: View {
    let center: CLLocationCoordinate2D
    let isManual: Bool
    let size: HomeModuleSize
    let layers: Set<HomeMapLayer>
    let outages: [CommunityOutage]
    let news: [HomeNetworkNews]
    let measures: [AndroidSpeedtestMarker]

    @EnvironmentObject private var router: AppRouter
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var renderer: MKMapSnapshotter?
    @State private var rendered: (key: Frame, plan: MKMapSnapshotter.Snapshot?)?

    private var height: CGFloat {
        switch size {
        case .small: return 136
        case .medium: return 162
        case .large: return widthClass == .regular ? 320 : 232
        }
    }

    private struct Frame: Equatable {
        let latitude: Double
        let longitude: Double
        let dimensions: CGSize
        let scale: CGFloat
        let dark: Bool
        let diameter: Double
    }

    private struct Pin: Identifiable {
        let id: String
        let coordinate: CLLocationCoordinate2D
        let symbol: String
        let color: Color
        let ink: Color
        let label: String
        let open: @MainActor () -> Void
    }

    /// Une cible au plus par calque sur l'aperçu. Les tests apparaissent aussi dans
    /// les nouveautés du fil, mais seul le calque Mesures les place sur la carte.
    private var pins: [Pin] {
        var result: [Pin] = []
        func valid(_ lat: Double, _ lon: Double) -> Bool {
            (lat != 0 || lon != 0) && CLLocationCoordinate2DIsValid(.init(latitude: lat, longitude: lon))
        }
        if layers.contains(.outages), let outage = outages.first(where: {
            $0.state.isVisible && valid($0.latitude, $0.longitude)
        }) {
            let state = outage.state == .confirmed ? String(localized: "Panne confirmée") : String(localized: "Panne signalée")
            let label = [state, outage.operatorKey, outage.siteName].compactMap { $0 }.joined(separator: " · ")
            result.append(Pin(id: "outage-\(outage.id)",
                              coordinate: .init(latitude: outage.latitude, longitude: outage.longitude),
                              symbol: "exclamationmark.triangle.fill", color: OutageTint.of(outage.severity), ink: .white,
                              label: label) {
                Haptics.selection()
                router.route(toCommunityOutage: outage)
            })
        }
        if layers.contains(.news), let item = news.first(where: { !$0.isMeasure && valid($0.latitude, $0.longitude) }) {
            result.append(Pin(id: "news-\(item.id)",
                              coordinate: .init(latitude: item.latitude, longitude: item.longitude),
                              symbol: "antenna.radiowaves.left.and.right", color: SQColor.accent, ink: SQColor.onAccent,
                              label: item.title + " · " + item.subtitle) {
                item.open(in: router)
            })
        }
        if layers.contains(.measures), let test = measures.first(where: {
            valid($0.lat, $0.lng) && $0.downloadMbps.isFinite && $0.downloadMbps >= 0
        }) {
            let speed = SQUnits.throughput(mbps: test.downloadMbps)
            let label = [String(localized: "Mesure de débit"), test.operator, speed].compactMap { $0 }.joined(separator: " · ")
            result.append(Pin(id: "test-\(test.id)",
                              coordinate: .init(latitude: test.lat, longitude: test.lng),
                              symbol: "speedometer", color: SQColor.success, ink: SQColor.surface,
                              label: label) {
                Haptics.selection()
                router.pendingMapFocus = Coordinates(latitude: test.lat, longitude: test.lng)
                router.pendingMapLayer = .speedtest
                router.selectedTab = .map
            })
        }
        return result
    }

    var body: some View {
        GeometryReader { proxy in
            let markers = pins
            let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
            let farthest = markers.map {
                origin.distance(from: CLLocation(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude))
            }.max() ?? 1_000
            let frame = Frame(latitude: center.latitude, longitude: center.longitude,
                              dimensions: proxy.size, scale: displayScale, dark: colorScheme == .dark,
                              diameter: max(750, min(farthest, 5_000) * 3.2))
            ZStack {
                SQColor.surfaceMuted
                if let rendered, rendered.key == frame {
                    if let plan = rendered.plan {
                        Image(uiImage: plan.image).resizable().accessibilityHidden(true)
                        centerMark.position(plan.point(for: center))
                        markersLayer(markers, on: plan, in: proxy.size)
                    } else {
                        VStack(spacing: SQSpace.xs) {
                            Text("Plan indisponible")
                                .font(SQType.caption)
                                .foregroundStyle(SQColor.labelSecondary)
                            HStack(spacing: 0) {
                                ForEach(markers) { markerButton($0) }
                            }
                        }
                        .padding(.top, 44)
                    }
                } else {
                    ProgressView()
                }
                MapFloatingIconButton(
                    systemImage: "arrow.up.left.and.arrow.down.right",
                    label: "Agrandir la carte",
                    identifier: "home.map.open"
                ) {
                    router.pendingMapFocus = Coordinates(latitude: center.latitude, longitude: center.longitude)
                    router.selectedTab = .map
                }
                .accessibilityValue(isManual ? Text("Lieu choisi") : Text("Ma position"))
                .padding(SQSpace.sm)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
            .task(id: frame) {
                cancelRendering()
                guard frame.dimensions.width > 1, frame.dimensions.height > 1,
                      CLLocationCoordinate2DIsValid(center), rendered?.key != frame || rendered?.plan == nil else { return }
                let options = MKMapSnapshotter.Options()
                options.size = frame.dimensions
                options.scale = frame.scale
                options.mapType = .mutedStandard
                options.pointOfInterestFilter = .excludingAll
                options.traitCollection = UITraitCollection(userInterfaceStyle: frame.dark ? .dark : .light)
                options.region = MKCoordinateRegion(center: center, latitudinalMeters: frame.diameter,
                                                    longitudinalMeters: frame.diameter)
                let job = MKMapSnapshotter(options: options)
                renderer = job
                job.start { [weak job] plan, _ in
                    guard let job, job === renderer else { return }
                    rendered = (frame, plan)
                    renderer = nil
                }
            }
            .onDisappear { cancelRendering() }
        }
        .frame(height: height)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.module.localMap")
    }

    private func cancelRendering() {
        let old = renderer
        renderer = nil
        old?.cancel()
    }

    private var centerMark: some View {
        Group {
            if isManual {
                Image(systemName: "scope")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(SQColor.label)
                    .frame(width: 26, height: 26)
                    .background(SQColor.surface, in: Circle())
            } else {
                Circle().fill(Color.blue).frame(width: 16, height: 16)
                    .overlay { Circle().strokeBorder(.white, lineWidth: 3) }
                    .background { Circle().fill(Color.blue.opacity(0.18)).frame(width: 32, height: 32) }
            }
        }
        .accessibilityHidden(true)
    }

    private func markerButton(_ pin: Pin) -> some View {
        Button(action: pin.open) {
            Image(systemName: pin.symbol)
                .font(.system(size: size == .small ? 13 : 17, weight: .semibold))
                .foregroundStyle(pin.ink)
                .frame(width: size == .small ? 28 : 36, height: size == .small ? 28 : 36)
                .background(pin.color, in: Circle())
                .overlay { Circle().strokeBorder(SQColor.surface, lineWidth: 2) }
                .sqHaloShadowSoft()
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityLabel(Text(verbatim: pin.label))
    }

    private func markersLayer(_ pins: [Pin], on plan: MKMapSnapshotter.Snapshot, in bounds: CGSize) -> some View {
        let positions = Self.positions(points: pins.map { plan.point(for: $0.coordinate) },
                                       origin: plan.point(for: center), bounds: bounds)
        return ForEach(Array(pins.enumerated()), id: \.element.id) { index, pin in
            if let position = positions[index] {
                let point = plan.point(for: pin.coordinate)
                Path { path in
                    path.move(to: point)
                    path.addLine(to: position)
                }
                .stroke(pin.color, lineWidth: 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                markerButton(pin)
                .position(position)
            }
        }
    }

    /// Ne pas décaler la donnée. Quand deux cibles se recouvrent, déporter le
    /// bouton avec un trait vers le point, hors des crédits et de la commande.
    static func positions(points: [CGPoint], origin: CGPoint, bounds: CGSize) -> [CGPoint?] {
        let safe = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - 30))
        var occupied = [CGRect(x: bounds.width - 56, y: 0, width: 56, height: 56),
                        CGRect(x: origin.x - 12, y: origin.y - 12, width: 24, height: 24)]
        let offsets: [(CGFloat, CGFloat)] = [
            (0, 0), (-46, 0), (46, 0), (0, -46), (0, 46),
            (-46, -46), (46, -46), (-46, 46), (46, 46),
            (-36, 0), (36, 0), (0, -36), (0, 36)
        ]
        return points.map { point -> CGPoint? in
            guard safe.contains(point) else { return nil }
            for (dx, dy) in offsets {
                let target = CGRect(x: point.x + dx - 22, y: point.y + dy - 22, width: 44, height: 44)
                guard safe.contains(target), !occupied.contains(where: { $0.intersects(target) }) else { continue }
                occupied.append(target)
                return CGPoint(x: target.midX, y: target.midY)
            }
            return nil
        }
    }
}
