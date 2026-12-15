import Foundation
@preconcurrency import CoreTelephony
import Network
import os
import CFNetwork

enum CellularRadioTechnology: String, Codable, Equatable, CaseIterable, Sendable {
    case twoG = "2G"
    case threeG = "3G"
    case fourG = "4G"
    case fiveGNSA = "5G NSA"
    case fiveGSA = "5G SA"

    var displayName: String { rawValue }

    /// Libellé affiché dans les mots du pays du réseau (« LTE » au Canada, décision du 04/12) ;
    /// `rawValue` et `displayName` restent ce qui est envoyé et stocké.
    func displayName(in vocabulary: NetworkVocabulary) -> String { vocabulary.label(rawValue) }

    static func map(_ radioAccessTechnology: String?) -> CellularRadioTechnology? {
        switch radioAccessTechnology {
        case CTRadioAccessTechnologyGPRS,
             CTRadioAccessTechnologyEdge,
             CTRadioAccessTechnologyCDMA1x:
            return .twoG
        case CTRadioAccessTechnologyWCDMA,
             CTRadioAccessTechnologyHSDPA,
             CTRadioAccessTechnologyHSUPA,
             CTRadioAccessTechnologyCDMAEVDORev0,
             CTRadioAccessTechnologyCDMAEVDORevA,
             CTRadioAccessTechnologyCDMAEVDORevB,
             CTRadioAccessTechnologyeHRPD:
            return .threeG
        case CTRadioAccessTechnologyLTE:
            return .fourG
        case CTRadioAccessTechnologyNRNSA:
            return .fiveGNSA
        case CTRadioAccessTechnologyNR:
            return .fiveGSA
        default:
            return nil
        }
    }
}

/// Génération radio du service de données, lue à la demande hors du fil principal (IOS-063) :
/// même lecture que le moniteur, pour suivre la génération PENDANT un speedtest.
final class CoreTelephonyRadioReader: @unchecked Sendable {
    static let shared = CoreTelephonyRadioReader()
    private let telephony = CTTelephonyNetworkInfo()

    func current() -> CellularRadioTechnology? {
        NetworkPathMonitor.activeServiceValue(in: telephony.serviceCurrentRadioAccessTechnology,
                                              dataServiceIdentifier: telephony.dataServiceIdentifier) {
            CellularRadioTechnology.map($0)
        }
    }
}

struct NetworkPathSnapshot: Equatable, Sendable {
    let usesWiFi: Bool
    let usesCellular: Bool
    let usesWired: Bool
    let isExpensive: Bool
    let isConstrained: Bool

    static let unknown = NetworkPathSnapshot(
        usesWiFi: false,
        usesCellular: false,
        usesWired: false,
        isExpensive: false,
        isConstrained: false
    )

    init(path: NWPath) {
        usesWiFi = path.usesInterfaceType(.wifi)
        usesCellular = path.usesInterfaceType(.cellular)
        usesWired = path.usesInterfaceType(.wiredEthernet)
        isExpensive = path.isExpensive
        isConstrained = path.isConstrained
    }

    init(usesWiFi: Bool, usesCellular: Bool, usesWired: Bool, isExpensive: Bool, isConstrained: Bool) {
        self.usesWiFi = usesWiFi
        self.usesCellular = usesCellular
        self.usesWired = usesWired
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }
}

struct NetworkPathStatus: Equatable, Sendable {
    let connection: NetworkConnectionKind
    let cellularTechnology: CellularRadioTechnology?
    let operatorName: String?
    let operatorMcc: Int?
    let operatorMnc: Int?
    /// PLMN de la SIM exposé par CoreTelephony. Ce n'est pas une preuve du
    /// réseau servant en roaming et ne doit jamais être envoyé comme tel.
    let simPlmn: String?
    let isExpensive: Bool
    let isConstrained: Bool

