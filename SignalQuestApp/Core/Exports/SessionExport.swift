import Foundation

/// L34 (I-08) : l'export d'UN trajet par son propriétaire, en tableur (CSV) ou en trace GPS (GPX),
/// porté de `apps/web/lib/exports/session-export.ts`. Le fichier est fait sur le téléphone, à partir
/// des points que la page a chargés : aucune route, aucune seconde lecture.
///
/// La promesse de la planche (« ce que tu as masqué n'y est pas ») : quand l'auteur cache le début
/// et la fin de ses trajets, le fichier les retire avec le même calcul que la vue publique
/// (`TripEndpointMask.trim`), sans dire combien de points sont partis.
enum SessionExport {
    enum Format: String, CaseIterable, Sendable { case csv, gpx }

    /// Les colonnes du tableur, dans l'ordre ; leurs titres (unités comprises) viennent du catalogue.
    enum Column: String, CaseIterable, Sendable {
        case time, latitude, longitude, accuracy, technology, rsrp, rsrq, sinr, rssi
        case `operator`, mcc, mnc, node, cell, pci, channel, band, sim
    }

    struct Context: Equatable, Sendable {
        /// Le marché de la session, pour le nom de la technologie quand le MCC manque.
        var market: String?
        /// Faux pour un trajet sans mesure radio (le signal vaut la sentinelle 0) : colonnes vides.
        var hasRsrp: Bool
        /// Les SIM dans l'ordre de la page (clés de série, `SessionSeriesSelection.key`) : le numéro d'une SIM
        /// dans le fichier est sa place à l'écran. Vide, l'ordre de l'analyse du serveur (le plus de points).
        var simOrder: [String] = []
    }

    /// Une mesure radio exploitable, comme le graphique du signal de la page.
    static func hasRsrp(_ points: [CoverageSessionPoint]) -> Bool {
        points.contains { point in point.signalStrength.map { $0 <= -44 && $0 > -140 } ?? false }
    }

    /// Les points du fichier, par ordre d'heure : le début et la fin retirés si l'auteur le demande.
    /// `trimmed` : le réglage s'applique et la session a au moins un point utilisable.
    static func exportablePoints(_ points: [SessionExportPoint], hideTripEndpoints: Bool) -> (points: [SessionExportPoint], trimmed: Bool) {
        let kept = hideTripEndpoints ? TripEndpointMask.trim(points) : nil
        let list = (kept?.points ?? points).enumerated().sorted { left, right in
            // Une heure illisible va en fin de fichier ; à heure égale, l'identifiant décide.
            switch (left.element.timestampMs, right.element.timestampMs) {
            case let (a?, b?) where a != b: return a < b
            case (nil, _?): return false
            case (_?, nil): return true
            default: return left.element.id != right.element.id ? left.element.id < right.element.id : left.offset < right.offset
            }
        }.map(\.element)
        return (list, kept?.endpoints != nil)
    }

    private static func text(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }

    /// « SIM 1 », « SIM 2 » : le rang de la SIM sur la page (`order`), puis celui des autres séries, le plus
    /// de points d'abord comme l'analyse du serveur. La clé brute d'une série ne sort jamais.
    static func simNumbers(_ points: [SessionExportPoint], order: [String] = []) -> [String: Int] {
        var counts: [String: Int] = [:]
        for point in points {
            if let key = point.seriesKey, !key.isEmpty { counts[key, default: 0] += 1 }
        }
        var numbers: [String: Int] = [:]
        for key in order where !key.isEmpty && numbers[key] == nil { numbers[key] = numbers.count + 1 }
        let rest = counts.keys.filter { numbers[$0] == nil }
            .sorted { counts[$0, default: 0] != counts[$1, default: 0] ? counts[$0, default: 0] > counts[$1, default: 0] : $0 < $1 }
        for key in rest { numbers[key] = numbers.count + 1 }
        return numbers
    }

