import Foundation

struct AntennaSite: Decodable, Identifiable, Equatable {
    let id: String
    let siteId: String?
    let anfrCode: String?
    let latitude: Double?
    let longitude: Double?
    let operators: [String]
    let technologies: [String]
    let bands: [Int]
    let azimuths: [Double]
    let sharingType: String?
    let crozonLeader: String?
    /// Zone Très Dense (mutualisation FR) — nécessaire au filtre « Partage › ZTD »
    /// (le backend renvoie ce booléen en mode minimal).
    let isZTD: Bool
    let address: String?
    let height: Double?
    let owner: String?
    /// Contributions publiques sur le site (photos/validations), ajoutées par le
    /// backend au zoom ≥ 13. Pilotent le badge « photos » sur le marqueur.
    var photoCount: Int = 0
    var validationCount: Int = 0
    /// Identifiants radio connus de la communauté (backend, zoom ≥ 13), pour le filtre.
    var hasEnb: Bool = false
    var hasGnb: Bool = false
    /// La coche du point : servie par les tuiles et par /api/antennas (#1745).
    var identification: AntennaIdentification?
    /// Nature du support et systèmes radio, connus dès la carte grâce aux tuiles.
    /// Ils permettent à la fiche de dessiner le bon support et de calculer une
    /// ligne de visée juste sans attendre la réponse du détail.
    var supportNature: String?
    var radioSystems: [String] = []
    /// Azimuts par opérateur sur un support partagé. Vide sur un site
    /// mono-opérateur, ou tant que le backend ne l'émet pas.
    var azimuthsByOperator: [String: [Double]] = [:]
    /// Opérateurs du site qui émettent en 5G (support partagé uniquement).
    var operators5G: [String] = []
    /// Systèmes de chaque opérateur sur un support partagé (TECH-BY-OP §3),
    /// libellés bruts. Une clé absente veut dire « inconnu ».
    var technologiesByOperator: [String: [String]] = [:]
    /// Filtres de la carte (IOS-037) : dernière mise en service ANFR ; au Canada, puissance
    /// d'émission (W), gain d'antenne (dBi) et hauteur de structure (m) des émetteurs ISED.
    var commissionedAt: Date?
    var caTxPowerW: Double?
    var caAntennaGainDbi: Double?
    var caStructureHeightMeters: Double?

    /// Empreinte du site quand la réponse la porte (`site_key` du registre ISED) :
    /// un résultat de la recherche rapide n'a sinon que son `sup_id`.
    var siteKey: String?

    /// Identifiant à écrire (validation, identification, favori, panne). Au
    /// Canada (ISED), le `sup_id` n'est pas unique entre titulaires de licence :
    /// le marqueur de carte porte l'empreinte hexadécimale du site dans `id`, la
    /// recherche dans `site_key`, et c'est elle que le serveur attend. En France,
    /// le `sup_id` reste la référence.
    var writeSiteId: String {
        if let siteKey, Self.isHexSiteKey(siteKey) { return siteKey }
        return Self.isHexSiteKey(id) ? id : (siteId ?? id)
    }

    /// Identifiant sous lequel la fiche lit : la clé d'écriture au Canada, le `sup_id` ailleurs
    /// (partagé entre les opérateurs d'un support). Les identifications relues ici doivent
    /// porter la même clé que celles qu'on écrit.
    func readSiteId(market: String) -> String {
        market.uppercased() == "CA" ? writeSiteId : siteId ?? id
    }

    /// Empreinte hexadécimale de 40 caractères d'un site (ISED, communauté).
    static func isHexSiteKey(_ value: String) -> Bool {
        value.range(of: #"^[0-9a-fA-F]{40}$"#, options: .regularExpression) != nil
    }

    /// Le site porte-t-il de la 5G ? `technologies` est déjà normalisé en
    /// « 5G / 4G / 3G / 2G » par `normalizedTechnologies`, le test est donc sûr.
    var has5G: Bool { technologies.contains("5G") }

    /// Les secteurs de CET opérateur sur le support.
    ///
    /// Sur un support partagé, la tuile ne met dans `azimuths` que ceux du
    /// PREMIER opérateur fusionné — le reste est dans `azimuthsByOperator`. S'en
    /// servir tel quel pour un autre opérateur affichait donc la fiche du
    /// premier : même lobe, même rose, même compte de secteurs, quel que soit
    /// l'opérateur choisi.
    ///
    /// Le backend n'émet `azimuthsByOperator` que sur un support réellement
    /// partagé, et n'y met que les opérateurs dont il connaît les secteurs : une
    /// clé absente de ce dictionnaire non vide veut dire « pas d'azimut publié
    /// pour lui », pas « prends ceux du voisin ».
    /// Les technologies de la tuile, seulement quand elles appartiennent
    /// sûrement à cet opérateur : support à un seul opérateur, ou vue « Tous »
    /// (le support entier, sans attribution). Sur un support partagé,
    /// `technologies` est l'union du support (TECH-BY-OP, avant : celle du
    /// premier opérateur rencontré) : la prêter à l'un d'eux affichait la 3G ou
    /// la 4G d'un voisin. On lit alors `technologiesByOperator` (§5, point 2),
    /// clé exacte d'abord (DROM : octet pour octet), puis sans casse. `nil` veut
    /// dire « inconnu » (clé absente, ou tuile antérieure) : on n'affiche rien
    /// plutôt qu'une donnée fausse, jamais la liste d'un autre opérateur.
    func technologies(attributedTo operatorKey: String) -> [String]? {
        let trimmed = operatorKey.trimmingCharacters(in: .whitespaces)
        let key = trimmed.uppercased()
        if key == "ALL" { return technologies }
        let distinct = Set(operators.map { $0.trimmingCharacters(in: .whitespaces).uppercased() })
        if distinct.count <= 1, distinct.isEmpty || distinct.contains(key) { return technologies }
        let scoped = technologiesByOperator[trimmed]
            ?? technologiesByOperator.first(where: { $0.key.uppercased() == key })?.value
        guard let scoped, !scoped.isEmpty else { return nil }
        return Self.normalizedTechnologies(scoped)
    }

    /// Systèmes bruts (« LTE 800 », « 5G NR 3500 ») de CET opérateur, mêmes
    /// règles que `technologies(attributedTo:)` : ceux de la tuile sur un
    /// support à un seul opérateur, sinon `technologiesByOperator`. `nil` =
    /// inconnu, jamais la liste du support ni celle d'un voisin (BANDES-OP).
    func systems(attributedTo operatorKey: String) -> [String]? {
        let trimmed = operatorKey.trimmingCharacters(in: .whitespaces)
        let key = trimmed.uppercased()
        let distinct = Set(operators.map { $0.trimmingCharacters(in: .whitespaces).uppercased() })
        if key == "ALL" || (distinct.count <= 1 && (distinct.isEmpty || distinct.contains(key))) {
            return radioSystems.isEmpty ? nil : radioSystems
        }
        let scoped = technologiesByOperator[trimmed]
            ?? technologiesByOperator.first(where: { $0.key.uppercased() == key })?.value
        guard let scoped, !scoped.isEmpty else { return nil }
        return scoped
    }

    func azimuths(for operatorKey: String) -> [Double] {
        guard !azimuthsByOperator.isEmpty else { return azimuths }
        let key = operatorKey.trimmingCharacters(in: .whitespaces).uppercased()
        guard !key.isEmpty, key != "ALL" else { return azimuths }
        guard let scoped = azimuthsByOperator.first(where: { $0.key.uppercased() == key })?.value else { return [] }
        return Self.normalizedAzimuths(scoped)
    }

    /// A site is mappable only with finite, in-range coordinates that aren't the
    /// 0,0 "null island" placeholder.
    var hasValidCoordinate: Bool {
        guard let latitude, let longitude, latitude.isFinite, longitude.isFinite else { return false }
        if latitude == 0 && longitude == 0 { return false }
        return (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }

    enum CodingKeys: String, CodingKey {
        case id, siteId, sup_id, anfrCode
        case latitude, lat
        case longitude, lng, lon
        case operators, operatorList, marketOperator
        case technologies, techs, emr_lb_systeme, generation
        case bands, bandes, azimuts, azimuths
        case sharingType, crozonLeader, isZTD
        case address, location, adr_lb_add1, adr_lb_lieu, adr_nm_cp, commune
        case height, sup_nm_haut, hauteur_antenne, structure_height
        case owner, proprietaire, sta_nm_anfr
        case siteKey, site_key
        case derniere_mise_en_service
        case identification
    }

    init(
        id: String,
        siteId: String?,
        anfrCode: String? = nil,
        latitude: Double?,
        longitude: Double?,
        operators: [String],
        technologies: [String],
        bands: [Int],
        azimuths: [Double],
        sharingType: String?,
        crozonLeader: String?,
        isZTD: Bool = false,
        address: String?,
        height: Double?,
        owner: String?
    ) {
        self.id = id
        self.siteId = siteId
        self.anfrCode = anfrCode
        self.latitude = latitude
        self.longitude = longitude
        self.operators = operators
        self.technologies = Self.normalizedTechnologies(technologies)
        self.bands = Self.normalizedBands(bands)
        self.azimuths = Self.normalizedAzimuths(azimuths)
        self.sharingType = sharingType
        self.crozonLeader = crozonLeader
        self.isZTD = isZTD
        self.address = address
        self.height = height
        self.owner = owner
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id))
            ?? c.decodeFlexibleString(forKey: .siteId)
            ?? c.decodeFlexibleString(forKey: .sup_id)
            ?? c.decodeFlexibleString(forKey: .anfrCode)
            ?? UUID().uuidString
        siteId = c.decodeFlexibleString(forKey: .siteId) ?? c.decodeFlexibleString(forKey: .sup_id)
        anfrCode = c.decodeFlexibleString(forKey: .anfrCode) ?? c.decodeFlexibleString(forKey: .sta_nm_anfr)
        siteKey = c.decodeFlexibleString(forKey: .siteKey) ?? c.decodeFlexibleString(forKey: .site_key)
        // La liste filtrée côté serveur (mode minimal) la sert aussi : le filtre « Mise en service »
        // vaut donc avec un filtre de technologie, de bande ou de partage (IOS-037).
        commissionedAt = c.decodeFlexibleString(forKey: .derniere_mise_en_service)
            .flatMap(AndroidAntennaMarker.commissioningDate)
        identification = AntennaIdentification(served: c.decodeFlexibleString(forKey: .identification))
        let latPrimary: Double? = (try? c.decodeIfPresent(Double.self, forKey: .latitude)) ?? nil
        let latFallback: Double? = (try? c.decodeIfPresent(Double.self, forKey: .lat)) ?? nil
        latitude = latPrimary ?? latFallback
        let lonPrimary: Double? = (try? c.decodeIfPresent(Double.self, forKey: .longitude)) ?? nil
        let lonFallback1: Double? = (try? c.decodeIfPresent(Double.self, forKey: .lng)) ?? nil
        let lonFallback2: Double? = (try? c.decodeIfPresent(Double.self, forKey: .lon)) ?? nil
        longitude = lonPrimary ?? lonFallback1 ?? lonFallback2
        let listedOperators = c.decodeLossyArray([String].self, forKey: .operators)
            + c.decodeLossyArray([String].self, forKey: .operatorList)
        // Hors France, la recherche rapide rend l'enregistrement brut du registre : son
        // titulaire est dans `marketOperator`, sans liste `operators`. Sans ce repli, la
        // fiche prenait l'opérateur du filtre de la carte (Bell au Canada) et le serveur,
        // qui cherche le site dans le jeu de cet opérateur, répondait « Antenna not found ».
        let marketOperator = c.decodeFlexibleString(forKey: .marketOperator)
            .flatMap { $0.uppercased() == "UNKNOWN" ? nil : $0 }
        operators = listedOperators.isEmpty ? [marketOperator].compactMap { $0 } : listedOperators
        let decodedTechnologies = c.decodeLossyArray([String].self, forKey: .technologies)
            + c.decodeLossyArray([String].self, forKey: .techs)
            + c.decodeLossyArray([String].self, forKey: .emr_lb_systeme)
            + [c.decodeFlexibleString(forKey: .generation)].compactMap { $0 }
        technologies = Self.normalizedTechnologies(decodedTechnologies)
        bands = Self.normalizedBands(
            c.decodeLossyArray([Int].self, forKey: .bands)
            + c.decodeLossyArray([Int].self, forKey: .bandes)
            + c.decodeLossyArray([String].self, forKey: .bands).compactMap(Self.parseBand)
            + c.decodeLossyArray([String].self, forKey: .bandes).compactMap(Self.parseBand)
        )
        azimuths = Self.normalizedAzimuths(
            c.decodeLossyArray([Double].self, forKey: .azimuts)
            + c.decodeLossyArray([Double].self, forKey: .azimuths)
            + c.decodeLossyArray([Int].self, forKey: .azimuts).map(Double.init)
            + c.decodeLossyArray([Int].self, forKey: .azimuths).map(Double.init)
        )
        sharingType = c.decodeFlexibleString(forKey: .sharingType)
        crozonLeader = c.decodeFlexibleString(forKey: .crozonLeader)
        isZTD = (try? c.decodeIfPresent(Bool.self, forKey: .isZTD)) ?? false
        let addressParts = [
            try? c.decodeIfPresent(String.self, forKey: .adr_lb_add1),
            try? c.decodeIfPresent(String.self, forKey: .adr_lb_lieu),
            try? c.decodeIfPresent(String.self, forKey: .adr_nm_cp),
            try? c.decodeIfPresent(String.self, forKey: .commune)
        ].compactMap { $0 }.filter { !$0.isEmpty }
        address = (try? c.decodeIfPresent(String.self, forKey: .address))
            ?? (try? c.decodeIfPresent(String.self, forKey: .location))
            ?? (addressParts.isEmpty ? nil : addressParts.joined(separator: " "))
        height = (try? c.decodeIfPresent(Double.self, forKey: .height))
            ?? (try? c.decodeIfPresent(Double.self, forKey: .sup_nm_haut))
            ?? (try? c.decodeIfPresent(Double.self, forKey: .hauteur_antenne))
            ?? (try? c.decodeIfPresent(Double.self, forKey: .structure_height))
        let ownerValue = try? c.decodeIfPresent(String.self, forKey: .owner)
        let proprietaireValue = try? c.decodeIfPresent(String.self, forKey: .proprietaire)
        let anfrValue = try? c.decodeIfPresent(String.self, forKey: .sta_nm_anfr)
        owner = ownerValue ?? proprietaireValue ?? anfrValue
    }

