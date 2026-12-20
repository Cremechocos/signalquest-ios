import Foundation

/// Échelle unique de lecture du réseau : débit, signal et génération.
///
/// Une même mesure garde la même couleur partout — carte, fiches, Drive Test,
/// messagerie, widget — et la même que sur le web et Android (« Meaning Rule »
/// de DESIGN.md). Seuils, teintes et ordre d'évaluation suivent le contrat
/// commun `contracts/quality-scale-v1.json` (figé le 01/10/2026 avec Alexandre),
/// vérifié par `QualityScaleContractTests` ; les bandes ANFR et les traits de
/// génération en sombre, sa v1.1 (`contracts/quality-scale-v1.1.json`, même
/// jour), vérifiée par `QualityScaleContractV11Tests`. Le débit suit la v2
/// (`contracts/quality-scale-v2.json`, servie le 12/11 : six paliers, vert foncé
/// au sommet, choix d'Alexandre), vérifiée par `QualityScaleContractTests`. Toute
/// nouvelle version passe par un changement visible de ces copies.
///
/// Partagé avec la cible widget : Foundation seulement, couleurs en hexadécimal.
/// Les glyphes donnent une lecture qui ne dépend pas des couleurs (WCAG 1.4.1) et
/// n'utilisent que des symboles présents dès iOS 16.
enum SQQualityScale {
    /// Gris « pas de mesure » (contrat : `signal.states.unknown`).
    static let unknownHex: UInt32 = 0x9CA3AF
    /// Ardoise « sans réseau constaté », dessinée hachurée (contrat :
    /// `signal.states.noService`).
    static let noServiceHex: UInt32 = 0x64748B

    // MARK: Débit descendant

    /// Paliers de débit, du plus rapide au plus lent.
    enum Throughput: CaseIterable, Sendable {
        case exceptional, veryGood, good, medium, slow, verySlow

        init(mbps: Double) {
            switch mbps {
            case 1_000...: self = .exceptional
            case 300..<1_000: self = .veryGood
            case 100..<300: self = .good
            case 30..<100: self = .medium
            case 10..<30: self = .slow
            default: self = .verySlow
            }
        }

        /// Seuil d'entrée du palier, en Mbit/s.
        var lowerBoundMbps: Double {
            switch self {
            case .exceptional: return 1_000
            case .veryGood: return 300
            case .good: return 100
            case .medium: return 30
            case .slow: return 10
            case .verySlow: return 0
            }
        }

        /// Débit montant : les mêmes six paliers et teintes, sur ses propres seuils de 2, 5, 15, 40 et
        /// 100 Mbit/s, communs aux cartes et aux jauges d'iOS, d'Android et du Web. Choix d'Alexandre du
        /// 20/12 sur 700 tests réels : avec les seuils du descendant, un envoi 4G n'était jamais vert ;
        /// avec ceux de la carte (2 à 50), la moitié des envois 5G finissaient en vert foncé.
        init(uploadMbps mbps: Double) {
            switch mbps {
            case 100...: self = .exceptional
            case 40..<100: self = .veryGood
            case 15..<40: self = .good
            case 5..<15: self = .medium
            case 2..<5: self = .slow
            default: self = .verySlow
            }
        }

        /// Seuil d'entrée du palier pour le débit montant, en Mbit/s.
        var uploadLowerBoundMbps: Double {
            switch self {
            case .exceptional: return 100
            case .veryGood: return 40
            case .good: return 15
            case .medium: return 5
            case .slow: return 2
            case .verySlow: return 0
            }
        }

        /// Rouge → orange → jaune → vert clair → vert → vert foncé (v2 : plus de cyan ni de bleu).
        var hex: UInt32 {
            switch self {
            case .exceptional: return 0x15803D
            case .veryGood: return 0x22C55E
            case .good: return 0x84CC16
            case .medium: return 0xEAB308
            case .slow: return 0xF97316
            case .verySlow: return 0xEF4444
            }
        }

        /// Clé du palier dans le contrat (`downloadSpeed.levels`).
        var contractKey: String {
            switch self {
            case .exceptional: return "exceptional"
            case .veryGood: return "very-good"
            case .good: return "good"
            case .medium: return "fair"
            case .slow: return "slow"
            case .verySlow: return "very-slow"
            }
        }

