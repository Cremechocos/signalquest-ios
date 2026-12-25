import SwiftUI
import CoreLocation
import Combine
import os
import UserNotifications

/// Point speedtest géolocalisé affiché sur la mini-carte Drive Test : coloré par
/// débit, tappable → ouvre la feuille de détails. Porte le résultat complet.
struct DriveSpeedtestPoint: Identifiable, Equatable {
    let id: UUID
    let coordinate: CLLocationCoordinate2D
    let result: SpeedtestRunResult

    init?(result: SpeedtestRunResult) {
        guard let measuredCoordinate = result.coordinate else { return nil }
        id = result.id
        coordinate = CLLocationCoordinate2D(
            latitude: measuredCoordinate.latitude,
            longitude: measuredCoordinate.longitude
        )
        self.result = result
    }

    static func == (lhs: DriveSpeedtestPoint, rhs: DriveSpeedtestPoint) -> Bool {
        lhs.id == rhs.id &&
        lhs.coordinate.latitude == rhs.coordinate.latitude &&
        lhs.coordinate.longitude == rhs.coordinate.longitude
    }
}

/// Mode Drive Test : enchaîne des speedtests en continu (rafale illimitée) tout en
/// suivant la position, en affichant les antennes proches sur une carte et en
/// indiquant si l'on est « dans le secteur » de l'antenne la plus proche. Réutilise
/// le moteur speedtest, le suivi de localisation continu et la géométrie de secteur.
@MainActor
final class DriveTestViewModel: ObservableObject {
    nonisolated private static let log = Logger(subsystem: "fr.signalquest.ios", category: "DriveTest")
    // Session speedtest continue.
    @Published private(set) var isRunning = false
    @Published private(set) var testCount = 0
    @Published private(set) var summary: SpeedtestBurstSummary?
    @Published private(set) var lastResult: SpeedtestRunResult?
    @Published private(set) var statusLabel = String(localized: "Prêt")
    @Published private(set) var errorMessage: String?
    /// Vrai quand la localisation est refusée/restreinte : le Drive Test ne peut
    /// placer les speedtests sur le trajet. La vue propose alors les Réglages.
    @Published private(set) var locationDenied = false

    // Carte / secteur.
    @Published private(set) var antennas: [AntennaSite] = []
    @Published private(set) var trace: [CLLocationCoordinate2D] = []
    @Published private(set) var userLocation: CLLocationCoordinate2D?
    @Published private(set) var nearestSite: AntennaSite?
    @Published private(set) var nearestDistanceMeters: Double?
    @Published private(set) var inSector = false
    @Published private(set) var sectorOffsetDegrees: Double?

    // Progression live du test en cours (readout du panneau + Live Activity).
    @Published private(set) var liveMbps: Double = 0
    @Published private(set) var livePhase: SpeedtestPhase = .idle
    // Valeurs du test courant : se remplissent en live, RESTENT affichées après le
    // test, et ne se réinitialisent qu'au démarrage du test suivant.
    @Published private(set) var livePing: Double?
    private var latestProgress = SpeedtestLiveProgress(phase: .idle)
    var liveNotice: String? { livePhase == .idle ? nil : latestProgress.notice }
    @Published private(set) var liveDownload: Double = 0
    @Published private(set) var liveUpload: Double = 0

    /// Libellé de l'opérateur de la SIM dont on affiche les antennes (ex « Orange »),
    /// ou nil si indéterminable (WiFi / VPN) → on retombe sur tous les opérateurs.
    @Published private(set) var simOperatorLabel: String?
    enum OperatorSource { case sim, internetAccess }
    @Published private(set) var operatorSource: OperatorSource?

    /// VPN actif : sous tunnel, l'opérateur réel n'est pas détectable et les tests
    /// ne sont pas publiés sur la carte. Pilote la bannière d'avertissement.
    @Published private(set) var isVPNActive = false

    /// Octets consommés par les speedtests de la session. Affiché en direct : un
    /// Drive Test peut engloutir plusieurs gigaoctets, et l'utilisateur ne pouvait
    /// pas le savoir avant de recevoir sa facture.
    @Published private(set) var sessionBytes: Int = 0
    /// Valeur du compteur global au démarrage de la session. `sessionBytes` en est
    /// l'écart, ce qui évite de remettre à zéro un compteur partagé par tous les modes.
    private var dataMeterBaseline: Int = 0
    /// Volume de chaque test de la session, pour estimer le suivant (plafond strict).
    private var testByteSamples: [Int] = []
    /// Session arrêtée parce que le plafond de données a été atteint — état
    /// distinct d'un arrêt manuel, pour l'expliquer plutôt que de s'interrompre.
    @Published private(set) var stoppedByDataCap = false
    /// Distance parcourue depuis le début (mètres), calculée sur la trace réelle.
    @Published private(set) var distanceMeters: Double = 0

    /// Bilan de la dernière session, affiché à l'arrêt puis à chaque retour sur
    /// l'écran : conservé sur l'appareil, par compte (MES-14). Valeurs brutes :
    /// le texte suit la langue du moment.
    struct SessionRecap: Codable, Equatable {
        let endedAt: Date
        let distanceMeters: Double
        let testCount: Int
        let bytes: Int
        let stoppedByDataCap: Bool
        let vpnActive: Bool
        /// Pour la carte de partage (plan 3, vague 1). Optionnels : un résumé
        /// enregistré avant eux se relit sans eux. Aucune position ici.
        var startedAt: Date? = nil
        var averageDownloadMbps: Double? = nil
        var maxDownloadMbps: Double? = nil
        var operatorLabel: String? = nil
        /// Tests mesurés sous VPN, donc non publiés sur la carte. `nil` : résumé enregistré avant ce compteur.
        var vpnTestCount: Int? = nil

        var summaryLine: String {
            [String(localized: "\(SQUnits.distance(meters: distanceMeters)) parcourus"),
             String(localized: "\(testCount) test"),
             String(localized: "\(DriveTestViewModel.formattedBytes(bytes)) de données")]
                .joined(separator: " · ")
        }

        /// Un trajet sans test ni distance n'a rien à raconter.
        var isWorthKeeping: Bool { testCount > 0 || distanceMeters >= 50 }

        /// Réserves éventuelles : plafond atteint, VPN. Les deux se disent si elles s'appliquent.
        var caveat: String? {
            var lines: [String] = []
            if stoppedByDataCap { lines.append(String(localized: "Arrêt automatique : plafond de données atteint.")) }
            if let count = vpnTestCount {
                if count > 0 { lines.append(String(localized: "VPN actif pendant \(count) tests : non publiés sur la carte.")) }
            } else if vpnActive {
                lines.append(String(localized: "VPN détecté pendant le trajet : certains tests n'ont pas été publiés sur la carte."))
            }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }

        private static var storageKey: String { "drive_test_last_recap.\(LocalAccountScope.storageNamespace)" }

        static func load(defaults: UserDefaults = .standard) -> SessionRecap? {
            defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode(SessionRecap.self, from: $0) }
        }