    private static func normalizedTechnologies(_ values: [String]) -> [String] {
        var result: [String] = []
        for value in values {
            let upper = value.uppercased()
            let normalized: String?
            if upper.contains("5G") || upper.contains("NR") {
                normalized = "5G"
            } else if upper.contains("4G") || upper.contains("LTE") {
                normalized = "4G"
            } else if upper.contains("3G") || upper.contains("UMTS") {
                normalized = "3G"
            } else if upper.contains("2G") || upper.contains("GSM") {
                normalized = "2G"
            } else {
                normalized = value
            }
            if let normalized, !result.contains(normalized) {
                result.append(normalized)
            }
        }
        return ["5G", "4G", "3G", "2G"].filter(result.contains) + result.filter { !["5G", "4G", "3G", "2G"].contains($0) }
    }

    private static func parseBand(_ value: String) -> Int? {
        let digits = value.filter(\.isNumber)
        return Int(digits)
    }

    private static func normalizedBands(_ values: [Int]) -> [Int] {
        Array(Set(values.filter { $0 > 0 })).sorted()
    }

    private static func normalizedAzimuths(_ values: [Double]) -> [Double] {
        values
            .filter { $0.isFinite }
            .map { value in
                let normalized = value.truncatingRemainder(dividingBy: 360)
                return normalized < 0 ? normalized + 360 : normalized
            }
    }
}

extension AntennaSite {
    /// De la plus récente à la plus ancienne, sans doublon. L'ordre alphabétique mettait
    /// « HSPA » et « LTE » (Canada) devant ou derrière « 5G » au hasard (REC-6).
    var technologiesNewestFirst: [String] {
        Set(technologies.map { $0.uppercased() }).sorted {
            let (left, right) = (SessionMeasurement.rank($0), SessionMeasurement.rank($1))
            return left != right ? left > right : $0 > $1
        }
    }
}

/// Réponse de `/api/custom-sites`.
///
/// Les sites communautaires sortent sous la clé `sites`, mais avec les MÊMES champs qu'une
/// antenne (`sup_id`, `latitude`, `adr_lb_add1`…) : `AntennaSite` les décode tels quels, et
/// tout l'écran d'identification fonctionne ensuite sans savoir d'où ils viennent.
struct CommunitySitesListResponse: Decodable {
    let sites: [AntennaSite]

    enum CodingKeys: String, CodingKey { case sites, antennas, items }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sites = (try? c.decode([AntennaSite].self, forKey: .sites))
            ?? (try? c.decode([AntennaSite].self, forKey: .antennas))
            ?? (try? c.decode([AntennaSite].self, forKey: .items))
            ?? []
    }
}

struct AntennasListResponse: Decodable {
    let antennas: [AntennaSite]

    enum CodingKeys: String, CodingKey { case antennas, items, results }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        antennas = (try? c.decode([AntennaSite].self, forKey: .antennas))
            ?? (try? c.decode([AntennaSite].self, forKey: .items))
            ?? (try? c.decode([AntennaSite].self, forKey: .results))
            ?? []
    }
}

