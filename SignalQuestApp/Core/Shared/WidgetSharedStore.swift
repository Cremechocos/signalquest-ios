import Foundation
import ActivityKit

/// Attributs de la Live Activity « speedtest en cours » (iOS 16.1+). Partagé
/// app ↔ widget (l'app démarre/met à jour, le widget affiche l'UI verrouillée +
/// Dynamic Island).
@available(iOS 16.1, *)
struct SpeedtestActivityAttributes: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public var phaseLabel: String
        public var downloadMbps: Double
        public var uploadMbps: Double
        public var pingMs: Double
        public var progress: Double
        /// Index 1-based du test courant dans une rafale (1 si test unique).
        public var runIndex: Int
        /// Nombre total de tests de la rafale (1 si test unique).
        public var runTotal: Int
        public var finished: Bool

        public init(
            phaseLabel: String,
            downloadMbps: Double,
            uploadMbps: Double,
            pingMs: Double = 0,
            progress: Double,
            runIndex: Int = 1,
            runTotal: Int = 1,
            finished: Bool = false
        ) {
            self.phaseLabel = phaseLabel
            self.downloadMbps = downloadMbps
            self.uploadMbps = uploadMbps
            self.pingMs = pingMs
            self.progress = progress
            self.runIndex = runIndex
            self.runTotal = runTotal
            self.finished = finished
        }

        /// Rafale en cours (plusieurs tests).
        public var isBurst: Bool { runTotal > 1 }
    }

    public var serverName: String
    public var network: String

    public init(serverName: String, network: String = "Réseau") {
        self.serverName = serverName
        self.network = network
    }
}

/// Configuration partagée entre l'app et l'extension. Les valeurs proviennent
/// des xcconfig afin que Beta ne lise jamais l'App Group ni le schéma URL de
/// production.
enum SQSharedConfiguration {
    private static func value(_ key: String, fallback: String) -> String {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !raw.isEmpty,
              !raw.contains("$(") else { return fallback }
        return raw
    }

    static var appGroupIdentifier: String {
        value("SQ_APP_GROUP", fallback: "group.fr.signalquest.ios")
    }

    static var urlScheme: String {
        value("SQ_URL_SCHEME", fallback: "signalquest")
    }

    static func deepLink(_ host: String) -> URL {
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = host
        // The configured scheme and static host are programmer-controlled.
        return components.url ?? URL(string: "signalquest://\(host)")!
    }
}

/// Instantané compact d'un speedtest, partagé app → widget via l'App Group.
/// Volontairement minimal (pas de dépendance aux modèles de l'app) pour être
/// compilé tel quel dans la cible widget.
struct SpeedtestWidgetSnapshot: Codable, Equatable, Identifiable {
    var downloadMbps: Double
    var uploadMbps: Double?
    var pingMs: Double?
    var jitterMs: Double?
    var network: String
    var label: String
    var date: Date

    var id: Double { date.timeIntervalSince1970 }

    init(downloadMbps: Double, uploadMbps: Double?, pingMs: Double?, jitterMs: Double? = nil, network: String, label: String, date: Date) {
        self.downloadMbps = downloadMbps
        self.uploadMbps = uploadMbps
        self.pingMs = pingMs
        self.jitterMs = jitterMs
        self.network = network
        self.label = label
        self.date = date
    }
}

/// Instantané « réseau autour de moi » (F8), partagé app → widget : opérateur
/// résolu, génération, antenne la plus proche connue, dernier débit. Écrit
/// pendant le Drive Test (où opérateur + antenne proche sont tous deux connus).
struct NetworkGlanceSnapshot: Codable, Equatable {
    var operatorLabel: String?
    var generation: String?
    var nearestDistanceMeters: Double?
    var nearestOperator: String?
    var lastDownloadMbps: Double?
    var date: Date

    init(operatorLabel: String?, generation: String?, nearestDistanceMeters: Double?, nearestOperator: String?, lastDownloadMbps: Double?, date: Date) {
        self.operatorLabel = operatorLabel
        self.generation = generation
        self.nearestDistanceMeters = nearestDistanceMeters
        self.nearestOperator = nearestOperator
        self.lastDownloadMbps = lastDownloadMbps
        self.date = date
    }
}