    init(
        connection: NetworkConnectionKind,
        cellularTechnology: CellularRadioTechnology?,
        operatorName: String?,
        operatorMcc: Int?,
        operatorMnc: Int?,
        simPlmn: String? = nil,
        isExpensive: Bool,
        isConstrained: Bool
    ) {
        self.connection = connection
        self.cellularTechnology = cellularTechnology
        self.operatorName = operatorName
        self.operatorMcc = operatorMcc
        self.operatorMnc = operatorMnc
        self.simPlmn = simPlmn
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }

    /// Démo (`--demo-data`, tours de captures et vidéo) : un iPhone en 5G chez Orange, plutôt que
    /// l'Ethernet du Mac qui fait tourner le simulateur. Jamais hors démo.
    static let demoCellular = NetworkPathStatus(
        connection: .cellular,
        cellularTechnology: .fiveGNSA,
        operatorName: "Orange",
        operatorMcc: 208,
        operatorMnc: 1,
        simPlmn: "208-01",
        isExpensive: true,
        isConstrained: false
    )

    static let unknown = NetworkPathStatus(
        connection: .other,
        cellularTechnology: nil,
        operatorName: nil,
        operatorMcc: nil,
        operatorMnc: nil,
        isExpensive: false,
        isConstrained: false
    )

    var displayName: String {
        switch connection {
        case .wifi:
            return "Wi‑Fi"
        case .cellular:
            return cellularTechnology?.displayName ?? String(localized: "Cellulaire")
        case .wired:
            return "Ethernet"
        case .other:
            return String(localized: "Autre")
        }
    }

    var shareDisplayName: String {
        switch connection {
        case .cellular:
            let technology = cellularTechnology?.displayName
            switch (operatorName, technology) {
            case let (.some(operatorName), .some(technology)):
                return "\(operatorName) \(technology)"
            case let (.some(operatorName), .none):
                return operatorName
            case let (.none, .some(technology)):
                return technology
            case (.none, .none):
                return "Cellulaire"
            }
        default:
            return displayName
        }
    }

    var speedtestConnectionType: String {
        switch connection {
        case .cellular:
            return cellularTechnology?.displayName ?? connection.rawValue
        default:
            return connection.rawValue
        }
    }

    static func map(
        _ snapshot: NetworkPathSnapshot,
        cellularTechnology: CellularRadioTechnology? = nil,
        operatorName: String? = nil,
        operatorMcc: Int? = nil,
        operatorMnc: Int? = nil,
        simPlmn: String? = nil
    ) -> NetworkPathStatus {
        let connection: NetworkConnectionKind
        if snapshot.usesCellular {
            connection = .cellular
        } else if snapshot.usesWiFi {
            connection = .wifi
        } else if snapshot.usesWired {
            connection = .wired
        } else {
            connection = .other
        }
        let activeCellularTechnology = connection == .cellular ? cellularTechnology : nil
        let activeOperatorName = connection == .cellular ? operatorName : nil
        let activeMcc = connection == .cellular ? operatorMcc : nil
        let activeMnc = connection == .cellular ? operatorMnc : nil
        let activeSimPlmn = connection == .cellular ? simPlmn : nil
        return NetworkPathStatus(
            connection: connection,
            cellularTechnology: activeCellularTechnology,
            operatorName: activeOperatorName,
            operatorMcc: activeMcc,
            operatorMnc: activeMnc,
            simPlmn: activeSimPlmn,
            isExpensive: snapshot.isExpensive,
            isConstrained: snapshot.isConstrained
        )
    }
}

/// Dernier état cellulaire vu au moment où TOUT réseau a disparu : c'est ce que
/// « Plus de réseau depuis 12 min, dernière vue 4G » raconte dans une panne.
struct CellularServiceLoss: Equatable, Sendable {
    let technology: CellularRadioTechnology
    let operatorName: String?
    let operatorMcc: Int?
    let operatorMnc: Int?
    let lostAt: Date
}

