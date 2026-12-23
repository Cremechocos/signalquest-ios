import Foundation
import SwiftUI
import WidgetKit

/// Système d'unités choisi par le membre (`GET/PATCH /api/user/preferences`).
enum SQUnitsSystem: String, Codable, CaseIterable, Sendable {
    case metric
    case imperial

    var label: String {
        switch self {
        case .metric: return String(localized: "Métrique")
        case .imperial: return String(localized: "Impérial")
        }
    }

    var hint: String {
        switch self {
        case .metric: return String(localized: "kilomètres et mètres")
        case .imperial: return String(localized: "miles et pieds")
        }
    }
}

/// Formatage des distances, en un seul endroit.
///
/// POURQUOI CENTRALISER. Le format `km`/`m` était réécrit à la main dans une
/// dizaine de vues, chacune avec ses propres seuils. Une préférence d'unités ne
/// pouvait pas s'y appliquer « dans toute l'app » : il aurait fallu retrouver
/// les dix, et le onzième appel écrit demain serait reparti en métrique en dur.
///
/// La préférence est LUE SYNCHRONEMENT depuis `UserDefaults` : ces formateurs
/// sont appelés depuis des `body` SwiftUI, où l'on ne peut pas attendre le
/// réseau. Le serveur reste la source de vérité — `SQUnitsStore` recopie sa
/// valeur au lancement et à chaque changement.
enum SQUnits {
    /// Clé de persistance. Publique au module : `SQUnitsStore` l'écrit.
    static let defaultsKey = "fr.signalquest.ios.unitsSystem"
    /// Unités choisies dans l'app. Le serveur rend « metric » aussi pour un compte
    /// qui n'a rien choisi : sans ce drapeau, la région de l'iPhone ne
    /// s'appliquerait jamais.
    static let chosenKey = "fr.signalquest.ios.unitsSystemChosen"

    static var current: SQUnitsSystem {
        guard let raw = UserDefaults.standard.string(forKey: defaultsKey),
              let system = SQUnitsSystem(rawValue: raw)
        else { return regionDefault() }
        return system
    }

    /// Unités de la région de l'iPhone : impériales aux États-Unis et au
    /// Royaume-Uni (routes en miles), métriques ailleurs.
    static func regionDefault(_ locale: Locale = .current) -> SQUnitsSystem {
        locale.measurementSystem == .metric ? .metric : .imperial
    }

    /// Unités effectives : la valeur du compte quand elle a été choisie (dans
    /// l'app, ou impériale, qui n'est jamais la valeur par défaut du serveur),
    /// sinon celle de la région.
    static func effective(account: SQUnitsSystem, chosen: Bool, region: SQUnitsSystem) -> SQUnitsSystem {
        chosen || account == .imperial ? account : region
    }

    private static let metersPerMile = 1609.344
    private static let metersPerFoot = 0.3048

