import Foundation

/// Un point de session tel que l'export le lit : les champs du détail (`fields=detail`), sans
/// interprétation. Le filtre qualité et le masque des extrémités travaillent sur ce type.
struct SessionExportPoint: Equatable, Sendable {
    var id: String
    var pointGroupId: String? = nil
    var latitude: Double
    var longitude: Double
    var accuracy: Double? = nil
    var timestamp: Date? = nil
    var signalStrength: Double? = nil
    var rsrq: Double? = nil
    var snr: Double? = nil
    var rssi: Double? = nil
    var technology: String? = nil
    var mobileOperator: String? = nil
    var mobileCountryCode: Int? = nil
    var mobileNetworkCode: Int? = nil
    var enb: String? = nil
    var gnb: String? = nil
    var ci: String? = nil
    var cellId: String? = nil
    var pci: Int? = nil
    var earfcn: Int? = nil
    var nrarfcn: Int? = nil
    var arfcn: Int? = nil
    var bands: String? = nil
    var seriesKey: String? = nil
}

extension SessionExportPoint {
    init(_ point: CoverageSessionPoint) {
        self.init(id: point.id, pointGroupId: point.pointGroupId, latitude: point.lat, longitude: point.lng,
                  accuracy: point.accuracy, timestamp: point.timestamp, signalStrength: point.signalStrength,
                  rsrq: point.rsrq, snr: point.snr, rssi: point.rssi, technology: point.tech,
                  mobileOperator: point.simOperator, mobileCountryCode: point.mobileCountryCode,
                  mobileNetworkCode: point.mobileNetworkCode, enb: point.enb, gnb: point.gnb, ci: point.ci,
                  cellId: point.cellId, pci: point.pci.flatMap { Int($0) }, earfcn: point.earfcn,
                  nrarfcn: point.nrarfcn, arfcn: point.arfcn, bands: point.bandsText, seriesKey: point.seriesKey)
    }

    var timestampMs: Double? { timestamp.map { $0.timeIntervalSince1970 * 1000 } }
}

/// Le filtre qualité des points de couverture, porté de `apps/web/lib/coverage-point-quality.ts` :
/// coordonnées valides, heure lisible, précision GPS de 100 m au plus, et pas de « saut impossible »
/// isolé (plus de 250 km/h sur au moins 75 m, entre deux voisins cohérents).
enum CoveragePointQuality {
    static let maxAccuracyMeters = 100.0
    static let suspectAccuracyMeters = 50.0
    static let maxSegmentSpeedKmh = 250.0
    static let minJumpDistanceMeters = 75.0

    enum Reason: String, Equatable, Sendable {
        case invalidCoordinates = "invalid_coordinates"
        case invalidTimestamp = "invalid_timestamp"
        case lowAccuracy = "low_accuracy"
        case impossibleJump = "impossible_jump"
    }

    private static let earthRadiusMeters = 6_371_000.0

    static func haversineMeters(_ aLat: Double, _ aLon: Double, _ bLat: Double, _ bLon: Double) -> Double {
        let radians = { (value: Double) in value * .pi / 180 }
        let deltaLat = radians(bLat - aLat)
        let deltaLon = radians(bLon - aLon)
        let value = pow(sin(deltaLat / 2), 2) + cos(radians(aLat)) * cos(radians(bLat)) * pow(sin(deltaLon / 2), 2)
        return 2 * earthRadiusMeters * atan2(value.squareRoot(), (1 - value).squareRoot())
    }

    static func hasValidCoordinates(_ latitude: Double, _ longitude: Double) -> Bool {
        latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }

    private static func normalizedAccuracy(_ accuracy: Double?) -> Double? {
        guard let accuracy, accuracy.isFinite, accuracy >= 0 else { return nil }
        return accuracy
    }

    private static func classify(_ point: SessionExportPoint) -> Reason? {
        if !hasValidCoordinates(point.latitude, point.longitude) { return .invalidCoordinates }
        guard let ms = point.timestampMs, ms.isFinite else { return .invalidTimestamp }
        if let accuracy = normalizedAccuracy(point.accuracy), accuracy > maxAccuracyMeters { return .lowAccuracy }
        return nil
    }

    private struct Segment { let distance: Double; let speedKmh: Double }

    private static func segment(_ a: SessionExportPoint, _ b: SessionExportPoint) -> Segment? {
        guard let timeA = a.timestampMs, let timeB = b.timestampMs else { return nil }
        let distance = haversineMeters(a.latitude, a.longitude, b.latitude, b.longitude)
        let seconds = max(0, (timeB - timeA) / 1000)
        let speed = seconds > 0 ? distance / seconds * 3.6 : (distance > minJumpDistanceMeters ? .infinity : 0)
        return Segment(distance: distance, speedKmh: speed)
    }

    private static func isImpossible(_ segment: Segment?) -> Bool {
        guard let segment else { return false }
        return segment.distance >= minJumpDistanceMeters && segment.speedKmh > maxSegmentSpeedKmh
    }

