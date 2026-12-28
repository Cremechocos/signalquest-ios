import SwiftUI
import MapKit
import CoreLocation

/// Borne le coût MapKit en conservant les extrémités et les virages les plus
/// significatifs du trajet entier. La distance est comptée avant simplification.
enum DriveTraceSampler {
    static func append(_ coordinate: CLLocationCoordinate2D, to trace: inout [CLLocationCoordinate2D], maxPoints: Int) {
        guard maxPoints >= 2 else { return }
        trace.append(coordinate)
        while trace.count > maxPoints {
            let projected = trace.map { MKMapPoint($0) }
            var leastArea = Double.infinity
            var leastImportantIndex = 1
            for index in 1..<(trace.count - 1) {
                let previous = projected[index - 1]
                let current = projected[index]
                let next = projected[index + 1]
                let area = abs((current.x - previous.x) * (next.y - previous.y)
                    - (current.y - previous.y) * (next.x - previous.x))
                if area < leastArea {
                    leastArea = area
                    leastImportantIndex = index
                }
            }
            trace.remove(at: leastImportantIndex)
        }
    }
}

/// Mini-carte MapKit du mode Drive Test (Apple Plan natif) : puck utilisateur (suivi),
/// antennes proches, cônes de secteur de l'antenne la plus proche (vert = dans le lobe,
/// orange = hors lobe), trace du parcours, points speedtest tappables (par débit).
struct DriveTestMapView: UIViewRepresentable {
    let antennas: [AntennaSite]
    let trace: [CLLocationCoordinate2D]
    /// Points speedtest capturés, colorés par débit et tappables (→ détails).
    var speedtestTrail: [DriveSpeedtestPoint] = []
    let highlightedSiteId: String?
    let userLocation: CLLocationCoordinate2D?
    let colorScheme: ColorScheme
    /// Couleur (UIKit) par clé d'opérateur EN MAJUSCULES, pour colorer les marqueurs.
    var operatorPalette: [String: UIColor] = [:]
    /// Opérateur affiché : s'il est défini, tous les marqueurs prennent SA couleur ;
    /// sinon chaque marqueur est coloré selon `site.operators.first` (cas « tous »).
    var displayedOperatorKey: String?
    /// Tap sur une antenne → ouvre ses détails (la session speedtest n'est pas interrompue).
    var onSelectSite: (AntennaSite) -> Void = { _ in }
    /// Tap sur un point speedtest → ouvre la feuille de détails.
    var onSelectSpeedtest: (DriveSpeedtestPoint) -> Void = { _ in }
    /// Point bleu et suivi seulement une fois la localisation accordée : les
    /// demander avant faisait partir l'invite système avant l'explication du
    /// Drive Test (MES-10).
    var showsUser: Bool = true
    /// Incrémenté par le bouton « Recentrer » : la carte reprend le suivi.
    var recenterToken: Int = 0
    /// Suivi actif ou non : un geste sur la carte l'interrompt (MES-19).
    var onFollowChange: (Bool) -> Void = { _ in }

