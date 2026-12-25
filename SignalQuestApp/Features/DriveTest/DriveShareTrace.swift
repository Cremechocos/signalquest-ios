import CoreGraphics
import CoreLocation
import Foundation

/// Tracé d'un Drive Test pour sa carte de partage (plan 3, vague 1).
///
/// Gardé en mémoire seulement, pour la session qui vient de finir : une
/// trace de position n'a pas à dormir sur le disque. La carte le dessine sans
/// fond de carte, et peut en retirer le départ et l'arrivée, qui disent
/// souvent où l'on habite ou travaille.
struct DriveShareTrace: Equatable {
    struct Measure: Equatable {
        let coordinate: CLLocationCoordinate2D
        let downloadMbps: Double
        /// Débit rapporté au maximum atteignable sur ce réseau, comme la carte
        /// d'un speedtest : 300 Mb/s est excellent en 4G et médiocre en 5G.
        let qualityRatio: Double

        static func == (lhs: Measure, rhs: Measure) -> Bool {
            lhs.coordinate.latitude == rhs.coordinate.latitude
                && lhs.coordinate.longitude == rhs.coordinate.longitude
                && lhs.downloadMbps == rhs.downloadMbps
                && lhs.qualityRatio == rhs.qualityRatio
        }
    }

    /// Le tracé, en plusieurs morceaux quand un passage du milieu est masqué.
    let pieces: [[CLLocationCoordinate2D]]
    let measures: [Measure]

    var route: [CLLocationCoordinate2D] { pieces.flatMap { $0 } }

    init(route: [CLLocationCoordinate2D], measures: [Measure]) {
        self.init(pieces: route.isEmpty ? [] : [route], measures: measures)
    }

    private init(pieces: [[CLLocationCoordinate2D]], measures: [Measure]) {
        self.pieces = pieces
        self.measures = measures
    }

    /// Même rayon que les exports (`TripEndpointMask`).
    static let privacyTrimMeters: CLLocationDistance = TripEndpointMask.radiusMeters
    /// Au-delà, les points sont espacés régulièrement : la carte n'en a pas
    /// besoin de plus pour dessiner la forme du trajet.
    static let maxRoutePoints = 400

    static func == (lhs: DriveShareTrace, rhs: DriveShareTrace) -> Bool {
        lhs.measures == rhs.measures
            && lhs.pieces.map(\.count) == rhs.pieces.map(\.count)
            && zip(lhs.route, rhs.route).allSatisfy { $0.latitude == $1.latitude && $0.longitude == $1.longitude }
    }

    /// Le trajet sans ce qui est à moins de `meters`, à vol d'oiseau, de son départ ou de son arrivée, mesures
    /// comprises : la règle des exports (TRIP-ENDPOINT-MASK). Un passage du milieu masqué coupe le tracé, au
    /// lieu d'y laisser un trait droit. Le tracé reçu est déjà simplifié : un long trait qui traverse la zone
    /// sans y avoir de point est coupé lui aussi.
    func trimmingEnds(by meters: CLLocationDistance = privacyTrimMeters) -> DriveShareTrace {
        guard meters > 0, let start = pieces.first?.first, let end = pieces.last?.last else { return self }
        func isHidden(_ point: CLLocationCoordinate2D) -> Bool {
            Self.distance(point, start) < meters || Self.distance(point, end) < meters
        }
        var kept: [[CLLocationCoordinate2D]] = []
        for piece in pieces {
            var current: [CLLocationCoordinate2D] = []
            for point in piece {
                let crosses = current.last.map {
                    Self.distance(from: start, toSegment: $0, point) < meters || Self.distance(from: end, toSegment: $0, point) < meters
                } ?? false
                if isHidden(point) || crosses {
                    kept.append(current)
                    current = []
                }
                if !isHidden(point) { current.append(point) }
            }
            kept.append(current)
        }
        return DriveShareTrace(pieces: kept.filter { $0.count >= 2 }, measures: measures.filter { !isHidden($0.coordinate) })
    }

    /// Au plus `maxRoutePoints` environ, en gardant les deux bouts de chaque morceau.
    func thinned(to limit: Int = maxRoutePoints) -> DriveShareTrace {
        let total = pieces.reduce(0) { $0 + $1.count }
        guard total > limit, limit >= 2 else { return self }
        let sampled = pieces.map { piece -> [CLLocationCoordinate2D] in
            let count = max(2, limit * piece.count / total)
            guard piece.count > count else { return piece }
            let step = Double(piece.count - 1) / Double(count - 1)
            return (0..<count).map { piece[Int((Double($0) * step).rounded())] }
        }
        return DriveShareTrace(pieces: sampled, measures: measures)
    }

    /// Positions dans un carré 0…1, proportions gardées (une latitude ne
    /// vaut pas une longitude : on corrige par le cosinus de la latitude).
    func normalized() -> (route: [[CGPoint]], measures: [(point: CGPoint, qualityRatio: Double)]) {
        let all = route + measures.map(\.coordinate)
        guard let first = all.first else { return ([], []) }
        let cosLat = cos(first.latitude * .pi / 180)
        let xs = all.map { $0.longitude * cosLat }, ys = all.map { $0.latitude }
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return ([], []) }
        let span = max(maxX - minX, maxY - minY, 1e-9)
        let offsetX = (span - (maxX - minX)) / 2, offsetY = (span - (maxY - minY)) / 2
        func project(_ c: CLLocationCoordinate2D) -> CGPoint {
            CGPoint(x: (c.longitude * cosLat - minX + offsetX) / span,
                    // Nord en haut : la latitude croît vers le haut.
                    y: 1 - (c.latitude - minY + offsetY) / span)
        }
        return (pieces.map { $0.map(project) }, measures.map { (project($0.coordinate), $0.qualityRatio) })
    }

    /// Distance d'un lieu au trait dessiné entre deux points, à plat : l'image le trace ainsi.
    private static func distance(from place: CLLocationCoordinate2D, toSegment a: CLLocationCoordinate2D,
                                 _ b: CLLocationCoordinate2D) -> CLLocationDistance {
        let cosLat = cos(place.latitude * .pi / 180)
        let ax = (a.longitude - place.longitude) * cosLat, ay = a.latitude - place.latitude
        let dx = (b.longitude - a.longitude) * cosLat, dy = b.latitude - a.latitude
        let length = dx * dx + dy * dy
        let t = length > 0 ? min(1, max(0, -(ax * dx + ay * dy) / length)) : 0
        return distance(place, CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                                      longitude: a.longitude + (b.longitude - a.longitude) * t))
    }

    private static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationDistance {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }
}