extension Notification.Name {
    /// Retour d'un chemin réseau exploitable après une coupure.
    static let sqNetworkRestored = Notification.Name("sqNetworkRestored")
}

@MainActor
final class NetworkPathMonitor: NSObject, ObservableObject, CTTelephonyNetworkInfoDelegate {
    @Published private(set) var status: NetworkPathStatus = .unknown
    /// `false` quand aucun chemin réseau n'est exploitable (mode avion, perte de
    /// connexion). Pilote la bannière hors-ligne globale.
    @Published private(set) var isOnline = true
    /// Perte du réseau cellulaire observée par CE processus, effacée au retour d'un chemin :
    /// tant qu'elle existe, l'appareil est resté hors ligne depuis `lostAt`.
    private(set) var lastCellularLoss: CellularServiceLoss?
    /// iOS refuse les données cellulaires À CETTE APP (Réglages > Données cellulaires) :
    /// hors ligne ne dit alors rien du réseau lui-même.
    private(set) var isCellularDataDeniedForApp = false
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "SignalQuest.NetworkPathMonitor")
    private let telephony = CTTelephonyNetworkInfo()
    private var latestPathSnapshot: NetworkPathSnapshot = .unknown
    private var radioObserver: NSObjectProtocol?
    private var isStarted = false
    private static let logger = Logger(subsystem: "fr.signalquest.ios", category: "NetworkPath")

    override init() {
        super.init()
        telephony.delegate = self
    }

    func start() {
        guard !isStarted else {
            refreshStatus()
            return
        }
        isStarted = true
        telephony.delegate = self
        radioObserver = NotificationCenter.default.addObserver(
            forName: .CTServiceRadioAccessTechnologyDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshStatus()
            }
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let snapshot = NetworkPathSnapshot(path: path)
            let satisfied = path.status == .satisfied
            let cellularDenied = !satisfied && path.unsatisfiedReason == .cellularDenied
            Task { @MainActor in
                guard let self else { return }
                self.recordCellularLoss(satisfied: satisfied, cellularDenied: cellularDenied)
                self.latestPathSnapshot = snapshot
                // `@Published` émet à CHAQUE assignation, égalité ou non. Cet
                // objet est injecté en `@EnvironmentObject` à la racine : une
                // émission inutile réinvalide tout l'arbre de vues qui l'observe.
                if self.isOnline != satisfied {
                    self.isOnline = satisfied
                    // Les écrans restés sur « Hors ligne » se rechargent seuls.
                    if satisfied { NotificationCenter.default.post(name: .sqNetworkRestored, object: nil) }
                }
                self.refreshStatus()
            }
        }
        monitor.start(queue: queue)
        refreshStatus()
    }

    func stop() {
        if let radioObserver {
            NotificationCenter.default.removeObserver(radioObserver)
            self.radioObserver = nil
        }
        telephony.delegate = nil
        monitor.cancel()
        isStarted = false
    }

    nonisolated func dataServiceIdentifierDidChange(_ identifier: String) {
        Task { @MainActor [weak self] in
            self?.refreshStatus()
        }
    }

    /// Photographie le cellulaire au moment où il disparaît, AVANT que `refreshStatus()`
    /// n'efface techno et opérateur d'un chemin devenu indisponible.
    private func recordCellularLoss(satisfied: Bool, cellularDenied: Bool) {
        isCellularDataDeniedForApp = cellularDenied
        if satisfied {
            lastCellularLoss = nil
        } else if lastCellularLoss == nil, status.connection == .cellular,
                  let technology = status.cellularTechnology {
            lastCellularLoss = CellularServiceLoss(
                technology: technology,
                operatorName: status.operatorName,
                operatorMcc: status.operatorMcc,
                operatorMnc: status.operatorMnc,
                lostAt: Date()
            )
        }
    }

    /// Force une relecture immédiate de l'opérateur/techno. Utile juste avant un
    /// speedtest pour repartir d'une lecture fraîche de CoreTelephony plutôt que
    /// du dernier statut publié.
    func refreshNow() {
        refreshStatus()
    }

    /// MCC/MNC de la SIM lus DIRECTEMENT (CoreTelephony), indépendamment du chemin
    /// réseau actif. Utile pour cibler l'opérateur de la SIM même quand l'app est
    /// sur WiFi (le `status` ne porte le PLMN que si le chemin actif est cellulaire).
    /// Peut être (nil, nil) si iOS masque le code réseau (16.4+).
    func simPLMN() -> (mcc: Int?, mnc: Int?, plmn: String?) {
        currentCellularPLMN()
    }

    private func refreshStatus() {
        if latestPathSnapshot.usesCellular { logCarrierDiagnosticsIfNeeded() }
        let cellularTechnology = latestPathSnapshot.usesCellular ? currentCellularTechnology() : nil
        let operatorName = latestPathSnapshot.usesCellular ? currentCarrierName() : nil
        let plmn: (mcc: Int?, mnc: Int?, plmn: String?) = latestPathSnapshot.usesCellular
            ? currentCellularPLMN()
            : (mcc: nil, mnc: nil, plmn: nil)
        let measured = NetworkPathStatus.map(
            latestPathSnapshot,
            cellularTechnology: cellularTechnology,
            operatorName: operatorName,
            operatorMcc: plmn.mcc,
            operatorMnc: plmn.mnc,
            simPlmn: plmn.plmn
        )
        // Démo : le réseau simulé, sauf hors connexion, qui reste dit tel quel.
        let next = AppEnvironment.usesDemoData && isOnline ? NetworkPathStatus.demoCellular : measured
        // `refreshStatus()` est appelé à chaque notification radio
        // (`CTServiceRadioAccessTechnologyDidChange`), très fréquente en
        // mobilité — c'est-à-dire précisément pendant un drive test. Sans cette
        // comparaison, chaque transition cellulaire réinvalidait tout l'arbre
        // SwiftUI observant ce moniteur. `NetworkPathStatus` est `Equatable`,
        // la comparaison est gratuite.
        if next != status { status = next }
    }

    private func currentCellularTechnology() -> CellularRadioTechnology? {
        Self.activeServiceValue(in: telephony.serviceCurrentRadioAccessTechnology,
                                dataServiceIdentifier: telephony.dataServiceIdentifier) {
            CellularRadioTechnology.map($0)
        }
    }

    private func currentCarrierName() -> String? {
        Self.activeServiceValue(in: telephony.serviceSubscriberCellularProviders,
                                dataServiceIdentifier: telephony.dataServiceIdentifier) {
            Self.normalizedCarrierName($0.carrierName)
        }
    }

    nonisolated static func activeServiceValue<Raw, Value>(
        in services: [String: Raw]?, dataServiceIdentifier: String?,
        transform: (Raw) -> Value?
    ) -> Value? {
        guard let services else { return nil }
        // CoreTelephony identifies the data line explicitly. Missing/unexposed
        // metadata for that line must not be replaced with another SIM's data.
        if let identifier = dataServiceIdentifier, !identifier.isEmpty {
            return services[identifier].flatMap(transform)
        }
        guard services.count == 1, let only = services.values.first else { return nil }
        return transform(only)
    }

    /// Diagnostic (debug uniquement) : trace les valeurs BRUTES renvoyées par
    /// l'API dépréciée CoreTelephony pour chaque service SIM. Permet de constater
    /// sur l'appareil si `carrierName`/MCC/MNC remontent un vrai opérateur ou le
    /// placeholder « -- » / 65535 introduit par iOS 16.4+. Rien n'est loggé hors
    /// du flag `debugLogsEnabled`.
    private func logCarrierDiagnosticsIfNeeded() {
        #if DEBUG
        let dataService = telephony.dataServiceIdentifier ?? "nil"
        guard let providers = telephony.serviceSubscriberCellularProviders, !providers.isEmpty else {
            Self.logger.notice("SQ_CARRIER providers=nil/empty dataService=\(dataService, privacy: .public)")
            return
        }
        for (serviceId, carrier) in providers {
            Self.logger.notice("SQ_CARRIER service=\(serviceId, privacy: .public) name=\(carrier.carrierName ?? "nil", privacy: .public) mcc=\(carrier.mobileCountryCode ?? "nil", privacy: .public) mnc=\(carrier.mobileNetworkCode ?? "nil", privacy: .public) iso=\(carrier.isoCountryCode ?? "nil", privacy: .public) dataService=\(dataService, privacy: .public)")
        }
        #endif
    }

    private func currentCellularPLMN() -> (mcc: Int?, mnc: Int?, plmn: String?) {
        guard let provider = currentCellularProvider(),
              let plmn = Self.plmn(from: provider) else {
            return (nil, nil, nil)
        }
        return plmn
    }

    private func currentCellularProvider() -> CTCarrier? {
        Self.activeServiceValue(in: telephony.serviceSubscriberCellularProviders,
                                dataServiceIdentifier: telephony.dataServiceIdentifier) { $0 }
    }

    private static func normalizedCarrierName(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw != "--" else {
            return nil
        }
        return raw
    }

    private static func plmn(from provider: CTCarrier) -> (mcc: Int?, mnc: Int?, plmn: String?)? {
        let rawMcc = normalizedPLMNComponent(provider.mobileCountryCode, lengths: [3], allowZero: false)
        let rawMnc = normalizedPLMNComponent(provider.mobileNetworkCode, lengths: [2, 3], allowZero: true)
        let mcc = rawMcc.flatMap(Int.init)
            ?? parsePLMNComponent(provider.mobileCountryCode, allowZero: false)
        let mnc = rawMnc.flatMap(Int.init)
            ?? parsePLMNComponent(provider.mobileNetworkCode, allowZero: true)
        guard mcc != nil || mnc != nil else { return nil }
        let exactPlmn = rawMcc.flatMap { mcc in rawMnc.map { mnc in mcc + mnc } }
        return (mcc, mnc, exactPlmn)
    }

    private static func normalizedPLMNComponent(
        _ value: String?,
        lengths: Set<Int>,
        allowZero: Bool
    ) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              lengths.contains(raw.count),
              raw != "--",
              raw.allSatisfy(\.isNumber),
              let parsed = Int(raw),
              parsed != 65535,
              allowZero ? parsed >= 0 : parsed > 0 else {
            return nil
        }
        return raw
    }

    private static func parsePLMNComponent(_ value: String?, allowZero: Bool) -> Int? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw != "--",
              raw.allSatisfy(\.isNumber),
              let parsed = Int(raw),
              // 65535 (0xFFFF) est le placeholder renvoyé par iOS 16+ quand le code
              // réseau n'est plus exposé : on ne le propage pas comme MCC/MNC réel.
              parsed != 65535,
              allowZero ? parsed >= 0 : parsed > 0 else {
            return nil
        }
        return parsed
    }
}