    /// Distance depuis des MÈTRES. Bascule vers l'unité longue au-delà d'un
    /// millier — le seuil que toutes les vues appliquaient déjà, à la main.
    /// Une décimale à la virgule en français (« 12,3 km ») : `String(format:)`
    /// écrivait « 12.3 km » dans toutes les langues (MES-25).
    static func distance(meters: Double, system: SQUnitsSystem = current, locale: Locale = .current) -> String {
        guard meters.isFinite else { return "—" }
        let oneDecimal = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1)).locale(locale)
        switch system {
        case .metric:
            return meters >= 1000
                ? "\(halfUp(meters: meters, unitMeters: 1000).formatted(oneDecimal)) km"
                : "\(Int(meters.rounded())) m"
        case .imperial:
            let miles = meters / metersPerMile
            // Sous un dixième de mile (~160 m), le pied est plus parlant : « 0,1 mi »
            // couvrirait indistinctement 80 et 240 mètres.
            return miles >= 0.1
                ? "\(halfUp(meters: meters, unitMeters: metersPerMile).formatted(oneDecimal)) mi"
                : "\(Int((meters / metersPerFoot).rounded())) ft"
        }
    }

    /// Distance ronde d'un rayon ou d'un seuil : « 5 km », « 1 km », « 250 m »,
    /// « 3,1 mi ». Les entiers restent entiers (`distance(meters:)` écrirait
    /// « 5,0 km »), et la préférence d'unités s'applique comme partout.
    static func distanceCompact(meters: Double, system: SQUnitsSystem = current, locale: Locale = .current) -> String {
        guard meters.isFinite else { return "—" }
        let upToOneDecimal = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1)).locale(locale)
        switch system {
        case .metric:
            return meters >= 1000
                ? "\(halfUp(meters: meters, unitMeters: 1000).formatted(upToOneDecimal)) km"
                : "\(Int(meters.rounded())) m"
        case .imperial:
            let miles = meters / metersPerMile
            return miles >= 0.1
                ? "\(halfUp(meters: meters, unitMeters: metersPerMile).formatted(upToOneDecimal)) mi"
                : "\(Int((meters / metersPerFoot).rounded())) ft"
        }
    }

    /// Rayon entier de recherche ou de zone (« 5 km », « 3,1 mi »), pour les phrases qui en citent un.
    static func radius(kilometers: Int, system: SQUnitsSystem = current) -> String {
        distanceCompact(meters: Double(kilometers) * 1000, system: system)
    }

    /// Distance depuis des KILOMÈTRES — la forme que renvoient les sessions.
    static func distance(kilometers: Double, system: SQUnitsSystem = current) -> String {
        distance(meters: kilometers * 1000, system: system)
    }

    /// Repère de position sur un trajet : « km 2,1 » en métrique, « mi 1,3 » en
    /// impérial. L'abscisse du trajet reste en kilomètres ; seul le libellé suit la
    /// préférence.
    static func routeMarker(
        kilometers: Double, fractionDigits: ClosedRange<Int> = 1...1,
        system: SQUnitsSystem = current, locale: Locale = .current
    ) -> String {
        guard kilometers.isFinite else { return "—" }
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(fractionDigits)).locale(locale)
        let meters = kilometers * 1000
        switch system {
        case .metric:
            let value = halfUp(meters: meters, unitMeters: 1000, digits: fractionDigits.upperBound).formatted(style)
            return String(localized: "km \(value)")
        case .imperial:
            let value = halfUp(meters: meters, unitMeters: metersPerMile, digits: fractionDigits.upperBound).formatted(style)
            return String(localized: "mi \(value)")
        }
    }

    /// Longueur en km (`unitMeters` 1 000) ou en miles, arrondie à `digits` décimales,
    /// la moitié vers le haut comme le serveur et Android : 12 250 m s'écrit « 12,3 km ».
    /// Le format d'Apple arrondit une égalité au chiffre pair (« 12,2 », 12 450 m
    /// « 12,4 », 1 050 m « 1,0 », vérifié le 12/11) ; une fois la valeur arrondie ici,
    /// il n'a plus d'égalité à trancher.
    ///
    /// Les mètres sont d'abord recalés au millimètre : 16,15 km × 1 000 vaut
    /// 16 149,999… m en double, juste sous l'égalité. Puis on multiplie avant de
    /// diviser : 12 250 × 10 / 1 000 = 122,5 est exact, alors que 12,25 × 10 passe
    /// par un double approché (idem pour 50 292 m = 31,25 mi).
    static func halfUp(meters: Double, unitMeters: Double, digits: Int = 1) -> Double {
        let scale = [1.0, 10, 100, 1000][min(max(digits, 0), 3)]
        let millimetres = (meters * 1000).rounded() / 1000
        return (millimetres * scale / unitMeters).rounded(.toNearestOrAwayFromZero) / scale
    }

    /// Rayon d'une zone, toujours court : on ne bascule pas en unité longue.
    static func radius(meters: Double, system: SQUnitsSystem = current) -> String {
        guard meters.isFinite else { return "—" }
        switch system {
        case .metric: return "\(Int(meters.rounded())) m"
        case .imperial: return "\(Int((meters / metersPerFoot).rounded())) ft"
        }
    }

    /// Hauteur d'un support ou d'une antenne, comme le registre la publie : une
    /// décimale au plus (« 29,5 m »), jamais arrondie au mètre (IOS-034).
    static func height(meters: Double, locale: Locale = .current) -> String {
        guard meters.isFinite else { return "—" }
        return "\(meters.formatted(.number.precision(.fractionLength(0...1)).grouping(.never).locale(locale))) m"
    }

    // MARK: Débit, latence, bande

    /// « 412 Mb/s », « 7,5 Mb/s », « 1,722 Gb/s », dans toutes les langues comme
    /// Android et le web (décision du 20/10).
    ///
    /// Trente écrans formataient le débit à la main avec `String(format:)`, donc
    /// avec un point décimal en français (« 64.0 »), et « Mbps » partout (TRX-24,
    /// MES-25).
    static func throughput(mbps: Double, locale: Locale = .current) -> String {
        guard mbps.isFinite, mbps >= 0 else { return "—" }
        // Insécable U+00A0 entre le nombre et l'unité : jamais « 84 » en fin de ligne
        // et « Mb/s » sur la suivante (décision des trois apps du 02/11).
        return "\(throughputValue(mbps: mbps, locale: locale))\u{00A0}\(throughputUnit(mbps: mbps))"
    }

    /// Le nombre seul, pour un grand chiffre dont l'unité est posée à part. Une
    /// décimale facultative sous 10 Mbit/s (« 7 », « 7,5 »), aucune de 10 à 999,
    /// trois en Gbit/s.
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

    /// Latence ou gigue : « 18 ms ».
    static func milliseconds(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return "—" }
        return "\(Int(value.rounded())) ms"
    }

    /// Le nombre d'une gigue : une décimale sous 10 ms (« 4,2 »), entier au-delà
    /// (« 12 »). Une seule règle pour le test en direct, le détail et le Drive
    /// Test : l'une affichait « 4 », l'autre « 4,2 » pour la même mesure.
    static func jitterValue(_ ms: Double, locale: Locale = .current) -> String {
        guard ms.isFinite, ms >= 0 else { return "—" }
        let tenth = (ms * 10).rounded() / 10
        guard tenth < 10 else { return "\(Int(ms.rounded()))" }
        return tenth.formatted(.number.precision(.fractionLength(1)).locale(locale))
    }

    /// Gigue avec son unité : « 4,2 ms », « 12 ms ».
    static func jitter(_ ms: Double, locale: Locale = .current) -> String {
        guard ms.isFinite, ms >= 0 else { return "—" }
        return "\(jitterValue(ms, locale: locale)) ms"
    }

    /// Bande radio : « n78 » en 5G, « B20 » en 4G (TRX-27). Sans technologie
    /// explicite, les numéros qui n'existent qu'en 5G restent en « n ». La 5G NSA
    /// seule ne tranche pas : sa bande principale est souvent celle de l'ancre 4G.
    static func band(_ number: Int, technology: String? = nil) -> String {
        let tech = (technology ?? "").uppercased()
        let explicitNR = tech.contains("NR") || (tech.contains("5G") && !tech.contains("NSA"))
        return band(number, isNR: explicitNR)
    }

    static func band(_ number: Int, isNR: Bool) -> String {
        let nrOnly = [77, 78, 79].contains(number) || number >= 257
        return isNR || nrOnly ? "n\(number)" : "B\(number)"
    }
}