        /// Rapide, moyen ou lent : trois repères suffisent, le chiffre dit le reste.
        var glyph: String {
            switch self {
            case .exceptional, .veryGood, .good: return "hare"
            case .medium: return "equal"
            case .slow, .verySlow: return "tortoise"
            }
        }
    }

    // MARK: Signal

    /// Qualité du signal reçu. Seuils propres à chaque technologie (RSRP en 4G,
    /// SS-RSRP en 5G, RSCP en 3G, RSSI en 2G) ; « sans réseau constaté » distinct
    /// de « pas de mesure ». Clés du contrat : `weak` est « poor » (Faible),
    /// `poor` est « critical » (Critique).
    enum Signal: CaseIterable, Sendable {
        case excellent, good, fair, weak, poor, noService, unknown

        enum Metric: Sendable {
            case rssi, rscp, rsrp, ssRsrp
            /// Qualité du signal (contrat v3) : RSRQ en 4G, SS-RSRQ en 5G, SINR
            /// (RSSNR en 4G, SS-SINR en 5G) aux mêmes seuils dans les deux.
            case rsrq, ssRsrq, sinr

            /// Seuils bas d'excellent, bon, moyen et faible, en dBm pour une
            /// puissance, en dB pour le RSRQ et le SINR.
            var thresholds: [Int] {
                switch self {
                case .rsrp, .ssRsrp: return [-80, -90, -100, -110]
                case .rscp: return [-75, -85, -95, -105]
                case .rssi: return [-70, -80, -90, -100]
                case .rsrq, .ssRsrq: return [-9, -12, -15, -19]
                case .sinr: return [20, 13, 5, 0]
                }
            }

            /// Plages du RSRQ et du SINR : celles du code d'Android (AOSP), que
            /// l'app Android envoie après ses propres filtres (vérifié le 21/11).
            var validRange: ClosedRange<Int> {
                switch self {
                case .rssi: return -120 ... -51
                case .rscp: return -130 ... -24
                case .rsrp: return -140 ... -40
                case .ssRsrp: return -156 ... -31
                case .rsrq: return -34 ... 3
                case .ssRsrq: return -43 ... 20
                case .sinr: return -23 ... 40
                }
            }

            /// Valeurs qui disent « pas de mesure » même dans la plage : 0 (import
            /// iOS, CoreTelephony ne donne pas le RSRP ; RSRQ et SINR bloqués à 0
            /// de certains modems, environ 240 000 points en 30 jours) et les
            /// planchers ou plafonds de chaque modem.
            func isSentinel(_ dbm: Int) -> Bool {
                if dbm == 0 { return true }
                switch self {
                case .rssi: return dbm <= -113
                case .rscp: return dbm >= -24
                case .rsrp, .ssRsrp: return dbm <= -140
                case .rsrq, .ssRsrq, .sinr: return false
                }
            }
        }

        /// Ce que colore la carte de couverture (contrat v3) : la puissance, dans
        /// la métrique de la technologie du point, la qualité (RSRQ) ou le SINR.
        enum Measure: String, CaseIterable, Sendable {
            case rsrp, rsrq, sinr
        }

        private enum Reading { case metric(Metric), noService, unknown }

        private static let aliases: [String: String] = [
            "LTE": "4G", "LTE-A": "4G+", "LTE_CA": "4G+", "NR": "5G", "NR_NSA": "5G NSA",
            "UMTS": "3G", "WCDMA": "3G", "HSPA": "3G", "GSM": "2G", "EDGE": "2G",
        ]
        private static let noServiceTechnologies: Set<String> = ["AUCUN", "NONE", "NO SERVICE"]

        private static func reading(technology raw: String?) -> Reading {
            guard let raw else { return .unknown }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if noServiceTechnologies.contains(value) { return .noService }
            switch aliases[value] ?? value {
            case "2G": return .metric(.rssi)
            case "3G": return .metric(.rscp)
            case "4G", "4G+": return .metric(.rsrp)
            case "5G", "5G NSA": return .metric(.ssRsrp)
            default: return .unknown
            }
        }

        /// Ordre du contrat, le même sur les trois plateformes : la technologie
        /// d'abord (« sans réseau constaté » quelle que soit la valeur, même 0),
        /// puis dBm absent, arrondi, plage, sentinelles et seuils.
        /// `median` : la valeur est une médiane servie par le serveur, jamais
        /// une sentinelle (voir `level`).
        init(dbm: Double?, technology: String?, median: Bool = false) {
            switch Self.reading(technology: technology) {
            case .noService: self = .noService
            case .unknown: self = .unknown
            case .metric(let metric): self = Self.level(dbm: dbm, metric: metric, median: median)
            }
        }