    @AppStorage(MapBackdrop.storageKey) private var backdropRaw = MapBackdrop.applePlan.rawValue
    private var backdrop: MapBackdrop { MapBackdrop.resolve(backdropRaw) }

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelectSite: onSelectSite, onSelectSpeedtest: onSelectSpeedtest, onFollowChange: onFollowChange)
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        map.delegate = context.coordinator
        // Ta position est bleue, comme sur la Carte et l'Accueil.
        map.tintColor = .systemBlue
        map.showsUserLocation = showsUser
        if showsUser { map.userTrackingMode = .follow }
        context.coordinator.lastRecenterToken = recenterToken
        map.pointOfInterestFilter = .excludingAll
        context.coordinator.applyBackdrop(backdrop, on: map)
        map.register(DriveAntennaMarkerView.self, forAnnotationViewWithReuseIdentifier: DriveAntennaMarkerView.reuseID)
        map.register(DriveSpeedtestMarkerView.self, forAnnotationViewWithReuseIdentifier: DriveSpeedtestMarkerView.reuseID)
        if let userLocation {
            map.setRegion(MKCoordinateRegion(center: userLocation, latitudinalMeters: 1500, longitudinalMeters: 1500), animated: false)
        }
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.applyBackdrop(backdrop, on: map)
        if map.showsUserLocation != showsUser {
            map.showsUserLocation = showsUser
            if showsUser { map.setUserTrackingMode(.follow, animated: false) }
        }
        if context.coordinator.lastRecenterToken != recenterToken {
            context.coordinator.lastRecenterToken = recenterToken
            if showsUser { map.setUserTrackingMode(.follow, animated: true) }
        }
        context.coordinator.sync(
            antennas: antennas, trace: trace, speedtestTrail: speedtestTrail,
            highlightedSiteId: highlightedSiteId, userLocation: userLocation,
            operatorPalette: operatorPalette, displayedKey: displayedOperatorKey, on: map
        )
    }

    @MainActor final class Coordinator: NSObject, MKMapViewDelegate {
        private var siteAnnotations: [DriveAntennaAnnotation] = []
        private var speedtestAnnotations: [DriveSpeedtestAnnotation] = []
        private var conePolygons: [MKPolygon] = []
        private var coneInSector: [ObjectIdentifier: Bool] = [:]
        private var tracePolyline: MKPolyline?
        private var lastAntennaSig = 0
        private var lastConeSig = ""
        private var lastTrace: [CLLocationCoordinate2D] = []
        private var lastSpeedtestSig = SpeedtestTrailSignature(count: -1, lastId: nil)
        private var appliedBackdrop: MapBackdrop?
        private var tileOverlay: MKTileOverlay?
        private let onSelectSite: (AntennaSite) -> Void
        private let onSelectSpeedtest: (DriveSpeedtestPoint) -> Void
        private let onFollowChange: (Bool) -> Void
        var lastRecenterToken = 0

        init(onSelectSite: @escaping (AntennaSite) -> Void, onSelectSpeedtest: @escaping (DriveSpeedtestPoint) -> Void, onFollowChange: @escaping (Bool) -> Void = { _ in }) {
            self.onSelectSite = onSelectSite
            self.onSelectSpeedtest = onSelectSpeedtest
            self.onFollowChange = onFollowChange
            super.init()
        }

        /// Un glissé sur la carte coupe le suivi : l'écran propose alors de
        /// recentrer. Différé : MapKit peut appeler pendant une mise à jour de vue.
        func mapView(_ mapView: MKMapView, didChange mode: MKUserTrackingMode, animated: Bool) {
            let following = mode != .none
            let onFollowChange = onFollowChange
            DispatchQueue.main.async { onFollowChange(following) }
        }

        func applyBackdrop(_ backdrop: MapBackdrop, on map: MKMapView) {
            guard backdrop != appliedBackdrop else { return }
            appliedBackdrop = backdrop
            if let old = tileOverlay { map.removeOverlay(old); tileOverlay = nil }
            map.showTileAttribution(backdrop.tileAttribution)
            switch backdrop.mapKitKind {
            case .applePlan:
                let c = MKStandardMapConfiguration(elevationStyle: .flat); c.pointOfInterestFilter = .excludingAll
                map.preferredConfiguration = c
            case .imagery:
                map.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .flat)
            case .raster(let template, let maxZoom):
                let c = MKStandardMapConfiguration(elevationStyle: .flat); c.pointOfInterestFilter = .excludingAll
                map.preferredConfiguration = c
                let o = MKTileOverlay(urlTemplate: template); o.canReplaceMapContent = true; o.maximumZ = maxZoom
                map.insertOverlay(o, at: 0, level: .aboveLabels); tileOverlay = o
            }
        }

        func sync(antennas: [AntennaSite], trace: [CLLocationCoordinate2D], speedtestTrail: [DriveSpeedtestPoint], highlightedSiteId: String?, userLocation: CLLocationCoordinate2D?, operatorPalette: [String: UIColor], displayedKey: String?, on map: MKMapView) {
            syncSites(antennas, operatorPalette: operatorPalette, displayedKey: displayedKey, on: map)
            syncCones(antennas: antennas, highlightedSiteId: highlightedSiteId, userLocation: userLocation, on: map)
            syncTrace(trace, on: map)
            syncSpeedtests(speedtestTrail, on: map)
        }

        // MARK: Antennes
        private func syncSites(_ antennas: [AntennaSite], operatorPalette: [String: UIColor], displayedKey: String?, on map: MKMapView) {
            var hasher = Hasher()
            hasher.combine(antennas.count); hasher.combine(displayedKey ?? "ALL")
            for s in antennas.prefix(400) { hasher.combine(s.id) }
            let sig = hasher.finalize()
            guard sig != lastAntennaSig else { return }
            lastAntennaSig = sig
            if !siteAnnotations.isEmpty { map.removeAnnotations(siteAnnotations) }
            siteAnnotations = antennas.compactMap { site -> DriveAntennaAnnotation? in
                guard site.hasValidCoordinate, let lat = site.latitude, let lon = site.longitude else { return nil }
                let key = (displayedKey ?? site.operators.first ?? "").uppercased()
                let color = operatorPalette[key] ?? UIColor(SQColor.brandRed)
                return DriveAntennaAnnotation(site: site, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), color: color)
            }
            if !siteAnnotations.isEmpty { map.addAnnotations(siteAnnotations) }
        }

        // MARK: Cônes de secteur de l'antenne la plus proche
        private func syncCones(antennas: [AntennaSite], highlightedSiteId: String?, userLocation: CLLocationCoordinate2D?, on map: MKMapView) {
            var sig = highlightedSiteId ?? "none"
            if let u = userLocation { sig += "@\(Int(u.latitude * 5000))/\(Int(u.longitude * 5000))" }
            guard sig != lastConeSig else { return }
            lastConeSig = sig
            if !conePolygons.isEmpty { map.removeOverlays(conePolygons); conePolygons.removeAll() }
            coneInSector.removeAll(keepingCapacity: true)
            guard let highlightedSiteId, let user = userLocation,
                  let site = antennas.first(where: { $0.id == highlightedSiteId }),
                  site.hasValidCoordinate, let lat = site.latitude, let lon = site.longitude, !site.azimuths.isEmpty else { return }
            let apex = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            for az in site.azimuths {
                var coords = AntennaSectorGeometry.sectorConeCoordinates(apex: apex, azimuth: az, lengthMeters: 320)
                guard coords.count >= 3 else { continue }
                let poly = MKPolygon(coordinates: &coords, count: coords.count)
                coneInSector[ObjectIdentifier(poly)] = AntennaSectorGeometry.isWithinSector(antenna: apex, user: user, azimuth: az)
                conePolygons.append(poly)
            }
            // Juste au-dessus des fonds OpenStreetMap et Relief, qui cachent tout le plan d'Apple, et sous le tracé.
            for cone in conePolygons { map.insertOverlay(cone, at: tileOverlay == nil ? 0 : 1, level: .aboveLabels) }
        }

        // MARK: Trace du parcours
        private func syncTrace(_ trace: [CLLocationCoordinate2D], on map: MKMapView) {
            guard !trace.elementsEqual(lastTrace, by: {
                $0.latitude == $1.latitude && $0.longitude == $1.longitude
            }) else { return }
            lastTrace = trace
            if let t = tracePolyline { map.removeOverlay(t); tracePolyline = nil }
            guard trace.count >= 2 else { return }
            var coords = trace
            let line = MKPolyline(coordinates: &coords, count: coords.count)
            tracePolyline = line
            map.addOverlay(line, level: .aboveLabels)
        }

        // MARK: Speedtests (annotations tappables colorées par débit)
        /// Le nombre de points ET le dernier : passé 500, chaque mesure chasse la
        /// plus ancienne et le nombre ne bouge plus. Comparer ce seul nombre
        /// figeait les losanges pour le reste du trajet (MES-27).
        struct SpeedtestTrailSignature: Equatable {
            let count: Int
            let lastId: UUID?

            init(count: Int, lastId: UUID?) {
                self.count = count
                self.lastId = lastId
            }

            init(_ points: [DriveSpeedtestPoint]) {
                self.init(count: points.count, lastId: points.last?.id)
            }
        }

        private func syncSpeedtests(_ points: [DriveSpeedtestPoint], on map: MKMapView) {
            let sig = SpeedtestTrailSignature(points)
            guard sig != lastSpeedtestSig else { return }
            lastSpeedtestSig = sig
            if !speedtestAnnotations.isEmpty { map.removeAnnotations(speedtestAnnotations) }
            speedtestAnnotations = points.map { DriveSpeedtestAnnotation(point: $0, coordinate: $0.coordinate, color: Self.speedColor($0.result.downloadAverageMbps)) }
            if !speedtestAnnotations.isEmpty { map.addAnnotations(speedtestAnnotations) }
        }
        /// Même échelle que la carte principale et la légende (`SQQualityScale`).
        private static func speedColor(_ mbps: Double) -> UIColor {
            SQNetworkColors.speedUIColor(mbps)
        }

        // MARK: Délégué
        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let tile = overlay as? MKTileOverlay { return MKTileOverlayRenderer(tileOverlay: tile) }
            if let line = overlay as? MKPolyline {
                let r = MKPolylineRenderer(polyline: line)
                r.strokeColor = UIColor(SQColor.brandOrange).withAlphaComponent(0.95)
                r.lineWidth = 4; r.lineJoin = .round; r.lineCap = .round
                return r
            }
            if let poly = overlay as? MKPolygon {
                let r = MKPolygonRenderer(polygon: poly)
                // Mêmes couleurs que le bandeau « Dans le secteur / Hors secteur » (MES-36).
                let color = UIColor((coneInSector[ObjectIdentifier(poly)] ?? false) ? SQColor.success : SQColor.warning)
                r.fillColor = color.withAlphaComponent(0.20)
                r.strokeColor = color.withAlphaComponent(0.6)
                r.lineWidth = 1
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let st = annotation as? DriveSpeedtestAnnotation {
                let v = map.dequeueReusableAnnotationView(withIdentifier: DriveSpeedtestMarkerView.reuseID, for: annotation) as? DriveSpeedtestMarkerView
                    ?? DriveSpeedtestMarkerView(annotation: annotation, reuseIdentifier: DriveSpeedtestMarkerView.reuseID)
                v.annotation = annotation; v.canShowCallout = false; v.apply(color: st.color)
                v.accessibilityLabel = String(localized: "Speedtest, réception \(SQUnits.throughput(mbps: st.point.result.downloadAverageMbps))")
                v.accessibilityHint = String(localized: "Ouvre le détail du test")
                return v
            }
            if let ant = annotation as? DriveAntennaAnnotation {
                let v = map.dequeueReusableAnnotationView(withIdentifier: DriveAntennaMarkerView.reuseID, for: annotation) as? DriveAntennaMarkerView
                    ?? DriveAntennaMarkerView(annotation: annotation, reuseIdentifier: DriveAntennaMarkerView.reuseID)
                v.annotation = annotation; v.canShowCallout = false; v.apply(color: ant.color)
                let address = ant.site.address?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                v.accessibilityLabel = address.isEmpty ? String(localized: "Antenne") : String(localized: "Antenne, \(address)")
                v.accessibilityHint = String(localized: "Ouvre la fiche de l'antenne")
                return v
            }
            return nil // position utilisateur → puck par défaut
        }

        func mapView(_ map: MKMapView, didSelect view: MKAnnotationView) {
            if let st = view.annotation as? DriveSpeedtestAnnotation { onSelectSpeedtest(st.point) }
            else if let ant = view.annotation as? DriveAntennaAnnotation { onSelectSite(ant.site) }
            map.deselectAnnotation(view.annotation, animated: false)
        }
    }
}