/// Miroir observable de la préférence, pour que les vues se rafraîchissent quand
/// elle change et que le réseau ne soit interrogé qu'une fois.
@MainActor
final class SQUnitsStore: ObservableObject {
    @Published private(set) var system: SQUnitsSystem = SQUnits.current

    init() {
        // Les widgets lisent la préférence dans l'App Group, y compris pour un choix
        // fait avant qu'ils ne la connaissent.
        WidgetSharedStore.saveImperialUnits(system == .imperial)
    }

    /// Applique la valeur du compte (`chosen` quand l'utilisateur vient de la
    /// choisir ici) : sans choix, la région de l'iPhone l'emporte sur le
    /// « metric » par défaut du serveur.
    func apply(_ account: SQUnitsSystem, chosen: Bool = false, region: SQUnitsSystem = SQUnits.regionDefault()) {
        if chosen { UserDefaults.standard.set(true, forKey: SQUnits.chosenKey) }
        let system = SQUnits.effective(
            account: account, chosen: UserDefaults.standard.bool(forKey: SQUnits.chosenKey), region: region
        )
        guard system != self.system || UserDefaults.standard.string(forKey: SQUnits.defaultsKey) == nil else { return }
        UserDefaults.standard.set(system.rawValue, forKey: SQUnits.defaultsKey)
        if system != self.system {
            WidgetSharedStore.saveImperialUnits(system == .imperial)
            WidgetCenter.shared.reloadAllTimelines()
        }
        self.system = system
    }
}