struct AntennaDetails: Decodable {
    let id: String
    let siteId: String?
    let operators: [String]
    let technologies: [String]
    let bands: [String]
    let sectors: [Int]
    let address: String?
    let height: Double?
    let validationsCount: Int?
    var photosCount: Int?
    let speedtestsCount: Int?
    let raw: [String: JSONValue]?
    let core: AntennaCoreDetails?
    let signalStats: AntennaSignalStats?
    let nearbySpeedtests: [NearbySpeedtest]
    /// Règle A (public-map-tiles v1.1) : heures des speedtests voisins tronquées à l'heure.
    let nearbySpeedtestsHourPrecision: Bool
    var photos: [AntennaPhotoSummary]
    /// OFFICIAL-NEARBY r1 §3 : faits officiels d'une position suisse (OFCOM) ou bruxelloise ;
    /// absent ailleurs, Flandre comprise.
    let officialDetails: OfficialSiteDetails?

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: WrapperKeys.self)
        if root.contains(.details), let nested = try? root.decode(AntennaDetails.self, forKey: .details) {
            self = nested
            return
        }
        if root.contains(.antenna), let antenna = try? root.decode(AntennaCoreDetails.self, forKey: .antenna) {
            let decodedSignalStats = try? root.decodeIfPresent(AntennaSignalStats.self, forKey: .signalStats)
            let decodedSpeedtests = root.decodeLossyArray([NearbySpeedtest].self, forKey: .nearbySpeedtests)
            let decodedPhotos = root.decodeLossyArray([AntennaPhotoSummary].self, forKey: .photos)
            id = antenna.id
            siteId = antenna.supId.isEmpty ? antenna.anfrCode : antenna.supId
            operators = antenna.operators
            technologies = antenna.technologies
            bands = antenna.frequencyBands
            sectors = antenna.azimuts.map { AntennaAzimuth.degrees($0) }
            address = antenna.fullAddress
            // « Hauteur » = hauteur du SUPPORT (pylône/mât) uniquement. Ne plus
            // retomber sur la hauteur d'ANTENNE (position de l'antenne sur le
            // support), qui est une grandeur physique différente : les confondre
            // sous un même label induisait en erreur (TEL-03). nil → « — ».
            height = antenna.siteInfo.supportHeightMeters
            // Le chemin « wrapper » n'expose pas de compteur de validations
            // communautaires distinct : ne PAS le confondre avec le nombre de
            // mesures (sinon deux tuiles identiques dont « Validations » est fausse,
            // TEL-01). Laisser nil → la tuile affiche « — ».
            validationsCount = nil
            photosCount = decodedPhotos.count
            speedtestsCount = decodedSpeedtests.count
            raw = nil
            core = antenna
            signalStats = decodedSignalStats
            nearbySpeedtests = decodedSpeedtests
            nearbySpeedtestsHourPrecision = (try? root.decodeIfPresent(String.self, forKey: .timestampPrecision)) == "hour"
            photos = decodedPhotos
            officialDetails = (try? root.decodeIfPresent(OfficialSiteDetails.self, forKey: .officialDetails)) ?? nil
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id))
            ?? c.decodeFlexibleString(forKey: .siteId)
            ?? c.decodeFlexibleString(forKey: .sup_id)
            ?? UUID().uuidString
        siteId = c.decodeFlexibleString(forKey: .siteId) ?? c.decodeFlexibleString(forKey: .sup_id)
        operators = c.decodeLossyArray([String].self, forKey: .operators)
            + c.decodeLossyArray([String].self, forKey: .operatorList)
        technologies = c.decodeLossyArray([String].self, forKey: .technologies)
            + c.decodeLossyArray([String].self, forKey: .techs)
            + c.decodeLossyArray([String].self, forKey: .emr_lb_systeme)
        bands = c.decodeLossyArray([String].self, forKey: .bands)
        sectors = c.decodeLossyArray([Int].self, forKey: .sectors)
            + c.decodeLossyArray([Int].self, forKey: .azimuts)
        address = (try? c.decodeIfPresent(String.self, forKey: .address))
            ?? [try? c.decodeIfPresent(String.self, forKey: .adr_lb_add1), try? c.decodeIfPresent(String.self, forKey: .adr_lb_lieu), try? c.decodeIfPresent(String.self, forKey: .commune)]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        height = (try? c.decodeIfPresent(Double.self, forKey: .height))
            ?? (try? c.decodeIfPresent(Double.self, forKey: .sup_nm_haut))
            ?? (try? c.decodeIfPresent(Double.self, forKey: .hauteur_antenne))
        validationsCount = try c.decodeIfPresent(Int.self, forKey: .validationsCount)
        photosCount = try c.decodeIfPresent(Int.self, forKey: .photosCount)
        speedtestsCount = try c.decodeIfPresent(Int.self, forKey: .speedtestsCount)
        raw = try c.decodeIfPresent([String: JSONValue].self, forKey: .raw)
        core = nil
        signalStats = nil
        nearbySpeedtests = []
        nearbySpeedtestsHourPrecision = false
        photos = []
        officialDetails = nil
    }

    enum CodingKeys: String, CodingKey {
        case id, siteId, sup_id, operators, operatorList, technologies, techs, emr_lb_systeme, bands, sectors, azimuts, address
        case adr_lb_add1, adr_lb_lieu, commune, height, sup_nm_haut, hauteur_antenne, validationsCount, photosCount, speedtestsCount, raw
    }

    enum WrapperKeys: String, CodingKey {
        case details, antenna, signalStats, nearbySpeedtests, photos, timestampPrecision, officialDetails
    }
}

/// `officialDetails` de la fiche d'une position BE/CH. Les valeurs sont des listes fermées : une
/// valeur inconnue donne nil, jamais une valeur inventée. Un champ non servi est absent.
struct OfficialSiteDetails: Decodable, Equatable, Sendable {
    enum PowerClass: String, Sendable { case veryLow = "very_low", low, medium, high }
    enum InstallationType: String, Sendable { case outdoorHigh = "outdoor_high", outdoorLow = "outdoor_low", indoorLow = "indoor_low", tunnel, temporary }

    var powerClass: PowerClass?
    var powerClassMaxW: Int?
    var powerClassMinW: Int?
    /// Limite de l'installation, en V/m.
    var installationLimitVm: Double?
    var installationType: InstallationType?
    var adaptivePartial = false
    /// Bruxelles : opérateurs qui partagent la position.
    var operatorCount: Int?

    enum CodingKeys: String, CodingKey {
        case powerClass, powerClassMaxW, powerClassMinW, installationLimitVm, installationType, adaptiveMode, operatorCount
    }

    init(powerClass: PowerClass? = nil, powerClassMaxW: Int? = nil, powerClassMinW: Int? = nil, installationLimitVm: Double? = nil,
         installationType: InstallationType? = nil, adaptivePartial: Bool = false, operatorCount: Int? = nil) {
        self.powerClass = powerClass
        self.powerClassMaxW = powerClassMaxW
        self.powerClassMinW = powerClassMinW
        self.installationLimitVm = installationLimitVm
        self.installationType = installationType
        self.adaptivePartial = adaptivePartial
        self.operatorCount = operatorCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        powerClass = (try? c.decodeIfPresent(String.self, forKey: .powerClass)).flatMap { $0.flatMap(PowerClass.init(rawValue:)) }
        powerClassMaxW = (try? c.decodeIfPresent(Double.self, forKey: .powerClassMaxW)).flatMap { $0 }.flatMap { $0.isFinite ? Int($0.rounded()) : nil }
        powerClassMinW = (try? c.decodeIfPresent(Double.self, forKey: .powerClassMinW)).flatMap { $0 }.flatMap { $0.isFinite ? Int($0.rounded()) : nil }
        installationLimitVm = (try? c.decodeIfPresent(Double.self, forKey: .installationLimitVm)).flatMap { $0 }.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        installationType = (try? c.decodeIfPresent(String.self, forKey: .installationType)).flatMap { $0.flatMap(InstallationType.init(rawValue:)) }
        // `adaptiveMode: null` est servi PRÉSENT quand le registre ne dit pas « partiellement adaptative ».
        adaptivePartial = (try? c.decodeIfPresent(String.self, forKey: .adaptiveMode)) == "partial"
        operatorCount = (try? c.decodeIfPresent(Int.self, forKey: .operatorCount)).flatMap { $0 }.flatMap { $0 > 0 ? $0 : nil }
    }

    /// Bruxelles ne sert que le nombre d'opérateurs : la carte prend son nom, sans la note suisse.
    var isBrussels: Bool {
        operatorCount != nil && powerClass == nil && installationLimitVm == nil && installationType == nil && !adaptivePartial
    }

    var isEmpty: Bool {
        powerClass == nil && installationLimitVm == nil && installationType == nil && !adaptivePartial && operatorCount == nil
    }
}

