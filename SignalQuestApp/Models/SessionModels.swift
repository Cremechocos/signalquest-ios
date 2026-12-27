import Foundation
import CoreLocation

// MARK: - Session (liste + détail)

/// Opérateur agrégé d'une session (`operators: [{key,label,color,count}]`) tel que
/// renvoyé par `GET /api/coverage/sessions` (liste). Couleur = teinte de marque
/// fournie par le backend (hex).
struct SessionOperator: Decodable, Equatable, Identifiable {
    let key: String
    let label: String
    let colorHex: String?
    let count: Int?

    var id: String { key }

    enum CodingKeys: String, CodingKey { case key, label, color, count }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let k = c.decodeFlexibleString(forKey: .key)
        let l = c.decodeFlexibleString(forKey: .label)
        key = k ?? l ?? "?"
        label = l ?? k ?? "?"
        colorHex = c.decodeFlexibleString(forKey: .color)
        count = try? c.decodeIfPresent(Int.self, forKey: .count)
    }

    init(key: String, label: String, colorHex: String?, count: Int?) {
        self.key = key
        self.label = label
        self.colorHex = colorHex
        self.count = count
    }
}

/// Session de mesure (drive-test ou couverture) enregistrée par l'utilisateur —
/// potentiellement depuis l'app Android (mêmes données, compte partagé côté
/// serveur). iOS les CONSULTE et permet d'identifier/valider, sans enregistrer
/// la radio fine (limite Apple). Décodage tolérant (tout optionnel).
///
/// Clés réelles du backend (`app/api/coverage/sessions/route.ts`) : type via
/// `source == "drive_test"`, `distance` en **km**, `operators` = tableau d'objets,
/// RSRP moyen sous `avgSignalStrength`, dates `startTime`/`endTime`.
/// `driveSummary` d'une session (contrat coverage-drive-summary v1). Le
/// propriétaire reçoit aussi les octets et les réserves ; les autres, les tests
/// et les débits seulement.
struct CoverageDriveSummary: Decodable, Equatable, Sendable {
    let testCount: Int?
    let bytesUsed: Int?
    let stoppedByDataCap: Bool?
    let vpnActive: Bool?
    let downloadAvgMbps: Double?
    let downloadMaxMbps: Double?
}

/// TRAJET-SIM : `seriesOperatorDisplay[seriesKey]` du détail d'un trajet, la part
/// des relevés de la série servie par chaque réseau. La marque ne va jamais dans
/// le titre de la série : une itinérance n'est souvent que partielle.
struct SessionSeriesOperatorDisplay: Decodable, Equatable, Sendable {
    /// Relevés visibles de la série ; nil sur un serveur qui ne le sert pas encore.
    let pointCount: Int?
    /// Du plus de relevés au moins ; vide = rien à mentionner, rien n'est déduit.
    let networks: [Network]

    struct Network: Decodable, Equatable, Sendable {
        /// `operatorKey` BRUT des points de ce réseau.
        let networkKey: String
        let network: String?
        /// Marque de la SIM, seulement là où elle diffère de ce réseau.
        let brand: String?
        let pointCount: Int
    }

    private enum CodingKeys: String, CodingKey { case pointCount, networks }
    private enum NetworkKeys: String, CodingKey { case networkKey, network, brand, pointCount }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pointCount = (try? c.decodeIfPresent(Int.self, forKey: .pointCount)).flatMap { $0 }.flatMap { $0 >= 0 ? $0 : nil }
        // Une entrée sans clé de réseau (points sans clé) ou sans compte ne s'apparie à rien : écartée.
        var entries: [Network] = []
        if var list = try? c.nestedUnkeyedContainer(forKey: .networks) {
            while !list.isAtEnd {
                guard let e = try? list.nestedContainer(keyedBy: NetworkKeys.self) else {
                    _ = try? list.decode(JSONValue.self)
                    continue
                }
                guard let key = e.decodeFlexibleString(forKey: .networkKey), !key.isEmpty,
                      let count = try? e.decodeIfPresent(Int.self, forKey: .pointCount), count >= 0 else { continue }
                entries.append(Network(networkKey: key, network: e.decodeFlexibleString(forKey: .network),
                                       brand: e.decodeFlexibleString(forKey: .brand), pointCount: count))
            }
        }
        networks = entries
    }
}

struct CoverageSession: Decodable, Identifiable, Equatable {
    let id: String
    let name: String?
    let sessionDescription: String?
    let source: String?
    let operatorKey: String?
    let mvnoKey: String?
    let mvnoName: String?
    let startTime: Date?
    let endTime: Date?
    let durationSeconds: Double?
    let totalPoints: Int?
    let distanceKm: Double?
    let avgSignalStrength: Double?
    let minSignalStrength: Double?
    let maxSignalStrength: Double?
    let operators: [SessionOperator]
    let technologies: [String]
    let showOnMap: Bool?
    /// Récap d'un trajet Drive Test envoyé sans tracé (MES-14) ; nil pour les autres.
    let driveSummary: CoverageDriveSummary?
    /// TRAJET-SIM, par `seriesKey` brut (celui de l'analyse) ; vide sur un ancien serveur.
    let seriesOperatorDisplay: [String: SessionSeriesOperatorDisplay]
    /// Modèle du téléphone qui a mesuré ; servi au seul propriétaire du trajet.
    let deviceModel: String?
    /// CV8 (#1228) : pays traversés, dans l'ordre de première apparition ; `[marketCode]`
    /// pour un trajet antérieur à la liste.
    let marketCodes: [String]
    /// Partage de position en direct (Android ou site) : le serveur en fait une session, ce n'est pas un trajet.
    let isLiveShare: Bool

    /// Trajet connu par son récap seulement : pas de points à montrer.
    var isSummaryOnly: Bool { driveSummary != nil && (totalPoints ?? 0) == 0 }

    enum CodingKeys: String, CodingKey {
        case driveSummary
        case id, name, description, source, operatorKey, mvnoKey, mvnoName
        case startTime, startedAt, createdAt, endTime, endedAt, duration
        case totalPoints, pointCount, distance
        case avgSignalStrength, minSignalStrength, maxSignalStrength
        case operators, technologies, technologiesDetected, showOnMap, seriesOperatorDisplay, deviceModel
        case marketCodes, marketCode, isLiveShare
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeFlexibleString(forKey: .id) ?? UUID().uuidString
        name = c.decodeFlexibleString(forKey: .name)
        sessionDescription = c.decodeFlexibleString(forKey: .description)
        source = c.decodeFlexibleString(forKey: .source)
        operatorKey = c.decodeFlexibleString(forKey: .operatorKey)
        mvnoKey = c.decodeFlexibleString(forKey: .mvnoKey)
        mvnoName = c.decodeFlexibleString(forKey: .mvnoName)
        startTime = (try? c.decodeIfPresent(Date.self, forKey: .startTime))
            ?? (try? c.decodeIfPresent(Date.self, forKey: .startedAt))
            ?? (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? nil
        endTime = (try? c.decodeIfPresent(Date.self, forKey: .endTime))
            ?? (try? c.decodeIfPresent(Date.self, forKey: .endedAt)) ?? nil
        durationSeconds = (try? c.decodeIfPresent(Double.self, forKey: .duration)) ?? nil
        totalPoints = (try? c.decodeIfPresent(Int.self, forKey: .totalPoints))
            ?? (try? c.decodeIfPresent(Int.self, forKey: .pointCount)) ?? nil
        distanceKm = (try? c.decodeIfPresent(Double.self, forKey: .distance)) ?? nil
        avgSignalStrength = (try? c.decodeIfPresent(Double.self, forKey: .avgSignalStrength)) ?? nil
        minSignalStrength = (try? c.decodeIfPresent(Double.self, forKey: .minSignalStrength)) ?? nil
        maxSignalStrength = (try? c.decodeIfPresent(Double.self, forKey: .maxSignalStrength)) ?? nil
        operators = Self.decodeOperators(c)
        technologies = {
            let t = c.decodeLossyArray([String].self, forKey: .technologies)
            return t.isEmpty ? c.decodeLossyArray([String].self, forKey: .technologiesDetected) : t
        }()
        showOnMap = (try? c.decodeIfPresent(Bool.self, forKey: .showOnMap)) ?? nil
        driveSummary = (try? c.decodeIfPresent(CoverageDriveSummary.self, forKey: .driveSummary)) ?? nil
        // Une série illisible ne fait pas tomber les autres.
        seriesOperatorDisplay = ((try? c.decodeIfPresent([String: FailableSeriesDisplay].self, forKey: .seriesOperatorDisplay)) ?? nil)?
            .compactMapValues(\.value) ?? [:]
        deviceModel = c.decodeFlexibleString(forKey: .deviceModel).flatMap {
            let model = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return model.isEmpty ? nil : model
        }
        let codes = c.decodeLossyArray([String].self, forKey: .marketCodes)
        marketCodes = codes.isEmpty ? c.decodeFlexibleString(forKey: .marketCode).map { [$0] } ?? [] : codes
        isLiveShare = ((try? c.decodeIfPresent(Bool.self, forKey: .isLiveShare)) ?? nil) ?? false
    }

