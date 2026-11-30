import Foundation

/// Les marchés de `GET /api/stats/identification` (contrat r1, docs/identification-stats-contract.md),
/// dans l'ordre du sélecteur de la page web /stats, onglet Identification. Sans le Canada (décision
/// d'Alexandre du 30/11) : ISED y publie déjà l'eNB ou le gNB de presque tous les sites, un
/// « 0 % identifié » y serait trompeur ; la route y répondra 400 INVALID_MARKET (r2).
enum IdentificationStatsMarket: String, CaseIterable, Identifiable, Sendable {
    case fr = "FR", drom = "DROM", be = "BE", ch = "CH", pt = "PT", es = "ES", ba = "BA", lu = "LU"

    var id: String { rawValue }

    /// Le marché de « Mon pays » quand la route le sert, sinon la métropole.
    static func from(marketCode: String?) -> IdentificationStatsMarket {
        let code = (marketCode ?? "").trimmingCharacters(in: .whitespaces).uppercased()
        return IdentificationStatsMarket(rawValue: code) ?? .fr
    }

    /// Les référentiels de l'ANFR comptent des supports ; ceux des autres pays, des sites.
    var countsSupports: Bool { self == .fr || self == .drom }
}

/// La part du réseau identifiée par la communauté, opérateur par opérateur. Les clés inconnues
/// sont ignorées (le contrat les annonce additives) ; les tableaux manquants valent vide.
struct IdentificationStats: Decodable, Equatable, Sendable {
    struct Reference: Decodable, Equatable, Sendable {
        let label: String
        /// « 2026-11-12 », jour du référentiel ; parfois absent.
        let date: String?
    }

    /// Une ligne chiffrée : une technologie, une bande ou une région. Sans référentiel,
    /// `declared`, `toIdentify` et `percent` valent nil.
    struct Band: Decodable, Equatable, Sendable {
        let system: String
        let declared: Int?
        let identified: Int
        let toIdentify: Int?
        let percent: Double?
    }

    struct Technology: Decodable, Equatable, Sendable {
        /// « 4G », « 5G », ou « ALL » quand la source ne les distingue pas (Belgique).
        let tech: String
        let declared: Int?
        let identified: Int
        let toIdentify: Int?
        let percent: Double?
        let identifiedWithoutBand: Int
        let bands: [Band]

        init(tech: String, declared: Int?, identified: Int, toIdentify: Int?, percent: Double?,
             identifiedWithoutBand: Int = 0, bands: [Band] = []) {
            self.tech = tech
            self.declared = declared
            self.identified = identified
            self.toIdentify = toIdentify
            self.percent = percent
            self.identifiedWithoutBand = identifiedWithoutBand
            self.bands = bands
        }

        private enum CodingKeys: String, CodingKey {
            case tech, declared, identified, toIdentify, percent, identifiedWithoutBand, bands
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            tech = try container.decode(String.self, forKey: .tech)
            declared = try container.decodeIfPresent(Int.self, forKey: .declared)
            identified = try container.decodeIfPresent(Int.self, forKey: .identified) ?? 0
            toIdentify = try container.decodeIfPresent(Int.self, forKey: .toIdentify)
            percent = try container.decodeIfPresent(Double.self, forKey: .percent)
            identifiedWithoutBand = try container.decodeIfPresent(Int.self, forKey: .identifiedWithoutBand) ?? 0
            bands = try container.decodeIfPresent([Band].self, forKey: .bands) ?? []
        }
    }

    struct Nodes: Decodable, Equatable, Sendable {
        let enb: Int
        let gnb: Int
    }

    struct Operator: Decodable, Equatable, Sendable {
        /// Clé du registre des marchés (« ORANGE », « DIGICEL », « PROXIMUS_BE »…).
        let key: String
        /// Nom français du serveur : un repli seulement, l'app nomme l'opérateur par sa clé.
        let label: String
        let technologies: [Technology]
        let nodes: Nodes
        /// Sites identifiés absents du référentiel, hors de la part, qui ne dépasse jamais 100 %.
        let outsideReference: Int

        init(key: String, label: String, technologies: [Technology], nodes: Nodes = Nodes(enb: 0, gnb: 0),
             outsideReference: Int = 0) {
            self.key = key
            self.label = label
            self.technologies = technologies
            self.nodes = nodes
            self.outsideReference = outsideReference
        }