struct AntennaCoreDetails: Decodable, Equatable {
    let id: String
    let supId: String
    let siteKey: String?
    let anfrCode: String
    let market: String?
    let rawLicenseeName: String?
    let lat: Double
    let lng: Double
    let address: String?
    let commune: String?
    let postalCode: String?
    /// Département du site (France et DROM), servi par le serveur depuis le code INSEE, jamais
    /// déduit du code postal (IOS-037, comme Android). `nil` hors France ou sur un serveur antérieur.
    let department: AntennaDepartment?
    let operators: [String]
    let operatorScope: String?
    let operatorFacets: [String]
    let sharingKind: String?
    let crozonLeader: String?
    let zbLeader: String?
    /// Zone très dense : Bouygues y numérote ses secteurs nord d'abord (`SectorOrientation`).
    /// `nil` sur un backend antérieur.
    let isZTD: Bool?
    /// Opérateurs d'une antenne mutualisée (métro, tunnel, gare), en codes
    /// SFR, BOUYGUES, ORANGE, FREE. Champ additif : vide hors mutualisation et
    /// sur un backend antérieur.
    let mutualiseOperators: [String]
    let technologies: [String]
    let azimuts: [Double]
    /// Directions des faisceaux hertziens — les paraboles point-à-point qui
    /// raccordent le site au réseau. Elles sont volontairement ABSENTES de
    /// `azimuts` : un FH ne dessert personne, le compter en secteur fausserait
    /// la couverture. Champ additif : vide sur un backend antérieur, et la fiche
    /// retombe alors sur le seul `technical.hasFh` (« oui, mais on ne sait pas
    /// où »).
    let azimutsFh: [Double]
    /// Le détail de chaque faisceau (parabole, site visé). Vide sur un backend
    /// qui ne sert que `azimutsFh` : la fiche retombe alors sur les directions
    /// seules, ce qu'elle sait déjà afficher.
    let fhLinks: [AntennaFhLink]
    /// Système intérieur ou distribué (métro, tunnel, centre commercial ; site ISED de
    /// type I ou U) : ses azimuts ne sont pas des directions de secteur, la fiche ne
    /// les dessine pas (IOS-032, comme Android). `false` sur un serveur antérieur.
    let isDistributedSystem: Bool
    let technical: AntennaTechnicalInfo
    let frequencyBands: [String]
    let radioCarriers: [AntennaRadioCarrier]
    /// Canada (contrat ISED r1) : date de l'extrait du registre (`YYYY-MM-DD`).
    let datasetPublishedAt: String?
    /// Canada (ISED r1, étape e) : marque commerciale du site (« Freedom », « Bell »),
    /// nil si inconnue ou si plusieurs marques s'y partagent le site.
    let operatorBrand: String?
    /// Canada (ISED r1, étape d) : licences du site, absentes tant que l'import ne les a pas produites.
    let licences: [ISEDSiteLicence]
    /// Canada (ISED r1, étape f) : ville du site par géocodage inverse, nil hors de toute ville
    /// ou sur un serveur antérieur. Depuis f, `commune` vaut cette ville et non plus la province.
    let municipality: String?
    /// Canada : code de la province (« QC »), servi à part depuis l'étape f. Champ additif.
    let provinceCode: String?
    let cellIdentifiers: AntennaCellIdentifiers
    let siteInfo: AntennaSiteInfo
    /// Statut ANFR brut (« En service », « Projet approuvé »…). Champ additif :
    /// `nil` sur un backend antérieur, et la fiche n'affiche alors pas de badge.
    let status: String?
    /// Champs corrigés par l'équipe SignalQuest (support-correction lot 2, servi le 25/11) :
    /// la fiche les signale par « corrigé par SignalQuest ». `nil` sans correction.
    let corrections: SupportCorrections?
    /// Opérateurs déclarés par la communauté (OP-DECL-1 §2), absents d'`operators` ; vide sans
    /// déclaration active, hors France ou sur un serveur antérieur.
    let communityOperators: [CommunityOperator]
    /// Technologies déclarées mais pas encore allumées sur ce site.
    let technologiesInProject: [String]
    /// Systèmes rayonnés par secteur — présent UNIQUEMENT quand les secteurs
    /// diffèrent réellement. Vide, cela veut dire « tous les secteurs portent les
    /// mêmes bandes », et la fiche montre alors `frequencyBands` une seule fois
    /// au lieu de la répéter sous chaque azimut.
    let sectorSystems: [AntennaSectorSystems]
    /// Site pointé à la main par un membre plutôt qu'issu d'un registre officiel.
    /// La même route de détail sert les deux : ce drapeau décide de la provenance
    /// affichée, pas de la structure de la fiche.
    let isCustomSite: Bool
    /// « validated » dès qu'une identification non automatique confirme le site.
    let validationStatus: String?
    /// Origine de la donnée telle que le backend la qualifie (« user »…).
    let source: String?
    /// Nom donné par le contributeur (« Pylône BH Telecom »). Les sites officiels
    /// n'en ont pas : la fiche retombe alors sur l'identifiant.
    let displayName: String?
    /// Commentaire libre du contributeur.
    let description: String?
    /// Pseudonyme public de l'auteur d'un site ajouté (COMMUNITY-TILES r2, § 5) : absent quand
    /// le site tombe dans une zone privée de son auteur, ou que son compte est supprimé.
    let createdByDisplayName: String?
    /// FREQ-BLOCKS r0 : bornes de fréquences par opérateur. `nil` sans source pour le pays, sur un
    /// site sans bande relevée ou sur un serveur antérieur.
    let frequencyBlocks: FrequencyBlocks?
    /// N° de site de l'opérateur de la fiche (ARCEP `num_site`), distinct du code ANFR de la station.
    let operatorSiteId: String?
    let operatorSiteIds: [String]

    /// Le n° ARCEP de l'opérateur ouvert, comme `getOperatorSiteValue` du Web en France : jamais le
    /// code ANFR en repli, il passerait pour le numéro de l'opérateur.
    var operatorSiteNumber: String? {
        operatorSiteId ?? operatorSiteIds.first
    }

    /// Le site est-il réellement en service ? L'ANFR distingue « En service » de
    /// « Techniquement opérationnel » (prêt, pas ouvert) et de « Projet approuvé ».
    var isInService: Bool {
        guard let status = status?.lowercased() else { return true }
        return status.contains("en service")
    }

    /// Ce que le registre du pays met dans `status`, quand c'en est vraiment un.
    ///
    /// Le champ n'a pas le même sens partout : la France y met un statut
    /// d'exploitation (« En service », « Projet approuvé »), la Belgique un statut
    /// de licence (« Octroye »), et la Suisse y recopie la **classe
    /// d'installation** OFCOM (« Outdoor > 6 Werp ») — qui n'est pas un statut du
    /// tout. Afficher ce dernier en badge orange laissait croire à un site à
    /// l'arrêt. On ne garde donc que ce qui décrit un état.
    var displayStatus: String? {
        guard let raw = status?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        // Suisse : `status` duplique la nature du support. C'est le signe fiable
        // que la source n'a pas de statut à donner.
        let supportType = siteInfo.supportType ?? technical.supportType
        if let supportType, raw.compare(supportType, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
            return nil
        }
        // Belgique : « Octroye » (sans accent, tel que le BIPT le publie).
        if raw.compare("Octroye", options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
            return String(localized: "Licence octroyée")
        }
        // France : les statuts de l'ANFR arrivent en français ; `Text(String)` ne les
        // traduit pas, la pastille restait « En service » en anglais (21/11).
        return Self.anfrStatusLabel(raw) ?? raw
    }