    /// CV8 (décision d'Alexandre, 13/11) : « France · Suisse » sous le titre d'un trajet, à partir
    /// de deux pays distincts. Noms dans la langue de l'app, DROM = « Outre-mer » ; un code
    /// réservé, qui n'est pas un pays ou que `locale` ne sait pas nommer est masqué.
    static func crossedCountryNames(_ codes: [String], locale: Locale = .current) -> [String] {
        var names: [String] = []
        for raw in codes {
            let code = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let name: String?
            if code == "DROM" {
                name = String(localized: "session.countries.drom", defaultValue: "Outre-mer")
            } else if code.count == 2, code.allSatisfy({ ("A"..."Z").contains($0) }),
                      !nonCountryCodes.contains(code),
                      let named = locale.localizedString(forRegionCode: code), named.uppercased() != code {
                name = named
            } else {
                name = nil
            }
            if let name, !names.contains(name) { names.append(name) }
        }
        return names.count >= 2 ? names : []
    }

    /// Codes réservés ou sans pays, que `Locale` nomme pourtant (garde commune aux 3 apps).
    private static let nonCountryCodes: Set<String> = ["ZZ", "EU", "UN", "XA", "QO", "AA"]

    private struct FailableSeriesDisplay: Decodable {
        let value: SessionSeriesOperatorDisplay?
        init(from decoder: Decoder) throws { value = try? SessionSeriesOperatorDisplay(from: decoder) }
    }

    /// Décode `operators` comme tableau d'objets `{key,label,color,count}` ; repli
    /// sur un tableau de chaînes (forme historique) si nécessaire.
    private static func decodeOperators(_ c: KeyedDecodingContainer<CodingKeys>) -> [SessionOperator] {
        if let objects = try? c.decodeIfPresent([SessionOperator].self, forKey: .operators), !objects.isEmpty {
            return objects
        }
        let strings = c.decodeLossyArray([String].self, forKey: .operators)
        return strings.map { SessionOperator(key: $0, label: $0, colorHex: nil, count: nil) }
    }

    /// Drive-test (mobile) vs couverture (statique) — clé backend `source`.
    var isDriveTest: Bool {
        let s = (source ?? "").lowercased()
        return s == "drive_test" || s.contains("drive")
    }

    /// Couverture contribuée par iOS : GÉNÉRATION seulement, pas de signal radio.
    /// iOS n'expose pas le RSRP → le backend stocke une sentinelle. Ces sessions
    /// doivent être colorées par génération, pas par RSRP (sinon tous les points
    /// tombent dans le gris « aucun signal »).
    var isIosCoverage: Bool {
        (source ?? "").lowercased() == "ios"
    }

    /// Durée en secondes : le champ `duration` stocké par le backend, ou à défaut
    /// `endTime − startTime` (une session Drive Test non correctement clôturée n'a
    /// pas de `duration` — sans ce repli, l'écran détail affichait « Durée — »).
    var resolvedDurationSeconds: Double? {
        if let d = durationSeconds, d > 0 { return d }
        if let start = startTime, let end = endTime {
            let delta = end.timeIntervalSince(start)
            return delta > 0 ? delta : nil
        }
        return nil
    }

    /// Libellé court de durée (« 12 min », « 1 h 04 ») si disponible.
    var durationLabel: String? {
        guard let d = resolvedDurationSeconds, d > 0 else { return nil }
        let minutes = Int(d / 60)
        if minutes < 60 { return "\(max(1, minutes)) min" }
        // Deux points relevés à des jours d'écart : « 3 j 4 h » plutôt que « 76 h 12 ».
        if minutes >= 24 * 60 { return String(localized: "\(minutes / (24 * 60)) j \(minutes % (24 * 60) / 60) h") }
        return String(format: "%d h %02d", minutes / 60, minutes % 60)
    }

    /// Libellé RSRP moyen (dBm) avec le garde-fou canonique : `nil` ou un RSRP
    /// > −44 dBm (sentinelle 0 « pas de mesure », ou au-delà du max 3GPP) → `nil`
    /// (affiché « — »), jamais un faux « 0 dBm ». Aligné sur `SQNetworkColors.rsrpHex`.
    var avgRsrpLabel: String? {
        guard let v = avgSignalStrength, v <= -44 else { return nil }
        return "\(Int(v)) dBm"
    }
}

/// Point de mesure d'une session (position + radio). Clés réelles : `latitude` /
/// `longitude`, RSRP sous `signalStrength`, techno sous `technology`.
struct CoverageSessionPoint: Decodable, Identifiable, Equatable {
    let id: String
    let lat: Double
    let lng: Double
    let signalStrength: Double?
    let enb: String?
    let gnb: String?
    let pci: String?
    let cellId: String?
    /// Variable : une mesure 5G NSA (ancre 4G + cellule NR) prend la génération la plus haute.
    var tech: String?
    /// Mesure dont cette ligne fait partie : Android enregistre la cellule servante, les
    /// autres bandes vues et la cellule NR d'un même instant en lignes sœurs (`fields=detail`).
    let pointGroupId: String?
    /// Clé canonique du RÉSEAU servant, résolue serveur (« SFR », « BOUYGUES »…).
    let operatorKey: String?
    /// Série SIM du point (DRIVE-ANALYSIS-1), opaque, jamais affichée.
    let seriesKey: String?
    /// Preuve réseau du point, distincte du nom de SIM. Les chaînes préservent
    /// les MNC à trois chiffres avec zéro initial (`310001`).
    private let observedPlmnValue: JSONValue?
    private let observedMccValue: JSONValue?
    private let observedMncValue: JSONValue?
    var observedPlmn: String? { RadioLogPlmn.rawText(observedPlmnValue) }
    var observedMcc: String? { RadioLogPlmn.rawText(observedMccValue) }
    var observedMnc: String? { RadioLogPlmn.rawText(observedMncValue) }
    let networkIdentitySource: String?
    let networkIdentityConfidence: String?
    let marketCode: String?
    let countryCode: String?
    let isRoaming: Bool?
    let mvnoKey: String?
    let mvnoName: String?
    /// Nom de la SIM tel qu'envoyé par le client. N'est PAS une clé : ne jamais
    /// l'utiliser là où un `operatorKey` est attendu (filtrage, scope, couleur).
    let simOperator: String?
    let timestamp: Date?
    /// RSRQ et SINR (dB), quand le client les a envoyés (trajets Android).
    let rsrq: Double?
    let snr: Double?
    /// Timing Advance LTE brut, tel qu'Android le lit (0…1282) : un pas vaut
    /// ≈ 78 m de distance à l'antenne. Absent sur les trajets iOS.
    let timingAdvance: Int?
    /// Précision horizontale du GPS du point, en mètres (rayon à 68 %), telle que
    /// le client l'a envoyée. Absente sur les anciens points.
    let accuracy: Double?
    /// Bande 3GPP de la cellule primaire (`cellMeasurements`), et si elle est NR.
    let primaryBand: Int?
    let primaryBandIsNR: Bool
    /// L34 : ce que seul l'export lit, tel que le détail le sert (RSSI, CI de la cellule
    /// primaire, canal, bandes en texte, MCC et MNC bruts).
    let rssi: Double?
    let ci: String?
    let earfcn: Int?
    let nrarfcn: Int?
    let arfcn: Int?
    let bandsText: String?
    let mobileCountryCode: Int?
    let mobileNetworkCode: Int?