extension NetworkConnectionKind {
    func isWiFiCellularBoundaryChange(to newConnection: NetworkConnectionKind) -> Bool {
        switch (self, newConnection) {
        case (.wifi, .cellular), (.cellular, .wifi):
            return true
        default:
            return false
        }
    }
}

extension NetworkPathStatus {
    /// Copie avec `operatorName` rempli par `fallback` quand l'API device
    /// (CoreTelephony) n'a rien renvoyé. Sert à injecter l'opérateur résolu par IP
    /// (backend) dans le résultat sans modifier le protocole du service.
    func merging(operatorName fallback: String?) -> NetworkPathStatus {
        guard operatorName == nil,
              let fallback = fallback?.trimmingCharacters(in: .whitespacesAndNewlines),
              !fallback.isEmpty else {
            return self
        }
        return NetworkPathStatus(
            connection: connection,
            cellularTechnology: cellularTechnology,
            operatorName: fallback,
            operatorMcc: operatorMcc,
            operatorMnc: operatorMnc,
            simPlmn: simPlmn,
            isExpensive: isExpensive,
            isConstrained: isConstrained
        )
    }
}

/// Détecte un tunnel VPN / relais actif sur l'appareil.
///
/// Sur iOS, l'unique signal client fiable est la présence d'interfaces réseau
/// « scoped » VPN (tap/tun/ppp/ipsec/utun) exposées par
/// `CFNetworkCopySystemProxySettings`. On ne peut **pas** récupérer l'IP publique
/// réelle derrière un VPN : le serveur ne voit que l'IP de sortie du tunnel, et
/// l'app elle-même ne voit que son IP locale (privée). Ce drapeau sert donc à NE
/// PAS faire confiance à la résolution opérateur par IP (l'IP refléterait le VPN,
/// pas le réseau réel) ; l'app retombe alors sur l'opérateur lu par CoreTelephony
/// ou sur la techno seule.
enum VPNDetector {
    private static let vpnInterfacePrefixes = ["tap", "tun", "ppp", "ipsec", "utun"]