    private static func anfrStatusLabel(_ raw: String) -> String? {
        func matches(_ known: String) -> Bool {
            raw.compare(known, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        if matches("En service") { return String(localized: "En service") }
        if matches("Projet approuvé") { return String(localized: "Projet approuvé") }
        if matches("Techniquement opérationnel") { return String(localized: "Techniquement opérationnel") }
        return nil
    }

    /// Un statut n'est « à surveiller » (orange) que si l'on sait qu'il décrit un
    /// site pas encore allumé. Un statut simplement inconnu reste neutre : le
    /// peindre en orange inventait une alerte. Lu sur le statut source, pas sur
    /// sa traduction : en anglais, « Licence granted » ne contient pas « octroy ».
    var isPendingStatus: Bool {
        guard displayStatus != nil, let raw = status?.lowercased() else { return false }
        return raw.contains("projet") || raw.contains("prévu") || raw.contains("octroy")
    }

    /// Le site relaie-t-il en hertzien ? Les deux sources disent la même chose à
    /// deux niveaux de précision : le drapeau du registre sait QUE, les azimuts
    /// savent OÙ. L'un suffit à l'affirmer.
    var hasFhLink: Bool {
        !azimutsFh.isEmpty || !fhLinks.isEmpty || technical.hasFh == true
    }

    /// Les faisceaux à afficher, quel que soit ce que le backend sait en dire :
    /// le détail complet s'il l'a, sinon les seules directions.
    var fhBeams: [AntennaFhLink] {
        fhLinks.isEmpty ? azimutsFh.map { AntennaFhLink(azimuth: $0) } : fhLinks
    }

    /// Canada : code de province, servi à part ou, sur un serveur d'avant l'étape f, porté par
    /// `commune` (« QC »).
    var isedProvinceCode: String? {
        guard market?.uppercased() == "CA" else { return nil }
        if let provinceCode, ISEDProvince.name(provinceCode) != nil { return provinceCode }
        return ISEDProvince.name(commune) != nil ? commune : nil
    }

    /// Canada : ville du site. `commune` n'en est une que s'il ne contient pas un code de province.
    var isedCity: String? {
        guard market?.uppercased() == "CA" else { return nil }
        let city = municipality ?? (ISEDProvince.name(commune) == nil ? commune : nil)
        return city.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    /// Canada : « Montréal, Québec », la province seule si la ville est inconnue (comme le Web).
    var isedPlace: String? {
        let parts = [isedCity, ISEDProvince.name(isedProvinceCode)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// Valeur de la rangée `localityLabel`.
    var localityValue: String? {
        if market?.uppercased() == "CA" { return isedPlace }
        let value = [postalCode, commune].compactMap { $0 }.joined(separator: " ")
        return value.isEmpty ? nil : value
    }

    var fullAddress: String? {
        if market?.uppercased() == "CA" {
            let values = [address?.trimmingCharacters(in: .whitespacesAndNewlines), isedPlace]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
            return values.isEmpty ? nil : values.joined(separator: ", ")
        }
        let values = [address, postalCode, commune]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return values.isEmpty ? nil : values.joined(separator: " ")
    }

    /// Libellé du champ « commune ». Au Canada, la rangée porte la ville et la province.
    var localityLabel: String {
        market?.uppercased() == "CA" ? String(localized: "Lieu") : String(localized: "Commune")
    }

    /// Libellé de l'identifiant de site, selon le régulateur du marché. « ANFR »
    /// n'a aucun sens devant un identifiant ISED, BIPT ou OFCOM.
    var registryLabel: String {
        // Un site relevé par un membre n'a pas d'identifiant de régulateur : son
        // `anfrCode` est le slug interne (« cs-site-250 »).
        if isCustomSite { return String(localized: "Référence du site") }
        switch market?.uppercased() {
        case "CA": return String(localized: "Identifiant ISED")
        case "BE": return String(localized: "Identifiant BIPT")
        case "CH": return String(localized: "Identifiant OFCOM")
        case "FR", "DROM": return String(localized: "Code ANFR")
        default: return String(localized: "Identifiant du registre")
        }
    }

    /// Le registre du pays ne publie ni géométrie d'antenne ni caractéristiques
    /// de support. Sert à expliquer une fiche maigre au lieu de la laisser
    /// ressembler à un chargement raté.
    var hasStructuralData: Bool {
        siteInfo.supportHeight != nil
            || siteInfo.pylonHeight != nil
            || siteInfo.sectorCount != nil
            || !azimuts.isEmpty
            || !siteInfo.antennaTypes.isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case id, supId, siteKey, anfrCode, market, rawLicenseeName, lat, lng, address, commune, postalCode, operators, operatorScope, operatorFacets, sharingKind, crozonLeader, zbLeader, isZTD, mutualiseOperators, technologies, azimuts, technical, frequencyBands, radioCarriers, cellIdentifiers, siteInfo
        case status, technologiesInProject, sectorSystems, azimutsFh, fhLinks, isDistributedSystem
        case datasetPublishedAt, operatorBrand, licences, municipality, provinceCode
        case isCustomSite, validationStatus, source, displayName, description, createdByDisplayName
        case frequencyBlocks, operatorSiteId, operatorSiteIds
        case department
        case corrections
        case communityOperators
    }

    /// `technologies_projet` arrive en objet `{ lte: [...], "5g": [...] }` : on
    /// l'aplatit en une liste de libellés, la seule forme dont la fiche a besoin.
    private struct TechnologiesInProject: Decodable {
        let lte: [String]
        let fiveG: [String]

        enum CodingKeys: String, CodingKey {
            case lte
            case fiveG = "5g"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            lte = (try? c.decodeIfPresent([String].self, forKey: .lte)) ?? []
            fiveG = (try? c.decodeIfPresent([String].self, forKey: .fiveG)) ?? []
        }

        var labels: [String] {
            fiveG.map { Self.label($0, generation: "5G") } + lte.map { Self.label($0, generation: "4G") }
        }

        /// Le serveur envoie le nom complet (« 5G NR 2100 », « LTE 800 ») : on le garde, comme pour
        /// les bandes en service. Une fréquence seule (« 800 ») reçoit sa génération.
        static func label(_ raw: String, generation: String) -> String {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !name.contains(where: \.isLetter) else { return name }
            return "\(generation) \(name)"
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeFlexibleString(forKey: .id) ?? c.decodeFlexibleString(forKey: .supId) ?? UUID().uuidString
        supId = c.decodeFlexibleString(forKey: .supId) ?? id
        siteKey = c.decodeFlexibleString(forKey: .siteKey)
        anfrCode = c.decodeFlexibleString(forKey: .anfrCode) ?? ""
        market = c.decodeFlexibleString(forKey: .market)
        rawLicenseeName = c.decodeFlexibleString(forKey: .rawLicenseeName)
        lat = (try? c.decode(Double.self, forKey: .lat)) ?? 0
        lng = (try? c.decode(Double.self, forKey: .lng)) ?? 0
        address = c.decodeFlexibleString(forKey: .address)
        commune = c.decodeFlexibleString(forKey: .commune)
        postalCode = c.decodeFlexibleString(forKey: .postalCode)
        department = (try? c.decodeIfPresent(AntennaDepartment.self, forKey: .department)).flatMap { $0 }
        operators = c.decodeLossyArray([String].self, forKey: .operators)
        operatorScope = c.decodeFlexibleString(forKey: .operatorScope)
        operatorFacets = c.decodeLossyArray([String].self, forKey: .operatorFacets)
        sharingKind = c.decodeFlexibleString(forKey: .sharingKind)
        crozonLeader = c.decodeFlexibleString(forKey: .crozonLeader)
        zbLeader = c.decodeFlexibleString(forKey: .zbLeader)
        isZTD = try? c.decodeIfPresent(Bool.self, forKey: .isZTD)
        mutualiseOperators = c.decodeLossyArray([String].self, forKey: .mutualiseOperators)
        technologies = c.decodeLossyArray([String].self, forKey: .technologies)
        azimuts = c.decodeLossyArray([Double].self, forKey: .azimuts)
        azimutsFh = c.decodeLossyArray([Double].self, forKey: .azimutsFh)
        fhLinks = c.decodeLossyArray([AntennaFhLink].self, forKey: .fhLinks)
            .sorted { $0.azimuth < $1.azimuth }
        isDistributedSystem = (try? c.decodeIfPresent(Bool.self, forKey: .isDistributedSystem)) ?? false
        technical = (try? c.decode(AntennaTechnicalInfo.self, forKey: .technical)) ?? AntennaTechnicalInfo()
        frequencyBands = c.decodeLossyArray([String].self, forKey: .frequencyBands)
        radioCarriers = c.decodeLossyArray([AntennaRadioCarrier].self, forKey: .radioCarriers)
        datasetPublishedAt = c.decodeFlexibleString(forKey: .datasetPublishedAt)
        operatorBrand = c.decodeFlexibleString(forKey: .operatorBrand)
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        licences = c.decodeLossyArray([ISEDSiteLicence].self, forKey: .licences).filter { !$0.number.isEmpty }
        municipality = c.decodeFlexibleString(forKey: .municipality)
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        provinceCode = c.decodeFlexibleString(forKey: .provinceCode)
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        cellIdentifiers = (try? c.decode(AntennaCellIdentifiers.self, forKey: .cellIdentifiers)) ?? AntennaCellIdentifiers()
        siteInfo = (try? c.decode(AntennaSiteInfo.self, forKey: .siteInfo)) ?? AntennaSiteInfo()
        status = c.decodeFlexibleString(forKey: .status)
        corrections = (try? c.decodeIfPresent(SupportCorrections.self, forKey: .corrections)) ?? nil
        // Un même opérateur servi deux fois (ce que le contrat exclut) ne s'affiche qu'une fois.
        var seenCommunity = Set<String>()
        communityOperators = c.decodeLossyArray([CommunityOperator].self, forKey: .communityOperators)
            .filter { seenCommunity.insert($0.operatorKey).inserted }
        technologiesInProject = (try? c.decodeIfPresent(TechnologiesInProject.self, forKey: .technologiesInProject))
            .flatMap { $0?.labels } ?? []
        sectorSystems = c.decodeLossyArray([AntennaSectorSystems].self, forKey: .sectorSystems)
            .sorted { $0.azimuth < $1.azimuth }
        isCustomSite = (try? c.decodeIfPresent(Bool.self, forKey: .isCustomSite)) ?? false
        validationStatus = c.decodeFlexibleString(forKey: .validationStatus)
        source = c.decodeFlexibleString(forKey: .source)
        displayName = c.decodeFlexibleString(forKey: .displayName)
        description = c.decodeFlexibleString(forKey: .description)
        createdByDisplayName = c.decodeFlexibleString(forKey: .createdByDisplayName)
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        frequencyBlocks = (try? c.decodeIfPresent(FrequencyBlocks.self, forKey: .frequencyBlocks))
            .flatMap { $0 }.flatMap { $0.isEmpty ? nil : $0 }
        operatorSiteId = c.decodeFlexibleString(forKey: .operatorSiteId)
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        operatorSiteIds = c.decodeLossyArray([String].self, forKey: .operatorSiteIds)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

/// Département d’un site : « Gironde (33) » dans la fiche, comme Android.
struct AntennaDepartment: Decodable, Equatable {
    let code: String
    let name: String

    var label: String { "\(name) (\(code))" }

    init(code: String, name: String) {
        self.code = code
        self.name = name
    }

    private enum CodingKeys: String, CodingKey { case code, name }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let code = c.decodeFlexibleString(forKey: .code)?.trimmingCharacters(in: .whitespaces) ?? ""
        let name = c.decodeFlexibleString(forKey: .name)?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !code.isEmpty, !name.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "département incomplet"))
        }
        self.code = code
        self.name = name
    }
}

/// Un faisceau hertzien du site : sa direction, sa parabole, et le site qu'il
/// vise à l'autre bout du bond.
struct AntennaFhLink: Decodable, Equatable, Identifiable {
    var id: Double { azimuth }
    let azimuth: Double
    /// Diamètre de la parabole en mètres (0,3 / 0,6 / 1,2 m le plus souvent).
    /// Il dit la portée du bond : plus l'assiette est grande, plus il va loin.
    let dishMeters: Double?
    /// L'autre extrémité du bond — **déduite**, jamais publiée.
    ///
    /// Le registre n'écrit nulle part vers quoi une parabole pointe : le backend
    /// apparie celles qui se répondent. C'est fiable mais pas certain, et
    /// l'interface doit le présenter comme une déduction. `nil` veut dire « pas
    /// de partenaire réciproque trouvé », pas « ce faisceau ne va nulle part ».
    let target: Target?

    struct Target: Decodable, Equatable {
        let supId: String
        let anfrCode: String
        let operatorName: String
        let distanceKm: Double

        enum CodingKeys: String, CodingKey {
            case supId, anfrCode, distanceKm
            case operatorName = "operator"
        }
    }

    init(azimuth: Double, dishMeters: Double? = nil, target: Target? = nil) {
        self.azimuth = azimuth
        self.dishMeters = dishMeters
        self.target = target
    }
}

/// Ce qu'un secteur rayonne réellement, quand il se distingue de ses voisins.
struct AntennaSectorSystems: Decodable, Equatable, Identifiable {
    var id: Double { azimuth }
    let azimuth: Double
    let systems: [String]
}

/// Une licence ISED d'un site (contrat r1, étape d).
struct ISEDSiteLicence: Decodable, Equatable, Sendable {
    let number: String
    let category: String?
}

extension AntennaRadioCarrier {
    /// Un nombre de la porteuse comme ailleurs : « 1800 », « 17,5 », jamais « 1800.0 ».
    static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)).grouping(.never))
    }
}