/// Lecture/écriture des instantanés dans `UserDefaults(suiteName:)` de l'App Group.
/// Fonctionne dès que la capacité App Group est active sur les 2 cibles ; sinon
/// `UserDefaults(suiteName:)` est nil et les accès sont des no-op silencieux.
enum WidgetSharedStore {
    private static let speedtestKey = "sq.widget.lastSpeedtest.v1"
    private static let recentKey = "sq.widget.recentSpeedtests.v1"
    private static let networkGlanceKey = "sq.widget.networkGlance.v1"
    private static let imperialUnitsKey = "sq.widget.imperialUnits.v1"
    private static let networkScrubKey = "sq.widget.networkLabelsScrubbed.v1"
    private static let maxRecent = 12

    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: SQSharedConfiguration.appGroupIdentifier)
    }

    /// Une fois : les anciennes versions gardaient le nom du Wi-Fi dans `network`.
    /// Impossible de le distinguer d'un opérateur, donc tous les libellés gardés
    /// repassent à « Réseau » ; les prochains tests écrivent un libellé sûr.
    private static func scrubStoredNetworkNamesIfNeeded(_ defaults: UserDefaults) {
        guard !defaults.bool(forKey: networkScrubKey) else { return }
        let generic = String(localized: "Réseau")
        func scrubbed(_ snapshot: SpeedtestWidgetSnapshot) -> SpeedtestWidgetSnapshot {
            var copy = snapshot
            copy.network = generic
            return copy
        }
        if let data = defaults.data(forKey: speedtestKey),
           let last = try? JSONDecoder().decode(SpeedtestWidgetSnapshot.self, from: data),
           let fresh = try? JSONEncoder().encode(scrubbed(last)) {
            defaults.set(fresh, forKey: speedtestKey)
        }
        if let data = defaults.data(forKey: recentKey),
           let recent = try? JSONDecoder().decode([SpeedtestWidgetSnapshot].self, from: data),
           let fresh = try? JSONEncoder().encode(recent.map(scrubbed)) {
            defaults.set(fresh, forKey: recentKey)
        }
        defaults.set(true, forKey: networkScrubKey)
    }

    static func saveLastSpeedtest(_ snapshot: SpeedtestWidgetSnapshot) {
        if let defaults { scrubStoredNetworkNamesIfNeeded(defaults) }
        guard let defaults, let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: speedtestKey)
        // Maintient une liste récente (la plus récente d'abord) pour les widgets
        // de tendance / historique.
        var recent = recentSpeedtests()
        recent.removeAll { abs($0.date.timeIntervalSince(snapshot.date)) < 0.5 }
        recent.insert(snapshot, at: 0)
        if recent.count > maxRecent { recent = Array(recent.prefix(maxRecent)) }
        if let recentData = try? JSONEncoder().encode(recent) {
            defaults.set(recentData, forKey: recentKey)
        }
    }

    static func lastSpeedtest() -> SpeedtestWidgetSnapshot? {
        if let defaults { scrubStoredNetworkNamesIfNeeded(defaults) }
        guard let defaults, let data = defaults.data(forKey: speedtestKey) else { return nil }
        return try? JSONDecoder().decode(SpeedtestWidgetSnapshot.self, from: data)
    }

    static func recentSpeedtests() -> [SpeedtestWidgetSnapshot] {
        if let defaults { scrubStoredNetworkNamesIfNeeded(defaults) }
        guard let defaults, let data = defaults.data(forKey: recentKey) else { return [] }
        return (try? JSONDecoder().decode([SpeedtestWidgetSnapshot].self, from: data)) ?? []
    }

    static func saveNetworkGlance(_ snapshot: NetworkGlanceSnapshot) {
        guard let defaults, let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: networkGlanceKey)
    }

    static func networkGlance() -> NetworkGlanceSnapshot? {
        guard let defaults, let data = defaults.data(forKey: networkGlanceKey) else { return nil }
        return try? JSONDecoder().decode(NetworkGlanceSnapshot.self, from: data)
    }

    /// Préférence d'unités du membre, recopiée par l'app : la cible widget ne lit
    /// pas les `UserDefaults` de l'app. Absente = métrique.
    static func saveImperialUnits(_ imperial: Bool) {
        defaults?.set(imperial, forKey: imperialUnitsKey)
    }

    static func prefersImperialUnits() -> Bool {
        defaults?.bool(forKey: imperialUnitsKey) ?? false
    }

    /// Efface les instantanés affichés par les widgets. Appelé à la
    /// déconnexion : le dernier test, le nom du Wi-Fi et « réseau autour de
    /// moi » restaient sinon visibles sur l'écran d'accueil (MES-13).
    static func clear() {
        guard let defaults else { return }
        for key in [speedtestKey, recentKey, networkGlanceKey] {
            defaults.removeObject(forKey: key)
        }
    }
}