    enum CodingKeys: String, CodingKey {
        case id, latitude, lat, longitude, lng
        case signalStrength, rsrp, enb, gnb, pci, cellId, rssi, ci, earfcn, nrarfcn, arfcn
        case rsrq, snr, timingAdvance, accuracy, cellMeasurements, pointGroupId, bands
        case technology, networkType, operatorKey, seriesKey, mobileOperator, mvnoKey, mvnoName, timestamp
        case observedPlmn, observedMcc, observedMnc, mobileCountryCode, mobileNetworkCode
        case marketCode, countryCode, isRoaming, networkIdentitySource, networkIdentityConfidence
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeFlexibleString(forKey: .id) ?? UUID().uuidString
        lat = (try? c.decode(Double.self, forKey: .latitude)) ?? (try? c.decode(Double.self, forKey: .lat)) ?? 0
        lng = (try? c.decode(Double.self, forKey: .longitude)) ?? (try? c.decode(Double.self, forKey: .lng)) ?? 0
        signalStrength = (try? c.decodeIfPresent(Double.self, forKey: .signalStrength))
            ?? (try? c.decodeIfPresent(Double.self, forKey: .rsrp)) ?? nil
        enb = c.decodeFlexibleString(forKey: .enb)
        gnb = c.decodeFlexibleString(forKey: .gnb)
        pci = c.decodeFlexibleString(forKey: .pci)
        cellId = c.decodeFlexibleString(forKey: .cellId)
        tech = c.decodeFlexibleString(forKey: .technology) ?? c.decodeFlexibleString(forKey: .networkType)
        pointGroupId = c.decodeFlexibleString(forKey: .pointGroupId)
        // Deux champs DISTINCTS. Le repli `operatorKey ?? mobileOperator` écrivait un
        // nom de SIM dans un champ censé porter une clé canonique — soit exactement le
        // mélange que ce chantier supprime : un « Lebara » ou un « Orange F » ne
        // correspond à aucune clé et fausse tout ce qui s'appuie dessus.
        operatorKey = c.decodeFlexibleString(forKey: .operatorKey)
        seriesKey = c.decodeFlexibleString(forKey: .seriesKey)
        observedPlmnValue = try? c.decodeIfPresent(JSONValue.self, forKey: .observedPlmn)
        observedMccValue = (try? c.decodeIfPresent(JSONValue.self, forKey: .observedMcc))
            ?? (try? c.decodeIfPresent(JSONValue.self, forKey: .mobileCountryCode))
        observedMncValue = (try? c.decodeIfPresent(JSONValue.self, forKey: .observedMnc))
            ?? (try? c.decodeIfPresent(JSONValue.self, forKey: .mobileNetworkCode))
        networkIdentitySource = c.decodeFlexibleString(forKey: .networkIdentitySource)
        networkIdentityConfidence = c.decodeFlexibleString(forKey: .networkIdentityConfidence)
        marketCode = c.decodeFlexibleString(forKey: .marketCode)
        countryCode = c.decodeFlexibleString(forKey: .countryCode)
        isRoaming = try? c.decodeIfPresent(Bool.self, forKey: .isRoaming)
        simOperator = c.decodeFlexibleString(forKey: .mobileOperator)
        mvnoKey = c.decodeFlexibleString(forKey: .mvnoKey)
        mvnoName = c.decodeFlexibleString(forKey: .mvnoName)
        timestamp = (try? c.decodeIfPresent(Date.self, forKey: .timestamp)) ?? nil
        rsrq = (try? c.decodeIfPresent(Double.self, forKey: .rsrq)) ?? nil
        snr = (try? c.decodeIfPresent(Double.self, forKey: .snr)) ?? nil
        timingAdvance = (try? c.decodeIfPresent(Int.self, forKey: .timingAdvance)) ?? nil
        accuracy = ((try? c.decodeIfPresent(Double.self, forKey: .accuracy)) ?? nil)
            .flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let cells = c.decodeLossyArray([PrimaryCellProbe].self, forKey: .cellMeasurements)
        let primary = cells.first { $0.isPrimary == true } ?? cells.first
        // Sans `cellMeasurements`, la ligne porte sa propre bande (`bands`, `fields=detail`).
        let ownBand = ((try? c.decodeIfPresent([Int].self, forKey: .bands)) ?? nil)?.first
        primaryBand = (primary?.band ?? ownBand).flatMap { $0 > 0 ? $0 : nil }
        primaryBandIsNR = primary?.cellType?.uppercased().contains("NR") == true
        rssi = (try? c.decodeIfPresent(Double.self, forKey: .rssi)) ?? nil
        ci = c.decodeFlexibleString(forKey: .ci)
        earfcn = (try? c.decodeIfPresent(Int.self, forKey: .earfcn)) ?? nil
        nrarfcn = (try? c.decodeIfPresent(Int.self, forKey: .nrarfcn)) ?? nil
        arfcn = (try? c.decodeIfPresent(Int.self, forKey: .arfcn)) ?? nil
        // Le détail sert `bands` en texte (« [3, 7, 20] ») ; un tableau reste lu plus haut.
        bandsText = ((try? c.decodeIfPresent(String.self, forKey: .bands)) ?? nil)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
        mobileCountryCode = (try? c.decodeIfPresent(Int.self, forKey: .mobileCountryCode)) ?? nil
        mobileNetworkCode = (try? c.decodeIfPresent(Int.self, forKey: .mobileNetworkCode)) ?? nil
    }

    /// Ce qu'on lit de `cellMeasurements` : la bande de la cellule primaire.
    private struct PrimaryCellProbe: Decodable {
        let isPrimary: Bool?
        let band: Int?
        let cellType: String?