struct AntennaRadioCarrier: Decodable, Equatable, Identifiable {
    let id: String
    let source: String?
    let technology: String?
    let band: Int?
    let bandLabel: String?
    let txFrequencyMhz: Double?
    let rxFrequencyMhz: Double?
    let bandwidthMhz: Double?
    let effectiveDownlinkBandwidthMhz: Double?
    let downlinkAllocationPercent: Double?
    let txPowerDbm: Double?
    let sectorAzimuthDeg: Double?
    let sectorBeamwidthDeg: Double?
    let antennaType: String?
    let cellIds: [String]
    let physicalIds: [String]
    let dateLastChanged: String?

    // Contrat ISED r1, étape b : un canal réel par porteuse, valeurs typées.
    // `band` et `technology` gardent leur type : les nouvelles valeurs vont dans
    // `bandId` (« B66 », « n78 ») et `technologyDetail` (« LTE », « 5GNR », « 5GDSS »).
    let bandId: String?
    let technologyDetail: String?
    /// À ne lire que si `bandId` n'est pas nil (règle client du contrat).
    let bandInferred: Bool?
    /// « FDD », « TDD » ou « SDL ».
    let duplex: String?
    let txRangeMhz: [Double]?
    let rxRangeMhz: [Double]?
    let txPowerW: Double?
    /// « W » : la puissance a été déclarée en watts par le titulaire, puis convertie.
    let txPowerUnitInferred: String?
    // Étape c : une antenne omni n'a pas d'azimut (`sectorAzimuthDeg` nil).
    let omni: Bool?
    // Étape g1 : profil de l'antenne TX, chaque champ absent quand ISED ne le publie pas.
    let gainDbi: Double?
    let tiltDeg: Double?
    let antennaHeightM: Double?
    let antennaCount: Double?
    let antennaModel: String?
    let antennaManufacturer: String?
}

struct AntennaTechnicalInfo: Decodable, Equatable {
    let generation: String?
    let hasFh: Bool?
    let supportType: String?

    init(generation: String? = nil, hasFh: Bool? = nil, supportType: String? = nil) {
        self.generation = generation
        self.hasFh = hasFh
        self.supportType = supportType
    }
}

struct AntennaCellIdentifiers: Decodable, Equatable {
    let enb: [String]
    let gnb: [String]
    let pci: [AntennaPciEntry]
    let cellId: [AntennaCellIdEntry]

    init(enb: [String] = [], gnb: [String] = [], pci: [AntennaPciEntry] = [], cellId: [AntennaCellIdEntry] = []) {
        self.enb = enb
        self.gnb = gnb
        self.pci = pci
        self.cellId = cellId
    }
}

struct AntennaPciEntry: Decodable, Equatable, Identifiable {
    var id: String { [value, tech, band.map(String.init), sector.map(String.init)].compactMap { $0 }.joined(separator: "-") }
    let value: String
    let sector: Int?
    let tech: String?
    let band: Int?
    let frequency: String?
    /// SECTOR-ORIGIN r1 : nœud de l'entrée, et comptes des membres qui ont confirmé ce secteur.
    /// Les comptes ne s'affichent qu'à côté des lignes du membre, jamais dans la partie publique.
    var enb: String? = nil
    var gnb: String? = nil
    var sectorConfirmations: Int? = nil
    var sectorVerifiedConfirmations: Int? = nil
    /// SECTOR-ORIGIN r1.3.1 à r1.3.5 : statut de la ligne retenue, et pour un membre connecté son rôle
    /// (« author », « voter » ou nul), sa confirmation encore valide, l'opérateur et les secteurs de
    /// sa ligne, à renvoyer tels quels à confirm-sector. Absents pour un anonyme.
    var sectorStatus: String? = nil
    var myRole: String? = nil
    var myConfirmation: String? = nil
    var `operator`: String? = nil
    var sectors: [Int]? = nil
}

struct AntennaCellIdEntry: Decodable, Equatable, Identifiable {
    var id: String { [value, pci, tech, band.map(String.init)].compactMap { $0 }.joined(separator: "-") }
    let value: String
    let pci: String?
    let tech: String?
    let band: Int?
    let frequency: String?
    let earfcn: Int?
    let arfcn: Int?
    /// Secteur porteur, quand le backend le connaît — c'est ce qui permet de
    /// ranger les cellules sous leur secteur plutôt qu'en liste indifférenciée.
    let sector: Int?
    /// Identité de cellule dans l'eNB/gNB (CI/ECI), distincte de l'identifiant
    /// global `value`.
    let ci: String?
    var enb: String? = nil
    var gnb: String? = nil
    var sectorConfirmations: Int? = nil
    var sectorVerifiedConfirmations: Int? = nil
    /// SECTOR-ORIGIN r1.3.1 à r1.3.5 : statut de la ligne retenue, et pour un membre connecté son rôle
    /// (« author », « voter » ou nul), sa confirmation encore valide, l'opérateur et les secteurs de
    /// sa ligne, à renvoyer tels quels à confirm-sector. Absents pour un anonyme.
    var sectorStatus: String? = nil
    var myRole: String? = nil
    var myConfirmation: String? = nil
    var `operator`: String? = nil
    var sectors: [Int]? = nil
}

/// `corrections` d'une fiche (contrat support-correction lot 2, §4) : ce qu'un admin a corrigé.
/// Clés ouvertes : une clé inconnue est ignorée, un champ absent vaut « rien de corrigé ».
struct SupportCorrections: Decodable, Equatable {
    /// `nature`, `height`, `owner`.
    let support: Set<String>
    /// Par opérateur (clé canonique) : `bands`, `antennaHeight`, `antennaTypes`, `status`, `azimuths`.
    let byOperator: [String: Set<String>]
    /// Bandes ajoutées par opérateur (« LTE 800 »), pour une mention bande par bande.
    let bandSystems: [String: [String]]

    enum CodingKeys: String, CodingKey { case support, byOperator, bandSystems }

    init(support: Set<String> = [], byOperator: [String: Set<String>] = [:], bandSystems: [String: [String]] = [:]) {
        self.support = support
        self.byOperator = byOperator
        self.bandSystems = bandSystems
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        support = Set(c.decodeLossyArray([String].self, forKey: .support))
        let operators = (try? c.decodeIfPresent([String: [String]].self, forKey: .byOperator)) ?? nil
        // « sfr » et « SFR » dans le même objet se fusionnent : `uniqueKeysWithValues` planterait.
        byOperator = Dictionary((operators ?? [:]).map { ($0.key.uppercased(), Set($0.value)) }, uniquingKeysWith: { $0.union($1) })
        let bands = (try? c.decodeIfPresent([String: [String]].self, forKey: .bandSystems)) ?? nil
        bandSystems = Dictionary((bands ?? [:]).map { ($0.key.uppercased(), $0.value) }, uniquingKeysWith: { $0 + $1 })
    }

    var isEmpty: Bool { support.isEmpty && byOperator.values.allSatisfy(\.isEmpty) && bandSystems.values.allSatisfy(\.isEmpty) }

    /// Un champ du support (`nature`, `height`, `owner`).
    func supportField(_ field: String) -> Bool { support.contains(field) }

    /// Un champ d'un opérateur, sa clé en n'importe quelle casse (« orange », « ORANGE »).
    func field(_ field: String, operator key: String) -> Bool {
        byOperator[key.uppercased()]?.contains(field) == true
    }

    /// Bandes ajoutées pour cet opérateur.
    func addedBands(operator key: String) -> [String] {
        bandSystems[key.uppercased()] ?? []
    }
}

/// Nœud d'une déclaration d'opérateur (OP-DECL-1) : `{ tech, enb }` ou `{ tech, gnb }`.
struct OperatorDeclarationNode: Decodable, Equatable, Hashable, Sendable {
    let tech: String
    let enb: String?
    let gnb: String?

    enum CodingKeys: String, CodingKey { case tech, enb, gnb }

    init(tech: String, enb: String? = nil, gnb: String? = nil) {
        self.tech = tech
        self.enb = enb
        self.gnb = gnb
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tech = c.decodeFlexibleString(forKey: .tech) ?? ""
        enb = c.decodeFlexibleString(forKey: .enb).flatMap { $0.isEmpty ? nil : $0 }
        gnb = c.decodeFlexibleString(forKey: .gnb).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// « eNB » ou « gNB » ; nil pour un nœud sans identifiant.
    var kind: String? { gnb != nil ? "gNB" : (enb != nil ? "eNB" : nil) }
    var identifier: String? { gnb ?? enb }
}

/// Opérateur déclaré par la communauté sur un support (`communityOperators`, OP-DECL-1 §2) :
/// jamais dans `operators`, qui reste l'ANFR seule. Aucun auteur dans la charge publique.
struct CommunityOperator: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    /// Clé canonique en majuscules (SFR, BOUYGUES, ORANGE, FREE).
    let operatorKey: String
    let declaredAt: Date?
    let nodes: [OperatorDeclarationNode]
    /// ZB-FIX : le support est une zone blanche, l'opérateur déclaré émet sur les antennes du leader.
    let isZoneBlanche: Bool
    /// Leader de la zone blanche ; nil hors zone blanche ou leader inconnu.
    let zoneBlancheLeader: String?