/// Débits et distances des widgets et de la Live Activity. La cible widget ne voit
/// pas `SQUnits` : ses règles sont recopiées ici (« Mbit/s » puis « Gbit/s » dès
/// 1 000, une décimale facultative sous 10, trois en Gbit/s, km/m ou mi/ft selon la préférence) et un test
/// vérifie qu'elles restent identiques.
enum WidgetUnits {
    /// Le nombre seul, pour un grand chiffre dont l'unité est posée à part.
    static func throughputValue(mbps: Double, locale: Locale = .current) -> String {
        guard mbps.isFinite, mbps >= 0 else { return "—" }
        // Arrondi sur des kb/s entiers, demi vers le haut, puis bascules sur la
        // valeur arrondie : la règle des contrats feed-text-keys v2 et
        // presentation-v1 (02/11), identique au web. 9,96 s'écrit « 10 », 999,6
        // « 1,000 Gbit/s », 10,5 « 11 » (jamais arrondi au pair).
        let kbps = (mbps * 1_000).rounded()
        if kbps >= 999_500 {
            // Trois décimales : la précision de l'entier en Mbit/s, sans saut au
            // passage du gigabit (règle commune web, Android et iOS du 20/10).
            let wholeMbps = ((kbps + 500) / 1_000).rounded(.down)
            return (wholeMbps / 1_000).formatted(.number.precision(.fractionLength(3)).locale(locale))
        }
        if kbps < 9_950 {
            // Décimale seulement si elle n'est pas nulle : « 7 », jamais « 7,0 ».
            let tenths = ((kbps + 50) / 100).rounded(.down)
            return (tenths / 10).formatted(.number.precision(.fractionLength(tenths.truncatingRemainder(dividingBy: 10) == 0 ? 0 : 1)).locale(locale))
        }
        return ((kbps + 500) / 1_000).rounded(.down).formatted(.number.precision(.fractionLength(0)).locale(locale))
    }

    static func throughputUnit(mbps: Double) -> String {
        (mbps * 1_000).rounded() >= 999_500 ? String(localized: "Gbit/s") : String(localized: "Mbit/s")
    }

    /// « 412 Mbit/s », « 1,722 Gbit/s ».
    static func throughput(mbps: Double, locale: Locale = .current) -> String {
        guard mbps.isFinite, mbps >= 0 else { return "—" }
        return "\(throughputValue(mbps: mbps, locale: locale))\u{00A0}\(throughputUnit(mbps: mbps))"
    }

    /// Sans place pour l'unité (Dynamic Island, jauge d'écran verrouillé) : un « G »
    /// signale les gigabits, aucune lettre sous 1 000 Mbit/s.
    static func compactThroughput(mbps: Double, locale: Locale = .current) -> String {
        throughputValue(mbps: mbps, locale: locale) + (mbps.isFinite && mbps >= 999.5 ? "G" : "")
    }

    /// La Live Activity utilise zéro pendant la préparation et sans upload validé.
    static func liveThroughputValue(mbps: Double, compact: Bool = false) -> String {
        guard mbps > 0 else { return "—" }
        return compact ? compactThroughput(mbps: mbps) : throughputValue(mbps: mbps)
    }

    /// Distance depuis des mètres : mêmes seuils que `SQUnits.distance`, et le même
    /// arrondi des dixièmes, la moitié vers le haut (`SQUnits.halfUp`).
    static func distance(meters: Double, imperial: Bool, locale: Locale = .current) -> String {
        guard meters.isFinite else { return "—" }
        let oneDecimal = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1)).locale(locale)
        let millimetres = (meters * 1000).rounded() / 1000
        func tenths(_ unitMeters: Double) -> Double { (millimetres * 10 / unitMeters).rounded(.toNearestOrAwayFromZero) / 10 }
        if imperial {
            let miles = meters / 1609.344
            return miles >= 0.1
                ? "\(tenths(1609.344).formatted(oneDecimal)) mi"
                : "\(Int((meters / 0.3048).rounded())) ft"
        }
        return meters >= 1000
            ? "\(tenths(1000).formatted(oneDecimal)) km"
            : "\(Int(meters.rounded())) m"
    }
}