        /// Un RSRP déjà connu comme tel (4G, ou SS-RSRP aux mêmes seuils).
        init(rsrp: Double?) {
            self = Self.level(dbm: rsrp, metric: .rsrp)
        }

        /// Un point de couverture pour la mesure choisie. Le RSRQ et le SINR
        /// n'existent qu'en 4G et en 5G : en 2G, en 3G ou sans technologie
        /// lisible, le point n'a rien à montrer (`unknown`, jamais dessiné).
        init(measure: Measure, rsrp: Double?, rsrq: Double?, sinr: Double?, technology: String?,
             median: Bool = false) {
            guard measure != .rsrp else {
                self.init(dbm: rsrp, technology: technology, median: median)
                return
            }
            let value = measure == .rsrq ? rsrq : sinr
            switch Self.reading(technology: technology) {
            case .noService: self = .noService
            case .metric(.rsrp): self = Self.level(dbm: value, metric: measure == .rsrq ? .rsrq : .sinr, median: median)
            case .metric(.ssRsrp): self = Self.level(dbm: value, metric: measure == .rsrq ? .ssRsrq : .sinr, median: median)
            default: self = .unknown
            }
        }

        private static func level(dbm: Double?, metric: Metric, median: Bool = false) -> Signal {
            guard let dbm, dbm.isFinite else { return .unknown }
            // Arrondi de Math.round (JavaScript, Java) : plancher(x + 0,5), soit
            // −80,5 → −80. Jamais `.rounded()`, qui s'éloigne de zéro (−81).
            let rounded = Int((dbm + 0.5).rounded(.down))
            // Une médiane n'est jamais une sentinelle (coverage-signal-medians-v1,
            // 21/11) : le serveur l'a calculée sur des relevés déjà filtrés, et
            // elle peut valoir 0 dB après arrondi (−1 et +1 en bordure de cellule).
            guard metric.validRange.contains(rounded), median || !metric.isSentinel(rounded) else { return .unknown }
            let thresholds = metric.thresholds
            if rounded >= thresholds[0] { return .excellent }
            if rounded >= thresholds[1] { return .good }
            if rounded >= thresholds[2] { return .fair }
            if rounded >= thresholds[3] { return .weak }
            return .poor
        }

        /// Clé du niveau ou de l'état dans le contrat.
        var contractKey: String {
            switch self {
            case .excellent: return "excellent"
            case .good: return "good"
            case .fair: return "fair"
            case .weak: return "poor"
            case .poor: return "critical"
            case .noService: return "noService"
            case .unknown: return "unknown"
            }
        }

        var hex: UInt32 {
            switch self {
            case .excellent: return 0x16A34A
            case .good: return 0x65A30D
            case .fair: return 0xEAB308
            case .weak: return 0xFB923C
            case .poor: return 0xEF4444
            case .noService: return SQQualityScale.noServiceHex
            case .unknown: return SQQualityScale.unknownHex
            }
        }

        /// « Sans réseau constaté » ne se dessine plus hachuré : gris plein depuis
        /// le contrat v3 (choix d'Alexandre du 21/11), d'une teinte distincte du
        /// gris « pas de mesure ».
        var isHatched: Bool { false }

        /// Remplissage du symbole `cellularbars` (valeur variable, iOS 16).
        var barsFraction: Double {
            switch self {
            case .excellent: return 1
            case .good: return 0.75
            case .fair: return 0.5
            case .weak: return 0.25
            case .poor, .noService, .unknown: return 0
            }
        }

        var glyph: String {
            switch self {
            case .noService: return "antenna.radiowaves.left.and.right.slash"
            case .unknown: return "questionmark"
            default: return "cellularbars"
            }
        }
    }

    // MARK: Génération radio

    enum Generation: CaseIterable, Sendable {
        case fiveG, fourG, threeG, twoG, none