    enum CodingKeys: String, CodingKey { case id, `operator`, declaredAt, nodes, zoneBlanche }
    private enum ZoneBlancheKeys: String, CodingKey { case leader }

    init(id: String, operatorKey: String, declaredAt: Date? = nil, nodes: [OperatorDeclarationNode] = [],
         isZoneBlanche: Bool = false, zoneBlancheLeader: String? = nil) {
        self.id = id
        self.operatorKey = operatorKey
        self.declaredAt = declaredAt
        self.nodes = nodes
        self.isZoneBlanche = isZoneBlanche
        self.zoneBlancheLeader = zoneBlancheLeader
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let key = c.decodeFlexibleString(forKey: .operator)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .operator, in: c, debugDescription: "operator manquant")
        }
        operatorKey = key.uppercased()
        id = c.decodeFlexibleString(forKey: .id) ?? operatorKey
        declaredAt = c.decodeFlexibleString(forKey: .declaredAt).flatMap(SQDateParsing.parse)
        nodes = c.decodeLossyArray([OperatorDeclarationNode].self, forKey: .nodes).filter { $0.identifier != nil }
        if let zone = try? c.nestedContainer(keyedBy: ZoneBlancheKeys.self, forKey: .zoneBlanche) {
            isZoneBlanche = true
            zoneBlancheLeader = zone.decodeFlexibleString(forKey: .leader)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
                .flatMap { $0.isEmpty ? nil : $0 }
        } else {
            isZoneBlanche = false
            zoneBlancheLeader = nil
        }
    }
}

struct AntennaSiteInfo: Decodable, Equatable {
    let supportType: String?
    let supportHeight: String?
    let supportOwner: String?
    let sectorCount: Int?
    /// Hauteurs d'antenne servies en mètres, décimales possibles (« 29,5 ») : en entier, une
    /// telle valeur échouait au décodage et la visée retombait sur la hauteur du support.
    let antennaHeight4g: Double?
    let antennaHeight5g: Double?
    let firstActivation: String?
    let lastCommissioned: String?
    /// Hauteur du pylône (m). Repli quand `supportHeight` est absent — un calcul
    /// de ligne de visée a besoin d'une hauteur, pas d'un trou. Champs additifs :
    /// absents des backends antérieurs, ils restent simplement `nil`.
    let pylonHeight: Double?
    let antennaTypes: [String]
    let implantationDate: String?
    let commissioningDate: String?
    let lastUpdated: String?

    init(
        supportType: String? = nil,
        supportHeight: String? = nil,
        supportOwner: String? = nil,
        sectorCount: Int? = nil,
        antennaHeight4g: Double? = nil,
        antennaHeight5g: Double? = nil,
        firstActivation: String? = nil,
        lastCommissioned: String? = nil,
        pylonHeight: Double? = nil,
        antennaTypes: [String] = [],
        implantationDate: String? = nil,
        commissioningDate: String? = nil,
        lastUpdated: String? = nil
    ) {
        self.supportType = supportType
        self.supportHeight = supportHeight
        self.supportOwner = supportOwner
        self.sectorCount = sectorCount
        self.antennaHeight4g = antennaHeight4g
        self.antennaHeight5g = antennaHeight5g
        self.firstActivation = firstActivation
        self.lastCommissioned = lastCommissioned
        self.pylonHeight = pylonHeight
        self.antennaTypes = antennaTypes
        self.implantationDate = implantationDate
        self.commissioningDate = commissioningDate
        self.lastUpdated = lastUpdated
    }

    enum CodingKeys: String, CodingKey {
        case supportType, supportHeight, supportOwner, sectorCount, antennaHeight4g, antennaHeight5g
        case firstActivation, lastCommissioned, pylonHeight, antennaTypes
        case implantationDate, commissioningDate, lastUpdated
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        supportType = c.decodeFlexibleString(forKey: .supportType)
        supportHeight = c.decodeFlexibleString(forKey: .supportHeight)
        supportOwner = c.decodeFlexibleString(forKey: .supportOwner)
        sectorCount = try? c.decodeIfPresent(Int.self, forKey: .sectorCount)
        antennaHeight4g = try? c.decodeIfPresent(Double.self, forKey: .antennaHeight4g)
        antennaHeight5g = try? c.decodeIfPresent(Double.self, forKey: .antennaHeight5g)
        firstActivation = c.decodeFlexibleString(forKey: .firstActivation)
        lastCommissioned = c.decodeFlexibleString(forKey: .lastCommissioned)
        pylonHeight = try? c.decodeIfPresent(Double.self, forKey: .pylonHeight)
        antennaTypes = c.decodeLossyArray([String].self, forKey: .antennaTypes)
        implantationDate = c.decodeFlexibleString(forKey: .implantationDate)
        commissioningDate = c.decodeFlexibleString(forKey: .commissioningDate)
        lastUpdated = c.decodeFlexibleString(forKey: .lastUpdated)
    }

    /// Hauteur du support en mètres ; `nil` quand elle est inconnue. Le registre écrit « 0 » pour
    /// un support souterrain ou intérieur : la fiche affichait « Hauteur support 0 m ».
    var supportHeightMeters: Double? {
        guard let supportHeight else { return nil }
        let normalized = supportHeight.replacingOccurrences(of: ",", with: ".")
        let value = normalized.filter { $0.isNumber || $0 == "." || $0 == "-" }
        guard let meters = Double(value), meters > 0 else { return nil }
        return meters
    }

    /// Hauteur à afficher pour le support : la sienne, sinon celle du pylône, jamais un zéro.
    var displayedSupportHeightMeters: Double? {
        [supportHeightMeters, pylonHeight].compactMap { $0 }.first { $0 > 0 }
    }

    /// Hauteur à laquelle rayonne l'antenne, du plus précis au plus grossier :
    /// hauteur d'antenne déclarée, puis hauteur du support, puis du pylône.
    /// `nil` quand rien n'est connu — auquel cas l'interface doit le dire plutôt
    /// que de laisser croire à une mesure.
    var radiatingHeightMeters: Double? {
        if let antennaHeight5g, antennaHeight5g > 0 { return antennaHeight5g }
        if let antennaHeight4g, antennaHeight4g > 0 { return antennaHeight4g }
        if let supportHeightMeters, supportHeightMeters > 0 { return supportHeightMeters }
        if let pylonHeight, pylonHeight > 0 { return pylonHeight }
        return nil
    }

    /// La hauteur vient-elle du support plutôt que de l'antenne elle-même ?
    /// L'interface l'annonce comme estimée dans ce cas.
    var radiatingHeightIsEstimated: Bool {
        let hasAntennaHeight = (antennaHeight5g ?? 0) > 0 || (antennaHeight4g ?? 0) > 0
        return !hasAntennaHeight && radiatingHeightMeters != nil
    }
}

struct AntennaSignalStats: Decodable, Equatable {
    let avgRsrp: Double?
    let avgRsrq: Double?
    let avgSnr: Double?
    let tac: String?
    let measurementCount: Int
    let lastMeasurement: String?
}

struct NearbySpeedtest: Decodable, Equatable, Identifiable {
    let id: String
    let downloadMbps: Double
    let uploadMbps: Double?
    let pingMs: Double?
    let rsrp: Int?
    let rsrq: Int?
    let snr: Double?
    let tech: String?
    let timestamp: String?
}

struct AntennaPhotoSummary: Decodable, Equatable, Identifiable {
    let id: String
    let imageUrl: URL?
    let thumbnailUrl: URL?
    let description: String?
    let uploadedAt: String?
    let likes: Int?
    let userName: String?
    let userReaction: String?
    let socialPostId: String?
    let commentCount: Int?
    let repostsCount: Int?

    enum CodingKeys: String, CodingKey {
        case id, imageUrl, thumbnailUrl, description, uploadedAt, likes, userName, userReaction, socialPostId, commentCount, repostsCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeFlexibleString(forKey: .id) ?? UUID().uuidString
        imageUrl = c.decodeLossyURL(forKey: .imageUrl)
        thumbnailUrl = c.decodeLossyURL(forKey: .thumbnailUrl)
        description = c.decodeFlexibleString(forKey: .description)
        uploadedAt = c.decodeFlexibleString(forKey: .uploadedAt)
        likes = try? c.decodeIfPresent(Int.self, forKey: .likes)
        userName = c.decodeFlexibleString(forKey: .userName)
        userReaction = c.decodeFlexibleString(forKey: .userReaction)
        socialPostId = c.decodeFlexibleString(forKey: .socialPostId)
        commentCount = try? c.decodeIfPresent(Int.self, forKey: .commentCount)
        repostsCount = try? c.decodeIfPresent(Int.self, forKey: .repostsCount)
    }

    /// La photo que le membre vient d'envoyer, d'après la réponse de `POST /api/photos`.
    init(uploaded photo: Photo) {
        id = photo.id
        imageUrl = photo.imageUrl
        thumbnailUrl = photo.thumbnailUrl
        description = photo.description
        uploadedAt = (photo.uploadedAt ?? photo.createdAt).map { ISO8601DateFormatter().string(from: $0) }
        likes = 0
        userName = nil
        userReaction = nil
        socialPostId = photo.socialPostId
        commentCount = 0
        repostsCount = 0
    }
}