    /// Le fichier distingue les SIM : au moins deux séries parmi ses points.
    static func isMultiSim(_ points: [SessionExportPoint]) -> Bool {
        Set(points.compactMap { $0.seriesKey.flatMap { $0.isEmpty ? nil : $0 } }).count > 1
    }

    /// Des points sans SIM identifiée dans un fichier à plusieurs SIM : le fichier le dit.
    static func hasPointsWithoutSim(_ points: [SessionExportPoint]) -> Bool {
        isMultiSim(points) && points.contains { $0.seriesKey?.isEmpty ?? true }
    }

    /// Vide quand la session n'a pas de mesure radio, ou pour un RSRP impossible (0 dBm et plus).
    private static func rsrp(_ point: SessionExportPoint, _ context: Context) -> Double? {
        guard context.hasRsrp, let value = finite(point.signalStrength), value < 0 else { return nil }
        return value
    }

    /// Le nom de la génération dans le pays du RÉSEAU (MCC capté, sinon marché de la session) :
    /// « LTE » au Canada, aux États-Unis et en Corée du Sud, comme l'écran (L40).
    static func technologyLabel(_ technology: String?, mcc: Int?, market: String?) -> String? {
        guard let value = text(technology) else { return nil }
        let vocabulary = mcc.map { String($0) }.flatMap { $0.count >= 3 ? $0 : nil }
            .map { NetworkVocabulary(marketCode: nil, mcc: $0) } ?? NetworkVocabulary(marketCode: market, mcc: nil as Int?)
        guard vocabulary.namesFourGLTE else { return value }
        switch value.uppercased() {
        case "4G", "LTE", "4G LTE": return "LTE"
        case "4G+", "LTE+", "LTE-A", "4G CA": return "LTE+"
        default: return value
        }
    }

    private static func technology(_ point: SessionExportPoint, _ context: Context) -> String? {
        technologyLabel(point.technology, mcc: point.mobileCountryCode, market: context.market)
    }

    /// Les cellules d'un point, dans l'ordre de `Column`.
    static func rows(_ points: [SessionExportPoint], context: Context) -> [[SQExportCSV.Cell]] {
        let sims = simNumbers(points, order: context.simOrder)
        let multiSim = isMultiSim(points)
        return points.map { point in
            let timestamp = point.timestamp.map(SQExportCSV.isoUTC)
            return [
                .init(timestamp),
                .init(SQExportCSV.coordinate(point.latitude)),
                .init(SQExportCSV.coordinate(point.longitude)),
                .init(finite(point.accuracy)),
                .init(technology(point, context)),
                .init(rsrp(point, context)),
                .init(context.hasRsrp ? finite(point.rsrq) : nil),
                .init(context.hasRsrp ? finite(point.snr) : nil),
                .init(context.hasRsrp ? finite(point.rssi) : nil),
                .init(text(point.mobileOperator)),
                .init(point.mobileCountryCode),
                .init(point.mobileNetworkCode),
                .init(text(point.gnb) ?? text(point.enb)),
                .init(text(point.ci) ?? text(point.cellId)),
                .init(point.pci),
                .init(point.nrarfcn ?? point.earfcn ?? point.arfcn),
                .init(text(point.bands)),
                .init(multiSim ? point.seriesKey.flatMap { sims[$0] } : nil),
            ]
        }
    }

    static func csv(_ points: [SessionExportPoint], context: Context, notes: [String], header: [Column: String]) -> String {
        SQExportCSV.file(notes: notes, header: Column.allCases.map { header[$0] ?? $0.rawValue }, rows: rows(points, context: context))
    }