        enum CodingKeys: String, CodingKey { case isPrimary, band, cellType }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            isPrimary = (try? c.decodeIfPresent(Bool.self, forKey: .isPrimary)) ?? nil
            band = (try? c.decodeIfPresent(Int.self, forKey: .band)) ?? nil
            cellType = c.decodeFlexibleString(forKey: .cellType)
        }
    }

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lng) }
    var hasValidCoordinate: Bool { lat != 0 || lng != 0 }

    /// Nœud radio du point, avec la clé du serveur pour les antennes desservantes
    /// (`enb ?? gnb`) : c'est l'`id` de chaque résultat de `servingAntennas`.
    var nodeKey: String? {
        if let enb, !enb.isEmpty { return enb }
        if let gnb, !gnb.isEmpty { return gnb }
        return nil
    }

    /// Distance à l'antenne déduite du TA, en mètres. Seulement pour un point LTE
    /// (eNB connu) : le TA d'Android est celui de la cellule LTE servante, et un
    /// TA de 0 dit seulement « à moins de 78 m ».
    var taDistanceMeters: Double? {
        guard let timingAdvance, (0...1282).contains(timingAdvance),
              let enb, !enb.isEmpty else { return nil }
        return max(Double(timingAdvance), 0.5) * ServingAntenna.metersPerTimingAdvance
    }

    var plmnEvidence: RadioLogPlmnEvidence {
        if [networkIdentitySource, networkIdentityConfidence].contains(where: {
            $0?.uppercased().contains("AMBIGUOUS") == true
        }) { return .legacyAmbiguous }
        if networkIdentitySource?.uppercased() == "SIM_ONLY" { return .missing }
        return RadioLogPlmn.resolve(observedPlmn: observedPlmnValue, mcc: observedMccValue, mnc: observedMncValue)
    }

    var servingPlmn: (mcc: String, mnc: String, plmn: String)? { plmnEvidence.components }
}

/// Tracé d'une session pour la carte principale, et le téléphone qui l'a mesuré.
struct SessionTrack: Equatable {
    /// Taille d'une page (plafond du serveur) et lignes lues au plus : 30 000 lignes font
    /// environ 1 Mo compressé, soit 4 000 à 7 000 mesures Android.
    static let pageLimit = 10_000
    static let maxRows = 30_000

    let points: [CoverageSessionPoint]
    /// Servi au seul propriétaire du trajet.
    let deviceModel: String?
}

/// Une mesure d'un trajet. Android l'enregistre en 4 à 8 lignes du même instant :
/// la cellule servante, les autres bandes vues et, en 5G NSA, la cellule NR. Dessinées
/// une à une, elles posaient au même endroit des points de couleurs différentes, et la
/// fiche lisait au hasard l'une d'elles, souvent « 4G » (12/11, trajet d'Alexandre).
struct SessionMeasurement: Equatable {
    /// Cellule servante : la ligne qui porte une identité de cellule, sinon la première
    /// qui n'est pas la NR, sinon la première.
    let primary: CoverageSessionPoint
    /// Cellule 5G NR de la même mesure (NSA), quand elle n'est pas la servante.
    let nr: CoverageSessionPoint?
    /// Génération de la mesure, la plus haute de ses lignes (règle du serveur, network-generation.ts).
    let generation: String?

    /// Ce que le tracé dessine : la servante, à la génération de la mesure.
    var drawPoint: CoverageSessionPoint {
        var point = primary
        point.tech = generation ?? primary.tech
        return point
    }

    /// Regroupe par `pointGroupId` (une ligne sans groupe est une mesure à elle seule),
    /// dans l'ordre d'arrivée.
    static func group(_ points: [CoverageSessionPoint]) -> [SessionMeasurement] {
        var order: [String] = []
        var rows: [String: [CoverageSessionPoint]] = [:]
        for point in points {
            let key = point.pointGroupId.flatMap { $0.isEmpty ? nil : $0 } ?? "id:\(point.id)"
            if rows[key] == nil { order.append(key) }
            rows[key, default: []].append(point)
        }
        return order.compactMap { key in rows[key].flatMap(Self.init(rows:)) }
    }

    init?(rows: [CoverageSessionPoint]) {
        guard let first = rows.first else { return nil }
        let isNR: (CoverageSessionPoint) -> Bool = { Self.rank($0.tech) == 5 }
        let identified = rows.first { !isNR($0) && ($0.cellId != nil || $0.enb != nil) }
            ?? rows.first { $0.gnb != nil || ($0.cellId != nil && isNR($0)) }
        let primary = identified ?? rows.first { !isNR($0) } ?? first
        self.primary = primary
        nr = isNR(primary) ? nil : rows.first(where: isNR)
        generation = rows.max { Self.rank($0.tech) < Self.rank($1.tech) }?.tech ?? primary.tech
    }

    /// Rang de génération par préfixe de libellé, comme `networkGenerationRank` du serveur.
    static func rank(_ tech: String?) -> Int {
        let t = (tech ?? "").trimmingCharacters(in: .whitespaces).uppercased()
        if t.hasPrefix("5G") || t.hasPrefix("NR") { return 5 }
        if t.hasPrefix("4G") || t.hasPrefix("LTE") { return 4 }
        if t.hasPrefix("3G") || t.hasPrefix("WCDMA") || t.hasPrefix("UMTS") || t.hasPrefix("HSPA") { return 3 }
        if t.hasPrefix("2G") || t.hasPrefix("GSM") || t.hasPrefix("EDGE") || t.hasPrefix("GPRS") { return 2 }
        return 0
    }
}

/// Une page des tests d'un Drive Test (DT-TESTS-1, `GET /api/coverage/sessions/speedtests`) : 20 par page,
/// du plus ancien au plus récent. Une valeur non mesurée est servie `null`, jamais 0.
struct DriveTestSpeedtestPage: Decodable, Equatable, Sendable {
    struct Item: Decodable, Identifiable, Equatable, Sendable {
        let id: String
        let measuredAt: Date
        let downloadMbps: Double?
        let uploadMbps: Double?
        let pingMs: Double?
        /// Ce lecteur peut ouvrir la fiche du test.
        let canOpen: Bool
    }

    let total: Int
    let page: Int
    let pageSize: Int
    let pageCount: Int
    let items: [Item]

    /// Rang du premier et du dernier test montrés ; nil pour une page vide.
    var range: ClosedRange<Int>? {
        guard !items.isEmpty else { return nil }
        let first = (max(page, 1) - 1) * pageSize + 1
        return first...(first + items.count - 1)
    }

    /// Cinq cases au plus : la première page, la dernière et ce qui entoure la page montrée.
    /// `nil` marque les pages sautées.
    static func slots(page: Int, pageCount: Int) -> [Int?] {
        guard pageCount > 5 else { return pageCount > 0 ? Array(1...pageCount) : [] }
        if page <= 3 { return [1, 2, 3, nil, pageCount] }
        if page >= pageCount - 2 { return [1, nil, pageCount - 2, pageCount - 1, pageCount] }
        return [1, nil, page, nil, pageCount]
    }
}

/// Speedtest rattaché à une session Drive Test — renvoyé par le backend SOUS
/// `session.speedtests` (même niveau que `session.points`). Décodage tolérant.
struct SessionSpeedtest: Decodable, Identifiable, Equatable {
    let id: String
    let lat: Double?
    let lng: Double?
    let downloadMbps: Double?
    let uploadMbps: Double?
    let pingMs: Double?
    let jitterMs: Double?
    let mobileOperator: String?
    let operatorKey: String?
    let mvnoKey: String?
    let mvnoName: String?
    /// Génération/type de connexion au moment du test (ex. "5G", "4G", "LTE").
    let networkType: String?
    let timestamp: Date?