    /// La raison d'exclusion de chaque point, dans l'ordre reçu ; `nil` : le point est utilisable.
    static func annotate(_ points: [SessionExportPoint]) -> [Reason?] {
        var reasons = points.map(classify)
        // Tri stable par heure, comme `Array.prototype.sort` : à égalité, l'ordre reçu.
        let candidates = points.indices.filter { reasons[$0] == nil }.sorted { left, right in
            let a = points[left].timestampMs ?? 0, b = points[right].timestampMs ?? 0
            return a != b ? a < b : left < right
        }
        guard candidates.count >= 3 else { return reasons }
        for index in 1..<(candidates.count - 1) {
            // Les voisins restent ceux du tri, même déjà écartés : c'est le calcul du site.
            let previous = points[candidates[index - 1]]
            let current = points[candidates[index]]
            let next = points[candidates[index + 1]]
            let previousToCurrent = segment(previous, current)
            let currentToNext = segment(current, next)
            let previousToNext = segment(previous, next)
            let lowConfidence = normalizedAccuracy(current.accuracy).map { $0 >= suspectAccuracyMeters } ?? false
            let plausibleBypass = previousToNext != nil && !isImpossible(previousToNext)
            let isolated = plausibleBypass && (
                (isImpossible(previousToCurrent) && isImpossible(currentToNext))
                || (lowConfidence && (isImpossible(previousToCurrent) || isImpossible(currentToNext)))
            )
            if isolated { reasons[candidates[index]] = .impossibleJump }
        }
        return reasons
    }
}

/// TRIP-ENDPOINT-MASK v1, porté de `apps/web/lib/trip-endpoint-mask.ts` : quand l'auteur cache le
/// début et la fin de ses trajets, tout ce qui est à moins de 500 m à vol d'oiseau du premier ou du
/// dernier point UTILISABLE (D et A, par heure) est retiré, avec toutes les lignes de son point
/// logique (`pointGroupId ?? id`). Jamais le nombre de lignes retirées.
enum TripEndpointMask {
    static let radiusMeters = 500.0

    struct Position: Equatable, Sendable { let latitude: Double; let longitude: Double }
    struct Endpoints: Equatable, Sendable { let start: Position; let end: Position }

    struct Trimmed: Equatable, Sendable {
        /// Lignes gardées, dans l'ordre reçu.
        let points: [SessionExportPoint]
        /// `nil` : aucun point utilisable, rien n'est rogné.
        let endpoints: Endpoints?
        let maskedIDs: Set<String>
    }

    static func isNear(_ endpoints: Endpoints?, latitude: Double, longitude: Double) -> Bool {
        guard let endpoints, CoveragePointQuality.hasValidCoordinates(latitude, longitude) else { return false }
        return CoveragePointQuality.haversineMeters(latitude, longitude, endpoints.start.latitude, endpoints.start.longitude) < radiusMeters
            || CoveragePointQuality.haversineMeters(latitude, longitude, endpoints.end.latitude, endpoints.end.longitude) < radiusMeters
    }

    /// D et A : le premier et le dernier point utilisable par heure ; à égalité, le plus tôt reçu
    /// pour D, le plus tard pour A.
    static func endpoints(_ points: [SessionExportPoint]) -> Endpoints? {
        let reasons = CoveragePointQuality.annotate(points)
        var start: SessionExportPoint?
        var end: SessionExportPoint?
        var startMs = Double.infinity
        var endMs = -Double.infinity
        for (index, point) in points.enumerated() where reasons[index] == nil {
            guard let ms = point.timestampMs else { continue }
            if ms < startMs { startMs = ms; start = point }
            if ms >= endMs { endMs = ms; end = point }
        }
        guard let start, let end else { return nil }
        return Endpoints(start: Position(latitude: start.latitude, longitude: start.longitude),
                         end: Position(latitude: end.latitude, longitude: end.longitude))
    }

    private static func logicalKey(_ point: SessionExportPoint) -> String {
        if let group = point.pointGroupId, !group.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return group }
        return point.id
    }

    static func maskedIDs(_ points: [SessionExportPoint], endpoints: Endpoints?) -> Set<String> {
        guard let endpoints else { return [] }
        let hiddenKeys = Set(points.filter { isNear(endpoints, latitude: $0.latitude, longitude: $0.longitude) }.map(logicalKey))
        guard !hiddenKeys.isEmpty else { return [] }
        return Set(points.filter { hiddenKeys.contains(logicalKey($0)) }.map(\.id))
    }

    /// LA fonction de rognage des lignes d'une session.
    static func trim(_ points: [SessionExportPoint]) -> Trimmed {
        let endpoints = endpoints(points)
        let masked = maskedIDs(points, endpoints: endpoints)
        guard !masked.isEmpty else { return Trimmed(points: points, endpoints: endpoints, maskedIDs: masked) }
        return Trimmed(points: points.filter { !masked.contains($0.id) }, endpoints: endpoints, maskedIDs: masked)
    }
}