    /// Les cinq caractères réservés du XML.
    static func escapeXML(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    /// L'espace de noms des mesures dans la trace : une adresse stable, jamais résolue par un lecteur GPX.
    static let gpxNamespace = "https://signalquest.fr/xmlns/gpx/1"
    /// Deux points à plus de deux minutes d'écart : un nouveau segment (perte de GPS, pause).
    static let gpxSegmentGapMs = 120_000.0

    private static func gpxPoint(_ point: SessionExportPoint, _ context: Context) -> String? {
        guard let lat = SQExportCSV.coordinate(point.latitude), let lon = SQExportCSV.coordinate(point.longitude),
              let timestamp = point.timestamp else { return nil }
        let measures: [(String, String?)] = [
            ("technology", technology(point, context)),
            ("rsrp", rsrp(point, context).map(SQExportCSV.number)),
            ("rsrq", context.hasRsrp ? finite(point.rsrq).map(SQExportCSV.number) : nil),
            ("sinr", context.hasRsrp ? finite(point.snr).map(SQExportCSV.number) : nil),
            ("pci", point.pci.map { String($0) }),
            ("band", text(point.bands)),
        ]
        let extensions = measures.compactMap { name, value in value.map { "<sq:\(name)>\(escapeXML($0))</sq:\(name)>" } }.joined()
        let time = "<time>\(SQExportCSV.isoUTC(timestamp))</time>"
        return "      <trkpt lat=\"\(SQExportCSV.number(lat))\" lon=\"\(SQExportCSV.number(lon))\">\(time)"
            + (extensions.isEmpty ? "" : "<extensions>\(extensions)</extensions>") + "</trkpt>"
    }

    /// La trace GPX 1.1 : une piste par SIM (une session double SIM ne zigzague pas d'une série à
    /// l'autre), coupée en segments aux pertes de GPS ; les mesures dans `<extensions>` (espace `sq:`).
    static func gpx(_ points: [SessionExportPoint], context: Context, name: String, description: String,
                    simLabel: (Int) -> String, noSimLabel: String = "SIM ?", exportedAt: Date) -> String {
        let sims = simNumbers(points, order: context.simOrder)
        let multiSim = isMultiSim(points)
        var order: [Int] = []
        var tracks: [Int: [SessionExportPoint]] = [:]
        for point in points {
            // 0 : un point sans SIM identifiée a sa propre piste, il n'est pas rangé sous la SIM 1.
            let sim = multiSim ? point.seriesKey.flatMap { sims[$0] } ?? 0 : 1
            if tracks[sim] == nil { order.append(sim) }
            tracks[sim, default: []].append(point)
        }
        order.sort { ($0 == 0 ? Int.max : $0) < ($1 == 0 ? Int.max : $1) }
        let trk = order.map { sim -> String in
            var segments: [[String]] = []
            var previous: Double?
            for point in tracks[sim] ?? [] {
                guard let line = gpxPoint(point, context), let at = point.timestampMs else { continue }
                if previous == nil || at - (previous ?? at) > gpxSegmentGapMs { segments.append([]) }
                segments[segments.count - 1].append(line)
                previous = at
            }
            let trackName = order.count > 1 ? "\(name) · \(sim == 0 ? noSimLabel : simLabel(sim))" : name
            let body = segments.map { "    <trkseg>\n\($0.joined(separator: "\n"))\n    </trkseg>" }.joined(separator: "\n")
            return "  <trk>\n    <name>\(escapeXML(trackName))</name>\n\(body)\n  </trk>"
        }
        return ([
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            "<gpx version=\"1.1\" creator=\"SignalQuest\" xmlns=\"http://www.topografix.com/GPX/1/1\" xmlns:sq=\"\(gpxNamespace)\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xsi:schemaLocation=\"http://www.topografix.com/GPX/1/1 http://www.topografix.com/GPX/1/1/gpx.xsd\">",
            "  <metadata><name>\(escapeXML(name))</name><desc>\(escapeXML(description))</desc><time>\(SQExportCSV.isoUTC(exportedAt))</time></metadata>",
        ] + trk + ["</gpx>", ""]).joined(separator: "\n")
    }
}