        func save(defaults: UserDefaults = .standard) {
            if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.storageKey) }
        }
    }

    @Published private(set) var lastSessionRecap: SessionRecap?
    /// Tracé du dernier trajet, pour sa carte de partage : en mémoire
    /// seulement, jamais écrit sur le disque avec le résumé.
    @Published private(set) var lastSessionTrace: DriveShareTrace?
    private var sessionStartedAt: Date?
    /// Début de la session en cours, pour la durée affichée en haut de la carte.
    var sessionStartDate: Date? { isRunning ? sessionStartedAt : nil }
    /// Un VPN a été vu à un moment de la session : le bilan ne doit pas dépendre
    /// de l'état au moment de l'arrêt.
    private var vpnSeenDuringSession = false
    /// Tests de la session dont la publication sur la carte a été refusée à cause du VPN.
    private var vpnTestCount = 0
    /// Trajet en cours pour « Mes trajets » (MES-14) : son id, les ids locaux de
    /// ses speedtests et le réseau vu à chaque test (nil quand il n'était pas connu).
    private var tripId: String?
    private var tripSpeedtestIds: [UUID] = []
    private var tripNetworks: [String?] = []
    /// Brouillon du trajet sur disque (TRJ-1) : dernier envoi et numéro d'écriture.
    private var lastCheckpointAt: Date = .distantPast
    private var checkpointRevision = 0
    private static let checkpointInterval: TimeInterval = 30

    /// Opérateurs du marché courant : alimente la palette de couleurs des marqueurs.
    @Published private(set) var availableOperators: [MarketRegistryOperator] = []

    var nearestSiteId: String? { nearestSite?.id }
    /// Marché / opérateur pour la feuille de détails antenne (opérateur de la SIM si résolu).
    var antennaDetailMarket: String { resolvedSim?.market ?? MapMarketStore.lastMarket() ?? MapMarketStore.localeMarketCode() }
    var antennaDetailOperator: String { displayedOperatorKey ?? "ALL" }

    /// Information issue de la SIM ou de l'accès Internet, avec sa source.
    /// Un filtre de carte ou un pays GPS ne constitue jamais une détection réseau.
    var displayedOperatorKey: String? { resolvedSim?.operatorKey }

    /// Libellé court de l'opérateur affiché, ou nil si indéterminé (→ feedback UI).
    var displayedOperatorLabel: String? {
        guard let key = displayedOperatorKey else { return nil }
        return marketEntry?.operatorEntry(forKey: key)?.shortLabel ?? simOperatorLabel ?? key
    }

    /// Couleur d'un opérateur (registre, repli sur la palette SQBrand).
    func operatorColor(_ key: String?) -> Color {
        marketEntry?.operatorColor(forKey: key) ?? SQBrand.operatorColor(key)
    }

    /// Préfixe « Opérateur · » pour les libellés de la Live Activity (F2) — vide
    /// tant que l'opérateur n'est pas résolu (WiFi/VPN au démarrage).
    private var liveOperatorPrefix: String {
        displayedOperatorLabel.map { "\($0) · " } ?? ""
    }

    private let services: AppServices
    private var sessionTask: Task<Void, Never>?
    private var measurementRunID = UUID()
    // Une pause annule la tentative mais conserve le groupe du trajet.
    private var activeAttempt: UUID?

    nonisolated static func acceptsResult(_ attempt: UUID, active: UUID?) -> Bool {
        !Task.isCancelled && attempt == active
    }
    private var accumulator = ContinuousSessionAccumulator()

    // MARK: Cadence et plafond de données

    /// Distance par défaut entre deux speedtests. La boucle enchaînait auparavant
    /// les tests avec 800 ms de pause : les mesures s'entassaient là où l'on roule
    /// lentement, et la consommation était sans limite. Espacer par la DISTANCE
    /// répartit les mesures dans l'espace, sans remplacer la borne temporelle.
    static let defaultTestIntervalMeters: Double = 500
    /// Plafond par défaut : 5 Go (Mo décimaux, comme le compteur). Au-delà, la
    /// session s'arrête proprement et le dit — jamais en silence.
    static let defaultDataCapMegabytes = 5_000

    /// L'ancien défaut 5 120 Mo s'affichait « 5,12 Go » : ramené aux 5 Go annoncés,
    /// sinon le choix enregistré ne correspond plus à aucune option.
    static func migrateLegacyDataCap(_ defaults: UserDefaults = .standard) {
        if defaults.object(forKey: "speedtest_drive_data_cap_mb") as? Int == 5_120 {
            defaults.set(defaultDataCapMegabytes, forKey: "speedtest_drive_data_cap_mb")
        }
    }

    private var testIntervalMeters: Double {
        let stored = UserDefaults.standard.object(forKey: "speedtest_drive_interval_meters") as? Int
        return Double(min(max(stored ?? Int(Self.defaultTestIntervalMeters), 100), 5_000))
    }

    /// `nil` = illimité (valeur 0 dans les réglages).
    private var dataCapBytes: Int? {
        let stored = UserDefaults.standard.object(forKey: "speedtest_drive_data_cap_mb") as? Int
            ?? Self.defaultDataCapMegabytes
        return stored <= 0 ? nil : stored * 1_000_000
    }

    /// Position du dernier speedtest — origine de la distance à parcourir avant le
    /// suivant.
    private var lastTestCoordinate: CLLocationCoordinate2D?
    /// Dernière position reçue pendant le trajet, même ancienne : à l'arrêt, le
    /// suivi (filtre de 8 m) n'en livre plus, et c'est bien la position courante.
    private var latestTripFix: CLLocation?
    /// Mesure de l'immobilité qui déclenche la pause automatique (MES-03).
    private var stationaryAnchor = DriveTestCadence.StationaryAnchor()
    /// Session en pause parce que l'appareil ne bouge plus.
    @Published private(set) var isPausedStationary = false
    /// Session en pause parce que plusieurs tests de suite n'ont pas eu de position valable (TRJ-4).
    @Published private(set) var isPausedNoGPS = false
    private var testsWithoutFix = 0
    /// Tri des positions du trajet : imprécises et sauts impossibles n'entrent pas dans la distance (TRJ-3).
    private var tripFixFilter = DriveTripFixFilter()
    /// Un trajet vient de se terminer et son bilan n'a pas encore été montré (AG4-2).
    @Published private(set) var finishedTripUnseen = false
    /// Batterie faible pendant le trajet (TRJ-8) : l'avis du moment, et l'événement pour CarPlay.
    @Published private(set) var batteryWarning: String?
    @Published private(set) var batteryEvent: DriveTestBatteryEvent?
    private var batteryWatch: DriveTestBatteryWatch?
    private var batteryObservers: [NSObjectProtocol] = []
    /// Veille de l'arrêt automatique d'un trajet oublié à l'arrêt (AG5-1).
    private var idleWatchTask: Task<Void, Never>?
    /// Dernier rappel de l'activité en direct entre deux tests ; toutes les 2 minutes, loin des 5
    /// minutes au bout desquelles elle se dit interrompue.
    private var lastIdleBeatAt: Date = .distantPast
    private static let idleBeatSeconds: TimeInterval = 120
    /// Dernière publication des valeurs en direct (MES-07).
    private var lastLiveReadoutAt: Date = .distantPast
    /// Dernier résumé écrit pour le widget (MES-28).
    private var lastGlance: (content: String, at: Date)?
    /// L'utilisateur a demandé un test tout de suite (arrêt volontaire, bouchon) :
    /// sans cette échappatoire, une cadence à la distance ne teste jamais à l'arrêt.
    private var manualTestRequested = false
    private var lastFetchCenter: CLLocationCoordinate2D?
    private var lastFetchOperator: String?
    private var antennaFetchInFlight = false
    private let traceCap = 600
    /// Points speedtest géolocalisés (carte Drive Test) — colorés par débit, tappables.
    @Published private(set) var speedtestTrail: [DriveSpeedtestPoint] = []
    /// Session en pause car le téléphone est en WiFi (réseau non représentatif du
    /// mobile) : reprise automatique au retour en cellulaire / zone réelle.
    @Published private(set) var isPausedForWiFi = false
    /// Opérateur de la SIM active résolu une fois (MCC→marché, operatorKey via IP/ASN
    /// ou MNC). Drive test = cellulaire : on n'affiche que SES antennes.
    private var resolvedSim: (market: String, operatorKey: String)?
    private struct OperatorNetworkContext: Equatable {
        let connection: NetworkConnectionKind
        let viaVPN: Bool
    }
    private var operatorNetworkContext: OperatorNetworkContext?
    private var operatorContextEpoch = 0
    private var simResolveInFlight = false
    /// Back-off de la résolution d'opérateur : instant du dernier échec et nombre
    /// d'échecs consécutifs. Sans cela, un marché non résolvable relançait une
    /// requête réseau à CHAQUE point GPS.
    private var lastSimResolveFailureAt: Date?
    private var simResolveFailures = 0
    /// Vrai quand la résolution a échoué assez de fois pour qu'on cesse de dire
    /// « détection en cours » : à un moment, il faut annoncer le résultat.
    var operatorDetectionGaveUp: Bool { resolvedSim == nil && simResolveFailures >= 2 }
    /// Dernier PLMN (MCC/MNC) vu sur la SIM : un changement en cours de session
    /// (échange SIM/eSIM) re-résout l'opérateur SANS arrêter la session (point 5).
    private var lastSimPLMN: (mcc: Int?, mnc: Int?)?
    /// Abonnement au type de connexion (pause auto en WiFi / reprise en cellulaire).
    private var pathCancellable: AnyCancellable?
    /// Jeton possédé par ce view model : les autres consommateurs GPS ne peuvent
    /// ni écraser le Drive Test, ni interrompre sa réception de positions.
    private var locationObserverToken: UUID?
    /// Attend l'accès à la position pour s'abonner (MES-10).
    private var authorizationCancellable: AnyCancellable?
    /// Trajet lancé depuis CarPlay (lot 4, choix d'Alexandre du 13/11) : il
    /// n'appartient pas à l'écran iPhone. Il s'arrête sur « Arrêter » ou au
    /// débranchement du véhicule, pas en quittant l'écran Drive Test.
    @Published private(set) var startedFromCarPlay = false
    /// Entrée de marché courante (couleurs + libellés d'opérateur du sélecteur).
    private var marketEntry: MarketRegistryEntry?
    // Mêmes mécanismes que le speedtest normal : Live Activity + assertion
    // d'arrière-plan pour enchaîner les tests écran verrouillé.
    private let liveActivity = SpeedtestLiveActivityController()
    private var background = BackgroundTaskScope()

    init(services: AppServices) {
        self.services = services
        tripDeletedObserver = NotificationCenter.default.addObserver(
            forName: .sqTripDeleted, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.forgetDeletedTrip() } }
        #if DEBUG
        if AppEnvironment.usesDemoData { applyDemoTrip() }
        #endif
    }

    private var tripDeletedObserver: NSObjectProtocol?

    /// Le récap enregistré vient d'être effacé avec son trajet : la copie en mémoire aussi (TRB-6).
    private func forgetDeletedTrip() {
        guard !isRunning, lastSessionRecap != nil, SessionRecap.load() == nil else { return }
        lastSessionRecap = nil
        lastSessionTrace = nil
    }

    #if DEBUG
    /// Mode démo (tours de captures, tests d'interface) : un trajet terminé à
    /// Lyon, pour lire la carte, le dernier trajet et la fiche d'un point sans
    /// lancer de mesure. Rien n'est enregistré.
    private func applyDemoTrip() {
        let stops: [(lat: Double, lon: Double, down: Double, up: Double, ping: Double, tech: CellularRadioTechnology)] = [
            (45.7578, 4.8320, 412.6, 58.3, 21, .fiveGNSA),
            (45.7640, 4.8430, 96.4, 22.1, 34, .fourG),
            (45.7702, 4.8519, 18.7, 6.4, 52, .fourG)
        ]
        let now = Date()
        var demoTrace: [CLLocationCoordinate2D] = []
        for (from, to) in zip(stops, stops.dropFirst()) {
            for step in 0..<10 {
                let t = Double(step) / 10
                demoTrace.append(CLLocationCoordinate2D(latitude: from.lat + (to.lat - from.lat) * t,
                                                        longitude: from.lon + (to.lon - from.lon) * t))
            }
        }
        if let last = stops.last { demoTrace.append(CLLocationCoordinate2D(latitude: last.lat, longitude: last.lon)) }
        trace = demoTrace
        speedtestTrail = stops.enumerated().compactMap { index, stop in
            let measuredAt = now.addingTimeInterval(Double(index - stops.count) * 240 - 3_600)
            return DriveSpeedtestPoint(result: SpeedtestRunResult(
                label: "Démo Drive Test",
                downloadMbps: stop.down, downloadAverageMbps: stop.down, downloadMaxMbps: stop.down * 1.18,
                uploadMbps: stop.up, uploadAverageMbps: stop.up, uploadMaxMbps: stop.up * 1.1,
                pingMs: stop.ping, pingMinMs: stop.ping - 4, pingMaxMs: stop.ping + 9, jitterMs: 2.4,
                durationSeconds: 10, connectionType: .cellular, cellularTechnology: stop.tech,
                networkOperatorName: "Orange", marketCode: "FR", operatorKey: "orange", city: "Lyon",
                coordinate: Coordinates(latitude: stop.lat, longitude: stop.lon, accuracy: 8, observedAt: measuredAt),
                serverName: "Lyon", createdAt: measuredAt,
                downloadSeriesMbps: [stop.down * 0.4, stop.down * 0.8, stop.down * 1.1, stop.down, stop.down * 0.97]
            ))
        }
        userLocation = demoTrace[demoTrace.count / 2]
        lastSessionRecap = SessionRecap(endedAt: now.addingTimeInterval(-3_600), distanceMeters: 2_140, testCount: stops.count,
                                        bytes: 612_000_000, stoppedByDataCap: false, vpnActive: false,
                                        startedAt: now.addingTimeInterval(-3_600 - 1_380),
                                        averageDownloadMbps: stops.map(\.down).reduce(0, +) / Double(stops.count),
                                        maxDownloadMbps: stops.map(\.down).max(), operatorLabel: "Orange")
        lastSessionTrace = makeShareTrace()
    }
    #endif

    func onAppear() {
        // Le dernier trajet reste lisible d'une visite à l'autre (MES-14).
        if !isRunning, lastSessionRecap == nil { lastSessionRecap = SessionRecap.load() }
        // Un récap resté en file (hors ligne à l'arrêt) repart vers « Mes trajets ».
        let summaries = services.driveTripSummaries
        Task { await summaries.flush() }
        isVPNActive = VPNDetector.isActive()
        observeOperatorContext(connection: services.networkPath.status.connection, viaVPN: isVPNActive)
        // Pré-remplit le sélecteur d'opérateur sans attendre une position.
        Task { await prepareOperatorSelector() }
        // S'abonner à la position pose la demande système quand l'accès n'a pas
        // encore été choisi : elle partait avant l'explication du Drive Test
        // (MES-10). On s'abonne une fois l'accès accordé, par le préflight de
        // Démarrer ou plus tard dans les Réglages.
        if authorizationCancellable == nil {
            authorizationCancellable = services.location.$authorizationStatus
                .removeDuplicates()
                .sink { [weak self] status in
                    guard status == .authorizedWhenInUse || status == .authorizedAlways else { return }
                    Task { @MainActor in self?.observeLocation() }
                }
        }
        // Position initiale admise (sans déclencher de prompt si pas déjà autorisé).
        // `lastLocation` peut survivre au timer d'expiration ou à une révocation
        // encore non livrée par le delegate : ne pas l'ajouter à la trace.
        guard services.location.authorizationStatus == .authorizedWhenInUse
            || services.location.authorizationStatus == .authorizedAlways else { return }
        observeLocation()
        if let cached = services.location.cachedLocation() { receiveLocation(cached) }
        Task {
            if let loc = await services.location.currentLocation(timeoutSeconds: 5) {
                receiveLocation(loc)
            }
        }
    }

    /// SwiftUI émet `onDisappear` DANS LES DEUX CAS : quand on quitte réellement
    /// l'écran (retour arrière) et quand on change simplement d'onglet. Arrêter
    /// sans distinguer revenait à terminer un trajet parce que l'utilisateur
    /// était allé voir où il en était sur la carte — vérifié par
    /// `DriveTestSessionLifecycleQATests.testSessionSurvivesTabSwitch`.
    ///
    /// `isLeavingScreen` tranche : faux = l'écran est seulement masqué derrière
    /// un autre onglet, la session continue et le callback de position qui
    /// l'alimente reste branché.
    func onDisappear(isLeavingScreen: Bool) {
        guard isLeavingScreen else { return }
        // Un passager qui regarde le trajet lancé en voiture ne doit pas le
        // couper : l'écran se détache, le trajet et sa position continuent.
        if startedFromCarPlay, isRunning {
            authorizationCancellable = nil
            return
        }
        shutDown()
    }

    /// Démarrage depuis CarPlay : aucun écran n'a branché la position du
    /// trajet (c'est `onAppear` qui le fait sur l'iPhone). Sans elle, ni trace
    /// ni distance, et la cadence retomberait sur le seul repli au temps.
    func startFromCarPlay() {
        guard !isRunning else { return }
        start()
        guard isRunning else { return }
        startedFromCarPlay = true
        guard locationObserverToken == nil else { return }
        locationObserverToken = services.location.addLocationObserver { [weak self] location in
            self?.receiveLocation(location)
        }
    }

    /// Sans abonnement à l'autorisation, l'écran a été quitté entre-temps : ne
    /// pas rallumer le GPS (MES-01).
    private func observeLocation() {
        guard locationObserverToken == nil, authorizationCancellable != nil else { return }
        locationObserverToken = services.location.addLocationObserver { [weak self] location in
            self?.receiveLocation(location)
        }
    }

    /// Arrêt complet : trajet, GPS, Live Activity, veille de l'écran. Appelé en
    /// quittant l'écran, et par `AppServices` au changement de compte ou sur une
    /// mise à jour forcée, quand plus aucune interface ne peut le faire (MES-02).
    func shutDown() {
        stop()
        authorizationCancellable = nil
        if let token = locationObserverToken {
            services.location.removeLocationObserver(token)
            locationObserverToken = nil
        }
    }

    func start() {
        guard !isRunning else { return }
        errorMessage = nil
        // Un test lancé depuis la voiture ou l'onglet Tester mesure déjà : deux
        // mesures simultanées se faussent (CAR-05).
        if services.speedtest.isRunning {
            errorMessage = SpeedtestBusyError.alreadyRunning.errorDescription
            return
        }
        // Un test d'expérience occupe déjà le réseau (SPD-3).
        if services.experienceSessionIfCreated?.running == true {
            errorMessage = ExperienceTestsModel.runningMessage
            return
        }
        // Sans position, les speedtests ne peuvent pas être placés sur le trajet.
        // Expliquer le blocage et renvoyer vers les Réglages si l'accès est refusé.
        switch services.location.authorizationStatus {
        case .denied, .restricted:
            locationDenied = true
            statusLabel = String(localized: "Localisation désactivée")
            errorMessage = String(localized: "Le Drive Test a besoin de ta position pour placer les speedtests sur le trajet. Active la localisation dans les Réglages, puis relance.")
            return
        default:
            locationDenied = false
        }
        measurementRunID = UUID()
        // Une nouvelle session doit re-détecter l'accès : même SIM, réseau visité
        // ou VPN peuvent avoir changé pendant que l'écran était fermé.
        operatorNetworkContext = nil
        vpnSeenDuringSession = VPNDetector.isActive()
        observeOperatorContext(connection: services.networkPath.status.connection, viaVPN: vpnSeenDuringSession)
        accumulator = ContinuousSessionAccumulator()
        summary = nil
        testCount = 0
        // Le compteur `SpeedtestDataMeter` est GLOBAL au processus : tous les moteurs
        // l'alimentent, y compris les tests lancés depuis l'onglet Speed. Le remettre à
        // zéro ici effaçait donc le comptage des autres modes. On mémorise plutôt une
        // référence de départ et on mesure l'écart : le plafond porte bien sur CE
        // trajet, sans rien écraser chez les autres.
        dataMeterBaseline = SpeedtestDataMeter.shared.bytes
        sessionBytes = 0
        testByteSamples = []
        stoppedByDataCap = false
        vpnTestCount = 0
        lastSessionRecap = nil
        lastSessionTrace = nil
        sessionStartedAt = Date()
        tripId = DriveTripSummaryDraft.newTripId()
        tripSpeedtestIds = []
        tripNetworks = []
        lastCheckpointAt = .distantPast
        distanceMeters = 0
        lastTestCoordinate = nil
        manualTestRequested = false
        latestTripFix = nil
        stationaryAnchor.reset()
        isPausedStationary = false
        isPausedNoGPS = false
        testsWithoutFix = 0
        tripFixFilter.reset()
        finishedTripUnseen = false
        batteryWarning = nil
        batteryEvent = nil
        trace.removeAll()
        speedtestTrail.removeAll()
        liveMbps = 0
        livePhase = .idle
        isRunning = true
        // En WiFi (réseau non représentatif du mobile), la session démarre EN PAUSE et
        // reprend automatiquement au retour en cellulaire.
        isPausedForWiFi = Self.isWiFiConnection(services.networkPath.status.connection)
        statusLabel = isPausedForWiFi
            ? String(localized: "En pause — Wi-Fi détecté")
            : String(localized: "Démarrage…")
        services.location.startTracking()
        UIApplication.shared.isIdleTimerDisabled = true
        // La Live Activity suit les speedtests du trajet.
        background.begin(name: "drivetest")
        do {
            liveActivity.start(serverName: displayedOperatorLabel ?? "SignalQuest", network: services.networkPath.status.displayName, runIndex: 1, runTotal: 0)
            if !isPausedForWiFi { sessionTask = Task { await runLoop() } }
        }
        observeConnectionForPause()
        startIdleWatch()
        startBatteryWatch()
        // L'utilisateur peut démarrer sans fix GPS récent : la source opérateur
        // doit quand même être re-détectée pour cette nouvelle session.
        Task { await resolveSimOperatorIfNeeded() }
    }

    func stop(endedAt: Date = Date()) {
        activeAttempt = nil
        sessionTask?.cancel()
        sessionTask = nil
        idleWatchTask?.cancel()
        idleWatchTask = nil
        stopBatteryWatch()
        pathCancellable?.cancel()
        pathCancellable = nil
        if isRunning {
            services.location.stopTracking()
            UIApplication.shared.isIdleTimerDisabled = false
            if stoppedByDataCap {
                // L'arrêt au plafond reste lisible sur l'écran verrouillé.
                liveActivity.end(phaseLabel: String(localized: "Plafond de données atteint"), keepsVisible: true)
            } else {
                liveActivity.cancel()
            }
            background.end()
            statusLabel = String(localized: "Arrêté")
            let recap = makeSessionRecap(endedAt: endedAt)
            if recap.isWorthKeeping {
                recap.save()
                lastSessionRecap = recap
                lastSessionTrace = makeShareTrace()
                // L'écran montre le bilan même s'il n'était pas là à l'arrêt (AG4-2).
                finishedTripUnseen = true
                sendTripSummary(recap)
            } else {
                // Trajet vide (arrêt aussitôt, pause Wi-Fi) : il n'efface pas le
                // dernier vrai trajet, qui reste affiché.
                lastSessionRecap = SessionRecap.load()
                discardTripCheckpoint()
            }
            // Draine la file des speedtests en attente (sinon rejeu uniquement à la
            // prochaine visite de l'onglet Speed) : un échec réseau/auth n'est plus perdu.
            Task { await services.speedtest.retryPendingSaves() }
        }
        isRunning = false
        isPausedForWiFi = false
        isPausedStationary = false
        isPausedNoGPS = false
        batteryWarning = nil
        liveMbps = 0
        livePhase = .idle
        // Trajet de la voiture sans écran iPhone ouvert : sa position s'arrête
        // avec lui (MES-01), sinon le GPS resterait allumé sans raison.
        if startedFromCarPlay {
            startedFromCarPlay = false
            if authorizationCancellable == nil, let token = locationObserverToken {
                services.location.removeLocationObserver(token)
                locationObserverToken = nil
            }
        }
    }

    // MARK: Pause auto en WiFi / reprise en cellulaire

    private static func isWiFiConnection(_ connection: NetworkConnectionKind) -> Bool {
        connection == .wifi || connection == .wired
    }

    /// Observe le type de connexion : en WiFi, la session se met en pause (réseau non
    /// représentatif du mobile) ; elle reprend dès le retour en cellulaire / zone réelle.
    /// Une vraie zone blanche (`.other`) n'est PAS une pause : on laisse le
    /// speedtest constater l'absence de service sans créer de point de couverture.
    private func observeConnectionForPause() {
        pathCancellable = services.networkPath.$status
            .map(\.connection)
            .removeDuplicates()
            .sink { [weak self] connection in
                Task { @MainActor in self?.handleConnectionChange(connection) }
            }
    }

    private func handleConnectionChange(_ connection: NetworkConnectionKind) {
        guard isRunning else { return }
        if observeOperatorContext(connection: connection, viaVPN: VPNDetector.isActive()),
           let userLocation {
            Task { await refreshAntennasIfNeeded(around: userLocation) }
        }
        let onWiFi = Self.isWiFiConnection(connection)
        if onWiFi && !isPausedForWiFi {
            pauseForWiFi()
        } else if !onWiFi && isPausedForWiFi {
            resumeAfterWiFi()
        }
    }

    private func pauseForWiFi() {
        isPausedForWiFi = true
        activeAttempt = nil
        sessionTask?.cancel()
        sessionTask = nil
        liveMbps = 0
        livePhase = .idle
        statusLabel = String(localized: "En pause — Wi-Fi détecté")
        // La Live Activity restait figée sur le dernier test : écran verrouillé,
        // rien ne distinguait une session en pause d'une session qui mesure.
        do {
            liveActivity.update(
                phaseLabel: String(localized: "En pause — Wi-Fi détecté"),
                downloadMbps: liveDownload,
                uploadMbps: liveUpload,
                pingMs: livePing ?? 0,
                progress: 0,
                runIndex: testCount,
                runTotal: 0
            )
        }
    }

    private func resumeAfterWiFi() {
        isPausedForWiFi = false
        statusLabel = String(localized: "Reprise…")
        if sessionTask == nil {
            sessionTask = Task { await runLoop() }
        }
    }

    // MARK: Position / antennes / secteur

    /// Position reçue : le point de l'utilisateur la suit toujours ; le trajet (tracé, distance,
    /// immobilité, départ d'un test) ne garde que les positions fiables (TRJ-3).
    private func receiveLocation(_ location: CLLocation) {
        guard isRunning else {
            apply(coordinate: location.coordinate)
            return
        }
        switch tripFixFilter.evaluate(location) {
        case .ignored, .jump:
            apply(coordinate: location.coordinate, admission: .skip)
        case .accepted:
            resumeIfGPSWasLost()
            receiveTripFix(location)
            apply(coordinate: location.coordinate, accuracy: location.horizontalAccuracy)
        case .rebased:
            resumeIfGPSWasLost()
            receiveTripFix(location)
            apply(coordinate: location.coordinate, accuracy: location.horizontalAccuracy, admission: .rebase)
        }
    }

    /// Le GPS est revenu : la mesure reprend, et l'immobilité repart de zéro (TRJ-4). Le temps passé
    /// sans position ne compte ni comme un arrêt ni vers l'arrêt automatique.
    private func resumeIfGPSWasLost() {
        guard isPausedNoGPS else { return }
        testsWithoutFix = 0
        stationaryAnchor.reset()
        setNoGPSPause(false)
        statusLabel = String(localized: "Reprise…")
    }

    private enum TraceAdmission { case normal, skip, rebase }

    private func apply(coordinate: CLLocationCoordinate2D, accuracy: CLLocationAccuracy = 0,
                       admission: TraceAdmission = .normal) {
        userLocation = coordinate
        if admission != .skip { appendTrace(coordinate, accuracy: accuracy, countsDistance: admission == .normal) }
        recomputeNearest()
        writeNetworkGlance()
        Task {
            await detectSimChangeIfNeeded()
            await refreshAntennasIfNeeded(around: coordinate)
        }
    }

    private func appendTrace(_ coordinate: CLLocationCoordinate2D, accuracy: CLLocationAccuracy, countsDistance: Bool) {
        guard isRunning else { return }
        // À l'arrêt, le GPS détendu dérive de plusieurs dizaines de mètres : rien ne s'ajoute au
        // tracé. `receiveTripFix`, appelé juste avant, lève la pause dès que l'appareil repart.
        if isPausedStationary { return }
        if let last = trace.last {
            let moved = CLLocation(latitude: last.latitude, longitude: last.longitude)
                .distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude))
            // Ignore le bruit GPS : sous 8 m, et sous l'imprécision de la position.
            let counted = DriveTripFixFilter.countedDistance(moved, accuracy: accuracy)
            if counted == 0 { return }
            // Distance cumulée sur la trace RÉELLE (points retenus, donc déjà
            // débruités) : ni le trajet à vol d'oiseau, ni la somme du bruit GPS.
            // Un nouveau départ après un saut (tunnel, vol) n'ajoute rien.
            if countsDistance { distanceMeters += counted }
        }
        DriveTraceSampler.append(coordinate, to: &trace, maxPoints: traceCap)
        // Le tracé avance sans écrire à chaque point GPS : un brouillon toutes les 30 s.
        checkpointTrip(force: false)
    }

    /// Conserve les résultats géolocalisés du trajet pour ouvrir leur détail.
    private func appendSpeedtestPoint(_ result: SpeedtestRunResult) {
        guard let point = DriveSpeedtestPoint(result: result) else { return }
        speedtestTrail.append(point)
        if speedtestTrail.count > 500 { speedtestTrail.removeFirst(speedtestTrail.count - 500) }
    }

    /// Message d'échec d'upload orienté action : un 401 = session expirée (le token
    /// iOS ne vit que 7 j et n'est pas rafraîchi), donc on invite à se reconnecter.
    private static func uploadFailureMessage(_ error: Error, subject: String) -> String {
        if case APIError.http(let status, _, _, _, _) = error, status == 401 {
            return String(localized: "Session expirée — reconnecte-toi pour enregistrer tes mesures.")
        }
        return String(localized: "Échec d'envoi (\(subject)) : \(error.userFacingMessage)")
    }

    /// Met à jour l'instantané « réseau autour de moi » (F8) lu par le widget d'accueil.
    /// Le widget ne relit ce résumé qu'à son propre rafraîchissement : l'écrire
    /// à chaque position, soit environ une fois par seconde en roulant, ne
    /// servait à rien (MES-28). Une écriture par demi-minute, ou dès que le
    /// contenu change vraiment (distance à la centaine de mètres près).
    private func writeNetworkGlance() {
        let now = Date()
        let snapshot = NetworkGlanceSnapshot(
            operatorLabel: displayedOperatorLabel,
            generation: services.networkPath.status.cellularTechnology?.rawValue,
            nearestDistanceMeters: nearestDistanceMeters,
            nearestOperator: nearestSite?.operators.first,
            lastDownloadMbps: lastResult?.downloadAverageMbps,
            date: now
        )
        let content = [snapshot.operatorLabel, snapshot.generation, snapshot.nearestOperator,
                       snapshot.lastDownloadMbps.map { String($0) },
                       snapshot.nearestDistanceMeters.map { String(Int($0 / 100)) }]
            .map { $0 ?? "-" }.joined(separator: "|")
        if let last = lastGlance, last.content == content, now.timeIntervalSince(last.at) < 30 { return }
        lastGlance = (content, now)
        WidgetSharedStore.saveNetworkGlance(snapshot)
    }

    private func recomputeNearest() {
        // Secteur UNIQUEMENT si l'opérateur est identifié (résolu ou choisi) : sinon les
        // antennes chargées sont « ALL » (multi-opérateurs) et désigner « ton secteur »
        // serait faux (ex. SIM Orange en WiFi → secteur SFR). Sans opérateur identifié,
        // aucun secteur n'est affiché (pas de cône sur la carte, bandeau d'invite).
        guard displayedOperatorKey != nil,
              let user = userLocation,
              let nearest = AntennaSectorGeometry.nearest(to: user, among: antennas) else {
            nearestSite = nil; nearestDistanceMeters = nil; inSector = false; sectorOffsetDegrees = nil
            return
        }
        nearestSite = nearest.site
        nearestDistanceMeters = nearest.distanceMeters
        if let lat = nearest.site.latitude, let lon = nearest.site.longitude,
           let best = AntennaSectorGeometry.bestSector(
               antenna: CLLocationCoordinate2D(latitude: lat, longitude: lon),
               azimuths: nearest.site.azimuths,
               user: user
           ) {
            inSector = best.inSector
            sectorOffsetDegrees = best.offset
        } else {
            inSector = false
            sectorOffsetDegrees = nil
        }
    }

    private func refreshAntennasIfNeeded(around coordinate: CLLocationCoordinate2D) async {
        // Résout l'opérateur de la SIM active (une fois) pour ne charger que SES antennes.
        await resolveSimOperatorIfNeeded()
        let market = resolvedSim?.market
            ?? marketEntry.map { $0.marketCode.isEmpty ? $0.code : $0.marketCode }
            ?? MapMarketStore.lastMarket() ?? MapMarketStore.localeMarketCode()
        // Opérateur automatique : SIM résolue (IP/ASN + marché GPS), sinon "ALL".
        let op = resolvedSim?.operatorKey ?? "ALL"

        // Refetch si on a bougé (~400 m) OU si l'opérateur ciblé vient de changer
        // (ex. SIM résolue après un démarrage en WiFi).
        if let center = lastFetchCenter, op == lastFetchOperator {
            let moved = CLLocation(latitude: center.latitude, longitude: center.longitude)
                .distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude))
            if moved < 400 { return }
        }
        guard !antennaFetchInFlight else { return }
        antennaFetchInFlight = true
        lastFetchCenter = coordinate
        lastFetchOperator = op
        let requestEpoch = operatorContextEpoch
        defer { antennaFetchInFlight = false }

        let delta = 0.045 // ~5 km de rayon
        let bbox = BoundingBox(
            north: coordinate.latitude + delta, south: coordinate.latitude - delta,
            east: coordinate.longitude + delta, west: coordinate.longitude - delta
        )
        do {
            let fetched = try await services.antennas.list(bbox: bbox, market: market, operatorName: op, technologies: [])
            guard requestEpoch == operatorContextEpoch else { return }
            antennas = fetched
            recomputeNearest()
        } catch {
            // Silencieux : on conserve les antennes précédemment chargées.
        }
    }

    /// Résout l'opérateur via IP/ASN sur cellulaire hors VPN, puis le PLMN SIM
    /// textuel exact dans le registre radio. Le MCC SIM sert au choix du marché ;
    /// la carte ne fournit qu'un marché de repli, jamais l'identité du réseau.
    /// Mis en cache (`resolvedSim`) : un drive test = une SIM stable. Fallback "ALL"
    /// seulement si rien n'est déterminable (ex. SIM masquée iOS 16.4+ sans carte ouverte).
    private func resolveSimOperatorIfNeeded() async {
        let currentVPN = VPNDetector.isActive()
        observeOperatorContext(connection: services.networkPath.status.connection, viaVPN: currentVPN)
        guard resolvedSim == nil, !simResolveInFlight else { return }
        // Back-off. Le seul garde était `resolvedSim == nil`, donc tant que la
        // résolution échouait — le cas NOMINAL à l'étranger, en WiFi ou sous VPN —
        // chaque point GPS relançait `refreshNow()`, le registre des marchés, une
        // requête HTTP `resolve()` et un `CLGeocoder` (débité par Apple). Sur un
        // trajet d'une heure cela faisait des milliers d'appels pour un résultat
        // qui, lui, ne changeait pas.
        if let last = lastSimResolveFailureAt {
            let cooldown = simResolveFailures >= 3 ? 300.0 : 60.0
            guard Date().timeIntervalSince(last) >= cooldown else { return }
        }
        simResolveInFlight = true
        var attemptEpoch = operatorContextEpoch
        defer {
            simResolveInFlight = false
            // Si l'accès a changé pendant un await, l'ancien résultat a été
            // écarté ; relancer pour le nouvel accès sans attendre le prochain GPS.
            if attemptEpoch != operatorContextEpoch {
                Task { await self.resolveSimOperatorIfNeeded() }
            }
        }

        services.networkPath.refreshNow()
        let status = services.networkPath.status
        let viaVpn = VPNDetector.isActive()
        observeOperatorContext(connection: status.connection, viaVPN: viaVpn)
        attemptEpoch = operatorContextEpoch
        let payload = await services.markets.registry()

        // 1. Marché via le MCC de la SIM (lecture directe, indépendante du WiFi).
        let plmn = services.networkPath.simPLMN()
        var entry: MarketRegistryEntry?
        if let mcc = plmn.mcc { entry = payload.markets.first { $0.mccs.contains(mcc) } }

        // 2. Opérateur le plus fiable : resolve() (IP/ASN) en cellulaire hors VPN.
        var operatorKey: String?
        var source: OperatorSource?
        if status.connection == .cellular,
           !viaVpn,
           let detected = await services.networkOperator.resolve(viaVpn: false),
           detected.viaVpn != true,
           let key = detected.operatorKey {
            operatorKey = key
            source = .internetAccess
            if entry == nil { entry = payload.markets.first { $0.operatorEntry(forKey: key) != nil } }
        }
        // 3. Repli opérateur via le PLMN de la SIM.
        //    Cherchait dans `selectableOperators`, dont le champ `mncs` est toujours
        //    vide (la table MNC vit dans `radioOperators`) : ce repli ne se déclenchait
        //    jamais. Même correction que dans SpeedtestService.
        if operatorKey == nil, let simPlmn = plmn.plmn, let entry,
           let key = entry.radioOperatorKey(observedPlmn: simPlmn) {
            operatorKey = key
            source = .sim
        }

        // Renseigne le sélecteur manuel + la palette à partir du meilleur marché
        // connu — MÊME si l'opérateur n'a pas pu être auto-résolu (WiFi/VPN/SIM
        // masquée) : l'utilisateur peut alors choisir son opérateur à la main.
        // Marché du sélecteur : MCC SIM / opérateur résolu déjà calculés ci-dessus,
        // sinon repli PAYS via le GPS (position réelle), puis locale du téléphone.
        var bestEntry = entry ?? payload.market(forCode: MapMarketStore.lastMarket())
        if bestEntry == nil, let user = userLocation,
           let iso = await reverseGeocodeISOCountry(user) {
            bestEntry = payload.markets.first { $0.countryCode.uppercased() == iso.uppercased() }
        }
        guard attemptEpoch == operatorContextEpoch else { return }
        if let bestEntry = bestEntry ?? payload.market(forCode: MapMarketStore.localeMarketCode()) {
            marketEntry = bestEntry
            availableOperators = bestEntry.selectableOperators.filter { $0.key.uppercased() != "ALL" }
        }

        guard let operatorKey, let source, let entry,
              entry.operatorEntry(forKey: operatorKey) != nil else {
            simResolveFailures += 1
            lastSimResolveFailureAt = Date()
            return
        }
        let market = entry.marketCode.isEmpty ? entry.code : entry.marketCode
        recordResolvedOperator(market: market, operatorKey: operatorKey, source: source,
            label: entry.operatorEntry(forKey: operatorKey)?.shortLabel ?? operatorKey)
        simResolveFailures = 0
        lastSimResolveFailureAt = nil
    }

    /// Toute bascule d'accès ou de VPN rend une résolution IP précédente périmée.
    /// Efface aussi le back-off : le nouvel accès a droit à une résolution immédiate.
    @discardableResult
    func observeOperatorContext(connection: NetworkConnectionKind, viaVPN: Bool) -> Bool {
        let current = OperatorNetworkContext(connection: connection, viaVPN: viaVPN)
        guard operatorNetworkContext != current else { return false }
        operatorNetworkContext = current
        clearResolvedOperator()
        return true
    }

    private func clearResolvedOperator() {
        operatorContextEpoch &+= 1
        resolvedSim = nil
        operatorSource = nil
        simOperatorLabel = nil
        lastFetchOperator = nil
        lastSimResolveFailureAt = nil
        simResolveFailures = 0
        antennas = []
        recomputeNearest()
    }

    func recordResolvedOperator(market: String, operatorKey: String,
                                source: OperatorSource, label: String) {
        resolvedSim = (market, operatorKey)
        operatorSource = source
        simOperatorLabel = label
    }

    /// Le speedtest interroge IP/ASN pour CHAQUE mesure. Son résultat prime sur
    /// le cache d'affichage, même si le type d'accès, le VPN et la SIM n'ont pas changé.
    @discardableResult
    func reconcileOperatorFromSpeedtest(_ result: SpeedtestRunResult,
                                        currentConnection: NetworkConnectionKind, viaVPN: Bool) -> Bool {
        guard currentConnection == .cellular, result.connectionType == .cellular,
              !viaVPN else { return false }
        let key = result.operatorKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let market = result.marketCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let key, !key.isEmpty, let market, !market.isEmpty else {
            // Sans nouvelle preuve IP, un ancien libellé IP n'est plus confirmé.
            guard operatorSource == .internetAccess else { return false }
            clearResolvedOperator()
            return true
        }
        guard resolvedSim?.operatorKey != key || resolvedSim?.market != market
                || operatorSource != .internetAccess else { return false }
        clearResolvedOperator()
        recordResolvedOperator(market: market, operatorKey: key, source: .internetAccess,
            label: result.networkOperatorName ?? key)
        return true
    }

    /// Détecte un changement de SIM (PLMN) en cours de session et re-résout l'opérateur
    /// SANS interrompre la boucle des speedtests.
    /// Le choix manuel reste prioritaire pour l'affichage.
    private func detectSimChangeIfNeeded() async {
        let plmn = services.networkPath.simPLMN()
        defer { lastSimPLMN = (plmn.mcc, plmn.mnc) }
        guard let previous = lastSimPLMN else { return } // 1er passage : on mémorise seulement
        guard previous.mcc != plmn.mcc || previous.mnc != plmn.mnc else { return }
        // Nouvelle SIM : on oublie l'ancienne résolution et on relance la détection + le
        // refetch des antennes (la session continue, rien n'est arrêté).
        resolvedSim = nil
        operatorSource = nil
        simOperatorLabel = nil
        lastFetchOperator = nil
        lastSimResolveFailureAt = nil
        simResolveFailures = 0
        await resolveSimOperatorIfNeeded()
    }

    /// Code pays ISO (ex. « FR ») de la position GPS — repli pour peupler le sélecteur
    /// d'opérateur quand la SIM est masquée (point 4).
    private func reverseGeocodeISOCountry(_ coordinate: CLLocationCoordinate2D) async -> String? {
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        return await withCheckedContinuation { continuation in
            CLGeocoder().reverseGeocodeLocation(location) { placemarks, _ in
                continuation.resume(returning: placemarks?.first?.isoCountryCode)
            }
        }
    }

    /// Charge les opérateurs du marché dès l'apparition (sans attendre une position),
    /// à partir du marché de la SIM / persisté / locale. Sert la palette de couleurs
    /// des marqueurs de la carte.
    func prepareOperatorSelector() async {
        guard availableOperators.isEmpty else { return }
        let payload = await services.markets.registry()
        let plmn = services.networkPath.simPLMN()
        let entry = plmn.mcc.flatMap { mcc in payload.markets.first { $0.mccs.contains(mcc) } }
            ?? payload.market(forCode: MapMarketStore.lastMarket())
            ?? payload.market(forCode: MapMarketStore.localeMarketCode())
        if let entry {
            marketEntry = entry
            availableOperators = entry.selectableOperators.filter { $0.key.uppercased() != "ALL" }
        }
    }

    // MARK: Boucle speedtest continue

    private func runLoop() async {
        while !Task.isCancelled {
            guard await waitUntilNextTestIsDue(), !Task.isCancelled else { break }
            if !canStartNextTest() { stopForDataCap(); return }

            testCount += 1
            let bytesBeforeTest = sessionBytes
            errorMessage = nil
            statusLabel = String(localized: "Test \(testCount) en cours…")
            // Le départ du test est la dernière position retenue, jamais une position imprécise.
            lastTestCoordinate = tripFixFilter.reference?.coordinate
                ?? services.location.cachedLocation(maximumAccuracy: DriveTripFixFilter.maximumAccuracyMeters)?.coordinate
            do {
                let result = try await runOneTest()
                try Task.checkCancellation()
                if let measuredCoordinate = result.coordinate {
                    lastTestCoordinate = CLLocationCoordinate2D(
                        latitude: measuredCoordinate.latitude,
                        longitude: measuredCoordinate.longitude
                    )
                }
                lastResult = result
                accumulator.add(result)
                summary = accumulator.summary(truncatedAt: nil)
                statusLabel = String(localized: "Test \(testCount) terminé")
                testsWithoutFix = result.coordinate == nil ? testsWithoutFix + 1 : 0
                if result.coordinate == nil, errorMessage == nil {
                    errorMessage = String(localized: "Position indisponible")
                }
            } catch is CancellationError {
                break
            } catch {
                // Session arrêtée pendant le test (plafond) : l'erreur d'annulation
                // ne doit pas remplacer l'explication de l'arrêt.
                guard isRunning, !Task.isCancelled else { break }
                // Un test raté n'interrompt pas la session : on note et on continue.
                errorMessage = error.userFacingMessage
            }
            refreshSessionBytes()
            testByteSamples.append(max(0, sessionBytes - bytesBeforeTest))
            checkpointTrip(force: true)
            // Les valeurs (ping/DL/UL) RESTENT affichées ; elles ne se réinitialisent
            // qu'au démarrage du test suivant (dans runOneTest).
            liveMbps = 0
            if Task.isCancelled { break }
            // Renouvelle l'assertion d'arrière-plan entre deux tests (écran verrouillé).
            background.renew(name: "drivetest")
            if !canStartNextTest() { stopForDataCap(); return }
        }
    }

    /// Attend que le prochain test soit dû. Renvoie `false` si la session est
    /// annulée pendant l'attente.
    ///
    /// La distance déclenche, le temps n'est qu'un repli sans position, et un
    /// arrêt prolongé met la session en pause (`DriveTestCadence`, MES-03). Le
    /// statut dit toujours ce qu'on attend : c'est l'absence de ce retour qui
    /// faisait passer un comportement voulu pour une panne.
    private func waitUntilNextTestIsDue() async -> Bool {
        var secondsWaited = 0
        while !Task.isCancelled {
            if manualTestRequested {
                manualTestRequested = false
                setStationaryPause(false)
                setNoGPSPause(false)
                return true
            }
            var metersMoved: Double?
            if let origin = lastTestCoordinate, let current = latestTripFix {
                let moved = current.distance(from: CLLocation(latitude: origin.latitude, longitude: origin.longitude))
                if moved.isFinite { metersMoved = moved }
            }
            let decision = DriveTestCadence.decide(
                testCount: testCount,
                secondsSinceLastTest: secondsWaited,
                metersMoved: metersMoved,
                stationarySeconds: stationaryAnchor.stationarySeconds(now: Date()),
                intervalMeters: testIntervalMeters,
                gpsLost: DriveTestCadence.isGPSLost(testsWithoutFix: testsWithoutFix)
            )
            if decision != .pausedNoGPS { setNoGPSPause(false) }
            switch decision {
            case .testNow:
                setStationaryPause(false)
                return true
            case .waitForDistance(let meters):
                setStationaryPause(false)
                statusLabel = String(localized: "Prochain test dans \(SQUnits.distance(meters: Double(meters)))")
            case .waitForSpacing(let seconds), .waitForTime(let seconds):
                setStationaryPause(false)
                statusLabel = String(localized: "Prochain test dans \(seconds) s")
            case .pausedStationary:
                setStationaryPause(true)
            case .pausedNoGPS:
                // Pas une pause « à l'arrêt » : le GPS reste au régime normal pour retrouver une position.
                setStationaryPause(false)
                setNoGPSPause(true)
            }
            let poll = DriveTestCadence.pollSeconds(after: decision)
            try? await Task.sleep(nanoseconds: UInt64(poll) * 1_000_000_000)
            secondsWaited += poll
        }
        return false
    }

    /// Un trajet resté 30 minutes à l'arrêt (pause « à l'arrêt » ou pause Wi-Fi) s'arrête
    /// comme avec le bouton : trajet enregistré, GPS et Live Activity éteints. Une veille à
    /// part, car la boucle des tests ne tourne pas pendant la pause Wi-Fi. Même règle pour
    /// un trajet lancé depuis CarPlay ; un guidage garde son propre suivi de position.
    private func startIdleWatch() {
        idleWatchTask?.cancel()
        idleWatchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(DriveTestCadence.autoStopCheckSeconds) * 1_000_000_000)
                guard !Task.isCancelled else { return }
                self?.stopIfLeftIdle()
                self?.refreshIdleLiveActivity()
            }
        }
    }

    /// Entre deux tests, rien ne poussait plus l'activité en direct : passé 5 minutes, elle
    /// annonçait « Test interrompu » pendant un trajet bien vivant (FIN-8).
    private func refreshIdleLiveActivity() {
        guard isRunning, activeAttempt == nil, Date().timeIntervalSince(lastIdleBeatAt) >= Self.idleBeatSeconds else { return }
        lastIdleBeatAt = Date()
        liveActivity.update(
            phaseLabel: statusLabel,
            downloadMbps: liveDownload,
            uploadMbps: liveUpload,
            pingMs: livePing ?? 0,
            progress: 0,
            runIndex: testCount,
            runTotal: 0
        )
    }

    private func stopIfLeftIdle() {
        guard isRunning else { return }
        let now = Date()
        guard DriveTestCadence.mustStopForInactivity(
            stationarySeconds: stationaryAnchor.stationarySeconds(now: now),
            testRunning: activeAttempt != nil,
            gpsLost: isPausedNoGPS
        ) else { return }
        let endedAt = DriveTestCadence.inactivityEndDate(
            stationarySince: stationaryAnchor.location?.timestamp, startedAt: sessionStartedAt, now: now)
        let kept = makeSessionRecap(endedAt: endedAt).isWorthKeeping
        // Écran verrouillé, le GPS coupé laisse iOS suspendre l'app dans la seconde : le temps de
        // prévenir et d'envoyer le trajet. Sans réseau, il reste dans la file.
        let farewell = BackgroundTaskScope()
        farewell.begin(name: "drivetest.idleStop")
        stop(endedAt: endedAt)
        errorMessage = DriveTestIdleStopNotification.message(kept: kept)
        Task {
            await DriveTestIdleStopNotification.postIfNeeded(kept: kept)
            try? await Task.sleep(for: .seconds(15))
            PendingQueueBackgroundTasks.queueDidFill()
            farewell.end()
        }
    }

    /// Positions du trajet : dernière position connue et ancre d'immobilité.
    private func receiveTripFix(_ location: CLLocation) {
        guard isRunning else { return }
        latestTripFix = location
        let anchorBefore = stationaryAnchor.location
        stationaryAnchor.update(with: location, paused: isPausedStationary)
        // Dès que l'appareil repart, le trajet et la précision du GPS reprennent sans attendre la boucle.
        if isPausedStationary, stationaryAnchor.location !== anchorBefore { setStationaryPause(false) }
    }

    /// Entrée et sortie de la pause « à l'arrêt », visibles aussi écran verrouillé.
    private func setStationaryPause(_ paused: Bool) {
        guard paused != isPausedStationary else { return }
        isPausedStationary = paused
        // À l'arrêt, le GPS se détend ; il ne s'éteint pas, et le départ reste lu.
        services.location.setStationaryPowerSaving(paused)
        guard paused else { return }
        statusLabel = String(localized: "En pause — à l’arrêt")
        liveActivity.update(
            phaseLabel: String(localized: "En pause — à l’arrêt"),
            downloadMbps: liveDownload,
            uploadMbps: liveUpload,
            pingMs: livePing ?? 0,
            progress: 0,
            runIndex: testCount,
            runTotal: 0
        )
    }

    /// Entrée et sortie de la pause « GPS introuvable » : la reprise est automatique au retour d'une position.
    private func setNoGPSPause(_ paused: Bool) {
        guard paused != isPausedNoGPS else { return }
        isPausedNoGPS = paused
        guard paused else { return }
        statusLabel = String(localized: "En pause — GPS introuvable")
        liveActivity.update(
            phaseLabel: String(localized: "En pause — GPS introuvable"),
            downloadMbps: liveDownload,
            uploadMbps: liveUpload,
            pingMs: livePing ?? 0,
            progress: 0,
            runIndex: testCount,
            runTotal: 0
        )
    }

    // MARK: Batterie faible (TRJ-8)

    private static func batterySnapshot() -> (percent: Int?, isCharging: Bool) {
        let device = UIDevice.current
        let percent = device.batteryLevel >= 0 ? Int((device.batteryLevel * 100).rounded()) : nil
        return (percent, device.batteryState == .charging || device.batteryState == .full)
    }

    private func startBatteryWatch() {
        stopBatteryWatch()
        UIDevice.current.isBatteryMonitoringEnabled = true
        batteryWatch = DriveTestBatteryWatch(startPercent: Self.batterySnapshot().percent)
        let center = NotificationCenter.default
        batteryObservers = [UIDevice.batteryLevelDidChangeNotification, UIDevice.batteryStateDidChangeNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkBattery() }
            }
        }
        checkBattery()
    }

    private func stopBatteryWatch() {
        for observer in batteryObservers { NotificationCenter.default.removeObserver(observer) }
        guard !batteryObservers.isEmpty || batteryWatch != nil else { return }
        batteryObservers = []
        batteryWatch = nil
        UIDevice.current.isBatteryMonitoringEnabled = false
    }

    private func checkBattery() {
        guard isRunning, var watch = batteryWatch else { return }
        let snapshot = Self.batterySnapshot()
        let action = watch.evaluate(percent: snapshot.percent, isCharging: snapshot.isCharging)
        batteryWatch = watch
        if snapshot.isCharging { batteryWarning = nil }
        guard let percent = snapshot.percent else { return }
        switch action {
        case .none:
            break
        case .warn:
            let message = DriveTestBatteryNotification.warningMessage(percent: percent)
            batteryWarning = message
            batteryEvent = DriveTestBatteryEvent(kind: .warning, message: message)
            Task { await DriveTestBatteryNotification.postIfNeeded(title: String(localized: "Batterie faible"), body: message) }
        case .stop:
            stopForLowBattery()
        }
    }

    /// Même chemin que le bouton Arrêter : trajet enregistré, GPS et Live Activity éteints. Le membre
    /// est prévenu à l'écran, en voiture et, hors de l'app, par une notification.
    private func stopForLowBattery() {
        let kept = makeSessionRecap().isWorthKeeping
        let farewell = BackgroundTaskScope()
        farewell.begin(name: "drivetest.lowBattery")
        stop()
        let message = DriveTestBatteryNotification.stoppedMessage(kept: kept)
        errorMessage = message
        batteryEvent = DriveTestBatteryEvent(kind: .stopped, message: message)
        Task {
            await DriveTestBatteryNotification.postIfNeeded(title: String(localized: "Drive Test arrêté"), body: message)
            try? await Task.sleep(for: .seconds(15))
            PendingQueueBackgroundTasks.queueDidFill()
            farewell.end()
        }
    }

    /// Bilan d'un trajet terminé : montré une seule fois, même si l'écran n'était pas là à l'arrêt (AG4-2).
    /// `true` quand il faut l'afficher ; un nouveau départ l'a déjà effacé.
    func consumeFinishedTrip() -> Bool {
        guard finishedTripUnseen, !isRunning else { return false }
        finishedTripUnseen = false
        return true
    }

    /// Déclenche un test sans attendre la distance — pour un arrêt volontaire
    /// (bouchon, mesure à un point précis).
    func requestImmediateTest() {
        guard isRunning, !isPausedForWiFi else { return }
        manualTestRequested = true
    }

    /// Bilan honnête : ce qui a été enregistré, et ce qui cloche le cas échéant.
    /// `testCount` inclut les tentatives échouées ou interrompues ; seul
    /// l'accumulateur compte les mesures réellement terminées.
    private func makeSessionRecap(endedAt: Date = Date()) -> SessionRecap {
        SessionRecap(endedAt: endedAt, distanceMeters: distanceMeters, testCount: accumulator.count,
                     bytes: sessionBytes, stoppedByDataCap: stoppedByDataCap,
                     vpnActive: vpnSeenDuringSession || VPNDetector.isActive(),
                     startedAt: sessionStartedAt,
                     averageDownloadMbps: accumulator.count > 0 ? summary?.avgDownload : nil,
                     maxDownloadMbps: accumulator.count > 0 ? summary?.maxDownload : nil,
                     operatorLabel: simOperatorLabel,
                     vpnTestCount: vpnTestCount)
    }

    /// Envoie le récap vers « Mes trajets » (MES-14), sans tracé. Il attend en
    /// file sur l'appareil tant que l'envoi n'a pas abouti.
    private func sendTripSummary(_ recap: SessionRecap) {
        guard let draft = makeTripDraft(from: recap) else { return }
        self.tripId = nil
        let summaries = services.driveTripSummaries
        Task {
            // Le brouillon du trajet disparaît dans la même étape que l'entrée en file.
            await summaries.complete(draft)
            await summaries.flush()
        }
    }

    /// Récap du trajet en cours, prêt pour la file. `nil` en invité ou en démo.
    private func makeTripDraft(from recap: SessionRecap) -> DriveTripSummaryDraft? {
        guard let tripId, let startedAt = recap.startedAt,
              LocalAccountScope.currentOwnerScopeId != "guest" else { return nil }
        #if DEBUG
        if AppEnvironment.usesDemoData { return nil }
        #endif
        let network = Self.tripNetwork(tripNetworks)
        return DriveTripSummaryDraft(
            clientTripId: tripId,
            ownerScopeId: LocalAccountScope.currentOwnerScopeId,
            startedAt: startedAt,
            endedAt: max(recap.endedAt, startedAt.addingTimeInterval(1)),
            distanceMeters: recap.distanceMeters,
            testCount: recap.testCount,
            bytesUsed: recap.bytes,
            stoppedByDataCap: recap.stoppedByDataCap,
            // Le récap affiché ne garde qu'une réserve ; le serveur doit savoir
            // si un VPN a été vu, même quand le plafond a aussi été atteint.
            vpnActive: vpnSeenDuringSession || VPNDetector.isActive(),
            downloadAvgMbps: recap.averageDownloadMbps,
            downloadMaxMbps: recap.maxDownloadMbps,
            marketCode: network?.market,
            operatorKey: network?.operatorKey,
            speedtestClientIds: tripSpeedtestIds,
            deviceModel: APIClient.hardwareModelIdentifier(),
            osVersion: APIClient.osVersionLabel,
            appVersion: APIClient.appVersionLabel(
                shortVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            )
        )
    }

    /// Garde le trajet en cours sur le disque : si iOS ferme l'app, il est clos
    /// au lancement suivant. `force` à chaque test, sinon au plus toutes les 30 s.
    private func checkpointTrip(force: Bool) {
        guard isRunning else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastCheckpointAt) >= Self.checkpointInterval else { return }
        lastCheckpointAt = now
        let recap = makeSessionRecap()
        guard recap.isWorthKeeping, let draft = makeTripDraft(from: recap) else { return }
        checkpointRevision += 1
        let revision = checkpointRevision
        let summaries = services.driveTripSummaries
        Task { await summaries.saveCheckpoint(draft, revision: revision) }
    }

    /// Trajet sans intérêt (arrêt aussitôt) : pas de brouillon à garder.
    private func discardTripCheckpoint() {
        guard let tripId else { return }
        self.tripId = nil
        let summaries = services.driveTripSummaries
        Task { await summaries.discardCheckpoint(clientTripId: tripId) }
    }

    /// Le réseau du trajet, seulement si chaque test l'a vu et que c'était le même :
    /// le contrat préfère l'omettre (itinérance, frontière, réseau inconnu) plutôt
    /// qu'en choisir un.
    nonisolated static func tripNetwork(_ networks: [String?]) -> (market: String, operatorKey: String)? {
        guard let first = networks.first, let key = first,
              networks.allSatisfy({ $0 == key }) else { return nil }
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (parts[0], parts[1])
    }

    /// Tracé et mesures du trajet, pour la carte de partage.
    private func makeShareTrace() -> DriveShareTrace {
        DriveShareTrace(route: trace, measures: speedtestTrail.map { point in
            DriveShareTrace.Measure(
                coordinate: point.coordinate,
                downloadMbps: point.result.downloadAverageMbps,
                qualityRatio: point.result.downloadAverageMbps
                    / max(SpeedtestGaugeScale.maxSpeed(for: point.result, upload: false), 1)
            )
        })
    }

    private func refreshSessionBytes() {
        // Écart depuis le début de CETTE session, jamais le total du processus.
        sessionBytes = max(0, SpeedtestDataMeter.shared.bytes - dataMeterBaseline)
    }

    /// Plafond strict : un test dont le volume attendu dépasse le reste n'est pas
    /// lancé (`DriveTestDataCap`).
    private func canStartNextTest() -> Bool {
        refreshSessionBytes()
        return DriveTestDataCap.canStartTest(
            sessionBytes: sessionBytes,
            estimatedTestBytes: DriveTestDataCap.estimatedTestBytes(previousTests: testByteSamples),
            capBytes: dataCapBytes
        )
    }

    /// Arrêt au plafond : la session se termine comme un arrêt manuel et les
    /// speedtests déjà mesurés restent conservés, mais l'état le DIT.
    private func stopForDataCap() {
        stoppedByDataCap = true
        stop()
        statusLabel = String(localized: "Plafond de données atteint — session arrêtée")
        errorMessage = String(
            localized: "Le Drive Test s'est arrêté à \(Self.formattedBytes(sessionBytes)) de données. Tu peux relever le plafond dans les réglages du test."
        )
        notifyStoppedByDataCap()
    }

    /// App en poche ou écran verrouillé : sans notification, le conducteur ne sait
    /// pas que la session est arrêtée. Au premier plan, l'écran le dit déjà.
    private func notifyStoppedByDataCap() {
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Drive Test arrêté")
        content.body = String(localized: "Plafond de données atteint : les mesures sont arrêtées.")
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "drivetest.dataCap", content: content, trigger: nil)
        ) { error in
            guard let error else { return }
            Self.log.error("notification plafond ÉCHEC : \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Volume lisible. `ByteCountFormatter` plutôt qu'une division maison : il suit
    /// la langue et les conventions locales (Go / GB).
    ///
    /// `nonisolated` : fonction pure, elle ne touche aucun état du modèle — sans
    /// cela elle hériterait de `@MainActor` et resterait inatteignable depuis un
    /// test synchrone.
    nonisolated static func formattedBytes(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .decimal
        // « 0 Mo » plutôt que « Zéro ko » au démarrage d'une session.
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: Int64(max(0, bytes)))
    }

    private func runOneTest() async throws -> SpeedtestRunResult {
        let attempt = UUID()
        activeAttempt = attempt
        defer { if activeAttempt == attempt { activeAttempt = nil } }
        let groupID = measurementRunID
        let index = testCount
        // Réinitialise les valeurs du test PRÉCÉDENT au démarrage de ce test.
        latestProgress = SpeedtestLiveProgress(phase: .ping, stage: "preparation")
        livePing = nil
        liveDownload = 0
        liveUpload = 0
        liveMbps = 0
        livePhase = .ping
        statusLabel = String(localized: "Test \(index) · \(latestProgress.displayTitle)")
        services.networkPath.refreshNow()
        let status = services.networkPath.status
        isVPNActive = VPNDetector.isActive()
        if isVPNActive { vpnSeenDuringSession = true }
        if observeOperatorContext(connection: status.connection, viaVPN: isVPNActive) {
            Task { await resolveSimOperatorIfNeeded() }
        }
        // Au-delà de 100 m d'imprécision, le test n'est pas placé sur le trajet.
        let measurementFix = services.location.cachedLocation(maximumAccuracy: DriveTripFixFilter.maximumAccuracyMeters)
        let location = measurementFix.map {
            Coordinates(
                latitude: $0.coordinate.latitude,
                longitude: $0.coordinate.longitude,
                accuracy: max(0, $0.horizontalAccuracy),
                observedAt: $0.timestamp
            )
        }
        let settings = makeSettings()
        let rawMeasurement = try await services.speedtest.run(
            pathStatus: status,
            location: location,
            settings: settings,
            progress: { [weak self] live in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.measurementRunID == groupID,
                          Self.acceptsResult(attempt, active: self.activeAttempt) else { return }
                    self.applyLiveProgress(live, testIndex: index)
                }
            }
        )
        guard Self.acceptsResult(attempt, active: activeAttempt) else { throw CancellationError() }
        let measured = rawMeasurement.withDriveTestContext(runID: groupID)
        // La mesure peut observer un nouvel ASN sans changement de type d'accès
        // ou de PLMN SIM. Ne pas laisser l'ancien opérateur sur la carte/le bandeau.
        let currentVPN = VPNDetector.isActive()
        let currentConnection = services.networkPath.status.connection
        observeOperatorContext(connection: currentConnection, viaVPN: currentVPN)
        if reconcileOperatorFromSpeedtest(measured,
            currentConnection: currentConnection, viaVPN: currentVPN) {
            if let userLocation {
                Task { await refreshAntennasIfNeeded(around: userLocation) }
            } else if displayedOperatorKey == nil {
                Task { await resolveSimOperatorIfNeeded() }
            }
        }
        let published = publishToMap()
        do {
            // Provenance et groupe sont portés par la mesure ; aucune session
            // de couverture n’est nécessaire pour retrouver le trajet.
            try await services.speedtest.save(
                measured,
                streams: measured.streamCount ?? settings.resolvedDownloadStreams,
                publishToMap: published,
                driveSessionId: nil
            )
        } catch {
            guard Self.acceptsResult(attempt, active: activeAttempt) else { throw CancellationError() }
            // `save` met déjà la mesure en file d'attente locale (rejeu ultérieur) ;
            // on rend la cause visible au lieu de l'avaler silencieusement.
            errorMessage = Self.uploadFailureMessage(error, subject: "speedtest")
            Self.log.error("drive speedtest save ÉCHEC (en file d'attente) : \(error.localizedDescription, privacy: .public)")
        }
        // La soumission durable survit à l’annulation de son appelant.
        guard Self.acceptsResult(attempt, active: activeAttempt) else { throw CancellationError() }
        tripSpeedtestIds.append(measured.id)
        if !published { vpnTestCount += 1 }
        tripNetworks.append(resolvedSim.map { "\($0.market)|\($0.operatorKey)" })
        // Valeurs finales du test (restent affichées jusqu'au test suivant).
        livePhaseFinalize(measured)
        // Point speedtest géolocalisé (carte Drive Test, tappable → détails).
        appendSpeedtestPoint(measured)
        // Affiche le résultat de ce test dans la Live Activity.
        liveActivity.update(
            phaseLabel: liveOperatorPrefix + String(localized: "Test \(index) terminé"),
            downloadMbps: measured.downloadAverageMbps,
            uploadMbps: measured.uploadAverageMbps ?? 0,
            pingMs: measured.primaryPingMs ?? 0,
            progress: 1, runIndex: index, runTotal: 0
        )
        return measured
    }

    private func livePhaseFinalize(_ measured: SpeedtestRunResult) {
        livePhase = .finished
        livePing = measured.primaryPingMs
        liveDownload = measured.downloadAverageMbps
        liveUpload = measured.uploadAverageMbps ?? 0
    }

    /// Reflète la progression d'un test (ping → download → upload) dans la jauge du
    /// panneau et la Live Activity (visible écran verrouillé).
    private func applyLiveProgress(_ event: SpeedtestLiveProgress, testIndex: Int) {
        guard isRunning, !isPausedForWiFi, testCount == testIndex, livePhase != .finished else { return }
        // Le moteur émet ~7 fois par seconde, et chaque publication redessinait tout
        // l'écran, carte et tracé compris (MES-07). Deux lectures par seconde
        // suffisent à l'œil ; un changement de phase passe toujours, et le résultat
        // final est appliqué à part.
        let now = Date()
        // Plafond strict : coupé dès qu'il est atteint, sans attendre la fin du test.
        // Lecture sans publication, pour ne pas redessiner l'écran à chaque émission.
        if DriveTestDataCap.mustStopRunningTest(
            sessionBytes: max(0, SpeedtestDataMeter.shared.bytes - dataMeterBaseline), capBytes: dataCapBytes
        ) {
            refreshSessionBytes()
            stopForDataCap()
            return
        }
        // Fusionner même les échantillons non affichés pour conserver le dernier
        // ping et invalider immédiatement les valeurs d'une cible abandonnée.
        let previous = latestProgress
        let live = previous.merging(event)
        latestProgress = live
        guard live.phase != livePhase || previous.stage != live.stage || previous.serverName != live.serverName
                || now.timeIntervalSince(lastLiveReadoutAt) >= 0.5 else { return }
        lastLiveReadoutAt = now
        livePhase = live.phase
        liveMbps = live.phase == .download || live.phase == .upload ? live.gaugeValue ?? 0 : 0
        // Le compteur monte PENDANT le transfert, pas seulement entre deux tests :
        // c'est là que le volume grimpe, et c'est là que l'utilisateur regarde.
        refreshSessionBytes()
        livePing = live.pingFinalMs ?? live.pingLiveMs
        liveDownload = live.downloadAverageMbps ?? live.downloadLiveMbps ?? (live.phase == .download ? liveMbps : 0)
        liveUpload = live.uploadAverageMbps ?? live.uploadLiveMbps ?? (live.phase == .upload ? liveMbps : 0)
        let label = String(localized: "Test \(testIndex) · \(live.displayTitle)")
        if statusLabel != label { statusLabel = label }
        liveActivity.update(
            phaseLabel: liveOperatorPrefix + label,
            downloadMbps: liveDownload,
            uploadMbps: liveUpload,
            pingMs: livePing ?? 0,
            progress: live.fraction,
            runIndex: testIndex, runTotal: 0
        )
    }

    private func makeSettings() -> SpeedtestRunSettings {
        let defaults = UserDefaults.standard
        // Durée propre au Drive Test : celle du test ponctuel (jusqu'à 30 s)
        // triplait le volume de chaque test du trajet (MES-26).
        let duration = (defaults.object(forKey: "drive_test_duration_seconds") as? Int) ?? 10
        let downloadStreams = defaults.integer(forKey: "speedtest_download_streams")
        let uploadStreams = defaults.integer(forKey: "speedtest_upload_streams")
        let reliability = (defaults.object(forKey: "speedtest_reliability_mode") as? Bool) ?? true
        let target = SpeedtestDownloadTarget(rawValue: defaults.string(forKey: "speedtest_download_target") ?? "") ?? .hybridAuto
        let libreSpeedHost = defaults.string(forKey: "speedtest_librespeed_host")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let iperfServerId = defaults.string(forKey: "speedtest_iperf_server_id")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return SpeedtestRunSettings(
            downloadTarget: target,
            durationSeconds: min(max(duration, 5), 30),
            streams: min(max(downloadStreams, 0), 16),
            uploadStreams: min(max(uploadStreams, 0), 16),
            reliabilityMode: reliability,
            libreSpeedHost: libreSpeedHost?.isEmpty == false ? libreSpeedHost : nil,
            iperfServerId: iperfServerId?.isEmpty == false ? iperfServerId : nil
        )
    }

    /// Un Drive Test publie TOUJOURS — c'est sa raison d'être : contribuer à la
    /// carte communautaire. L'utilisateur en est informé une fois, avant son
    /// premier trajet (`DriveTestDisclosureView`), sans qu'on lui demande son avis.
    ///
    /// Ces deux méthodes lisaient auparavant la même clé `speedtest_publish_to_map`
    /// avec des défauts OPPOSÉS — `false` pour le speedtest, `true` pour la
    /// couverture. Sur une installation neuve l'interrupteur des réglages affichait
    /// donc « désactivé » pendant que la trace du trajet, elle, était publiée. Ne
    /// plus lire cette clé supprime la contradiction. Les nouveaux speedtests
    /// ponctuels demandent également leur publication ; le serveur applique
    /// l’éligibilité et les protections des zones privées.
    ///
    /// Le garde VPN reste : sous tunnel l'opérateur détecté est celui de la sortie
    /// du tunnel, donc la mesure serait attribuée au mauvais réseau. C'est une
    /// exigence de qualité de donnée, pas un réglage de confidentialité.
    private func publishToMap() -> Bool { !VPNDetector.isActive() }

}