/// Annotation antenne portant le `AntennaSite` (détails au tap).
final class DriveAntennaAnnotation: NSObject, MKAnnotation {
    let site: AntennaSite
    let coordinate: CLLocationCoordinate2D
    let color: UIColor
    init(site: AntennaSite, coordinate: CLLocationCoordinate2D, color: UIColor) {
        self.site = site; self.coordinate = coordinate; self.color = color
    }
}

/// Annotation d'un point speedtest portant son résultat (détails au tap).
final class DriveSpeedtestAnnotation: NSObject, MKAnnotation {
    let point: DriveSpeedtestPoint
    let coordinate: CLLocationCoordinate2D
    let color: UIColor
    init(point: DriveSpeedtestPoint, coordinate: CLLocationCoordinate2D, color: UIColor) {
        self.point = point; self.coordinate = coordinate; self.color = color
    }
}

/// Marqueur d'antenne minimal (petit disque coloré par opérateur). Le disque
/// garde 14 pt, la zone de toucher en fait 44 : un marqueur de la taille du
/// dessin se ratait au doigt (audit d'accessibilité, Lot 4c).
final class DriveAntennaMarkerView: MKAnnotationView {
    static let reuseID = "drivetest-antenna"
    private let dot = UIView()
    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityTraits = .button
        dot.frame = CGRect(x: 15, y: 15, width: 14, height: 14)
        dot.layer.cornerRadius = 7
        dot.layer.borderWidth = 2
        dot.layer.borderColor = UIColor.white.cgColor
        dot.backgroundColor = UIColor(SQColor.brandRed)
        dot.layer.shadowColor = UIColor.black.cgColor
        dot.layer.shadowOpacity = 0.25
        dot.layer.shadowRadius = 3
        dot.layer.shadowOffset = CGSize(width: 0, height: 1.5)
        addSubview(dot)
    }
    required init?(coder: NSCoder) { nil }
    func apply(color: UIColor) { dot.backgroundColor = color }
}

/// Marqueur speedtest : losange coloré par débit (distinct des pastilles antennes).
final class DriveSpeedtestMarkerView: MKAnnotationView {
    static let reuseID = "drivetest-speedtest"
    private let diamond = UIView()
    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityTraits = .button
        diamond.frame = CGRect(x: 14, y: 14, width: 16, height: 16)
        diamond.layer.cornerRadius = 3
        diamond.layer.borderWidth = 2
        diamond.layer.borderColor = UIColor.white.cgColor
        diamond.transform = CGAffineTransform(rotationAngle: .pi / 4)
        diamond.layer.shadowColor = UIColor.black.cgColor
        diamond.layer.shadowOpacity = 0.25
        diamond.layer.shadowRadius = 3
        diamond.layer.shadowOffset = CGSize(width: 0, height: 1.5)
        addSubview(diamond)
    }
    required init?(coder: NSCoder) { nil }
    func apply(color: UIColor) { diamond.backgroundColor = color }
}