        private enum CodingKeys: String, CodingKey {
            case key = "operator", label, technologies, nodes, outsideReference
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            key = try container.decode(String.self, forKey: .key)
            label = try container.decodeIfPresent(String.self, forKey: .label) ?? key
            technologies = try container.decodeIfPresent([Technology].self, forKey: .technologies) ?? []
            nodes = try container.decodeIfPresent(Nodes.self, forKey: .nodes) ?? Nodes(enb: 0, gnb: 0)
            outsideReference = try container.decodeIfPresent(Int.self, forKey: .outsideReference) ?? 0
        }

        func technology(_ tech: String) -> Technology? {
            technologies.first { $0.tech == tech }
        }
    }

    struct RegionEntry: Decodable, Equatable, Sendable {
        let key: String
        let tech: String
        let declared: Int?
        let identified: Int
        let percent: Double?

        private enum CodingKeys: String, CodingKey {
            case key = "operator", tech, declared, identified, percent
        }
    }

    struct Region: Decodable, Equatable, Sendable {
        /// Code INSEE de la région, département d'outre-mer, province, ou VLG/BRU.
        let code: String
        let label: String
        let operators: [RegionEntry]

        private enum CodingKeys: String, CodingKey { case code, label, operators }

        init(code: String, label: String, operators: [RegionEntry]) {
            self.code = code
            self.label = label
            self.operators = operators
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            code = try container.decode(String.self, forKey: .code)
            label = try container.decodeIfPresent(String.self, forKey: .label) ?? code
            operators = try container.decodeIfPresent([RegionEntry].self, forKey: .operators) ?? []
        }
    }

    let market: String
    /// Horodatage ISO 8601 UTC du calcul (« 2026-11-30T00:51:50.657Z »).
    let generatedAt: String
    /// Nil sans référentiel officiel (Portugal, Espagne, Bosnie-Herzégovine, Luxembourg).
    let reference: Reference?
    let operators: [Operator]
    let regions: [Region]

    init(market: String, generatedAt: String, reference: Reference?, operators: [Operator], regions: [Region] = []) {
        self.market = market
        self.generatedAt = generatedAt
        self.reference = reference
        self.operators = operators
        self.regions = regions
    }

    private enum CodingKeys: String, CodingKey { case market, generatedAt, reference, operators, regions }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        market = try container.decode(String.self, forKey: .market)
        generatedAt = try container.decodeIfPresent(String.self, forKey: .generatedAt) ?? ""
        reference = try container.decodeIfPresent(Reference.self, forKey: .reference)
        operators = try container.decodeIfPresent([Operator].self, forKey: .operators) ?? []
        regions = try container.decodeIfPresent([Region].self, forKey: .regions) ?? []
    }
}

/// La mise en forme de la page web (apps/web/lib/identification-stats-view.ts), règle pour règle,
/// pour que les deux surfaces disent la même chose. Module pur : la vue n'y ajoute que le dessin.
enum IdentificationStatsPresentation {
    static let techOrder = ["4G", "5G", "ALL"]
    private static let franceOrder = ["ORANGE", "BOUYGUES", "FREE", "SFR"]

    /// Les opérateurs à montrer : la métropole dans l'ordre des autres statistiques (Orange,
    /// Bouygues, Free, SFR), les autres marchés dans celui du registre. Un opérateur sans support
    /// déclaré ni identification (« Autres » d'outre-mer, Maore Mobile) est retiré ; sans
    /// référentiel (`declared` nil), tous restent.
    static func visibleOperators(_ stats: IdentificationStats) -> [IdentificationStats.Operator] {
        let shown = stats.operators.filter { op in
            op.outsideReference > 0 || op.technologies.contains { $0.identified > 0 || $0.declared != 0 }
        }
        guard stats.market == IdentificationStatsMarket.fr.rawValue else { return shown }
        func rank(_ key: String) -> Int { franceOrder.firstIndex(of: key) ?? franceOrder.count }
        return shown.enumerated()
            .sorted { (rank($0.element.key), $0.offset) < (rank($1.element.key), $1.offset) }
            .map(\.element)
    }

    /// Les technologies servies : 4G et 5G, ou « ALL » seule quand la source n'en distingue pas.
    static func techs(_ stats: IdentificationStats) -> [String] {
        let present = Set(stats.operators.flatMap { $0.technologies.map(\.tech) })
        return techOrder.filter { present.contains($0) }
    }

    /// La règle du serveur : au dixième, et nil sans support déclaré.
    static func sharePercent(identified: Int, declared: Int?) -> Double? {
        guard let declared, declared > 0 else { return nil }
        return (Double(identified) / Double(declared) * 1000).rounded() / 10
    }

    struct Totals: Equatable {
        let declared: Int?
        let identified: Int
        let percent: Double?
    }