struct DriveTestView: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var router: AppRouter
    @ObservedObject private var model: DriveTestViewModel
    @State private var selectedAntenna: AntennaSite?
    @State private var selectedSpeedtest: DriveSpeedtestPoint?
    @State private var showMapLegend = false
    /// Carte de partage du dernier trajet (plan 3, vague 1).
    @State private var showDriveShare = false
    /// Information « ce qu'un Drive Test partage », une seule fois avant le premier
    /// trajet. Présentée à l'ouverture de l'écran plutôt qu'au tap sur Démarrer :
    /// on informe AVANT que l'utilisateur ait décidé de partir, pas après.
    @State private var showDisclosure = false
    @AppStorage("speedtest_drive_interval_meters") private var driveIntervalMeters = 500
    @AppStorage("speedtest_drive_data_cap_mb") private var driveDataCapMB = 5_000
    /// Le préflight est une interface d'exception : `nil` quand tout est prêt,
    /// sinon uniquement les avertissements ou blocages réellement observables.
    @State private var preflightReport: DriveTestPreflightReport?
    /// Position affichée seulement une fois l'accès accordé (MES-10).
    @State private var locationAuthorized = false
    /// Faux dès qu'un geste déplace la carte : le bouton « Recentrer » apparaît.
    @State private var isFollowingUser = true
    @State private var recenterToken = 0
    /// Pendant un trajet, le panneau se réduit à l'état du test et à l'arrêt :
    /// déplié, il cachait la moitié de la carte (MES-19).
    @State private var panelCollapsed = false
    /// Bilan affiché juste après l'arrêt d'un trajet, jusqu'à « Nouveau trajet ».
    @State private var showsFinishedTrip = false
    /// Arrêt du trajet à confirmer ; `leavesAfterStop` : le toucher venait de la flèche retour.
    @State private var confirmingStop = false
    @State private var leavesAfterStop = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dismiss) private var dismiss
    /// Faux sous l'onglet Tester, dont la pile garde déjà la place du dock (`sqDockNavigationReserve`).
    @Environment(\.sqHasDock) private var hasDock

    init(services: AppServices) {
        _model = ObservedObject(wrappedValue: services.driveTest)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            mapLayer
                .ignoresSafeArea()
            controlPanel
                // Sur iPad, un panneau de 900 pt de large pour trois lignes.
                .sqReadableWidth(520)
                .padding(SQSpace.md)
                // Bande du haut laissée aux boutons de la carte : aux grandes
                // tailles de texte, le panneau défilant passait sous la légende.
                .padding(.top, 52)
                // Le panneau se pose sur la zone sûre, où la pile de l'onglet garde la
                // place du dock (17/12) ; ailleurs, il ajoute lui-même celle du dock.
                .padding(.bottom, SQDock.floatingContentInset(subtracting: SQSpace.md, hasDock: hasDock))
                // Bande des mentions légales d'Apple, posées par MapKit juste
                // au-dessus du dock : le panneau les recouvrait.
                .padding(.bottom, Self.mapLegalBand)
        }
        .overlay(alignment: .topTrailing) { mapLegendControl.sqClearsWindowCorner(margin: .infinity) }
        .overlay(alignment: .topLeading) {
            // Même verre que le bouton de légende, en face : posé sur la carte.
            Button {
                if model.isRunning {
                    confirmLeaving()
                } else {
                    dismiss()
                }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(SQColor.label)
                    .frame(width: 40, height: 40)
                    .background { sqMapGlassBackground(Circle()) }
                    .sqShadowSoft()
                    .padding(2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityLabel("Retour")
            .accessibilityIdentifier("drivetest.back")
            .padding(.leading, SQSpace.md)
            .padding(.top, SQSpace.sm)
            .sqClearsWindowCorner(margin: SQSpace.md)
        }
        .overlay(alignment: .top) { sessionClockPill.sqClearsWindowCorner(margin: .infinity) }
        .onReceive(services.location.$authorizationStatus) { status in
            locationAuthorized = status == .authorizedWhenInUse || status == .authorizedAlways
        }
        // Le bilan s'affiche quand une session s'arrête, quelle qu'en soit la cause, et aussi à
        // l'ouverture si elle s'est arrêtée écran fermé. Le modèle sait si le bilan a déjà été montré :
        // un trajet vide n'en laisse aucun, et un nouveau départ efface l'ancien.
        .onChangeCompat(of: model.isRunning) { _, isRunning in
            if isRunning {
                showsFinishedTrip = false
            } else if model.consumeFinishedTrip() {
                showsFinishedTrip = true
            }
        }
        .modifier(DriveTestStopConfirmation(isPresented: $confirmingStop, leavesAfterStop: $leavesAfterStop, model: model))
        .navigationTitle("Drive Test")
        .toolbar(.hidden, for: .navigationBar)
        .sqKeepsSwipeBack(onBlocked: model.isRunning ? { confirmLeaving() } : nil)
        .onAppear {
            DriveTestViewModel.migrateLegacyDataCap()
            model.onAppear()
            if model.consumeFinishedTrip() { showsFinishedTrip = true }
            if !UserDefaults.standard.bool(forKey: DriveTestDisclosureView.seenKey) {
                showDisclosure = true
            }
        }
        .sqPresent(isPresented: $showDisclosure) {
            DriveTestDisclosureView { showDisclosure = false }
                .interactiveDismissDisabled()
        }
        .sqPresent(item: $preflightReport) { report in
            DriveTestPreflightSheet(
                report: report,
                onDismiss: { preflightReport = nil },
                onStartAnyway: {
                    preflightReport = nil
                    model.start()
                },
                onAction: handlePreflightAction
            )
        }
        // L'onglet Tester encore sélectionné = on a quitté l'écran (retour) ;
        // un autre onglet = l'écran est seulement masqué, la session continue.
        .onDisappear { model.onDisappear(isLeavingScreen: router.selectedTab == .speed) }
        // Détails antenne au tap — la session speedtest continue en arrière-plan.
        .sqPresent(item: $selectedAntenna) { site in
            AntennaDetailSheet(
                site: site,
                market: model.antennaDetailMarket,
                operatorName: model.antennaDetailOperator,
                service: services.antennas
            )
        }
        .sqPresent(item: $selectedSpeedtest) { point in
            DriveSpeedtestDetailSheet(
                point: point,
                visibilityService: services.speedtest,
                guestMode: services.auth.cachedUser() == nil
            )
        }
    }

    /// Quitter l'écran arrête le trajet : la flèche et le glissé retour le demandent d'abord (TRB-1).
    private func confirmLeaving() {
        leavesAfterStop = true
        confirmingStop = true
    }

    /// « En cours · 12:04 » au-dessus de la carte pendant une session ;
    /// « En pause » en ambre quand le Wi-Fi l'interrompt.
    @ViewBuilder
    private var sessionClockPill: some View {
        if let startedAt = model.sessionStartDate {
            TimelineView(.periodic(from: startedAt, by: 1)) { context in
                let elapsed = Duration.seconds(max(0, context.date.timeIntervalSince(startedAt)))
                let clock = elapsed.formatted(.time(pattern: elapsed >= .seconds(3_600) ? .hourMinuteSecond : .minuteSecond))
                HStack(spacing: 6) {
                    Circle()
                        .fill(model.isPausedForWiFi ? SQColor.warning : SQColor.danger)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(model.isPausedForWiFi ? "En pause · \(clock)" : "En cours · \(clock)")
                        .font(SQFont.body(13, .semibold, relativeTo: .footnote))
                        .monospacedDigit()
                        .foregroundStyle(SQColor.label)
                }
                .padding(.horizontal, SQSpace.sm2)
                .frame(minHeight: 36)
                .background { sqMapGlassBackground(Capsule(style: .continuous)) }
                .sqShadowSoft()
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("drivetest.session.clock")
            }
            .padding(.top, SQSpace.sm + 4)
        }
    }

    /// Fond des contrôles posés sur la carte : verre crème (`surfaceGlass` sur blur
    /// système) — la profondeur vient des ombres, jamais d'une bordure.
    /// Bouton de légende (masquée par défaut) + légende compacte génération/débit.
    private var mapLegendControl: some View {
        VStack(alignment: .trailing, spacing: SQSpace.xs) {
            Button {
                withAnimation(SQMotion.resolve(.easeInOut(duration: 0.2), reduceMotion)) { showMapLegend.toggle() }
            } label: {
                Image(systemName: showMapLegend ? "xmark" : "list.bullet")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(SQColor.label)
                    .frame(width: 40, height: 40)
                    .background { sqMapGlassBackground(Circle()) }
                    .sqShadowSoft()
                    .padding(2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityLabel(showMapLegend ? "Masquer la légende" : "Afficher la légende")
            if locationAuthorized && !isFollowingUser {
                Button {
                    Haptics.selection()
                    recenterToken += 1
                } label: {
                    Image(systemName: "location.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(SQColor.accentInk)
                        .frame(width: 40, height: 40)
                        .background { sqMapGlassBackground(Circle()) }
                        .sqShadowSoft()
                        .padding(2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityLabel("Recentrer sur ma position")
                .accessibilityIdentifier("drivetest.recenter")
                .transition(.opacity)
            }
            if showMapLegend { mapLegend }
        }
        .padding(.trailing, SQSpace.md)
        .padding(.top, SQSpace.sm)
    }

    // Couleurs de la légende : échelles génération / débit des points dessinés sur la
    // carte + la ligne du parcours (terre cuite). La génération inclut « Aucun » (gris,
    // zone sans cellulaire) ; la ligne « Parcours » n'encode AUCUN signal, elle marque
    // seulement le trajet suivi (visible seul quand la session est en pause WiFi).
    private var mapLegend: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            legendSection("Parcours", items: [
                (String(localized: "Trajet suivi"), SQColor.brandOrange, nil)
            ], mark: .line)
            // Échelle complète (7 paliers) réellement dessinée pour les losanges
            // (DriveTestMapView.speedColor), au lieu de 3 couleurs incomplètes qui
            // laissaient les points sans clé de lecture (UI-06).
            legendSection(
                String(localized: "Débit mesuré (Mbit/s)"),
                items: SQQualityScale.Throughput.allCases.map { ($0.rangeLabel, $0.color, $0.glyph) },
                mark: .diamond
            )
        }
        .padding(SQSpace.sm2)
        .background { sqMapGlassBackground(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous)) }
        .sqHaloShadowCard()
        // Largeur PLAFONNÉE et non figée : à 146 pt fixes, la légende débordait dès
        // les grandes tailles de texte.
        .frame(maxWidth: 190, alignment: .leading)
        .transition(.opacity.combined(with: .move(edge: .top)))
        // La légende est la clé de lecture de la carte : la masquer à VoiceOver
        // revenait à livrer une carte que le lecteur d'écran ne peut pas interpréter.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Légende de la carte")
    }

    private enum LegendMark { case circle, diamond, line }

    private func legendSection(
        _ title: String,
        items: [(String, Color, String?)],
        mark: LegendMark
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(LocalizedStringKey(title)).font(SQType.micro).foregroundStyle(SQColor.labelSecondary)
            ForEach(items, id: \.0) { label, color, glyph in
                HStack(spacing: 6) {
                    legendMark(mark, color: color).frame(width: 14, alignment: .center)
                    // Le glyphe double la couleur : l'échelle reste lisible en
                    // niveaux de gris, sous « Differentiate Without Color », et
                    // pour un daltonien deutan sur qui l'ambre et le vert se
                    // confondent.
                    if let glyph {
                        Image(systemName: glyph)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(color)
                            .frame(width: 12)
                    }
                    Text(LocalizedStringKey(label)).font(SQFont.body(12)).foregroundStyle(SQColor.label)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder
    private func legendMark(_ mark: LegendMark, color: Color) -> some View {
        switch mark {
        case .circle:
            Circle().fill(color).frame(width: 9, height: 9)
        case .diamond:
            Rectangle().fill(color).frame(width: 8, height: 8).rotationEffect(.degrees(45))
        case .line:
            Capsule().fill(color).frame(width: 14, height: 3)
        }
    }

    private var mapLayer: some View {
        DriveTestMapView(
            antennas: model.antennas,
            trace: model.trace,
            speedtestTrail: model.speedtestTrail,
            highlightedSiteId: model.nearestSiteId,
            userLocation: model.userLocation,
            colorScheme: colorScheme,
            operatorPalette: operatorPalette,
            displayedOperatorKey: model.displayedOperatorKey,
            onSelectSite: { selectedAntenna = $0 },
            onSelectSpeedtest: { selectedSpeedtest = $0 },
            showsUser: locationAuthorized,
            recenterToken: recenterToken,
            onFollowChange: { isFollowingUser = $0 }
        )
    }

    /// Aux grandes tailles de texte, le panneau défile au lieu de sortir de l'écran.
    private var controlPanel: some View {
        VStack(spacing: SQSpace.sm2) {
            ViewThatFits(in: .vertical) {
                panelContent
                ScrollView { panelContent }
            }
            actionButton
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
        }
        .padding(SQSpace.lg)
        // L'ombre est portée par la forme du fond : sur tout le panneau, chaque tuile du bilan
        // projetait la sienne.
        .background {
            RoundedRectangle(cornerRadius: SQRadius.xl + 4, style: .continuous)
                .fill(SQColor.surface)
                .sqShadowDock()
        }
    }

    private var panelContent: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm2) {
            if model.isVPNActive {
                VPNWarningBanner(message: "VPN actif : opérateur non détectable, ces tests ne seront pas publiés sur la carte.")
            }
            if let warning = model.batteryWarning {
                Label {
                    Text(verbatim: warning)
                } icon: {
                    Image(systemName: "battery.25percent").foregroundStyle(SQColor.warning)
                }
                .font(SQFont.body(12.5, .medium))
                .foregroundStyle(SQColor.label)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, SQSpace.sm2)
                .accessibilityIdentifier("drivetest.batteryWarning")
            }
            if model.isRunning {
                runningPanel
            } else if showsFinishedTrip, let recap = model.lastSessionRecap {
                finishedTripPanel(recap)
            } else {
                readyPanel
            }
            if let errorMessage = model.errorMessage {
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    Text(errorMessage)
                        .font(SQFont.body(12.5, .medium))
                        .foregroundStyle(SQColor.dangerInk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.locationDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                        Link("Ouvrir les Réglages", destination: url)
                            .font(SQFont.body(12.5, .semibold))
                            .foregroundStyle(SQColor.dangerInk)
                    }
                }
                .padding(.horizontal, SQSpace.sm2)
                .padding(.vertical, SQSpace.xs2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SQColor.dangerSoft, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
            }
        }
    }

    // MARK: Prêt — titre, opérateur, dernier trajet, réglages du trajet

    @ViewBuilder
    private var readyPanel: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: SQSpace.sm) {
                panelTitle
                Spacer(minLength: SQSpace.xs)
                operatorPill
            }
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                panelTitle
                operatorPill
            }
        }
        operatorSourceLine
        // Le dernier trajet reste lisible d'une visite à l'autre (MES-14).
        if let recap = model.lastSessionRecap {
            lastTripTile(recap)
        }
        driveTestPurpose
        // Secteur seulement quand l'opérateur est identifié.
        if model.displayedOperatorLabel != nil { sectorLine }
    }

    private var panelTitle: some View {
        Text("Drive Test")
            .font(SQFont.display(24, .bold, relativeTo: .title))
            .foregroundStyle(SQColor.label)
            .sqHeader()
            .accessibilityIdentifier("drivetest.title")
    }

    /// Opérateur en pastille, point de sa couleur ; « en cours de détection… »
    /// tant qu'il n'est pas connu.
    private var operatorPill: some View {
        HStack(spacing: 6) {
            // Pas de point sans opérateur : invisible, il restait un nœud que
            // l'audit de contraste mesurait.
            if let key = model.displayedOperatorKey {
                Circle().fill(model.operatorColor(key))
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
            }
            Text(operatorRowTitle)
                .font(SQFont.body(13, .semibold, relativeTo: .footnote))
                .foregroundStyle(model.displayedOperatorLabel == nil ? SQColor.labelSecondary : SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("drivetest.operator.title")
        }
        .padding(.horizontal, SQSpace.sm2)
        .padding(.vertical, 6)
        .frame(minHeight: 30)
        .sqGlassFill(SQColor.chip, in: Capsule(style: .continuous), interactive: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Opérateur détecté")
        .accessibilityValue(model.displayedOperatorLabel.map { [$0, operatorRowSubtitle].compactMap { $0 }.joined(separator: ", ") } ?? operatorRowTitle)
    }

    /// L'origine de l'information reste visible ; ni la SIM ni l'IP ne prouvent
    /// à elles seules le réseau radio servant en itinérance.
    @ViewBuilder
    private var operatorSourceLine: some View {
        if let subtitle = operatorRowSubtitle {
            HStack(spacing: SQSpace.xs) {
                Text(subtitle)
                    .font(Self.panelCaption)
                    .foregroundStyle(model.displayedOperatorLabel == nil ? SQColor.warningInk : SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("drivetest.operator.subtitle")
                if operatorGuessedFromIP {
                    SQInfoButton(term: .ipOperator)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func lastTripTile(_ recap: DriveTestViewModel.SessionRecap) -> some View {
        HStack(spacing: SQSpace.sm2) {
            SQIconPastille(systemImage: "flag.checkered", size: 36, tint: SQColor.ink2, fill: SQColor.chip)
            VStack(alignment: .leading, spacing: 2) {
                // Conservé d'une visite à l'autre : la date dit de quel trajet il s'agit.
                Text("Dernier trajet · \(recap.endedAt.formatted(.relative(presentation: .named)))")
                    .font(SQFont.body(14, .semibold))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("drivetest.lastTrip.title")
                // Encre : le bilan est l'information de la tuile, pas un détail.
                Text(recap.summaryLine)
                    .font(SQFont.body(13))
                    .monospacedDigit()
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("drivetest.lastTrip.summary")
                if let caveat = recap.caveat { caveatLabel(caveat) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("drivetest.lastTrip")
            shareTripButton(recap)
        }
        .padding(SQSpace.sm2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqSurface(SQColor.surfaceMuted, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
    }

    private func caveatLabel(_ caveat: String) -> some View {
        Label {
            Text(caveat)
                .font(SQFont.body(12.5))
                .foregroundStyle(SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(SQColor.warning)
        }
        .accessibilityIdentifier("drivetest.lastTrip.caveat")
    }

    private func shareTripButton(_ recap: DriveTestViewModel.SessionRecap) -> some View {
        SQIconButton("square.and.arrow.up", label: "Partager le trajet",
                          identifier: "drivetest.lastTrip.share") {
            showDriveShare = true
        }
        .sqPresent(isPresented: $showDriveShare) {
            DriveShareSheet(recap: recap, trace: model.lastSessionTrace)
        }
    }

    private var driveTestPurpose: some View {
        VStack(alignment: .leading, spacing: SQSpace.xs2) {
            // L'explication vit dans le glossaire (ⓘ) et l'écran d'explication :
            // la ligne qui la répétait allongeait le panneau (MES-19).
            HStack(spacing: SQSpace.xs) {
                // Titre de section plutôt qu'un surtitre en capitales de 12 pt :
                // l'audit d'accessibilité refusait ce dernier, même à l'encre.
                Text("Pendant ton trajet")
                    .font(SQFont.body(15, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("drivetest.purpose.title")
                SQInfoButton(term: .driveTest)
                Spacer(minLength: 0)
            }
            let tiles = Group {
                settingTile(
                    "Un test tous les",
                    selection: $driveIntervalMeters,
                    // Libellés dans l'unité choisie ; les valeurs stockées restent en mètres.
                    options: [250, 500, 1_000, 2_000].map { ($0, LocalizedStringKey(SQUnits.distanceCompact(meters: Double($0)))) },
                    identifier: "drivetest.interval"
                )
                settingTile(
                    "Plafond de données",
                    selection: $driveDataCapMB,
                    options: [
                        (500, "500 Mo"), (2_000, "2 Go"), (5_000, "5 Go"), (10_000, "10 Go"),
                        (25_000, "25 Go"), (50_000, "50 Go"), (100_000, "100 Go"), (0, "Sans limite"),
                    ],
                    identifier: "drivetest.dataCap"
                )
            }
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: SQSpace.sm) { tiles }
            } else {
                HStack(alignment: .top, spacing: SQSpace.sm) { tiles }
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Tuile à menu : le titre, la valeur choisie et un chevron.
    private func settingTile(
        _ title: LocalizedStringKey,
        selection: Binding<Int>,
        options: [(Int, LocalizedStringKey)],
        identifier: String
    ) -> some View {
        SQMenu(title) {
            SQActionSection {
                ForEach(options, id: \.0) { option in
                    SQActionCheck(option.1, isOn: selection.wrappedValue == option.0) { selection.wrappedValue = option.0 }
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                // Encre forte et trait moyen : sur la tuile grise, le gris secondaire en 13 pt
                // était rendu à 4,1:1 (audit du 17/12) ; `ink2` seule, à 5,7:1 sur les pixels,
                // restait signalée par l'auditeur d'Apple cinq passes sur six.
                Text(title)
                    .font(SQFont.body(13, .medium, relativeTo: .footnote))
                    .foregroundStyle(SQColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    Text(options.first { $0.0 == selection.wrappedValue }?.1 ?? "—")
                        .font(SQFont.display(17, .bold, relativeTo: .headline))
                        .foregroundStyle(SQColor.label)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(SQColor.labelSecondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, SQSpace.sm2)
            .padding(.vertical, SQSpace.sm)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .frame(minHeight: 44)
            .sqSurface(SQColor.surfaceMuted, in: RoundedRectangle(cornerRadius: SQRadius.iconTile, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    // MARK: En cours — état du test, valeur en direct, trajet, antenne

    @ViewBuilder
    private var runningPanel: some View {
        // Pendant le trajet : état du test, résultats et arrêt, y compris pendant
        // la pause Wi-Fi. Réduit, il ne garde que l'état du test et l'arrêt.
        // En pause, le bandeau dit déjà l'état : l'opérateur prend sa place.
        if model.isPausedForWiFi {
            HStack(spacing: SQSpace.sm) {
                operatorPill
                Spacer(minLength: 0)
                panelToggle
            }
        } else {
            // Les deux pastilles sur une ligne quand elles y tiennent entières ;
            // sinon l'opérateur passe dessous.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: SQSpace.sm) {
                    statusPill.fixedSize()
                    Spacer(minLength: 0)
                    operatorPill.fixedSize()
                    panelToggle
                }
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    HStack(spacing: SQSpace.sm) {
                        statusPill
                        Spacer(minLength: 0)
                        panelToggle
                    }
                    operatorPill
                }
            }
        }
        if model.isPausedForWiFi {
            pauseBanner
        } else {
            liveReadout
        }
        if !panelCollapsed {
            if !model.isPausedForWiFi {
                currentTestLine
                if let notice = model.liveNotice {
                    Label(notice, systemImage: "arrow.triangle.swap")
                        .font(Self.panelCaption)
                        .foregroundStyle(SQColor.warningInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            sessionTiles
            if let summary = model.summary, summary.count > 0 {
                Text(verbatim: [
                    String(localized: "\(summary.count) test"),
                    String(localized: "réception moyenne \(SQUnits.throughput(mbps: summary.avgDownload))"),
                    summary.minPing.map { String(localized: "latence minimale \(SQUnits.milliseconds($0))") }
                ].compactMap { $0 }.joined(separator: " · "))
                    .font(SQFont.body(12))
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Le bandeau dit déjà « En pause — Wi-Fi détecté » : seul un autre
            // état (prochain test, reprise) mérite sa ligne.
            if model.isPausedForWiFi, model.statusLabel != String(localized: "Prêt"),
               model.statusLabel != String(localized: "En pause — Wi-Fi détecté") {
                Label {
                    Text(model.statusLabel)
                        .font(Self.panelCaption)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "clock").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SQColor.labelSecondary)
                }
            }
            sectorLine
        }
    }

    /// « Test 3 · Réception », « Prochain test dans 320 m » : encre pleine.
    private var statusPill: some View {
        HStack(spacing: 6) {
            if model.livePhase == .ping || model.livePhase == .download || model.livePhase == .upload {
                SQSpinner().controlSize(.small).tint(SQColor.onInk)
            }
            Text(model.statusLabel)
                .font(SQFont.body(13, .semibold, relativeTo: .footnote))
                .foregroundStyle(SQColor.onInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, SQSpace.sm2)
        .padding(.vertical, 6)
        .frame(minHeight: 30)
        .sqGlassFill(SQColor.label, tint: SQColor.label, in: Capsule(style: .continuous), interactive: false)
        .accessibilityElement(children: .combine)
    }

    private var isMeasuringThroughput: Bool {
        model.livePhase == .download || model.livePhase == .upload
    }

    /// Débit en direct pendant la mesure ; sinon la réception du dernier test.
    private var liveReadout: some View {
        let mbps = isMeasuringThroughput ? model.liveMbps : model.liveDownload
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: throughputValue(mbps))
                .font(SQFont.display(44, .bold))
                .monospacedDigit()
                .foregroundStyle(mbps > 0 ? SQColor.label : SQColor.labelTertiary)
                .contentTransition(.numericText())
            Text(verbatim: SQUnits.throughputUnit(mbps: mbps))
                .font(SQFont.body(14, .semibold))
                .foregroundStyle(SQColor.labelSecondary)
            Spacer(minLength: SQSpace.xs)
            if let best = model.summary?.maxDownload, best > 0 {
                Text("Meilleur test \(SQUnits.throughput(mbps: best))")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Valeurs du test courant : se remplissent en direct et RESTENT jusqu'au
    /// test suivant.
    private var currentTestLine: some View {
        Text(verbatim: [
            "\(String(localized: "Latence")) \(model.livePing.map { SQUnits.milliseconds($0) } ?? "—")",
            "\(String(localized: "Réception")) \(throughputValue(model.liveDownload)) \(SQUnits.throughputUnit(mbps: model.liveDownload))",
            "\(String(localized: "Envoi")) \(throughputValue(model.liveUpload)) \(SQUnits.throughputUnit(mbps: model.liveUpload))"
        ].joined(separator: " · "))
            .font(Self.panelCaption)
            .monospacedDigit()
            .foregroundStyle(SQColor.labelSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Distance parcourue, tests et données consommées. Le volume est celui des
    /// speedtests : c'est lui qui pèse sur le forfait.
    private var sessionTiles: some View {
        tileRow([
            ("Distance", distanceText),
            // Mesures terminées, comme le bilan : `testCount` compte aussi les essais ratés.
            ("Tests", "\(model.summary?.count ?? 0)"),
            ("Données", DriveTestViewModel.formattedBytes(model.sessionBytes))
        ])
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progression de la session")
        .accessibilityValue(
            Text("\(distanceText) parcourus, \(DriveTestViewModel.formattedBytes(model.sessionBytes)) de données")
        )
    }

    @ViewBuilder
    private func tileRow(_ items: [(LocalizedStringKey, String)]) -> some View {
        let tiles = ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            VStack(alignment: .leading, spacing: 1) {
                Text(item.0)
                    .font(SQFont.body(10.5, .bold, relativeTo: .caption2))
                    .tracking(10.5 * 0.12)
                    .textCase(.uppercase)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: item.1)
                    .font(SQFont.display(17, .bold, relativeTo: .headline))
                    .monospacedDigit()
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, SQSpace.sm2)
            .padding(.vertical, SQSpace.sm)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .sqSurface(SQColor.surfaceMuted, in: RoundedRectangle(cornerRadius: SQRadius.iconTile, style: .continuous))
        }
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: SQSpace.sm) { tiles }
                .fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(alignment: .top, spacing: SQSpace.sm) { tiles }
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Distance lisible : mètres sous 1 km, puis kilomètres à une décimale.
    private var distanceText: String {
        Self.distanceText(model.distanceMeters)
    }

    /// Par `SQUnits` : le panneau suit la préférence métrique ou impériale, comme le reste
    /// de l'app (un `MeasurementFormatter` suivait la région, et descendait en millimètres).
    private static func distanceText(_ meters: Double) -> String {
        SQUnits.distance(meters: meters)
    }

    /// Bandeau « en pause Wi-Fi » (reprise auto en cellulaire) : ambre teinté.
    private var pauseBanner: some View {
        HStack(spacing: SQSpace.sm2) {
            Image(systemName: "wifi")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(SQColor.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("En pause — Wi-Fi détecté")
                    .font(SQFont.body(14.5, .semibold))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Reprise automatique en cellulaire")
                    .font(SQFont.body(12.5))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, SQSpace.sm2)
        .padding(.vertical, SQSpace.sm)
        .frame(maxWidth: .infinity)
        .background(SQColor.warningSoft, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Session en pause : Wi-Fi détecté, reprise automatique en cellulaire")
    }

    /// Antenne la plus proche, avec l'écart, et la pastille du secteur.
    private var sectorLine: some View {
        HStack(spacing: SQSpace.sm) {
            Image(systemName: model.nearestSite == nil ? "antenna.radiowaves.left.and.right.slash" : "antenna.radiowaves.left.and.right")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(SQColor.labelSecondary)
                .accessibilityHidden(true)
            if let detail = sectorDetail {
                Text(detail)
                    .font(Self.panelCaption)
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("drivetest.sector.detail")
            } else if model.nearestSite == nil {
                Text(sectorTitle)
                    .font(Self.panelCaption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .accessibilityIdentifier("drivetest.sector.title")
            }
            Spacer(minLength: SQSpace.xs)
            if model.nearestSite != nil {
                // L'icône double la couleur : lisible sans distinguer le vert de l'ambre.
                Label {
                    Text(sectorTitle).foregroundStyle(SQColor.label)
                } icon: {
                    Image(systemName: sectorIcon).foregroundStyle(sectorColor)
                }
                    .font(SQFont.body(12, .semibold, relativeTo: .caption))
                    .labelStyle(.titleAndIcon)
                    .padding(.horizontal, SQSpace.sm)
                    .padding(.vertical, 4)
                    .background(sectorSoftColor, in: Capsule(style: .continuous))
                    .fixedSize()
                    .accessibilityIdentifier("drivetest.sector.title")
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Trajet terminé — bilan juste après l'arrêt

    @ViewBuilder
    private func finishedTripPanel(_ recap: DriveTestViewModel.SessionRecap) -> some View {
        HStack(spacing: SQSpace.sm) {
            Label("Trajet terminé", systemImage: "flag.checkered")
                .font(SQFont.body(13, .semibold, relativeTo: .footnote))
                .foregroundStyle(SQColor.successInk)
                .padding(.horizontal, SQSpace.sm2)
                .padding(.vertical, 5)
                .background(SQColor.successSoft, in: Capsule(style: .continuous))
                .accessibilityIdentifier("drivetest.lastTrip.title")
            Spacer(minLength: SQSpace.xs)
            Text(recap.endedAt.formatted(.relative(presentation: .named)))
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
        }
        if let average = recap.averageDownloadMbps, average > 0 {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: SQUnits.throughputValue(mbps: average))
                    .font(SQFont.display(40, .bold))
                    .monospacedDigit()
                    .foregroundStyle(SQColor.label)
                Text("\(SQUnits.throughputUnit(mbps: average)) en moyenne")
                    .font(SQFont.body(14, .semibold))
                    .foregroundStyle(SQColor.labelSecondary)
            }
            .accessibilityElement(children: .combine)
        }
        tileRow([
            ("Distance", Self.distanceText(recap.distanceMeters)),
            ("Tests", "\(recap.testCount)"),
            ("Données", DriveTestViewModel.formattedBytes(recap.bytes))
        ])
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(recap.summaryLine))
        .accessibilityIdentifier("drivetest.lastTrip.summary")
        if let caveat = recap.caveat { caveatLabel(caveat) }
        VStack(spacing: SQSpace.xxs) {
            if let best = recap.maxDownloadMbps, best > 0 {
                recapRow("Réception max", SQUnits.throughput(mbps: best))
            }
            if let minPing = model.summary?.minPing {
                recapRow("Latence minimale", SQUnits.milliseconds(minPing))
            }
        }
        // Empilés : côte à côte, « Partager le trajet » passait sur deux lignes.
        VStack(spacing: SQSpace.xs2) {
            GradientButton("Partager le trajet", systemImage: "square.and.arrow.up") { showDriveShare = true }
                .accessibilityIdentifier("drivetest.lastTrip.share")
            GradientButton("Nouveau trajet", style: .secondary) {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { showsFinishedTrip = false }
            }
            .accessibilityIdentifier("drivetest.newTrip")
        }
        Color.clear.frame(height: 0)
            .sqPresent(isPresented: $showDriveShare) {
                DriveShareSheet(recap: recap, trace: model.lastSessionTrace)
            }
    }

    private func recapRow(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm) {
            Text(label)
                .font(SQType.subhead(.regular))
                .foregroundStyle(SQColor.labelSecondary)
                .layoutPriority(1)
            SQDotLeader()
                .frame(minWidth: SQSpace.md, maxWidth: .infinity)
                .frame(height: 1)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
            Text(verbatim: value)
                .font(SQFont.body(14, .bold, relativeTo: .subheadline))
                .monospacedDigit()
                .foregroundStyle(SQColor.label)
                .layoutPriority(1)
        }
        .frame(minHeight: 28)
        .accessibilityElement(children: .combine)
    }

    private static let mapLegalBand: CGFloat = 20

    /// Légendes du panneau à 13 pt : posées sur le verre, en brun secondaire, elles
    /// tombaient sous le seuil une fois rendues à 12,5 pt (audit, Lot 4c).
    private static var panelCaption: Font { SQFont.body(13, relativeTo: .footnote) }

    private var panelToggle: some View {
        Button {
            Haptics.selection()
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { panelCollapsed.toggle() }
        } label: {
            Image(systemName: panelCollapsed ? "chevron.up" : "chevron.down")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(SQColor.label)
                .frame(width: 36, height: 36)
                .sqSurface(SQColor.surfaceMuted, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityLabel(panelCollapsed ? "Afficher le détail du trajet" : "Réduire le panneau")
        .accessibilityIdentifier("drivetest.panel.toggle")
    }

    private var operatorGuessedFromIP: Bool {
        model.displayedOperatorLabel != nil && model.operatorSource == .internetAccess
    }

    private var operatorRowTitle: String {
        if let label = model.displayedOperatorLabel { return label }
        return model.operatorDetectionGaveUp
            ? String(localized: "Opérateur non détecté")
            : String(localized: "Opérateur en cours de détection…")
    }

    /// « Détection en cours… » restait affiché indéfiniment quand l'opérateur
    /// n'était pas résolvable — WiFi, VPN, ou pays absent du registre. Après
    /// plusieurs échecs on annonce le résultat et ses conséquences, plutôt que de
    /// laisser tourner un message d'attente qui n'attend plus rien. Pendant la
    /// détection, le titre suffit : pas de sous-titre qui le répète.
    private var operatorRowSubtitle: String? {
        if model.displayedOperatorLabel != nil {
            switch model.operatorSource {
            case .sim: return String(localized: "Information SIM")
            case .internetAccess: return String(localized: "Deviné par l’adresse IP")
            case nil: return String(localized: "Opérateur non détecté")
            }
        }
        guard model.operatorDetectionGaveUp else { return nil }
        return String(localized: "L’opérateur ne peut pas être confirmé. Les résultats restent disponibles dans ton historique.")
    }

    /// Palette UIKit par clé d'opérateur (MAJ), pour colorer les marqueurs carte.
    private var operatorPalette: [String: UIColor] {
        var map: [String: UIColor] = [:]
        for op in model.availableOperators {
            map[op.key.uppercased()] = UIColor(model.operatorColor(op.key))
        }
        if let key = model.displayedOperatorKey {
            map[key.uppercased()] = UIColor(model.operatorColor(key))
        }
        return map
    }

    private func throughputValue(_ mbps: Double) -> String {
        mbps > 0 ? SQUnits.throughputValue(mbps: mbps) : "—"
    }

    @ViewBuilder
    private var actionButton: some View {
        if model.isRunning {
            VStack(spacing: SQSpace.xs2) {
                // La cadence est désormais liée à la DISTANCE : à l'arrêt (bouchon,
                // point précis à mesurer) aucun test ne partirait jamais. Ce bouton
                // est l'échappatoire, et il n'a de sens que dans ce cas.
                if !model.isPausedForWiFi && !panelCollapsed {
                    GradientButton("Tester maintenant", systemImage: "bolt.fill", style: .secondary) {
                        Haptics.selection()
                        model.requestImmediateTest()
                    }
                }
                GradientButton("Arrêter le drive test", systemImage: "stop.fill", style: .destructive) { confirmingStop = true }
            }
        } else if !(showsFinishedTrip && model.lastSessionRecap != nil) {
            GradientButton(startButtonTitle, systemImage: "play.fill") { requestStart() }
                .accessibilityIdentifier("drivetest.start")
        }
    }

    private func requestStart() {
        let report = DriveTestPreflightPolicy.evaluate(.current(services: services))
        guard !report.isReady else {
            model.start()
            return
        }
        preflightReport = report
    }

    private func handlePreflightAction(_ action: DriveTestPreflightIssue.Action) {
        switch action {
        case .none:
            break
        case .requestLocation:
            preflightReport = nil
            services.location.requestWhenInUse()
        case .openSettings:
            preflightReport = nil
            guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
            UIApplication.shared.open(url)
        }
    }

    private var startButtonTitle: String { String(localized: "Démarrer le Drive Test") }

    // MARK: Dérivés UI

    private var sectorIcon: String {
        guard model.nearestSite != nil else { return "antenna.radiowaves.left.and.right.slash" }
        return model.inSector ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
    }

    private var sectorColor: Color {
        guard model.nearestSite != nil else { return SQColor.labelSecondary }
        return model.inSector ? SQColor.success : SQColor.warning
    }

    /// Teinte douce de la pastille du statut secteur (olive / ambre / neutre).
    private var sectorSoftColor: Color {
        guard model.nearestSite != nil else { return SQColor.surfaceMuted }
        return model.inSector ? SQColor.successSoft : SQColor.warningSoft
    }

    private var sectorTitle: String {
        guard model.nearestSite != nil else { return String(localized: "Recherche d'antennes…") }
        return model.inSector ? String(localized: "Dans le secteur") : String(localized: "Hors secteur")
    }

    private var sectorDetail: String? {
        guard let distance = model.nearestDistanceMeters else { return nil }
        let distanceText = SQUnits.distance(meters: distance)
        if let offset = model.sectorOffsetDegrees {
            return String(localized: "Antenne la plus proche · \(distanceText) · écart \(Int(offset.rounded()))°")
        }
        return String(localized: "Antenne la plus proche · \(distanceText)")
    }
}

/// ⓘ VoiceOver seulement quand le terme s'applique.
/// Confirmation avant d'arrêter un trajet, bouton ou flèche retour. Un modificateur à part : l'écran
/// garde la même profondeur de type (voir `DriveTestView.body`).
private struct DriveTestStopConfirmation: ViewModifier {
    @Binding var isPresented: Bool
    /// Le toucher venait de la flèche retour : on quitte l'écran une fois le trajet arrêté.
    @Binding var leavesAfterStop: Bool
    @ObservedObject var model: DriveTestViewModel
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .sqConfirmation("Arrêter le trajet ?", isPresented: $isPresented, cancelTitle: "Continuer le trajet",
                            onCancel: { leavesAfterStop = false }) {
                SQAction("Arrêter et enregistrer", role: .destructive) { model.stop() }
            } message: {
                Text("Le trajet s’arrête et s’enregistre. Pour reprendre, il faudra lancer un nouveau trajet.")
            }
            .onChangeCompat(of: isPresented) { _, presented in
                guard !presented, leavesAfterStop else { return }
                leavesAfterStop = false
                if !model.isRunning { dismiss() }
            }
    }
}