        /// Normalise les libellés hétérogènes (« 5G NSA », « LTE », « HSPA »…).
        init(technology raw: String?) {
            let value = (raw ?? "").uppercased()
            if value.contains("5G") || value.contains("NR") { self = .fiveG }
            else if value.contains("4G") || value.contains("LTE") { self = .fourG }
            else if value.contains("3G") || value.contains("UMTS") || value.contains("HSPA") || value.contains("WCDMA") { self = .threeG }
            else if value.contains("2G") || value.contains("GSM") || value.contains("EDGE") || value.contains("GPRS") { self = .twoG }
            else { self = .none }
        }

        /// Teintes foncées du contrat, pour qu'un libellé blanc reste lisible :
        /// 5G violet · 4G bleu · 3G sarcelle · 2G ardoise · aucune gris.
        var hex: UInt32 {
            switch self {
            case .fiveG: return 0x7C3AED
            case .fourG: return 0x2563EB
            case .threeG: return 0x0F766E
            case .twoG: return 0x64748B
            case .none: return SQQualityScale.unknownHex
            }
        }

        /// Trait « tous supports » d'un graphique en sombre (contrat v1.1,
        /// `bands.generationStroke`) : éclairci pour garder 3:1 sur les fonds
        /// sombres. En clair, et sur la carte, le trait reste `hex`.
        var chartDarkHex: UInt32 {
            switch self {
            case .fiveG: return 0x9160FF
            case .fourG: return 0x3877FF
            case .threeG: return 0x308C83
            case .twoG: return 0x6F8097
            case .none: return SQQualityScale.unknownHex
            }
        }

        /// Priorité pour élire la génération dominante d'un lieu (5G NSA : ancre
        /// 4G et cellule 5G co-localisées).
        var rank: Int {
            switch self {
            case .fiveG: return 5
            case .fourG: return 4
            case .threeG: return 3
            case .twoG: return 2
            case .none: return 0
            }
        }
    }

    // MARK: Bandes ANFR (contrat v1.1)

    /// Trait d'une bande ANFR (courbe, barre, pastille de légende ; jamais le
    /// remplissage d'un point de carte) : contrat v1.1, `bands`. Chaque bande
    /// reste dans la famille de sa génération, la plus basse fréquence la plus
    /// contrastée ; au moins 3:1 sur la carte, le fond et la tuile.
    struct Band: Equatable, Sendable {
        let light: UInt32
        let dark: UInt32

        /// Clés de `GET /api/anfr/stats?view=bands`, comparées en minuscules.
        static let levels: [String: Band] = [
            "2g900": Band(light: 0x485363, dark: 0xC6D2E3), "2g1800": Band(light: 0x717D8F, dark: 0x727D8C),
            "3g900": Band(light: 0x03483F, dark: 0x81CFC0), "3g2100": Band(light: 0x228A87, dark: 0x338886),
            "4g700": Band(light: 0x013761, dark: 0x88C3FE), "4g800": Band(light: 0x014282, dark: 0x76B4FF),
            "4g900": Band(light: 0x024AAD, dark: 0x6AA3FE), "4g1800": Band(light: 0x2452CF, dark: 0x6191FF),
            "4g2100": Band(light: 0x455FE2, dark: 0x617FF6), "4g2600": Band(light: 0x616CF3, dark: 0x626FE7),
            "n28": Band(light: 0x3F0091, dark: 0xBCB2FE), "n1": Band(light: 0x761FC6, dark: 0xB480FE),
            "n78": Band(light: 0xB14AE5, dark: 0xAB53DA),
        ]

        /// Teinte d'une clé : celle de la table ; sinon le trait de sa
        /// génération (clés de génération, bandes inconnues) ; sans génération
        /// reconnaissable, aucune.
        static func stroke(_ key: String) -> Band? {
            let key = key.trimmingCharacters(in: .whitespaces).lowercased()
            if let band = levels[key] { return band }
            guard let generation = generation(ofKey: key) else { return nil }
            return Band(light: generation.hex, dark: generation.chartDarkHex)
        }

        /// Génération lue sur le préfixe : « 2g » à « 5g », ou « n » suivi de
        /// chiffres pour la 5G NR.
        static func generation(ofKey key: String) -> Generation? {
            if key.hasPrefix("2g") { return .twoG }
            if key.hasPrefix("3g") { return .threeG }
            if key.hasPrefix("4g") { return .fourG }
            if key.hasPrefix("5g") { return .fiveG }
            if key.hasPrefix("n"), key.count > 1, key.dropFirst().allSatisfy({ ("0"..."9").contains($0) }) {
                return .fiveG
            }
            return nil
        }
    }
}