/// Bandes d'un opérateur rangées par génération (BANDES-OP, forme B choisie le
/// 09/11) : « 5G ··· 2100 · 3500 ». Chaque bande reste sous l'opérateur ET la
/// génération qui la déclarent, si bien que « 2100 » ne peut plus vouloir dire
/// à la fois la 4G d'Orange et la 5G de Bouygues.
struct GenerationBands: Equatable, Identifiable {
    let generation: String
    /// Bandes en service, en MHz, croissantes.
    let bands: [Int]
    /// Bandes déclarées en projet pour cet opérateur, absentes de `bands`.
    let plannedBands: [Int]
    /// Nom d'une bande qui ne se dit pas en MHz (Canada : « AWS », « mmWave »), par clé de tri.
    var bandNames: [Int: String] = [:]
    var id: String { generation }

    func name(_ band: Int) -> String { bandNames[band] ?? String(band) }

    static let order = ["5G", "4G", "3G", "2G"]

    /// `systems` : libellés bruts de l'ANFR ; `planned` : « 5G 3500 », « 4G 700 ».
    /// Un libellé sans génération connue ou sans fréquence est ignoré.
    static func rows(systems: [String], planned: [String] = []) -> [GenerationBands] {
        var active: [String: Set<Int>] = [:]
        var projected: [String: Set<Int>] = [:]
        for system in systems {
            if let (gen, mhz) = parse(system) { active[gen, default: []].insert(mhz) }
        }
        for label in planned {
            if let (gen, mhz) = parse(label), active[gen]?.contains(mhz) != true {
                projected[gen, default: []].insert(mhz)
            }
        }
        return order.compactMap { gen in
            let on = (active[gen] ?? []).sorted()
            let later = (projected[gen] ?? []).sorted()
            guard !on.isEmpty || !later.isEmpty else { return nil }
            return GenerationBands(generation: gen, bands: on, plannedBands: later)
        }
    }

    /// Les opérateurs déclarent-ils exactement les mêmes bandes en service ?
    /// Les projets n'entrent pas dans la comparaison : la fiche ne les connaît
    /// que pour l'opérateur affiché.
    static func sameDeclaredBands(_ lists: [[GenerationBands]]) -> Bool {
        guard lists.count > 1 else { return false }
        let keys = lists.map { rows in
            rows.filter { !$0.bands.isEmpty }.map { "\($0.generation):\($0.bands)" }
        }
        guard let first = keys.first, !first.isEmpty else { return false }
        return keys.allSatisfy { $0 == first }
    }

    private static func parse(_ label: String) -> (String, Int)? {
        let upper = label.uppercased()
        let gen: String
        if upper.contains("5G") || upper.contains("NR") { gen = "5G" }
        else if upper.contains("LTE") || upper.contains("4G") { gen = "4G" }
        else if upper.contains("UMTS") || upper.contains("3G") { gen = "3G" }
        else if upper.contains("GSM") || upper.contains("2G") { gen = "2G" }
        else { return nil }
        guard let range = label.range(of: #"\d{3,4}"#, options: .regularExpression),
              let mhz = Int(label[range]) else { return nil }
        return (gen, mhz)
    }
}

extension OfficialSiteDetails {
    /// « Moyenne, jusqu’à 5 000 W » : une classe, jamais une puissance mesurée ; la borne la situe.
    func powerClassText(locale: Locale = .current) -> String? {
        guard let powerClass else { return nil }
        let name: String
        switch powerClass {
        // Clés dédiées : « Faible », « Moyenne »… existent déjà dans le catalogue, au sens d'une
        // qualité de signal (« Poor », « Average ») et non d'une classe de puissance.
        case .veryLow: name = String(localized: "official.power.veryLow", defaultValue: "Très faible")
        case .low: name = String(localized: "official.power.low", defaultValue: "Faible")
        case .medium: name = String(localized: "official.power.medium", defaultValue: "Moyenne")
        case .high: name = String(localized: "official.power.high", defaultValue: "Forte")
        }
        let bound: String? = if let max = powerClassMaxW {
            String(localized: "jusqu’à \(max.formatted(.number.grouping(.automatic).locale(locale))) W")
        } else if let min = powerClassMinW {
            String(localized: "plus de \(min.formatted(.number.grouping(.automatic).locale(locale))) W")
        } else {
            nil
        }
        guard let bound else { return name }
        return Self.keepingUnitsTogether(String(localized: "\(name), \(bound)"))
    }

    /// « 5,0 V/m » : toujours une décimale, comme le registre.
    func installationLimitText(locale: Locale = .current) -> String? {
        guard let installationLimitVm else { return nil }
        let value = installationLimitVm.formatted(.number.precision(.fractionLength(1)).locale(locale))
        return Self.keepingUnitsTogether(String(localized: "\(value) V/m"))
    }

    var installationText: String? {
        let text: String
        switch installationType {
        case .outdoorHigh: text = String(localized: "Extérieure, plus de 6 W ERP")
        case .outdoorLow: text = String(localized: "Extérieure, 6 W ERP ou moins")
        case .indoorLow: text = String(localized: "Intérieure, 6 W ERP ou moins")
        case .tunnel: text = String(localized: "Tunnel")
        case .temporary: text = String(localized: "Station temporaire")
        case nil: return nil
        }
        return Self.keepingUnitsTogether(text)
    }

    /// « plus de 6 / W ERP » coupait l'unité de son nombre en fin de ligne : espaces insécables
    /// entre le nombre et l'unité, à l'affichage seulement (les clés restent celles d'Android).
    static func keepingUnitsTogether(_ text: String) -> String {
        text.replacingOccurrences(of: #"(\d) (W|V/m)\b"#, with: "$1\u{00A0}$2", options: .regularExpression)
            .replacingOccurrences(of: "W ERP", with: "W\u{00A0}ERP")
    }

    var title: String {
        isBrussels ? String(localized: "Données officielles Bruxelles Environnement") : String(localized: "Données officielles OFCOM")
    }
}

/// Un azimut ou un cap en degrés entiers, toujours entre 0 et 359 : 359,6° arrondi donne 0°, jamais 360°.
enum AntennaAzimuth {
    static func degrees(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        let rounded = Int(value.rounded()) % 360
        return rounded < 0 ? rounded + 360 : rounded
    }
}

/// La photo en tête de la fiche : le serveur sert les photos validées, la principale d'abord
/// (`sortPhotosWithPrimary`). On prend la première qui a une adresse d'image.
enum AntennaHeroPhoto {
    static func url(in photos: [AntennaPhotoSummary]) -> URL? {
        photos.lazy.compactMap { $0.imageUrl ?? $0.thumbnailUrl }.first
    }
}

/// L'adresse d'un support en deux morceaux lisibles : la voie (titre de la fiche) puis
/// « code postal commune » (sous le titre). L'ANFR sert « 10 b  r girié 69003 Lyon 3e » :
/// ni espaces doubles, ni casse, ni abréviations n'y sont corrigés par le serveur.
struct AntennaAddress: Equatable {
    let street: String?
    let locality: String?

    /// Voie et localité telles que la fiche détaillée les sert, en champs séparés.
    static func make(street: String?, postalCode: String?, commune: String?, french: Bool = true) -> AntennaAddress? {
        let road = street.map { ANFRText.street($0, french: french) }.flatMap { $0.isEmpty ? nil : $0 }
        let place = ANFRText.locality(postalCode: postalCode, commune: commune, french: french)
        return road == nil && place == nil ? nil : AntennaAddress(street: road, locality: place)
    }

    /// Marchés dont l'adresse vient de l'ANFR (France et outre-mer) : eux seuls ont leurs
    /// abréviations développées. Un marché inconnu ou vide compte comme la France.
    static func usesFrenchStreetRules(market: String) -> Bool {
        let code = market.uppercased()
        return code.isEmpty || ["FR", "AUTO", "GP", "MQ", "GF", "RE", "YT", "PM", "BL", "MF"].contains(code)
    }

    /// Adresse d'un seul tenant, comme la servent les tuiles : la localité commence au dernier
    /// code postal à cinq chiffres suivi d'un nom. Sans lui, tout le texte est la voie.
    static func parse(_ full: String?, french: Bool = true) -> AntennaAddress? {
        guard let full else { return nil }
        // L'ANFR sépare parfois par des virgules (« 16 Che de St Gobain, 69190 »), sans commune.
        let tokens = full.split(whereSeparator: { $0.isWhitespace || (french && $0 == ",") }).map(String.init)
        guard !tokens.isEmpty else { return nil }
        let postalIndex = tokens.indices.last { index in
            (index < tokens.count - 1 || (french && index > 0))
                && tokens[index].count == 5 && tokens[index].allSatisfy(\.isASCIINumber)
        }
        guard let postalIndex else {
            return make(street: tokens.joined(separator: " "), postalCode: nil, commune: nil, french: french)
        }
        var street = tokens[..<postalIndex].joined(separator: " ")
        // « Calle Mayor 5, 28013 Madrid » : la virgule qui précède le code postal n'est pas la voie.
        while street.hasSuffix(",") { street.removeLast() }
        let commune = tokens[(postalIndex + 1)...].joined(separator: " ")
        return make(street: street, postalCode: tokens[postalIndex], commune: commune, french: french)
    }

    /// L'adresse servie, remise en forme sur une ligne ; `nil` si elle est vide.
    static func readable(_ full: String?, market: String = "FR") -> String? {
        parse(full, french: usesFrenchStreetRules(market: market))?.oneLine
    }

    /// « 10 B rue Girié, 69003 Lyon 3e » : les deux morceaux sur une ligne.
    var oneLine: String {
        [street, locality].compactMap { $0 }.joined(separator: ", ")
    }

    /// Le titre : la voie, à défaut la localité.
    var title: String? { street ?? locality }
}

private extension Character {
    var isASCIINumber: Bool { isASCII && isNumber }
}