    enum CodingKeys: String, CodingKey {
        case id, latitude, longitude, lat, lng
        case downloadSpeed, averageSpeed, uploadAvg, uploadSpeed
        case ping, pingMin, jitter
        case mobileOperator, operatorKey, mvnoKey, mvnoName, connectionType, networkType, timestamp
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeFlexibleString(forKey: .id) ?? UUID().uuidString
        lat = (try? c.decodeIfPresent(Double.self, forKey: .latitude))
            ?? (try? c.decodeIfPresent(Double.self, forKey: .lat)) ?? nil
        lng = (try? c.decodeIfPresent(Double.self, forKey: .longitude))
            ?? (try? c.decodeIfPresent(Double.self, forKey: .lng)) ?? nil
        // Débit : la moyenne seule (quality-scale v2). `downloadSpeed` est le MAX public
        // (schema.prisma) : s'y rabattre peignait un pic comme une moyenne.
        downloadMbps = (try? c.decodeIfPresent(Double.self, forKey: .averageSpeed)) ?? nil
        uploadMbps = (try? c.decodeIfPresent(Double.self, forKey: .uploadAvg))
            ?? (try? c.decodeIfPresent(Double.self, forKey: .uploadSpeed)) ?? nil
        pingMs = (try? c.decodeIfPresent(Double.self, forKey: .pingMin))
            ?? (try? c.decodeIfPresent(Double.self, forKey: .ping)) ?? nil
        jitterMs = (try? c.decodeIfPresent(Double.self, forKey: .jitter)) ?? nil
        mobileOperator = c.decodeFlexibleString(forKey: .mobileOperator)
        operatorKey = c.decodeFlexibleString(forKey: .operatorKey)
        mvnoKey = c.decodeFlexibleString(forKey: .mvnoKey)
        mvnoName = c.decodeFlexibleString(forKey: .mvnoName)
        networkType = c.decodeFlexibleString(forKey: .connectionType)
            ?? c.decodeFlexibleString(forKey: .networkType)
        timestamp = (try? c.decodeIfPresent(Date.self, forKey: .timestamp)) ?? nil
    }

    var coordinate: CLLocationCoordinate2D? {
        guard let lat, let lng, lat != 0 || lng != 0 else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    /// Nom du réseau mesuré tel que le registre l'écrit (« Orange », pas la clé « ORANGE ») ;
    /// repli sur l'opérateur de la SIM quand le réseau n'a pas été résolu.
    func networkOperatorLabel(in registry: MarketRegistryPayload?) -> String? {
        if let key = operatorKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            let entry = registry?.markets.first { $0.operatorEntry(forKey: key) != nil }
            return MarketRegistryEntry.operatorLabel(key, in: entry)
        }
        guard let name = mobileOperator?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name
    }
}

// MARK: - Antenne desservante

/// État d'identification d'une antenne desservante, dérivé de
/// `identificationStatus` (confirmed/auto/uncertain/insufficient_data) + `source`
/// + présence d'une `hypothesis`.
enum ServingStatus: String, Equatable {
    case identified   // confirmed / auto → site confirmé
    case hypothesis   // uncertain → meilleure hypothèse
    case proximity    // insufficient_data + source proximity → site ANFR le plus proche
    case unknown

    var label: String {
        switch self {
        case .identified: return String(localized: "Identifiée")
        case .hypothesis: return String(localized: "Hypothèse")
        case .proximity: return String(localized: "Proximité ANFR")
        case .unknown: return String(localized: "Indéterminée")
        }
    }
}

/// Antenne desservante d'une session. Aplatie depuis le wrapper backend
/// `{ id, ok, result }` où l'antenne réelle vit sous `result.antenna`
/// (`EnrichedAntennaResponse`).
struct ServingAntenna: Identifiable, Equatable {
    let id: String
    let lat: Double
    let lng: Double
    /// Opérateur principal conservé pour les actions qui exigent un PLMN unique.
    let operatorName: String?
    /// Tous les opérateurs reconnus sur un site mutualisé, pour l'affichage.
    let operatorNames: [String]
    let status: ServingStatus
    /// Niveau de confiance backend : "HIGH" | "MEDIUM" | "LOW".
    let confidenceLabel: String?
    /// Distance à la trace, en kilomètres.
    let distanceKm: Double?
    let siteId: String?
    let displayName: String?
    let commune: String?
    let evidence: [String]
    let enb: String?
    let gnb: String?
    let pci: String?
    let cellId: String?
    /// Clé du nœud résolu (`enb ?? gnb` du point), l'`id` du résultat serveur :
    /// elle relie l'antenne aux points qu'elle sert.
    let lookupKey: String?
    /// Score 0–100 du moteur d'identification, quand il est servi.
    let confidenceScore: Int?
    /// Azimut du secteur servant supposé (hypothèse), en degrés.
    let sectorAzimuthDeg: Double?
    /// Position estimée par recoupement communautaire, si le serveur en a une.
    let estimatedSite: EstimatedSite?
    /// LOOKUP-CONFLICT r1 : le même nœud est validé sur d'autres supports. Absent sans conflit.
    let identificationConflict: IdentificationConflict?
    /// Support confirmé, mais la cellule du point n'est pas validée : invitation à la valider.
    let cellValidationSuggested: Bool
    /// Niveau de l'hypothèse servi par le serveur (#2051) ; nil : l'ancien affichage.
    let hypothesisLevel: HypothesisDisplayLevel?
    /// Le score de l'hypothèse a été ramené au plafond sans TA.
    let hypothesisTaCapped: Bool

    struct EstimatedSite: Equatable {
        let latitude: Double
        let longitude: Double
        let uncertaintyMeters: Double
        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    }