    static func isActive() -> Bool {
        guard let proxies = CFNetworkCopySystemProxySettings()?.takeRetainedValue() else { return false }
        let settings = proxies as NSDictionary
        guard let scoped = settings["__SCOPED__"] as? [String: Any] else { return false }
        return scoped.keys.contains { interface in
            vpnInterfacePrefixes.contains { interface.hasPrefix($0) }
        }
    }
}

/// Opérateur résolu côté backend à partir de l'IP publique (lookup ASN), réponse
/// de `GET /api/speedtest/operator`. Champs nuls si inconnu / sous VPN / base ASN
/// absente.
struct DetectedOperator: Decodable, Equatable, Sendable {
    let operatorKey: String?
    let label: String?
    let shortLabel: String?
    let color: String?
    let viaVpn: Bool?
    /// AIRMOB-1 (20/11) : MVNO multi-réseaux qui sort par ses propres AS (Airmob).
    /// Son IP dit la marque, jamais le réseau : `networkKnown` reste faux.
    var mvnoKey: String? = nil
    var mvnoLabel: String? = nil
    var networkKnown: Bool? = nil

    /// La marque seule d'un MVNO sans réseau attribué (« Airmob »), pour l'affichage.
    /// Jamais un opérateur : ni clé, ni couleur, ni `networkOperatorName`, que l'envoi
    /// transmet comme `mobileOperator` et que le serveur rattacherait à l'hôte du registre.
    var brandWithoutNetwork: String? {
        guard viaVpn != true, operatorKey == nil, networkKnown != true,
              let label = mvnoLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty
        else { return nil }
        return label
    }
}

protocol NetworkOperatorServicing: Sendable {
    /// Résout l'opérateur via l'IP publique (ASN) côté backend. `viaVpn` = état du
    /// tunnel détecté sur l'appareil : sous VPN le backend renvoie un opérateur nul
    /// (l'IP refléterait le VPN). Renvoie `nil` en cas d'échec réseau.
    func resolve(viaVpn: Bool) async -> DetectedOperator?
}

final class NetworkOperatorService: NetworkOperatorServicing {
    private let api: APIClient

    init(api: APIClient) {
        self.api = api
    }

    func resolve(viaVpn: Bool) async -> DetectedOperator? {
        let endpoint = APIEndpoint(
            path: "/api/speedtest/operator",
            query: [URLQueryItem(name: "vpn", value: viaVpn ? "1" : "0")],
            // Sans cookie, comme les tuiles : les lectures de carte restent
            // anonymes (décision du 06/10) ; le serveur compte alors par IP.
            authenticated: false
        )
        return try? await api.request(endpoint, as: DetectedOperator.self)
    }
}