    /// Le total d'une technologie, opérateurs additionnés : un support compte une fois par opérateur.
    static func totals(_ stats: IdentificationStats, operators: [IdentificationStats.Operator], tech: String) -> Totals {
        var declared = 0
        var identified = 0
        for op in operators {
            guard let entry = op.technology(tech) else { continue }
            identified += entry.identified
            declared += entry.declared ?? 0
        }
        guard stats.reference != nil else { return Totals(declared: nil, identified: identified, percent: nil) }
        return Totals(declared: declared, identified: identified, percent: sharePercent(identified: identified, declared: declared))
    }

    struct NodeTotals: Equatable {
        let enb: Int
        let gnb: Int
        let outside: Int
    }

    static func nodeTotals(_ operators: [IdentificationStats.Operator]) -> NodeTotals {
        operators.reduce(NodeTotals(enb: 0, gnb: 0, outside: 0)) { total, op in
            NodeTotals(enb: total.enb + op.nodes.enb, gnb: total.gnb + op.nodes.gnb, outside: total.outside + op.outsideReference)
        }
    }

    /// Mise en page selon la taille du texte. Aux tailles d'accessibilité, deux tuiles par rangée
    /// et les colonnes des tableaux coupaient les mots (« identifi/és », « Franc/e ») et réduisaient
    /// les opérateurs à une lettre (audit QA iOS, IOS-094) : une tuile par rangée, et les tableaux
    /// s'empilent, le nom sur sa ligne puis ses valeurs.
    struct Layout: Equatable {
        let figuresPerRow: Int
        let stackedTables: Bool
    }

    static func layout(accessibilitySize: Bool) -> Layout {
        accessibilitySize ? Layout(figuresPerRow: 1, stackedTables: true) : Layout(figuresPerRow: 2, stackedTables: false)
    }

    /// Aucune identification sur le marché : l'écran le dit au lieu d'aligner des zéros.
    static func hasIdentification(_ stats: IdentificationStats) -> Bool {
        stats.operators.contains { op in op.outsideReference > 0 || op.technologies.contains { $0.identified > 0 } }
    }

    /// Le détail par bande n'existe que si la source le donne (ni le Canada ni la Suisse en v1,
    /// ni la Belgique).
    static func hasBands(_ operators: [IdentificationStats.Operator]) -> Bool {
        operators.contains { op in op.technologies.contains { !$0.bands.isEmpty } }
    }

    /// L'échelle des barres (décision d'Alexandre du 30/11, à l'échelle du plus grand) : le plus
    /// petit pas rond (1, 2, 2,5 ou 5 × 10ⁿ) qui contient la plus grande valeur.
    /// 3,9 % → 5 %, 6,2 % → 10 %, 236 sites → 250.
    static func barScale(_ values: [Double]) -> Double {
        let largest = values.max() ?? 0
        guard largest > 0 else { return 1 }
        let exponent = floor(log10(largest))
        for power in [exponent, exponent + 1] {
            for step in [1.0, 2, 2.5, 5] {
                // Arrondi à 12 chiffres, comme `toPrecision(12)` : 2,5 × 10⁻¹ vaut 0,25 tout rond.
                let value = Double(String(format: "%.12g", step * pow(10, power))) ?? step * pow(10, power)
                if value >= largest { return value }
            }
        }
        return pow(10, exponent + 1)
    }

    /// La part de la piste qu'occupe une barre, entre 0 et 1.
    static func barFraction(_ value: Double?, scale: Double) -> Double {
        guard let value, value > 0, scale > 0 else { return 0 }
        return min(1, value / scale)
    }

    struct RegionCell: Equatable {
        let identified: Int
        let declared: Int?
        let percent: Double?
    }

    struct RegionRow: Equatable, Identifiable {
        let code: String
        let label: String
        /// Une cellule par opérateur montré ; nil sans support déclaré pour lui dans la région.
        let cells: [RegionCell?]
        var id: String { code }
    }

    /// Les régions par nom (la réponse les trie par code), une cellule par opérateur montré.
    static func regionRows(_ stats: IdentificationStats, operators: [IdentificationStats.Operator], tech: String,
                           locale: Locale = .current) -> [RegionRow] {
        stats.regions
            .map { region in
                RegionRow(code: region.code, label: region.label, cells: operators.map { op in
                    region.operators.first { $0.key == op.key && $0.tech == tech }
                        .map { RegionCell(identified: $0.identified, declared: $0.declared, percent: $0.percent) }
                })
            }
            .sorted { $0.label.compare($1.label, options: [.caseInsensitive, .diacriticInsensitive], locale: locale) == .orderedAscending }
    }
}