    /// Un pas de TA LTE ≈ 78 m (aller-retour divisé par deux), comme le serveur.
    static let metersPerTimingAdvance: Double = 78

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lng) }
    var hasValidCoordinate: Bool { lat != 0 || lng != 0 }
    /// « Bouygues Telecom + SFR » : noms d'affichage, chacun une seule fois.
    var operatorDisplayName: String? {
        guard !operatorNames.isEmpty else { return operatorName.map { SQBrand.operatorName($0) ?? $0 } }
        var seen = Set<String>()
        return operatorNames
            .map { SQBrand.operatorName($0) ?? $0 }
            .filter { seen.insert($0.uppercased()).inserted }
            .joined(separator: " + ")
    }

    /// Le serveur mêle des clés seules (`BOUYGUES`) et des libellés de partage
    /// (`SFR / BOUYGUES`) : on éclate ces derniers et on garde chaque clé une fois,
    /// sinon un site mutualisé s'affichait « BOUYGUES + SFR + SFR / BOUYGUES ».
    static func distinctOperatorKeys(_ raws: [String]) -> [String] {
        var seen = Set<String>()
        return raws
            .flatMap { $0.components(separatedBy: CharacterSet(charactersIn: "/+,")) }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.uppercased()).inserted }
    }

    /// Confiance traduite (« confiance haute / moyenne / faible »).
    var confidenceFR: String? {
        switch (confidenceLabel ?? "").uppercased() {
        case "HIGH": return String(localized: "confiance haute")
        case "MEDIUM": return String(localized: "confiance moyenne")
        case "LOW": return String(localized: "confiance faible")
        default: return nil
        }
    }

    /// L'antenne n'est pas encore confirmée → on propose de l'identifier.
    var isUnconfirmed: Bool { status != .identified }

    /// « possible · 60 % · sans TA » pour une hypothèse dont le serveur a donné le niveau ;
    /// nil sinon, et l'écran garde son ancien libellé. `showingTaCap: false` tait « sans TA ».
    func hypothesisScoreText(showingTaCap: Bool = true) -> String? {
        guard status == .hypothesis, let hypothesisLevel else { return nil }
        return HypothesisDisplayLevel.scoreText(
            level: hypothesisLevel, score: confidenceScore, taCapped: showingTaCap && hypothesisTaCapped)
    }

    init?(wrapper: ServingAntennaWrapper) {
        guard wrapper.ok != false, let r = wrapper.result else { return nil }
        let a = r.antenna
        let lat = a?.latitude ?? 0
        let lng = a?.longitude ?? 0
        // Canada (ISED) : le `sup_id` n'y est pas unique entre titulaires de
        // licence ; seule la `siteKey` désigne le site pour les écritures
        // (validation, identification). En France, le `sup_id` reste en tête.
        let communitySiteKey = a?.siteKey.flatMap { Self.isCommunitySiteKey($0) ? $0 : nil }
        let resolvedSiteId = communitySiteKey ?? a?.supId ?? a?.siteKey ?? r.canonicalSiteId ?? r.hypothesis?.siteId
        // Il faut au moins une coordonnée OU un identifiant de site exploitable.
        guard lat != 0 || lng != 0 || resolvedSiteId != nil else { return nil }

        self.lat = lat
        self.lng = lng
        self.siteId = resolvedSiteId
        let resolvedOperatorName = a?.operatorName
            ?? r.hypothesis?.operatorName
            ?? r.matchedOperators?.first
            ?? a?.operators?.first
        // Une action (identifier, ouvrir la fiche) veut une seule clé, jamais « SFR / BOUYGUES ».
        self.operatorName = resolvedOperatorName.flatMap { Self.distinctOperatorKeys([$0]).first }
        self.operatorNames = Self.distinctOperatorKeys(
            (r.matchedOperators ?? []) + (a?.operators ?? []) + [resolvedOperatorName].compactMap { $0 })
        self.status = ServingAntenna.resolveStatus(r)
        self.confidenceLabel = r.confidence ?? r.hypothesis?.confidence
        self.distanceKm = r.distance ?? r.hypothesis?.distanceMeters.map { $0 / 1000 }
        self.displayName = a?.displayName
        self.commune = a?.commune
        self.evidence = r.hypothesis?.evidence.isEmpty == false ? r.hypothesis!.evidence : (r.confidenceReason ?? [])
        self.enb = a?.enb ?? r.hypothesis?.enb
        self.gnb = a?.gnb
        self.pci = a?.pci
        self.cellId = a?.cellId
        self.lookupKey = wrapper.id
        self.confidenceScore = r.hypothesis?.confidenceScore ?? r.confidenceScore
        self.sectorAzimuthDeg = r.hypothesis?.sectorAzimuthDeg
        self.estimatedSite = r.estimatedSite
        self.identificationConflict = r.identificationConflict
        self.cellValidationSuggested = r.cellValidationSuggested == true
        self.hypothesisLevel = r.hypothesis?.level
        self.hypothesisTaCapped = r.hypothesis?.taCapped == true
        self.id = wrapper.id ?? resolvedSiteId ?? "\(lat),\(lng)"
    }

    /// Site de l'opérateur proposé sur la carte d'un trajet pour le nœud d'un point :
    /// « C'est elle » l'identifie avec les identifiants radio de ce point.
    init(candidate site: AntennaSite, node point: CoverageSessionPoint, operatorName: String?) {
        let siteId = site.writeSiteId
        self.id = "candidate|\(siteId)|\(point.nodeKey ?? "")"
        self.lat = site.latitude ?? 0
        self.lng = site.longitude ?? 0
        self.operatorName = operatorName
        self.operatorNames = [operatorName].compactMap { $0 }
        self.status = .unknown
        self.confidenceLabel = nil
        self.distanceKm = nil
        self.siteId = siteId
        self.displayName = nil
        self.commune = site.address
        self.evidence = []
        self.enb = point.enb.flatMap { $0.isEmpty ? nil : $0 }
        self.gnb = self.enb == nil ? point.gnb.flatMap { $0.isEmpty ? nil : $0 } : nil
        self.pci = point.pci
        self.cellId = point.cellId
        self.lookupKey = point.nodeKey
        self.confidenceScore = nil
        self.sectorAzimuthDeg = nil
        self.estimatedSite = nil
        self.identificationConflict = nil
        self.cellValidationSuggested = false
        self.hypothesisLevel = nil
        self.hypothesisTaCapped = false
    }

    /// Même règle que le serveur : empreinte hexadécimale de 40 caractères
    /// (Canada, sites communautaires) ou UUID.
    static func isCommunitySiteKey(_ value: String) -> Bool {
        AntennaSite.isHexSiteKey(value) || UUID(uuidString: value) != nil
    }

    private static func resolveStatus(_ r: ServingAntennaResult) -> ServingStatus {
        switch (r.identificationStatus ?? "").lowercased() {
        case "confirmed", "auto":
            // AUDIT-ID-1 lot 3, comme Android : un site que le serveur ne tient pas pour
            // identifié (validation sans geste humain, opérateur non reconnu) ou qu'il demande
            // de confirmer reste une hypothèse, avec « C'est elle ». Un ancien serveur sans
            // `identified` garde la lecture du statut.
            if r.identified == false || r.requiresUserConfirmation == true { return .hypothesis }
            return .identified
        case "uncertain": return .hypothesis
        case "insufficient_data":
            if r.source?.lowercased() == "proximity" { return .proximity }
            return r.hypothesis != nil ? .hypothesis : .proximity
        default:
            if r.identified == true { return .identified }
            if r.hypothesis != nil { return .hypothesis }
            if r.source?.lowercased() == "proximity" { return .proximity }
            return .unknown
        }
    }
}

// MARK: - Wrappers de décodage (formes backend brutes)

/// Wrapper `{ id, ok, result }` d'un lot `lookup-by-enb`. Décodage non-throwing
/// (un élément malformé devient `ok == nil`/`result == nil` puis est filtré, sans
/// faire échouer toute la liste).
struct ServingAntennaWrapper: Decodable {
    let id: String?
    let ok: Bool?
    let result: ServingAntennaResult?

    enum CodingKeys: String, CodingKey { case id, ok, result }

    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
            id = nil; ok = false; result = nil; return
        }
        id = c.decodeFlexibleString(forKey: .id)
        ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? nil
        result = try? c.decodeIfPresent(ServingAntennaResult.self, forKey: .result) ?? nil
    }
}

struct ServingAntennaResult: Decodable {
    let found: Bool?
    let identified: Bool?
    let identificationStatus: String?
    let source: String?
    let confidence: String?
    let confidenceReason: [String]?
    let distance: Double?
    let canonicalSiteId: String?
    let matchedOperators: [String]?
    let antenna: ServingAntennaCore?
    let hypothesis: ServingAntennaHypothesis?
    let confidenceScore: Int?
    let estimatedSite: ServingAntenna.EstimatedSite?
    let identificationConflict: IdentificationConflict?
    let cellValidationSuggested: Bool?
    /// Le serveur demande une confirmation (validation sans geste humain, autre opérateur…).
    let requiresUserConfirmation: Bool?

    enum CodingKeys: String, CodingKey {
        case found, identified, identificationStatus, source, confidence, confidenceReason
        case distance, canonicalSiteId, matchedOperators, antenna, hypothesis
        case confidenceScore, estimatedSite, identificationConflict, cellValidationSuggested
        case requiresUserConfirmation
    }

