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
    /// Antennes autour de la position (Accueil sans compte), posées en points ; vide pour un membre.
    var antennas: [HomeMapAntenna] = []

    @EnvironmentObject private var router: AppRouter
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.homeMapFillsRow) private var fillsRow
    @State private var renderer: MKMapSnapshotter?
    @State private var rendered: Rendered?

    private var height: CGFloat { Self.height(for: size, regular: widthClass == .regular) }

    /// Partagée avec l'attente : la carte ne change pas de hauteur en arrivant.
    static func height(for size: HomeModuleSize, regular: Bool) -> CGFloat {
        switch size {
        case .small: return 136
        case .medium: return 162
        case .large: return regular ? 320 : 216
        }
    }

    private struct Frame: Equatable {
        let session = LocalAccountScope.sessionSnapshot()
        let latitude: Double
        let longitude: Double
        let dimensions: CGSize
        let scale: CGFloat
        let dark: Bool
        let diameter: Double

        func samePlace(as other: Self) -> Bool {
            latitude == other.latitude && longitude == other.longitude && dark == other.dark && session == other.session
        }
    }

    private struct Rendered {
        let key: Frame
        let plan: MKMapSnapshotter.Snapshot?
    }

    // En passant d'une rangée à une autre, la carte change parfois d'identité
    // SwiftUI. Un seul plan, pendant la transition, sans les données des repères.
    @MainActor private static var handoff: (result: Rendered, id: UUID)?

    private struct Pin: Identifiable {
        let id: String
        let coordinate: CLLocationCoordinate2D
        let symbol: String
        let color: Color
        let ink: Color
        let label: String
        let open: @MainActor () -> Void
    }

    /// Nom complet lu par VoiceOver : « Bouygues Telecom », jamais la clé « BOUYGUES ».
    private static func spokenOperator(_ key: String) -> String {
        SQBrand.operatorName(key) ?? SQBrand.operatorDisplayLabel(key)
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
            let label = [state, Self.spokenOperator(outage.operatorKey), outage.siteName].compactMap { $0 }.joined(separator: " · ")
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
            let label = [String(localized: "Mesure de débit"), test.operator.map(Self.spokenOperator), speed].compactMap { $0 }.joined(separator: " · ")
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
                              dimensions: CGSize(width: proxy.size.width.rounded(), height: proxy.size.height.rounded()),
                              scale: displayScale, dark: colorScheme == .dark,
                              diameter: max(750, min(farthest, 5_000) * (size == .large ? 2.85 : 3.6)))
            ZStack {
                SQColor.surfaceMuted
                if let result = rendered ?? Self.handoff?.result, result.key.samePlace(as: frame),
                   let plan = result.plan {
                    mapImage(plan, markers: markers)
                        .transition(reduceMotion ? .identity : .opacity)
                } else if rendered?.key == frame {
                    VStack(spacing: SQSpace.xs) {
                        Text("Plan indisponible")
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                        HStack(spacing: 0) {
                            ForEach(markers) { markerButton($0) }
                        }
                    }
                    .padding(.top, 44)
                } else {
                    Image(systemName: "map")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(SQColor.labelSecondary)
                        .accessibilityHidden(true)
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
            .task(id: frame) { await render(frame) }
            .onDisappear {
                cancelRendering()
                guard let rendered, rendered.plan != nil else { return }
                let id = UUID()
                Self.handoff = (rendered, id)
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(650))
                    if Self.handoff?.id == id { Self.handoff = nil }
                }
            }
        }
        .frame(minHeight: height, maxHeight: fillsRow ? .infinity : height)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.module.localMap")
    }

    private func render(_ frame: Frame) async {
        cancelRendering()
        guard frame.dimensions.width > 1, frame.dimensions.height > 1,
              CLLocationCoordinate2DIsValid(center) else { return }
        if rendered == nil, let previous = Self.handoff?.result, previous.key.samePlace(as: frame) {
            rendered = previous
        }
        guard rendered?.key != frame || rendered?.plan == nil else { return }

        // L'animation d'une rangée publie des dimensions à chaque image. Seule
        // la dernière valeur stable déclenche un rendu, même en mode sans animation.
        do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
        guard !Task.isCancelled else { return }
        let options = MKMapSnapshotter.Options()
        options.size = frame.dimensions
        options.scale = frame.scale
        options.mapType = .standard
        options.pointOfInterestFilter = .excludingAll
        options.traitCollection = UITraitCollection(userInterfaceStyle: frame.dark ? .dark : .light)
        options.region = MKCoordinateRegion(center: center, latitudinalMeters: frame.diameter,
                                            longitudinalMeters: frame.diameter)
        let job = MKMapSnapshotter(options: options)
        renderer = job
        job.start { [weak job] plan, _ in
            guard let job, job === renderer else { return }
            renderer = nil
            let previous = rendered.flatMap { $0.key.samePlace(as: frame) ? $0.plan : nil }
            // L'ancien fond, correctement reprojeté, reste utile si le rendu
            // échoue en cours de redimensionnement. Ne jamais le changer de lieu.
            guard previous == nil || plan != nil else { return }
            withAnimation(previous == nil ? SQMotion.resolve(SQMotion.fast, reduceMotion) : nil) {
                rendered = Rendered(key: frame, plan: plan)
            }
        }
    }

    private func cancelRendering() {
        let old = renderer
        renderer = nil
        old?.cancel()
    }

    /// L'image précédente est ajustée sans rognage. Les épingles prennent les
    /// dimensions de l'image réellement affichée, jamais celles du plan en attente.
    private func mapImage(_ plan: MKMapSnapshotter.Snapshot, markers: [Pin]) -> some View {
        Image(uiImage: plan.image)
            .resizable()
            .scaledToFit()
            .accessibilityHidden(true)
            .overlay {
                GeometryReader { proxy in
                    let bounds = proxy.size
                    let x = bounds.width / max(1, plan.image.size.width)
                    let y = bounds.height / max(1, plan.image.size.height)
                    let project: (CLLocationCoordinate2D) -> CGPoint = { location in
                        let point = plan.point(for: location)
                        return CGPoint(x: point.x * x, y: point.y * y)
                    }
                    let origin = project(center)
                    antennaDots(antennas, project: project, bounds: bounds)
                    let points = markers.map { project($0.coordinate) }
                    let targets = Self.positions(points: points, origin: origin, bounds: bounds)
                    ForEach(Array(markers.enumerated()), id: \.element.id) { index, pin in
                        if let target = targets[index] {
                            let point = points[index]
                            Path { path in
                                path.move(to: point)
                                path.addLine(to: target)
                            }
                            .stroke(pin.color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            markerButton(pin, angle: .radians(atan2(point.y - target.y, point.x - target.x) - .pi / 2))
                                .position(target)
                        }
                    }
                    centerMark.position(origin)
                }
                // Une interpolation séparée des positions placerait brièvement les
                // repères sur des coordonnées qui ne sont pas celles du plan.
                .transaction { $0.animation = nil }
            }
    }

    /// Des points sans geste : la carte entière ouvre la Carte. Hors de la commande, des crédits
    /// et de la position.
    private func antennaDots(_ items: [HomeMapAntenna], project: @escaping (CLLocationCoordinate2D) -> CGPoint,
                             bounds: CGSize) -> some View {
        let safe = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - 30))
        let control = CGRect(x: bounds.width - 56, y: 0, width: 56, height: 56)
        let origin = project(center)
        return ForEach(items) { item in
            let point = project(item.coordinate)
            if safe.contains(point), !control.contains(point), hypot(point.x - origin.x, point.y - origin.y) > 24 {
                HomeAntennaDot(count: item.count).position(point)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var centerMark: some View {
        ZStack {
            if isManual {
                Image(systemName: "scope")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(SQColor.label)
                    .frame(width: 28, height: 28)
                    .background(SQColor.surface, in: Circle())
                    .sqHaloShadowSoft()
            } else {
                Circle().fill(Color.blue.opacity(0.16))
                    .overlay { Circle().strokeBorder(Color.blue.opacity(0.42), lineWidth: 1) }
                    .frame(width: 40, height: 40)
                Circle().fill(Color.blue).frame(width: 19, height: 19)
                    .overlay { Circle().strokeBorder(.white, lineWidth: 3) }
                    .sqHaloShadowSoft()
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func markerButton(_ pin: Pin, angle: Angle? = nil) -> some View {
        let compact = size == .small
        let diameter: CGFloat = compact ? 29 : 36
        return Button(action: pin.open) {
            ZStack {
                if let angle {
                    // La pointe indique la coordonnée, même si le bouton est déporté.
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(pin.color)
                        .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(.white, lineWidth: 2) }
                        .frame(width: diameter * 0.46, height: diameter * 0.46)
                        .rotationEffect(.degrees(45))
                        .offset(y: diameter * 0.32)
                        .rotationEffect(angle)
                }
                Circle()
                    .fill(pin.color)
                    .overlay { Circle().strokeBorder(.white, lineWidth: 2) }
                    .frame(width: diameter, height: diameter)
                Image(systemName: pin.symbol)
                    .font(.system(size: compact ? 14 : 17, weight: .bold))
                    .foregroundStyle(pin.ink)
            }
            .sqHaloShadowCard()
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityLabel(Text(verbatim: pin.label))
    }

    /// Ne pas décaler la donnée. Quand deux cibles se recouvrent, déporter le
    /// bouton avec un trait vers le point, hors des crédits et de la commande.
    static func positions(points: [CGPoint], origin: CGPoint, bounds: CGSize) -> [CGPoint?] {
        let safe = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - 30))
        var occupied = [CGRect(x: bounds.width - 56, y: 0, width: 56, height: 56),
                        CGRect(x: origin.x - 12, y: origin.y - 12, width: 24, height: 24)]
        let offsets: [(CGFloat, CGFloat)] = [
            (0, -22), (-22, 0), (22, 0), (0, 22),
            (-46, 0), (46, 0), (0, -46), (0, 46),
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

private struct HomeMapFillsRowKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// La carte partage sa rangée avec un module plus haut : elle en prend la hauteur.
    var homeMapFillsRow: Bool {
        get { self[HomeMapFillsRowKey.self] }
        set { self[HomeMapFillsRowKey.self] = newValue }
    }
}

/// L'attente de la position : un fond sans carte propre, à la hauteur de la carte. Le module
/// (ou la carte commune avec la panne) fournit déjà la carte, sans en superposer une seconde.
struct HomeLocalMapPlaceholder: View {
    let size: HomeModuleSize
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.homeMapFillsRow) private var fillsRow

    var body: some View {
        ZStack {
            SQColor.surfaceMuted
            Image(systemName: "map")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(SQColor.labelSecondary)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: HomeLocalMap.height(for: size, regular: widthClass == .regular),
               maxHeight: fillsRow ? .infinity : HomeLocalMap.height(for: size, regular: widthClass == .regular))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Chargement…")
    }
}

/// Une antenne, ou un groupe d'antennes, sur le plan de l'Accueil sans compte (mêmes données que la Carte).
struct HomeMapAntenna: Identifiable, Equatable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    /// 1 = une antenne ; plus = un groupe, affiché avec son nombre.
    let count: Int

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.count == rhs.count
            && lhs.coordinate.latitude == rhs.coordinate.latitude && lhs.coordinate.longitude == rhs.coordinate.longitude
    }
}

private struct HomeAntennaDot: View {
    let count: Int

    var body: some View {
        if count > 1 {
            Text(verbatim: count > 99 ? "99+" : "\(count)")
                .font(SQType.micro(.bold))
                .foregroundStyle(SQColor.onInk)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: 28, height: 28)
                .background(SQColor.label, in: Circle())
                .overlay { Circle().strokeBorder(SQColor.surface, lineWidth: 2) }
        } else {
            Circle().fill(SQColor.label)
                .frame(width: 12, height: 12)
                .overlay { Circle().strokeBorder(SQColor.surface, lineWidth: 2) }
        }
    }
}
