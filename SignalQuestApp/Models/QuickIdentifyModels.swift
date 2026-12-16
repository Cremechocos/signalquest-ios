import Foundation

/// Résolution d'opérateur et contrat `identify/quick` — le socle partagé de
/// l'identification.
///
/// Ces types vivaient dans `RadioLogImportModels.swift`, aux côtés de l'import
/// de fichiers de logs. Cet écran a été retiré ; ce qui reste ici n'a jamais
/// été propre à l'import, c'est la page « Logs antennes » qui s'en sert
/// aujourd'hui pour balayer le catalogue et proposer des sites.

// MARK: - Résolution opérateur → MCC/MNC + marché (miroir de OperatorNetworkFallback.kt)

/// Compatibilité des anciens exports, sans jamais fabriquer un PLMN depuis un nom
/// modem seul. « ZB » (Zone Blanche) reste intrinsèquement FR mais sans MNC.
enum RadioLogOperatorResolver {
    struct ServingNetwork {
        let operatorKey: String?
        let operatorName: String?
        let marketCode: String?
        let countryCode: String?
        let hasConfirmedNrLocalWidth: Bool
    }

    /// Même référentiel exact que les autres clients. Chargé une seule fois ;
    /// l'agrégateur mémoïse ensuite chaque PLMN distinct du lot.
    private static let radioReference: MarketRegistryPayload = {
        guard let url = Bundle.main.url(forResource: "market_registry_fallback", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let registry = try? JSONDecoder.signalQuest.decode(MarketRegistryPayload.self, from: data) else {
            return .empty
        }
        return registry
    }()

    static func servingNetwork(observedPlmn: String) -> ServingNetwork {
        let market = radioReference.market(forObservedPlmn: observedPlmn)
        let key = market?.radioOperatorKey(observedPlmn: observedPlmn)
        let radioOperator = market?.radioOperators.first { $0.key == key }
        let networkKey = "\(market?.marketCode ?? ""):\(key ?? "")"
        // Fixtures terrain partagées avec CellIdentityNormalizer (Android) et
        // confirmedNciNodeDerivationStrategy (API), jamais depuis un MCC seul.
        let confirmed = ["FR:ORANGE", "FR:SFR", "FR:BOUYGUES", "FR:FREE", "LU:ORANGE_LU"]
        return ServingNetwork(
            operatorKey: key, operatorName: radioOperator?.label,
            marketCode: market?.marketCode, countryCode: market?.countryCode,
            hasConfirmedNrLocalWidth: confirmed.contains(networkKey)
        )
    }

    static func mccMnc(forOperator name: String?, marketCode: String? = nil) -> (mcc: String, mnc: String)? {
        guard normalizedMarket(marketCode) == "FR" else { return nil }
        switch normalize(name) {
        case "SFR": return ("208", "10")
        case "BOUYGUES", "BYTEL", "BOUYGUES TELECOM": return ("208", "20")
        case "ORANGE": return ("208", "1")
        case "FREE", "FREE MOBILE": return ("208", "15")
        default: return nil
        }
    }

    /// Clé d'opérateur attendue par l'API (`SFR`, `ORANGE`, `BOUYGUES`, `FREE`,
    /// `ZB`), à partir du nom porté par le log.
    ///
    /// Le journal écrit « Orange » ou « Bouygues Telecom » selon la source, là où
    /// les routes carte attendent la clé canonique. Passer le nom brut en
    /// `?operator=` renvoie une liste vide — et l'écran d'identification n'aurait
    /// alors aucune antenne à proposer, sans dire pourquoi.
    static func operatorKey(
        forOperator name: String?,
        marketCode: String? = nil,
        mcc: String? = nil
    ) -> String? {
        let normalizedName = normalize(name)
        if normalizedName == "ZB" || normalizedName == "ZONE BLANCHE" { return "ZB" }
        guard normalizedMarket(marketCode) == "FR" || mcc?.trimmingCharacters(in: .whitespacesAndNewlines) == "208" else {
            return nil
        }
        switch normalizedName {
        case "SFR": return "SFR"
        case "BOUYGUES", "BYTEL", "BOUYGUES TELECOM": return "BOUYGUES"
        case "ORANGE": return "ORANGE"
        case "FREE", "FREE MOBILE": return "FREE"
        default: return nil
        }
    }

    /// Marché du log : MCC observé ou marché stocké en premier. Un nom opérateur
    /// n'est jamais une preuve de pays ; ZB reste l'unique exception sémantique.
    static func marketCode(
        forOperator name: String?,
        mcc: String?,
        explicitMarketCode: String? = nil
    ) -> String? {
        if let explicit = normalizedMarket(explicitMarketCode) { return explicit }
        if mcc?.trimmingCharacters(in: .whitespacesAndNewlines) == "208" { return "FR" }
        let normalizedName = normalize(name)
        return normalizedName == "ZB" || normalizedName == "ZONE BLANCHE" ? "FR" : nil
    }

    private static func normalizedMarket(_ value: String?) -> String? {
        guard let normalized = value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased(), !normalized.isEmpty else {
            return nil
        }
        return normalized
    }

    private static func normalize(_ value: String?) -> String {
        (value ?? "")
            .folding(options: .diacriticInsensitive, locale: .init(identifier: "fr_FR"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
    }
}

// MARK: - /api/android/map/identify/quick/batch (résolution en lot, lecture seule)

struct QuickIdentifyBatchItem: Encodable, Sendable {
    let id: String
    let `operator`: String?
    let market: String?
    /// PLMN servant exact ; ne jamais le reconstruire depuis le nom opérateur.
    let observedPlmn: String?
    let mcc: String?
    let mnc: String?
    let enb: String?
    let gnb: String?
    let pci: String?
    let cellId: String?
    let ci: String?
    let lat: Double?
    let lng: Double?
    let band: Int?
    let earfcn: Int?
    let tech: String?
}

struct QuickIdentifyBatchRequest: Encodable, Sendable {
    let items: [QuickIdentifyBatchItem]
}

struct QuickIdentifyBatchResponse: Decodable, Sendable {
    let ok: Bool
    let count: Int
    let results: [QuickIdentifyBatchResult]
}

struct QuickIdentifyBatchResult: Decodable, Sendable {
    let id: String?
    let ok: Bool
    /// Payload identique au GET `identify/quick` en cas de succès, `{error, code}` sinon.
    /// Tous les champs sont optionnels : un résultat d'erreur laisse `found`/`siteId` à nil.
    let result: QuickIdentifyResolution?
}

struct QuickIdentifyResolution: Decodable, Sendable {
    let found: Bool?
    let siteId: String?
    let canonicalSiteId: String?
    let market: String?
    let operatorMatched: Bool?
    let distanceMeters: Double?
    /// Identifiants radio que le serveur a RECONNUS (`[{type,value}]`, types `enb`,
    /// `gnb`, `pci`, `cellid`). Vide quand la résolution ne vient pas d'une
    /// correspondance radio (repli proximité) — c'est ce qui distingue « ce nœud
    /// est connu » de « il y a une antenne dans le coin ».
    let matchedRadio: [QuickIdentifyMatchedRadio]
    /// `proximity`, `community_user_site`… — d'où vient la résolution.
    let resolutionMode: String?
    let source: String?
    /// Vrai quand le serveur signale lui-même qu'il ne fait que proposer.
    let requiresUserConfirmation: Bool?
    /// Nœud logique porté par plusieurs sites et non départagé.
    let ambiguous: Bool?
    let sharedNode: Bool?
    let hypothesis: QuickIdentifyHypothesis?
    /// `declared`, `centroid` ou `estimated` : d'où vient la position du support.
    let positionSource: String?
    /// Rayon d'incertitude d'un centroïde d'observations, en mètres.
    let radiusMeters: Double?
    /// Incertitude d'une position calculée par multilatération TA (`estimatedSite`), en mètres.
    let estimatedUncertaintyMeters: Double?
    private let hasEstimatedSite: Bool
    /// Qui a validé l'identification et quand (C18) ; absent sans identification.
    let provenance: RadioLogIdentificationProvenance?

    enum CodingKeys: String, CodingKey {
        case found, siteId, canonicalSiteId, market, operatorMatched, distanceMeters
        case matchedRadio, matchedRadioTypes, resolutionMode, source, requiresUserConfirmation
        case ambiguous, sharedNode, hypothesis, positionSource, radiusMeters, estimatedSite
        case validationProvenance, lastHumanValidatedAt
    }

    private enum EstimatedSiteKeys: String, CodingKey { case uncertaintyMeters }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        found = try? c.decodeIfPresent(Bool.self, forKey: .found)
        siteId = c.decodeFlexibleString(forKey: .siteId)
        canonicalSiteId = c.decodeFlexibleString(forKey: .canonicalSiteId)
        market = c.decodeFlexibleString(forKey: .market)
        operatorMatched = try? c.decodeIfPresent(Bool.self, forKey: .operatorMatched)
        distanceMeters = try? c.decodeIfPresent(Double.self, forKey: .distanceMeters)
        let primary = c.decodeLossyArray([QuickIdentifyMatchedRadio].self, forKey: .matchedRadio)
        matchedRadio = primary.isEmpty
            ? c.decodeLossyArray([QuickIdentifyMatchedRadio].self, forKey: .matchedRadioTypes)
            : primary
        resolutionMode = c.decodeFlexibleString(forKey: .resolutionMode)
        source = c.decodeFlexibleString(forKey: .source)
        requiresUserConfirmation = try? c.decodeIfPresent(Bool.self, forKey: .requiresUserConfirmation)
        ambiguous = try? c.decodeIfPresent(Bool.self, forKey: .ambiguous)
        sharedNode = try? c.decodeIfPresent(Bool.self, forKey: .sharedNode)
        hypothesis = try? c.decodeIfPresent(QuickIdentifyHypothesis.self, forKey: .hypothesis)
        positionSource = c.decodeFlexibleString(forKey: .positionSource)
        radiusMeters = try? c.decodeIfPresent(Double.self, forKey: .radiusMeters)
        let estimated = try? c.nestedContainer(keyedBy: EstimatedSiteKeys.self, forKey: .estimatedSite)
        hasEstimatedSite = estimated != nil
        estimatedUncertaintyMeters = try? estimated?.decodeIfPresent(Double.self, forKey: .uncertaintyMeters)
        provenance = RadioLogIdentificationProvenance(
            served: c.decodeFlexibleString(forKey: .validationProvenance),
            lastHumanValidatedAt: try? c.decodeIfPresent(Date.self, forKey: .lastHumanValidatedAt)
        )
    }

    /// Le serveur ne connaît le support que par une position CALCULÉE : multilatération TA
    /// (`estimated`, id `estimated:…`) ou centroïde d'observations (`centroid`). Ce n'est
    /// jamais une identification, comme chez Android (LG2).
    var isEstimatedPosition: Bool {
        switch positionSource?.lowercased() {
        case "estimated", "centroid": return true
        case nil: break
        default: return false
        }
        if hasEstimatedSite { return true }
        return [siteId, canonicalSiteId].contains { $0?.hasPrefix(Self.estimatedSiteIdPrefix) == true }
    }

    /// Rayon à afficher (« ± X m ») : celui de la multilatération d'abord, puis celui du centroïde.
    var positionUncertaintyMeters: Int? {
        (estimatedUncertaintyMeters ?? radiusMeters).flatMap { $0.isFinite && $0 > 0 ? Int($0.rounded()) : nil }
    }

    /// Identifiant synthétique d'une position calculée : aucune fiche de site derrière.
    static let estimatedSiteIdPrefix = "estimated:"

    /// Types d'identifiants reconnus, normalisés en minuscules.
    var matchedTypes: Set<String> { Set(matchedRadio.map { $0.type.lowercased() }) }

    var isAmbiguousOrUnresolved: Bool {
        if ambiguous == true { return true }
        guard let mode = resolutionMode?.lowercased() else { return false }
        return mode.contains("ambiguous") || mode.contains("unresolved")
    }
}

struct QuickIdentifyMatchedRadio: Decodable, Sendable {
    let type: String
    let value: String?

    enum CodingKeys: String, CodingKey { case type, value }

    init(from decoder: Decoder) throws {
        // Le serveur envoie `{type, value}` ; certaines réponses historiques
        // n'envoient que la chaîne du type. On accepte les deux.
        if let single = try? decoder.singleValueContainer(), let raw = try? single.decode(String.self) {
            type = raw
            value = nil
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = c.decodeFlexibleString(forKey: .type) ?? ""
        value = c.decodeFlexibleString(forKey: .value)
    }
}

/// Hypothèse de site, telle que `serializeRankedHypothesis` la rend côté serveur.
struct QuickIdentifyHypothesis: Decodable, Sendable {
    let siteId: String?
    let canonicalSiteId: String?
    let operatorName: String?
    let latitude: Double?
    let longitude: Double?
    let commune: String?
    let address: String?
    let distanceMeters: Double?
    let sector: Int?
    let confidenceScore: Int?
    let confidence: String?
    /// Niveau affiché, posé par le serveur sur une hypothèse scorée (16/12) ; nil sinon.
    let level: HypothesisDisplayLevel?
    /// Le score a été ramené au plafond sans TA (`score_capped_no_ta`).
    let taCapped: Bool?

    enum CodingKeys: String, CodingKey {
        case siteId, canonicalSiteId, latitude, longitude, commune, address
        case distanceMeters, sector, confidenceScore, confidence, level, taCapped
        case `operator`
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        siteId = c.decodeFlexibleString(forKey: .siteId)
        canonicalSiteId = c.decodeFlexibleString(forKey: .canonicalSiteId)
        operatorName = c.decodeFlexibleString(forKey: .operator)
        latitude = try? c.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try? c.decodeIfPresent(Double.self, forKey: .longitude)
        commune = c.decodeFlexibleString(forKey: .commune)
        address = c.decodeFlexibleString(forKey: .address)
        distanceMeters = try? c.decodeIfPresent(Double.self, forKey: .distanceMeters)
        sector = try? c.decodeIfPresent(Int.self, forKey: .sector)
        confidenceScore = try? c.decodeIfPresent(Int.self, forKey: .confidenceScore)
        confidence = c.decodeFlexibleString(forKey: .confidence)
        level = HypothesisDisplayLevel.decode(c.decodeFlexibleString(forKey: .level))
        taCapped = (try? c.decodeIfPresent(Bool.self, forKey: .taCapped)) ?? nil
    }
}

// MARK: - Niveau affiché d'une hypothèse (#2051, servi le 16/12)

/// Niveau d'une hypothèse de site, posé par le serveur sur `hypothesis` (et chaque
/// `alternatives[]`) de lookup-by-enb, pour le détail d'un trajet, et d'identify/quick,
/// pour les journaux d'antennes. Règle d'Android, appliquée par le serveur : « probable »
/// dès 70 avec un TA fiable et 10 points d'avance sur le meilleur des autres sites,
/// « possible » dès 40, sinon « à vérifier ». Le score CLASSE les sites, ce n'est pas une
/// probabilité : le mot le dit mieux que le pourcentage seul.
///
/// Absent (ancien serveur, site identifié ou estimé, valeur inconnue) : l'ancien affichage.
enum HypothesisDisplayLevel: String, Sendable, Equatable {
    case probable
    case possible
    case verify

    /// Valeur servie, lue sans faire échouer la réponse : une valeur inconnue vaut absence.
    static func decode(_ raw: String?) -> HypothesisDisplayLevel? {
        raw.flatMap { HypothesisDisplayLevel(rawValue: $0.trimmingCharacters(in: .whitespaces)) }
    }

    /// Le mot, en minuscules : il suit « Hypothèse » ou une autre mention de la ligne.
    var word: String {
        switch self {
        case .probable: return String(localized: "probable")
        case .possible: return String(localized: "possible")
        case .verify: return String(localized: "à vérifier")
        }
    }

    /// « possible · 60 % », puis « · sans TA » quand le serveur a ramené le score au plafond
    /// sans TA, juste après le pourcentage comme sur Android et le Web (décision du 16/12).
    /// Chaque morceau est insécable : la ligne ne se coupe qu'entre deux « · ».
    static func scoreText(level: HypothesisDisplayLevel, score: Int?, taCapped: Bool) -> String {
        var parts = [level.word]
        if let score {
            parts.append(String(localized: "\(min(max(score, 0), 100)) %"))
            if taCapped { parts.append(String(localized: "sans TA")) }
        }
        return parts.map(unbreakable).joined(separator: " · ")
    }

    /// Espaces insécables dans un morceau de ligne (« à 800 m », « 60 % »).
    static func unbreakable(_ text: String) -> String {
        text.replacingOccurrences(of: " ", with: "\u{00A0}")
    }
}