    private enum EstimatedSiteKeys: String, CodingKey { case latitude, longitude, uncertaintyMeters }

    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
            found = nil; identified = nil; identificationStatus = nil; source = nil
            confidence = nil; confidenceReason = nil; distance = nil; canonicalSiteId = nil
            matchedOperators = nil
            antenna = nil; hypothesis = nil; confidenceScore = nil; estimatedSite = nil
            identificationConflict = nil; cellValidationSuggested = nil; requiresUserConfirmation = nil; return
        }
        found = (try? c.decodeIfPresent(Bool.self, forKey: .found)) ?? nil
        identified = (try? c.decodeIfPresent(Bool.self, forKey: .identified)) ?? nil
        identificationStatus = c.decodeFlexibleString(forKey: .identificationStatus)
        source = c.decodeFlexibleString(forKey: .source)
        confidence = c.decodeFlexibleString(forKey: .confidence)
        confidenceReason = try? c.decodeIfPresent([String].self, forKey: .confidenceReason) ?? nil
        distance = (try? c.decodeIfPresent(Double.self, forKey: .distance)) ?? nil
        canonicalSiteId = c.decodeFlexibleString(forKey: .canonicalSiteId)
        matchedOperators = try? c.decodeIfPresent([String].self, forKey: .matchedOperators) ?? nil
        antenna = try? c.decodeIfPresent(ServingAntennaCore.self, forKey: .antenna) ?? nil
        hypothesis = try? c.decodeIfPresent(ServingAntennaHypothesis.self, forKey: .hypothesis) ?? nil
        confidenceScore = ((try? c.decodeIfPresent(Double.self, forKey: .confidenceScore)) ?? nil).map { Int($0.rounded()) }
        if let e = try? c.nestedContainer(keyedBy: EstimatedSiteKeys.self, forKey: .estimatedSite),
           let lat = (try? e.decodeIfPresent(Double.self, forKey: .latitude)) ?? nil,
           let lng = (try? e.decodeIfPresent(Double.self, forKey: .longitude)) ?? nil,
           lat != 0 || lng != 0 {
            let uncertainty = (try? e.decodeIfPresent(Double.self, forKey: .uncertaintyMeters)) ?? nil
            estimatedSite = ServingAntenna.EstimatedSite(latitude: lat, longitude: lng, uncertaintyMeters: max(uncertainty ?? 0, 0))
        } else {
            estimatedSite = nil
        }
        // Un `kind` inconnu fait échouer le bloc seul : le statut reste affiché.
        identificationConflict = (try? c.decodeIfPresent(IdentificationConflict.self, forKey: .identificationConflict)) ?? nil
        cellValidationSuggested = (try? c.decodeIfPresent(Bool.self, forKey: .cellValidationSuggested)) ?? nil
        requiresUserConfirmation = (try? c.decodeIfPresent(Bool.self, forKey: .requiresUserConfirmation)) ?? nil
    }
}

/// LOOKUP-CONFLICT r1 (11/11) : le nœud du support retenu est aussi validé ailleurs.
/// Un conflit ne déclasse jamais le statut ; il montre les autres supports, à départager
/// par les anneaux TA du trajet (calculés ici, jamais par le serveur).
struct IdentificationConflict: Decodable, Equatable {
    /// Enum fermée : toute nouvelle valeur demande une révision du contrat.
    enum Kind: String, Equatable {
        /// Même nœud validé sur un autre support du même opérateur.
        case multiSite = "multi_site"
        /// Même numéro chez un opérateur d'un autre PLMN : informatif.
        case multiOperator = "multi_operator"
        /// Une même cellule porte des PCI différents d'un support à l'autre.
        case pciMismatch = "pci_mismatch"
    }

    struct Candidate: Decodable, Equatable, Identifiable {
        /// Identifiant d'écriture du support (siteKey au Canada).
        let siteId: String
        let market: String?
        let operatorName: String?
        let nodeType: String?
        let nodeId: String?
        let tech: String?
        let source: String?
        let validatedAt: Date?
        let validationCount: Int
        let pci: [Int]
        let latitude: Double?
        let longitude: Double?
        /// Distance au support retenu, arrondie à 10 m par le serveur.
        let distanceMeters: Double?

        var id: String { "\(siteId)|\(operatorName ?? "")" }
        var coordinate: CLLocationCoordinate2D? {
            guard let latitude, let longitude, latitude != 0 || longitude != 0 else { return nil }
            return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }

        enum CodingKeys: String, CodingKey {
            case siteId, market, nodeType, nodeId, tech, source, validatedAt, validationCount, pci
            case latitude, longitude, distanceMeters
            case operatorName = "operator"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            guard let siteId = c.decodeFlexibleString(forKey: .siteId), !siteId.isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: .siteId, in: c, debugDescription: "siteId absent")
            }
            self.siteId = siteId
            market = c.decodeFlexibleString(forKey: .market)
            operatorName = c.decodeFlexibleString(forKey: .operatorName)
            nodeType = c.decodeFlexibleString(forKey: .nodeType)
            nodeId = c.decodeFlexibleString(forKey: .nodeId)
            tech = c.decodeFlexibleString(forKey: .tech)
            source = c.decodeFlexibleString(forKey: .source)
            validatedAt = c.decodeFlexibleString(forKey: .validatedAt).flatMap(SQDateParsing.parse)
            validationCount = (try? c.decodeIfPresent(Int.self, forKey: .validationCount)) ?? 0
            pci = c.decodeLossyArray([Int].self, forKey: .pci)
            latitude = (try? c.decodeIfPresent(Double.self, forKey: .latitude)) ?? nil
            longitude = (try? c.decodeIfPresent(Double.self, forKey: .longitude)) ?? nil
            distanceMeters = (try? c.decodeIfPresent(Double.self, forKey: .distanceMeters)) ?? nil
        }
    }

    let kind: Kind
    let candidates: [Candidate]

    enum CodingKeys: String, CodingKey { case kind, candidates }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let raw = c.decodeFlexibleString(forKey: .kind), let kind = Kind(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "kind inconnu")
        }
        self.kind = kind
        candidates = c.decodeLossyArray([Candidate].self, forKey: .candidates)
    }

    /// Le conflit demande d'arbitrer : un autre support, ou des PCI qui divergent.
    var isActionable: Bool { kind != .multiOperator && !candidates.isEmpty }
}

struct ServingAntennaCore: Decodable {
    let latitude: Double?
    let longitude: Double?
    let operatorName: String?
    let operators: [String]?
    let displayName: String?
    let commune: String?
    let siteKey: String?
    let supId: String?
    let enb: String?
    let gnb: String?
    let cellId: String?
    let pci: String?

    enum CodingKeys: String, CodingKey {
        case latitude, longitude, operators, displayName, commune, siteKey
        case operatorName = "operator"
        case supId = "sup_id"
        case enb, gnb, cellId, pci
    }

    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
            latitude = nil; longitude = nil; operatorName = nil; operators = nil
            displayName = nil; commune = nil; siteKey = nil; supId = nil
            enb = nil; gnb = nil; cellId = nil; pci = nil; return
        }
        latitude = (try? c.decodeIfPresent(Double.self, forKey: .latitude)) ?? nil
        longitude = (try? c.decodeIfPresent(Double.self, forKey: .longitude)) ?? nil
        operatorName = c.decodeFlexibleString(forKey: .operatorName)
        operators = try? c.decodeIfPresent([String].self, forKey: .operators) ?? nil
        displayName = c.decodeFlexibleString(forKey: .displayName)
        commune = c.decodeFlexibleString(forKey: .commune)
        siteKey = c.decodeFlexibleString(forKey: .siteKey)
        supId = c.decodeFlexibleString(forKey: .supId)
        enb = c.decodeFlexibleString(forKey: .enb)
        gnb = c.decodeFlexibleString(forKey: .gnb)
        cellId = c.decodeFlexibleString(forKey: .cellId)
        pci = c.decodeFlexibleString(forKey: .pci)
    }
}

struct ServingAntennaHypothesis: Decodable {
    let siteId: String?
    let operatorName: String?
    let confidence: String?
    let distanceMeters: Double?
    let evidence: [String]
    let enb: String?
    let confidenceScore: Int?
    let sectorAzimuthDeg: Double?
    /// Niveau affiché (#2051, 16/12) ; nil sur un ancien serveur ou un site identifié.
    let level: HypothesisDisplayLevel?
    /// Score ramené au plafond sans TA (`score_capped_no_ta`).
    let taCapped: Bool?

    enum CodingKeys: String, CodingKey {
        case siteId, confidence, distanceMeters, evidence, enb, confidenceScore, sectorAzimuthDeg
        case level, taCapped
        case operatorName = "operator"
    }

    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
            siteId = nil; operatorName = nil; confidence = nil
            distanceMeters = nil; evidence = []; enb = nil; confidenceScore = nil; sectorAzimuthDeg = nil
            level = nil; taCapped = nil; return
        }
        siteId = c.decodeFlexibleString(forKey: .siteId)
        operatorName = c.decodeFlexibleString(forKey: .operatorName)
        confidence = c.decodeFlexibleString(forKey: .confidence)
        distanceMeters = (try? c.decodeIfPresent(Double.self, forKey: .distanceMeters)) ?? nil
        evidence = c.decodeLossyArray([String].self, forKey: .evidence)
        enb = c.decodeFlexibleString(forKey: .enb)
        confidenceScore = ((try? c.decodeIfPresent(Double.self, forKey: .confidenceScore)) ?? nil).map { Int($0.rounded()) }
        sectorAzimuthDeg = (try? c.decodeIfPresent(Double.self, forKey: .sectorAzimuthDeg)) ?? nil
        level = HypothesisDisplayLevel.decode(c.decodeFlexibleString(forKey: .level))
        taCapped = (try? c.decodeIfPresent(Bool.self, forKey: .taCapped)) ?? nil
    }
}

// MARK: - Réponses

struct SessionsListResponse: Decodable {
    let sessions: [CoverageSession]
    let pagination: SessionsPagination?
    /// Nuage de points allégé, présent uniquement sur `?mapPoints=1`.
    ///
    /// Il remplace, pour « Mes mesures », l'appel au DÉTAIL de chaque session :
    /// le détail pèse ~5,5 Mo pièce (759 octets par point, `cellMeasurements`
    /// imbriqué compris) alors que la carte n'a besoin que de la position, de la
    /// techno et du niveau. Le serveur charge déjà ces colonnes pour ses
    /// agrégats — les renvoyer ne lui coûte pas une requête de plus.
    let mapPoints: [CoverageSessionPoint]
    /// Présent avec `?mapPoints=1` sur les API récentes ; nil reste compatible
    /// avec les versions déjà servies pendant un déploiement progressif.
    let mapPointSummary: SessionMapPointSummary?
    /// Trajets du compte, partages en direct exclus (`totals.trajets`) ; nil sur un ancien serveur.
    let tripTotal: Int?

    enum CodingKeys: String, CodingKey { case sessions, pagination, mapPoints, mapPointSummary, totals }
    private enum TotalsKeys: String, CodingKey { case trajets }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessions = c.decodeLossyArray([CoverageSession].self, forKey: .sessions)
        pagination = try? c.decodeIfPresent(SessionsPagination.self, forKey: .pagination) ?? nil
        mapPoints = c.decodeLossyArray([CoverageSessionPoint].self, forKey: .mapPoints)
        mapPointSummary = try? c.decodeIfPresent(SessionMapPointSummary.self, forKey: .mapPointSummary)
        tripTotal = (try? c.nestedContainer(keyedBy: TotalsKeys.self, forKey: .totals))
            .flatMap { (try? $0.decodeIfPresent(Int.self, forKey: .trajets)) ?? nil }
    }
}

struct SessionMapPointSummary: Decodable, Equatable {
    let locatedCount: Int
    let returnedCount: Int
    let sampleStep: Int
    let maxPoints: Int

    var isSampled: Bool { sampleStep > 1 }
}

struct SessionsPagination: Decodable {
    let total: Int?
    let limit: Int?
    let offset: Int?
    let hasMore: Bool?
}

/// Détail d'une session : enveloppe `{ session, servingAntennas }`. Les points
/// vivent sous `session.points` ; `servingAntennas` est un tableau de wrappers
/// `{id,ok,result}` à plat.
struct CoverageSessionDetail: Decodable {
    let session: CoverageSession
    /// Première page seulement quand `page` porte un curseur : les suivantes
    /// s'y ajoutent au fil du chargement progressif.
    var points: [CoverageSessionPoint]
    let speedtests: [SessionSpeedtest]
    /// Relue seule après une identification, sans recharger les points.
    var servingAntennas: [ServingAntenna]
    /// Absente d'une réponse complète (serveur sans pagination).
    let page: SessionPointsPage?
    /// Répartition calculée par le serveur sur TOUS les points visibles.
    let technologyBreakdown: [SessionTechnologyShare]
    /// Lignes de points visibles attendues, pour la progression (nil si inconnu).
    let expectedPointRows: Int?

    enum CodingKeys: String, CodingKey { case session, points, servingAntennas, antennas, page }
    enum SessionInnerKeys: String, CodingKey {
        case points, speedtests, technologyBreakdown, rawTotalPoints, excludedPoints
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        page = try? c.decodeIfPresent(SessionPointsPage.self, forKey: .page)
        var breakdown: [SessionTechnologyShare] = []
        var expected: Int?
        if let nested = try? c.decodeIfPresent(CoverageSession.self, forKey: .session) {
            session = nested
            // Les points ET les speedtests sont imbriqués sous `session`.
            if let inner = try? c.nestedContainer(keyedBy: SessionInnerKeys.self, forKey: .session) {
                points = inner.decodeLossyArray([CoverageSessionPoint].self, forKey: .points)
                speedtests = inner.decodeLossyArray([SessionSpeedtest].self, forKey: .speedtests)
                breakdown = inner.decodeLossyArray([SessionTechnologyShare].self, forKey: .technologyBreakdown)
                if let raw = (try? inner.decodeIfPresent(Int.self, forKey: .rawTotalPoints)) ?? nil {
                    let excluded = (try? inner.decodeIfPresent(Int.self, forKey: .excludedPoints)) ?? nil
                    expected = max(raw - (excluded ?? 0), 0)
                }
            } else {
                points = []
                speedtests = []
            }
        } else {
            // Repli : session au niveau racine, points au niveau racine.
            session = try CoverageSession(from: decoder)
            points = c.decodeLossyArray([CoverageSessionPoint].self, forKey: .points)
            speedtests = []
        }
        technologyBreakdown = breakdown
        expectedPointRows = expected
        let wrappers = c.decodeLossyArray([ServingAntennaWrapper].self, forKey: .servingAntennas)
        let fallback = wrappers.isEmpty ? c.decodeLossyArray([ServingAntennaWrapper].self, forKey: .antennas) : wrappers
        servingAntennas = fallback.compactMap(ServingAntenna.init(wrapper:))
    }
}

/// Page de points d'une session (`fields=detail&limit=`, `after=` ensuite).
struct SessionPointsPage: Decodable, Equatable {
    let returned: Int?
    let nextCursor: String?
}

/// Page suivante : `{ session: { id, points }, page }`, sans résumé ni antennes.
struct SessionPointsPageResponse: Decodable {
    let points: [CoverageSessionPoint]
    let page: SessionPointsPage?

    enum CodingKeys: String, CodingKey { case session, page }
    enum SessionInnerKeys: String, CodingKey { case points }

    init(points: [CoverageSessionPoint], page: SessionPointsPage?) {
        self.points = points
        self.page = page
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let inner = try c.nestedContainer(keyedBy: SessionInnerKeys.self, forKey: .session)
        points = inner.decodeLossyArray([CoverageSessionPoint].self, forKey: .points)
        page = try? c.decodeIfPresent(SessionPointsPage.self, forKey: .page)
    }
}

/// Une ligne de `technologyBreakdown` : une mesure 5G NSA compte pour son ancre
/// 4G et pour sa cellule 5G, d'où `logicalPoints` à part.
struct SessionTechnologyShare: Decodable, Equatable {
    let technology: String?
    let points: Int
    let logicalPoints: Int
}
