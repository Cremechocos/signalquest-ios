import SwiftUI
import UIKit
import CoreLocation
import os

private let speedtestQALogger = Logger(subsystem: "fr.signalquest.ios", category: "SpeedtestQA")

/// L'information accompagne le bouton. Seule une demande extérieure à l'app
/// doit encore être confirmée, quel que soit le réseau.
enum SpeedtestDataNotice {
    /// Débits de référence « 5G très rapide » : 1 Gb/s reçus et 100 Mb/s envoyés, en Mo/s décimaux.
    static let referenceMegabytesPerSecond = 125 + 12.5

    /// Réception et envoi d'un test à ces débits, chauffe (2 à 3 s par sens) comprise (SPD-9).
    /// Au-delà de 1 Go, arrondi au dixième supérieur : c'est un ordre de grandeur, jamais trop bas.
    static func maxMegabytes(durationSeconds: Int) -> Int {
        let duration = max(1, durationSeconds)
        let warmUp = min(SpeedtestEngineConfig.iperf3OmitSeconds, max(2, duration / 4))
        let total = Double(warmUp + duration) * referenceMegabytesPerSecond
        let step = total >= 1_000 ? 100.0 : 50.0
        return Int((total / step).rounded(.up) * step)
    }

    /// « 1,5 Go » au-dessus de 1 000 Mo, sinon « 750 Mo » : l'unité suit la langue du système.
    static func amount(megabytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .decimal
        formatter.allowedUnits = [.useMB, .useGB]
        return formatter.string(fromByteCount: Int64(megabytes) * 1_000_000)
    }

    static func message(for network: NetworkPathStatus, tests: Int, durationSeconds: Int = 10) -> String? {
        guard network.connection == .cellular || network.isConstrained else { return nil }
        let amount = amount(megabytes: maxMegabytes(durationSeconds: durationSeconds))
        let usage = tests > 1
            ? String(localized: "\(tests) tests peuvent consommer jusqu’à environ \(amount) chacun en 5G très rapide.")
            : String(localized: "Ce test peut consommer jusqu’à environ \(amount) en 5G très rapide.")
        if network.isConstrained {
            return String(localized: "Le Mode données faibles est activé.") + " " + usage
        }
        return usage
    }
}

struct SpeedtestView: View {
    private let guestMode: Bool
    /// Membre connecté : le reçu de classement ouvre son Classement (« Voir ma place »).
    private let user: AuthUser?
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var router: AppRouter
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.sqDockEdge) private var dockEdge
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Environment(\.sqIsWideAndShort) private var isShort
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Défaut « Auto » : préflight hybride iPerf3 (OVH/Bouygues/Scaleway/MilkyWan)
    // + Cloudflare, le plus rapide gagne.
    @AppStorage("speedtest_download_target") private var downloadTargetRaw = SpeedtestDownloadTarget.hybridAuto.rawValue
    // Défaut 10 s : méthodologie v6 commune avec Android (b40baca2). Réglable de
    // 5 à 30 s pour le test ponctuel seulement : le Drive Test a sa propre durée
    // (`drive_test_duration_seconds`), sinon 30 s ici triplaient le volume de
    // chaque test du trajet (MES-26).
    @AppStorage("speedtest_duration_seconds") private var durationSeconds = 10
    @AppStorage("speedtest_download_streams") private var downloadStreams = 0
    @AppStorage("speedtest_upload_streams") private var uploadStreams = 0
    @AppStorage("speedtest_reliability_mode") private var reliabilityMode = true
    /// Serveur LibreSpeed choisi manuellement (hostname). Vide = le plus proche.
    @AppStorage("speedtest_librespeed_host") private var libreSpeedHost = ""
    /// POP iPerf3 choisi dans le catalogue distant (id de catalogue). Persisté à
    /// part de la cible, comme `libreSpeedHost` : la cible dit QUEL moteur, celui-ci
    /// dit LEQUEL de ses serveurs.
    @AppStorage("speedtest_iperf_server_id") private var iperfServerId = ""
    /// Nombre de tests enchaînés en rafale (1 = test simple). La distance entre
    /// tests et le plafond de données se règlent dans le Drive Test lui-même.
    @AppStorage("speedtest_burst_count") private var burstCount = 1
    /// Les anciens speedtests cellulaires sont publiés à leur tour (hors zones
    /// privées) : on le dit une fois, au-dessus de l'historique où l'on masque un test.
    @AppStorage("speedtest_map_publication_notice_seen_v1") private var mapPublicationNoticeSeen = false
    /// Débit (speedtest) ou Expérience (vidéo, pages, jeu, envoi) : maquette v3 du 26/10.
    @State private var mode: SpeedtestMode = .throughput
    @State private var phase: SpeedtestPhase = .idle
    /// Hauteur visible de l'écran : sur iPhone SE ou 8, le cadran pleine taille
    /// repoussait « Lancer le test » sous la barre d'onglets (UI-01).
    @State private var viewportHeight: CGFloat = 0
    @State private var result: SpeedtestRunResult?
    @State private var liveProgress = SpeedtestLiveProgress(phase: .idle)
    @State private var transferGeneration = 0
    @State private var liveActivity = SpeedtestLiveActivityController()
    @State private var background = BackgroundTaskScope()
    /// Progression d'une rafale (test courant, total) — nil hors rafale.
    @State private var burstProgress: (index: Int, total: Int)?
    @State private var burstSummary: SpeedtestBurstSummary?
    /// Résultats déjà mesurés de la rafale en cours : `stop()` s'en sert pour
    /// afficher le bilan partiel (la tâche annulée ne le publie plus).
    @State private var burstResults: [SpeedtestRunResult] = []
    /// La feuille « localisation désactivée » ne s'affiche qu'une fois par
    /// lancement de l'app (MES-09).
    @MainActor private static var deniedLocationSheetShown = false
    /// Test demandé par Siri, un raccourci ou le Centre de contrôle (MES-34).
    @State private var confirmExternalStart = false
    /// Octets échangés par le dernier test, mesurés par `SpeedtestDataMeter`.
    @State private var lastRunBytes: Int?
    @State private var history: [SpeedtestRunResult] = []
    /// Tests de l'historique pas encore partis vers le serveur (« À envoyer »).
    @State private var pendingHistoryIds: Set<UUID> = []
    /// Derniers tests du compte, tous appareils (UI-12). Vide en invité.
    @State private var accountHistory: [SocialShareableSpeedtest] = []
    /// « Tous · Speedtests · Expérience » ; visible seulement avec un test d'expérience.
    @State private var historyKind: HistoryKind = .all
    /// Dernière page chargée des tests du compte, et s'il en reste après.
    @State private var accountPage = 1
    @State private var accountHasMore = false
    @State private var loadingHistory = true
    @State private var accountHistoryUnavailable = false
    @State private var loadingMoreAccountHistory = false
    @State private var accountMoreFailed = false
    @State private var selectedAccountTest: SocialShareableSpeedtest?
    @State private var showHistory = false
    private enum AfterHistory { case confirmStart, start, driveTest }
    @State private var afterHistory: AfterHistory?
    @State private var historyLocalDetail: SpeedtestRunResult?
    @State private var historyAccountDetail: SocialShareableSpeedtest?
    @State private var failedSaveID: UUID?
    @State private var isRetryingPendingSave = false
    /// Échec du MOTEUR de test (≠ échec de synchronisation) : carte dédiée
    /// dont le bouton relance le test au lieu de re-envoyer l'historique.
    @State private var runErrorMessage: String?
    /// Nature de `runErrorMessage` : un changement de réseau ou un Drive Test
    /// en cours ne sont pas des échecs, leur carte le dit autrement.
    @State private var runErrorKind: RunErrorKind = .failure
    /// Test de l'historique ouvert en fiche détaillée.
    @State private var detailResult: SpeedtestRunResult?
    /// Reçu de classement joint à l'accusé de réception du test qui vient de finir.
    @State private var singleResultID: UUID?
    @State private var resultReceipt: PresentedLeaderboardReceipt?
    @State private var leaderboardReceipt: PresentedLeaderboardReceipt?
    /// Pages poussées depuis Tester, derrière une seule destination (voir `SQPush`).
    private enum Page: Hashable { case driveTest, notifications, leaderboard }
    @State private var page: Page?
    /// Mesure du reçu : « Voir ma place » ouvre le Classement sur l'upload quand le reçu le montre.
    @State private var leaderboardCategory = "download"
    /// Débit habituel de l'opérateur autour du dernier test (carte verdict).
    @State private var typicalNearby: SpeedtestVerdictCard.Typical?
    /// Tracé de la phase de débit en cours, sous l'anneau.
    @State private var sparkPoints: [SpeedtestSparkline.Point] = []
    @State private var sparkPhase = -1
    @State private var idlePingStart: TimeInterval?
    @State private var idlePingEnd: TimeInterval?
    @State private var runTask: Task<Void, Never>?
    /// Identité de la session propriétaire de l'état partagé. Une tâche annulée
    /// peut terminer après qu'une nouvelle session a démarré ; elle ne doit alors
    /// ni vider `runTask`, ni arrêter la Live Activity de la nouvelle mesure.
    @State private var runSessionID: UUID?
    /// Invalide les mises à jour déjà en file à chaque mesure et chaque arrêt.
    @State private var runGeneration: Int = 0
    @State private var showSettings = false
    @State private var showLocationPriming = false
    @State private var primingDenied = false
    @State private var currentNetworkStatus: NetworkPathStatus = .unknown
    /// Opérateur résolu par IP (ASN) côté backend — repli quand CoreTelephony ne
    /// renvoie rien (iOS 16.4+). Nul sous VPN (l'IP refléterait le tunnel).
    @State private var detectedOperator: DetectedOperator?
    @State private var runStartConnection: NetworkConnectionKind?
    @State private var runStartNetworkDisplayName: String?
    @State private var networkAbortMessage: String?
    /// VPN actif : on masque la publication carte et on affiche un avertissement
    /// (sous tunnel, l'opérateur réel n'est pas détectable).
    @State private var isVPNActive = false
    @State private var didRunQASpeedtest = false
    /// Copie qui invalide réellement SwiftUI après un rafraîchissement du catalogue.
    /// Lire directement une globale verrouillée dans le picker ne déclenchait aucun rendu.
    @State private var iperfCatalogServers = activeIPerfServers
    // Partage : le résultat ouvre d'abord un aperçu exact. Le PNG et la feuille
    // système ne sont créés qu'après confirmation des métadonnées publiées.
    @State private var sharePreviewResult: SpeedtestRunResult?

    /// Invité : ouvre « Mes tests partagés » (feuille tenue par la racine de l'app).
    private let showGuestReceipts: (() -> Void)?

    init(guestMode: Bool = false, user: AuthUser? = nil, showGuestReceipts: (() -> Void)? = nil) {
        self.guestMode = guestMode
        self.user = user
        self.showGuestReceipts = showGuestReceipts
    }

    /// Fournisseur affiché dans le bandeau, lié au chemin réellement mesuré.
    ///
    /// En Wi‑Fi, le nom vient de l'IP/ASN (le FAI de la box), jamais de
    /// CoreTelephony qui décrit la SIM inactive. En cellulaire, le résultat puis
    /// le chemin radio priment. Cette séparation évite qu'une SIM SFR fasse croire
    /// qu'un test lancé sur une box Orange utilise le réseau mobile SFR.
    private var headerOperatorName: String? {
        let connection = result?.connectionType ?? currentNetworkStatus.connection
        switch connection {
        case .wifi:
            return result?.accessOperatorName
                ?? (detectedOperator?.shortLabel ?? detectedOperator?.label).map(SQBrand.accessProviderName)
        case .cellular:
            // AIRMOB-1 : à défaut de réseau, la marque seule d'un MVNO multi-réseaux.
            let name = result?.displayOperatorName
                ?? currentNetworkStatus.operatorName
                ?? detectedOperator?.shortLabel
                ?? detectedOperator?.label
                ?? detectedOperator?.brandWithoutNetwork
            // Nom complet, comme sur l'image de partage (demande du 25/12).
            let label = SQBrand.operatorName(name) ?? name
            return label.map { result?.withRoaming($0) ?? $0 }
        case .wired, .other:
            return nil
        }
    }

    /// Résout l'opérateur via IP (ASN) côté backend, en transmettant l'état VPN
    /// détecté localement. Silencieux en cas d'échec (repli sur l'API device).
    private func resolveDetectedOperator() async {
        guard !AppEnvironment.runsOfflineSpeedtestQA else { return }
        detectedOperator = await services.networkOperator.resolve(viaVpn: VPNDetector.isActive())
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                content(scrollProxy: scrollProxy)
            }
            // Directement sur le ScrollView (avant tout wrap) : rétraction du dock.
            .sqDockAutoMinimize()
            .onChangeCompat(of: isRunning) { _, running in
                guard running else { return }
                // GO peut encore être visible après défilement, notamment sur SE.
                scrollProxy.scrollTo(Self.topAnchor, anchor: .top)
            }
        }
        // En invité, garder « Mes tests partagés » directement dans Tester.
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestinationItemCompat($page) { page in
            switch page {
            case .driveTest:
                DriveTestView(services: services)
            case .notifications:
                NotificationsCenterView(service: services.notifications, badge: services)
            case .leaderboard:
                LeaderboardsView(service: services.leaderboards, gamification: services.gamification, user: user,
                                 category: leaderboardCategory)
            }
        }
        .sqPresent(item: $leaderboardReceipt) { presented in
            LeaderboardReceiptSheet(
                receipt: presented.receipt,
                countedAt: presented.countedAt,
                onShowLeaderboard: user == nil ? nil : {
                    leaderboardCategory = presented.receipt.shown?.category == .upload ? "upload" : "download"
                    page = .leaderboard
                }
            )
        }
        // F4 : « Lance un Drive Test » (Siri/Raccourcis) → présente Drive Test
        // une fois l'onglet Speed actif.
        .onReceive(router.$pendingDriveTest) { pending in
            if pending {
                router.pendingDriveTest = false
                performAfterHistory(.driveTest)
            }
        }
        // Siri, raccourci ou contrôle iOS 18 : proposer le test tout de suite,
        // mais le lancer seulement sur confirmation (MES-34).
        .onReceive(router.$pendingSpeedtestStart) { pending in
            guard pending else { return }
            router.pendingSpeedtestStart = false
            guard !isRunning, services.experienceSessionIfCreated?.running != true else { return }
            performAfterHistory(.confirmStart)
        }
        // La capsule de l'Accueil : un toucher dans l'app vaut accord, pas de confirmation.
        .onReceive(router.$pendingSpeedtestStartInApp) { pending in
            guard pending else { return }
            router.pendingSpeedtestStartInApp = false
            performAfterHistory(.start)
        }
        // Confirmation Halo : « Annuler » toujours visible et Échap la ferme. Le texte ne dit pas d'où
        // vient la demande (Siri, raccourci ou clavier) : il ne pouvait pas le savoir.
        .sqConfirmation("Lancer un test de débit ?", isPresented: $confirmExternalStart) {
            SQAction("Lancer le test") { startFromShortcut() }
        } message: {
            if let dataNotice { Text(verbatim: dataNotice) }
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { viewportHeight = proxy.size.height }
                    .onChangeCompat(of: proxy.size.height) { _, height in viewportHeight = height }
            }
        }
        .signalQuestBackground()
        // L'action de l'onglet, au-dessus de la barre, en Drive Test seulement (choix d'Alexandre
        // du 16/12) : en Débit, elle doublait le GO, et l'Expérience a son propre bouton.
        // Retirée dès qu'une page est ouverte : sur le Drive Test lui-même, elle le proposait encore.
        .modifier(SQDriveAction(model: services.driveTest, visible: mode == .driveTest && page == nil,
                                open: { page = .driveTest }))
        .sqTabAction("Rechercher", systemImage: "magnifyingglass", identifier: "speedtest.search", tab: .speed,
                     isShown: searchesFromSide && page == nil) { router.openSearch() }
        .sqPresent(item: $detailResult) { localDetail($0) }
        .sqPresent(item: $selectedAccountTest) { accountDetail($0) }
        .sqPresent(isPresented: $showHistory, onDismiss: {
            historyLocalDetail = nil
            historyAccountDetail = nil
            if let action = afterHistory {
                afterHistory = nil
                performAfterHistory(action)
            }
        }) { historySheet }
        .sqPresent(item: $sharePreviewResult) { selectedResult in
            SpeedtestSharePreviewSheet(
                result: selectedResult,
                theme: SQShareCardTheme.current(colorScheme: colorScheme)
            )
        }
        .sqPresent(isPresented: $showSettings) { settingsSheet }
        .sqPresent(isPresented: $showLocationPriming) {
            LocationPrimingSheet(
                isDenied: primingDenied,
                onAllow: { showLocationPriming = false; dispatchConfiguredRun(requestLocation: true) },
                onSkip: { showLocationPriming = false; dispatchConfiguredRun(requestLocation: false) }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .task(id: result?.id) { await loadTypicalNearby(for: result) }
        .task {
            // L'historique du compte n'attend pas l'identification de
            // l'opérateur, le catalogue iPerf ni les renvois en attente.
            guard !AppEnvironment.runsOfflineSpeedtestQA,
                  !AppEnvironment.showsSpeedtestSharePreviewQA else {
                loadingHistory = false
                return
            }
            await loadAccountHistory()
            await services.experienceHistory.refresh()
        }
        .task {
            // Le scénario hors ligne attend le bouton GO, sans autorun ni synchronisation.
            guard !AppEnvironment.runsOfflineSpeedtestQA else { return }
            DriveTestViewModel.migrateLegacyDataCap()
            // Ancienne option « Trajet » (0) : un test simple désormais.
            if burstCount < 1 { burstCount = 1 }
            if await presentSpeedtestSharePreviewQAIfNeeded() { return }
            presentLeaderboardReceiptQAIfNeeded()
            // L'historique est local : l'afficher tout de suite, avant les appels
            // réseau ci-dessous qui peuvent traîner hors couverture (MES-04).
            history = await services.speedtest.history()
            await refreshPendingSaves()
            // Relecture fraîche de CoreTelephony (opérateur/techno) à l'ouverture
            // de la page, plutôt que le dernier statut publié au démarrage.
            services.networkPath.refreshNow()
            currentNetworkStatus = services.networkPath.status
            isVPNActive = VPNDetector.isActive()
            await resolveDetectedOperator()
            // Catalogue des POPs iPerf3 : rafraîchi ICI et pas pendant un test — le
            // catalogue doit rester figé pour la durée d'une mesure, sinon l'id
            // publié pourrait ne plus correspondre au serveur réellement mesuré.
            // Best-effort : une API injoignable laisse le catalogue précédent.
            await services.iperfCatalog.refreshIfNeeded()
            iperfCatalogServers = activeIPerfServers
            await services.speedtest.retryPendingSaves()
            history = await services.speedtest.history()
            await refreshPendingSaves()
            await runQASpeedtestIfNeeded()
        }
        .onReceive(services.networkPath.$status) { status in
            handleNetworkStatusUpdate(status)
        }
        // Un test d'expérience enregistré rejoint l'historique commun.
        .onReceive(services.experienceSession.$lastTest.dropFirst()) { _ in
            Task { await services.experienceHistory.refresh() }
        }
        .onChangeCompat(of: scenePhase) { _, newValue in
            // Le test CONTINUE en arrière-plan (assertion `beginBackgroundTask`).
            // Au retour au premier plan, on resynchronise l'historique au cas où
            // un test/rafale se serait terminé pendant l'absence.
            if newValue == .active { isVPNActive = VPNDetector.isActive() }
            if newValue == .active, runTask == nil {
                Task {
                    history = await services.speedtest.history()
                    await refreshPendingSaves()
                    await services.experienceHistory.refresh()
                }
            }
        }
    }

    /// Un seul état à l'écran, comme signalquest.fr/speedtest et Android (piste A) :
    /// le GO au repos, les courbes puis la jauge pendant la mesure, la réception moyenne à la fin.
    /// Le détail de l’historique s’ouvre à la demande, hors du parcours de mesure.
    private func content(scrollProxy: ScrollViewProxy) -> some View {
        VStack(spacing: SQSpace.xl) {
            header
                .id(Self.topAnchor)

            switch mode {
            case .experience:
                ExperienceTestsView(model: services.experienceSession) {
                    scrollProxy.scrollTo(Self.topAnchor, anchor: .top)
                }
                .frame(maxWidth: Self.readingWidth)
            case .driveTest:
                SpeedtestDriveTestPanel(model: services.driveTest)
                    .frame(maxWidth: Self.readingWidth)
            case .throughput:
                throughputContent
            }
        }
        .padding(.horizontal, SQSpace.lg)
        .padding(.top, SQSpace.sm)
        .padding(.bottom, SQSpace.huge + SQSpace.huge)
        .sqReadableWidth(isUnfolded ? 980 : 700)
    }

    /// Colonne de lecture (700 pt) moins ses marges.
    private static let readingWidth: CGFloat = 700 - SQSpace.lg * 2

    /// iPhone Duo déplié : large et bas. GO à gauche, les derniers tests à droite (choix d'Alexandre du
    /// 25/12) ; pendant la mesure, le cadran à gauche, les étapes et « Arrêter » à droite.
    private var isUnfolded: Bool { isShort && horizontalSize == .regular && dynamicTypeSize < .xxLarge }

    /// Une seule structure, en ligne ou en colonne : plier le téléphone garde le GO, le cadran et leur état.
    private func columns(_ sideBySide: Bool, spacing: CGFloat, alignment: VerticalAlignment = .top) -> AnyLayout {
        sideBySide ? AnyLayout(HStackLayout(alignment: alignment, spacing: SQSpace.xxl)) : AnyLayout(VStackLayout(spacing: spacing))
    }

    /// Le speedtest : GO, mesure, résultat, puis l'historique.
    private var throughputContent: some View {
        // Pas pendant la mesure : l'historique y est caché, et le relire à chaque image coûterait.
        let recent = isUnfolded && !isMeasuring
            ? SpeedtestAccountHistory.recent(local: history, account: accountHistory, limit: 5) : []
        let layout = columns(!recent.isEmpty, spacing: SQSpace.xl)
        return layout {
            VStack(spacing: SQSpace.xl) { testContent(showsHistory: recent.isEmpty) }
                .frame(maxWidth: .infinity)
            if !recent.isEmpty {
                recentTests(recent).frame(maxWidth: .infinity)
            }
        }
    }

    private func recentTests(_ tests: [SpeedtestAccountHistory.Latest]) -> some View {
        VStack(spacing: SQSpace.xs) {
            HStack(spacing: SQSpace.sm) {
                Text("Derniers tests")
                    .font(SQFont.body(17, .bold, relativeTo: .headline))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                historyButton(hasLatest: true)
            }
            VStack(spacing: 0) {
                ForEach(Array(tests.enumerated()), id: \.element.id) { index, test in
                    if index > 0 { historyDivider }
                    Button {
                        Haptics.selection()
                        switch test {
                        case .local(let local): detailResult = local
                        case .account(let account): selectedAccountTest = account
                        }
                    } label: {
                        switch test {
                        case .local(let local):
                            SpeedtestRecordLabel(result: local, isPending: pendingHistoryIds.contains(local.id) || failedSaveID == local.id)
                        case .account(let account):
                            SpeedtestRecordLabel(account: account)
                        }
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .accessibilityHint("Voir le détail du test")
                    .accessibilityIdentifier("speedtest.recent.\(index)")
                }
            }
            .padding(.vertical, 2)
            .sqCardBackground()
            guestReceiptsRow
                .padding(.top, SQSpace.sm)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("speedtest.recent")
    }

    @ViewBuilder
    private func testContent(showsHistory: Bool) -> some View {
        if isVPNActive {
            alertCard(
                title: "VPN actif",
                message: String(localized: "Ton opérateur ne peut pas être détecté : ce test ne sera pas publié sur la carte."),
                systemImage: "lock.shield",
                tone: .warning
            )
        }

        stage(showsHistory: showsHistory)

        if let burstSummary {
            burstSummaryCard(burstSummary)
                .accessibilityIdentifier("speedtest.burst.summary")
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        }

        if let runErrorMessage, !isRunning {
            runErrorCard(runErrorMessage)
                .transition(.opacity)
        }

        // Le message brut du serveur (« not found »…) ne dit rien à
        // l'utilisateur : la carte dit ce qui arrive au résultat.
        if failedSaveID != nil {
            alertCard(
                title: "Speedtest non synchronisé",
                message: String(localized: "Le résultat est gardé sur ton iPhone. Il partira dès que le serveur répondra."),
                systemImage: "exclamationmark.icloud",
                tone: .danger,
                actionTitle: "Réessayer",
                actionStyle: .secondary,
                isBusy: isRetryingPendingSave
            ) {
                guard !isRetryingPendingSave else { return }
                isRetryingPendingSave = true
                Task {
                    defer { isRetryingPendingSave = false }
                    do {
                        try await services.speedtest.retryPendingSavesReporting()
                    } catch {
                        // La file reste en attente, garder la possibilité de réessayer.
                    }
                    history = await services.speedtest.history()
                    await refreshPendingSaves()
                }
            }
            .transition(.opacity)
        }

        if !isRunning, showsHistory {
            if result != nil { historyAccess(showsLatest: false) }
            guestReceiptsRow
        }
    }

    /// La mesure est à l'écran, et non son résultat (qui reste affiché pendant la sauvegarde).
    private var isMeasuring: Bool {
        isRunning && (burstProgress != nil || result == nil || (phase != .saving && phase != .finished))
    }

    /// L'invité accède à ses reçus même sans aucun résultat conservé sur l'appareil.
    @ViewBuilder
    private var guestReceiptsRow: some View {
        if guestMode, let showGuestReceipts {
            Button(action: showGuestReceipts) {
                SQListRow("Mes tests partagés",
                          subtitle: "Tu peux supprimer ceux que tu as envoyés sans compte.",
                          systemImage: "doc.text.magnifyingglass") {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SQColor.labelTertiary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, SQSpace.cardPadding)
                .padding(.vertical, SQSpace.sm2)
                .sqCardBackground()
            }
            .buttonStyle(SQPressButtonStyle())
            .accessibilityIdentifier("speedtest.guestReceipts")
        }
    }

    private static let topAnchor = "speedtest.top.anchor"

    /// GO au repos, courbes puis jauge pendant la mesure, résultat une fois le test fini.
    @ViewBuilder
    private func stage(showsHistory: Bool) -> some View {
        // Dès que la mesure simple est disponible, garder ses chiffres à
        // l'écran pendant la sauvegarde. Une rafale reste arrêtable entre tests.
        if isMeasuring {
            runStage
                .transition(.opacity)
        } else if let result {
            SpeedtestResultSummary(
                result: result,
                deviceBytes: lastRunBytes,
                typical: typicalNearby,
                restartTitle: restartTitle,
                onRestart: start,
                // Même fiche que depuis l'historique (choix du 04/11 : une seule fiche).
                onDetails: { detailResult = result },
                // Le partage quitte l'en-tête pour la carte du résultat (refonte du 16/12).
                onShare: {
                    Haptics.light()
                    sharePreviewResult = result
                },
                onSettings: openSettings,
                settingsSummary: settingsSummary,
                saving: isRunning && phase == .saving,
                pending: pendingHistoryIds.contains(result.id) || failedSaveID == result.id,
                compact: stageScale < 0.84 || isUnfolded,
                receipt: resultReceipt?.receipt,
                onReceipt: {
                    guard let resultReceipt else { return }
                    Haptics.selection()
                    leaderboardReceipt = resultReceipt
                }
            )
            // Une apparition par test, pas à chaque retour sur l'onglet.
            .id(result.id)
            dataNoticeLabel
        } else {
            idleStage(showsHistory: showsHistory)
                .transition(.opacity)
        }
    }

    /// Écrans courts (iPhone SE, 8) : le GO et l'anneau rétrécissent pour garder
    /// « Arrêter » et le dernier test au-dessus de la barre d'onglets (UI-01).
    private var stageScale: CGFloat {
        // Déplié, l'historique et les étapes sont à côté : la hauteur revient au GO et au cadran.
        if isUnfolded { return viewportHeight > 0 ? min(1, max(0.6, (viewportHeight - 230) / 300)) : 1 }
        // En grand texte, la ligne réseau/serveur prend une ligne de plus : le GO lui laisse la place.
        let largeText = dynamicTypeSize.isAccessibilitySize
        return viewportHeight > 0
            ? min(1, max(largeText ? 0.55 : 0.68, (viewportHeight - 320 - (largeText ? 40 : 0)) / 340)) : 1
    }

    // MARK: - Repos

    private func idleStage(showsHistory: Bool) -> some View {
        VStack(spacing: SQSpace.sm2) {
            networkLine
            SpeedtestGoButton(action: start)
                .scaleEffect(stageScale)
                .frame(width: 300 * stageScale, height: 300 * stageScale)
            settingsLine
            dataNoticeLabel
            if showsHistory { historyAccess(showsLatest: true) }
        }
        .frame(maxWidth: .infinity)
    }

    /// Sur la ligne du haut, garder la largeur du serveur flexible. Le changement
    /// de cible ne doit pas décaler le cadran et le bouton d'arrêt.
    private var networkLine: some View {
        let network = AppEnvironment.runsOfflineSpeedtestQA ? "QA hors ligne" : currentNetworkStatus.displayName
        let label = [headerOperatorName, network].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let idle = downloadTarget == .hybridAuto ? String(localized: "Auto") : idleServerLabel
        let server = isRunning ? liveProgress.serverName ?? idleServerLabel : idle
        let symbol = currentNetworkStatus.connection == .wifi ? "wifi" : "cellularbars"
        let icon = Image(systemName: services.networkPath.isOnline ? symbol : "wifi.slash")
            .foregroundStyle(services.networkPath.isOnline ? SQColor.success : SQColor.danger)
        let networkText = Text(verbatim: label)
            .accessibilityIdentifier(isRunning ? "speedtest.network" : "speedtest.networkLine")
        let serverText = Text(verbatim: server)
            .accessibilityIdentifier(isRunning ? "speedtest.server" : "speedtest.idleServer")
        // Grand texte : le réseau puis le serveur, chacun sur sa ligne, à la taille du texte (plafonnée
        // pour que GO reste à l'écran) ; sinon une seule ligne qui peut rétrécir un peu.
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 2) {
                    HStack(spacing: 7) { icon.accessibilityHidden(true); networkText }
                    serverText
                }
                .lineLimit(2)
                .multilineTextAlignment(.center)
            } else {
                HStack(spacing: 7) {
                    icon.accessibilityHidden(true)
                    networkText.layoutPriority(1)
                    Text(verbatim: "/").foregroundStyle(SQColor.labelTertiary).accessibilityHidden(true)
                    serverText
                }
                .lineLimit(1)
                .minimumScaleFactor(0.78)
            }
        }
        .font(SQFont.body(13, .semibold, relativeTo: .footnote))
        .foregroundStyle(SQColor.ink2)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .frame(maxWidth: .infinity)
    }

    private func openSettings() {
        guard !isRunning else { return }
        Haptics.selection()
        showSettings = true
    }

    private var settingsLine: some View {
        Button(action: openSettings) {
            HStack(spacing: 6) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 12, weight: .semibold))
                    .accessibilityHidden(true)
                Text(verbatim: settingsSummary)
                    .font(SQFont.body(12.5, .semibold, relativeTo: .footnote))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                    .minimumScaleFactor(0.85)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(SQColor.chipInk)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .sqGlassFill(SQColor.chip, in: Capsule(style: .continuous), interactive: false)
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(SQPressButtonStyle())
        .disabled(isRunning)
        .accessibilityHint(Text("Réglages du test"))
        .accessibilityIdentifier("speedtest.settings")
    }

    private var settingsSummary: String {
        let count = burstCount > 1 ? String(localized: "\(burstCount) tests") : String(localized: "1 test")
        return [count, idleServerLabel, String(localized: "\(durationSeconds) s par sens")].joined(separator: " · ")
    }

    /// « Serveur auto » plutôt qu'« Auto » seul, qui ne disait pas de quoi il s'agit.
    private var idleServerLabel: String {
        downloadTarget == .hybridAuto ? String(localized: "Serveur auto") : selectedServerName
    }

    // MARK: - Mesure

    private var runStage: some View {
        let spacing: CGFloat = stageScale < 0.8 ? 6 : 12
        let layout = columns(isUnfolded, spacing: spacing, alignment: .center)
        return layout {
            VStack(spacing: spacing) {
                networkLine
                if let burstProgress {
                    burstRunningPill(index: burstProgress.index, total: burstProgress.total)
                }
                // Le cadran détermine seulement la hauteur, pour éviter de déplacer
                // Arrêter à la transition. Les courbes occupent toute la largeur.
                Color.clear
                    .aspectRatio(428.0 / 404, contentMode: .fit)
                    .frame(maxWidth: 428 * stageScale)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        if liveProgress.showsStability {
                            SpeedtestStabilityView(progress: liveProgress)
                        } else {
                            SpeedtestRunRing(
                                label: liveProgress.displayTitle,
                                target: liveProgress.gaugeValue,
                                phase: phase,
                                stage: liveProgress.stage,
                                glideKey: "\(runGeneration)-\(phase.order)-\(transferGeneration)",
                                progress: liveProgress.fraction,
                                elapsedSeconds: liveProgress.stage == "measurement" ? liveProgress.usefulElapsedSeconds : nil,
                                totalSeconds: liveProgress.usefulDurationSeconds,
                                reduceMotion: reduceMotion
                            )
                            .frame(maxWidth: 428 * stageScale)
                        }
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: liveProgress.showsStability)
                    .padding(.horizontal, -SQSpace.lg)
            }
            .frame(maxWidth: .infinity)

            VStack(spacing: spacing) {
                // En grand texte, les étapes s'empilent et repoussent l'arrêt sous le dock.
                if dynamicTypeSize.isAccessibilitySize { stopButton }

                SpeedtestRunSteps(steps: runSteps)

                // Une même hauteur pour le temps à vide, le tracé du débit et
                // les messages de préparation. L'arrêt ne change pas de place.
                Group {
                    if let notice = liveProgress.notice,
                       liveProgress.isSelectingServer || liveProgress.resetsTransfer {
                        runNotice(notice)
                    } else if liveProgress.showsStability {
                        if let idlePingStart {
                            SpeedtestIdleTimer(start: idlePingStart, end: idlePingEnd)
                        } else {
                            Color.clear.accessibilityHidden(true)
                        }
                    } else {
                        SpeedtestSparkline(points: sparkPoints)
                    }
                }
                .frame(height: 52)

                if !dynamicTypeSize.isAccessibilitySize { stopButton }
                if let notice = liveProgress.notice, !liveProgress.isSelectingServer, !liveProgress.resetsTransfer {
                    runNotice(notice)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
    }

    private func runNotice(_ notice: String) -> some View {
        Label(notice, systemImage: "arrow.triangle.swap")
            .font(SQType.caption)
            .foregroundStyle(SQColor.warningInk)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.8)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("speedtest.notice")
            .transition(.opacity)
    }

    private var stopButton: some View {
        // L'encre reste réservée à l'action principale : « Arrêter » est discret.
        Button(action: stop) {
            HStack(spacing: 9) {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(SQColor.brandRed)
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)
                Text(burstProgress == nil ? "Arrêter" : "Arrêter la rafale")
                    .font(SQFont.body(15, .bold, relativeTo: .subheadline))
                    .foregroundStyle(SQColor.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .padding(.horizontal, 26)
            .frame(minWidth: 130, minHeight: 48)
            .sqGlassFill(SQColor.chip, in: Capsule(style: .continuous), interactive: false)
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityIdentifier("speedtest.stop")
    }

    private var runSteps: [SpeedtestRunSteps.Step] {
        let current = liveProgress.showsStability ? SpeedtestPhase.ping.order : phase.order
        func state(_ step: SpeedtestPhase) -> SpeedtestRunSteps.Step.State {
            current > step.order ? .done : current == step.order ? .active : .pending
        }
        let ping = (liveProgress.pingFinalMs ?? liveProgress.pingLiveMs).map(SQUnits.milliseconds)
        func transfer(_ step: SpeedtestPhase, title: String, average: Double?) -> SpeedtestRunSteps.Step {
            let status = state(step)
            let measured = status != .pending && !(status == .active && liveProgress.stage == "warmup")
            let value = measured ? average.flatMap { $0.isFinite && $0 > 0 ? SQUnits.throughput(mbps: $0) : nil } : nil
            let caption = status == .active && value != nil ? String(localized: "Moyenne") : title
            return .init(id: step.order - 1, title: caption, value: value, state: status)
        }
        return [
            .init(id: 0, title: String(localized: "Latence min."), value: ping, state: state(.ping)),
            transfer(.download, title: String(localized: "Réception"), average: liveProgress.downloadAverageMbps),
            transfer(.upload, title: String(localized: "Envoi"), average: liveProgress.uploadAverageMbps)
        ]
    }

    /// Tracé de la phase de débit en cours : un point par mise à jour, posé à sa
    /// progression ; il repart de zéro à chaque phase ou reprise.
    private func recordSparkPoint(_ update: SpeedtestLiveProgress) {
        let key = update.phase.order
        if key != sparkPhase || update.resetsTransfer || (sparkPoints.last.map { update.fraction < $0.progress - 0.05 } ?? false) {
            sparkPhase = key
            sparkPoints = []
            transferGeneration &+= 1
        }
        // La chauffe arrive à la progression 0 : la garder dessinait un trait
        // vertical depuis la ligne de base au début du tracé.
        guard update.phase == .download || update.phase == .upload,
              let value = update.gaugeValue, update.fraction > 0, update.stage != "warmup" else { return }
        if let last = sparkPoints.last, update.fraction - last.progress < 0.004 { return }
        sparkPoints.append(.init(progress: update.fraction, value: value))
    }

    // MARK: - En-tête

    /// Barre sur le côté (iPhone Duo) : la recherche y est aussi, sauf en Drive Test, qui y met son départ.
    private var searchesFromSide: Bool { dockEdge != nil && mode != .driveTest && !guestMode && user != nil }

    /// L'en-tête commun des onglets (refonte de la navigation du 16/12) : avatar, « Tester »,
    /// cloche. Le partage passe sur la carte du résultat, l'historique a sa feuille, le
    /// Drive Test devient un mode et la rafale vit dans les réglages : plus de menu ⋯.
    private var header: some View {
        SQTabHeader(
            title: "Tester",
            titleIdentifier: "speedtest.title",
            searchLabel: "Rechercher",
            searchIdentifier: "speedtest.search",
            onSearch: guestMode || user == nil || searchesFromSide ? nil : { router.openSearch() },
            onNotifications: guestMode || user == nil ? nil : { page = .notifications },
            mode: AnyView(SpeedtestModeButton(mode: $mode, experience: services.experienceSession,
                                              speedtestRunning: isRunning))
        )
    }

    private var dataNotice: String? {
        SpeedtestDataNotice.message(for: currentNetworkStatus, tests: burstCount, durationSeconds: durationSeconds)
    }

    @ViewBuilder
    private var dataNoticeLabel: some View {
        if let dataNotice {
            Text(verbatim: dataNotice)
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("speedtest.dataNotice")
        }
    }

    private var restartTitle: String {
        // Traduits ici : « ×3 » n'était pas une clé du catalogue (TRX-06).
        burstCount > 1 ? String(localized: "Relancer la rafale ×\(burstCount)") : String(localized: "Relancer")
    }

    @ViewBuilder
    private func burstRunningPill(index: Int, total: Int) -> some View {
        HStack(spacing: SQSpace.sm2) {
            Label {
                Text("Rafale · test \(index)/\(total)")
            } icon: {
                Image(systemName: "bolt.fill")
            }
            .font(SQFont.body(12, .semibold))
            .foregroundStyle(SQColor.onInk)
            .padding(.horizontal, SQSpace.md)
            .frame(minHeight: 28)
            .sqGlassFill(SQColor.label, tint: SQColor.label, in: Capsule(style: .continuous), interactive: false)
            // Un segment par test : vert une fois mesuré, encre pour le test en
            // cours, teinte de la piste de la jauge pour les suivants.
            HStack(spacing: SQSpace.xs) {
                ForEach(1...max(total, 1), id: \.self) { step in
                    Capsule(style: .continuous)
                        .fill(step < index ? SQColor.success : step == index ? SQColor.label : SQColor.labelTertiary.opacity(0.28))
                        .frame(width: total > 5 ? 12 : 22, height: 5)
                }
            }
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Share

    private func resetShareState() {
        sharePreviewResult = nil
    }

    // MARK: - Débit habituel autour du test

    /// Débit habituel de l'opérateur autour du test, pour situer le résultat
    /// (MES-05). Seulement en réseau mobile avec une position : en Wi-Fi, la
    /// comparaison n'aurait pas de sens. Silencieux en cas d'échec.
    private func loadTypicalNearby(for result: SpeedtestRunResult?) async {
        typicalNearby = nil
        guard let result, result.connectionType == .cellular,
              let coordinate = result.coordinate else { return }
        let quality = await services.nearbyQuality.verdict(
            latitude: coordinate.latitude, longitude: coordinate.longitude,
            isCellular: true, simPlmn: result.simPlmn, maxAge: 300)
        guard !Task.isCancelled, let quality, let median = quality.medianDownloadMbps, median > 0 else { return }
        // Même opérateur que le test, sinon la comparaison tromperait.
        if let key = result.operatorKey, key != quality.operatorKey { return }
        typicalNearby = SpeedtestVerdictCard.Typical(operatorLabel: quality.operatorLabel, mbps: median)
    }

    /// Ligne clé · · · valeur, comme le « Diagnostic radio » du web. Les très
    /// grands textes empilent la clé et la valeur plutôt que de les tronquer.
    private func detailItem(label: String, value: String, trailing: String? = nil, highlight: Bool = false) -> some View {
        let valueText = HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value)
                .font(SQFont.body(14, .bold, relativeTo: .subheadline))
                .monospacedDigit()
                .foregroundStyle(highlight ? SQColor.label : SQColor.label)
                .multilineTextAlignment(.trailing)
            if let trailing {
                Text(trailing)
                    .font(SQType.micro)
                    .foregroundStyle(SQColor.labelSecondary)
            }
        }
        let labelText = Text(LocalizedStringKey(label))
            .font(SQType.subhead(.regular))
            .foregroundStyle(SQColor.labelSecondary)
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: SQSpace.xxs) {
                    labelText
                    valueText
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // Le libellé et la valeur passent avant les pointillés, qui
                // remplissent seulement l'espace restant.
                HStack(alignment: .firstTextBaseline, spacing: SQSpace.sm) {
                    labelText
                        .layoutPriority(1)
                    SQDotLeader()
                        .frame(minWidth: SQSpace.md, maxWidth: .infinity)
                        .frame(height: 1)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
                    valueText
                        .layoutPriority(1)
                }
                .frame(minHeight: 28)
            }
        }
    }

    // MARK: - Alerts

    enum AlertTone { case warning, danger, brand }

    enum RunErrorKind: Equatable {
        case failure
        case networkChanged(from: String, to: String)
        case driveTestRunning
    }

    @ViewBuilder
    private func runErrorCard(_ message: String) -> some View {
        switch runErrorKind {
        case let .networkChanged(from, to):
            alertCard(
                title: "Test arrêté : réseau changé",
                message: String(localized: "\(from) → \(to) pendant la mesure. Relance le test pour mesurer une connexion stable."),
                systemImage: "arrow.left.arrow.right",
                tone: .warning
            )
        case .driveTestRunning:
            alertCard(
                title: "Un Drive Test est en cours",
                message: String(localized: "Ouvre-le pour suivre ses mesures, ou arrête-le avant un test simple."),
                systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                tone: .brand,
                actionTitle: "Ouvrir le Drive Test",
                actionIcon: nil,
                actionStyle: .secondary
            ) {
                runErrorMessage = nil
                page = .driveTest
            }
        case .failure:
            alertCard(title: "Speedtest impossible", message: message, systemImage: "exclamationmark.triangle", tone: .danger, actionTitle: "Réessayer") {
                runErrorMessage = nil
                start()
            }
        }
    }

    /// Carte d'alerte Halo : ambre posée sur le fond pour un avertissement,
    /// carte blanche à pastille rouge pour un échec (carmin pour une
    /// information), l'action en dessous. Le message brut du serveur n'y figure
    /// pas : il reste dans les journaux de l'APIClient.
    private func alertCard(
        title: String,
        message: String,
        systemImage: String,
        tone: AlertTone,
        actionTitle: String? = nil,
        actionIcon: String? = "arrow.clockwise",
        actionStyle: GradientButton.Style = .primary,
        isBusy: Bool = false,
        action: (() -> Void)? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            HStack(spacing: SQSpace.sm2) {
                SQIconPastille(
                    systemImage: systemImage,
                    size: 32,
                    tint: tone == .danger ? SQColor.dangerInk : tone == .brand ? SQColor.ink2 : SQColor.warning,
                    fill: tone == .danger ? SQColor.dangerSoft : tone == .brand ? SQColor.chip : SQColor.chip,
                    font: .system(size: 14, weight: .semibold)
                )
                Text(LocalizedStringKey(title))
                    .font(SQFont.body(15, .bold))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(message)
                .font(SQType.subhead(.regular))
                .foregroundStyle(SQColor.ink2)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                GradientButton(actionTitle, systemImage: actionIcon, isBusy: isBusy, style: actionStyle, action: action)
                    .padding(.top, SQSpace.xxs)
            }
        }
        .padding(SQSpace.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if tone == .warning {
                RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous)
                    .fill(SQColor.warningSoft)
            }
        }
        .modifier(AlertCardSurface(isCard: tone != .warning))
        .accessibilityElement(children: .contain)
    }

    // MARK: - Burst summary

    private func burstSummaryCard(_ s: SpeedtestBurstSummary) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            HStack(alignment: .center) {
                Label {
                    Text(verbatim: "\(String(localized: "Rafale")) · \(String(localized: "\(s.count) test"))")
                } icon: {
                    Image(systemName: "bolt.fill")
                }
                .font(SQFont.body(12, .bold, relativeTo: .caption))
                .tracking(12 * 0.16)
                .textCase(.uppercase)
                .foregroundStyle(SQColor.labelSecondary)
                Spacer()
                if s.truncatedAt != nil {
                    Text("arrêtée")
                        .font(SQType.micro)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(SQColor.warningSoft, in: Capsule(style: .continuous))
                        .foregroundStyle(SQColor.warningInk)
                }
            }
            .frame(minHeight: 28)
            VStack(spacing: SQSpace.xs) {
                detailItem(label: "Réception (moyenne)", value: speed(s.avgDownload), highlight: true)
                detailItem(label: "Réception (pic)", value: speed(s.maxDownload), highlight: true)
                detailItem(label: "Envoi (moyenne)", value: speed(s.avgUpload))
                detailItem(label: "Latence (minimum)", value: ms(s.minPing))
            }
        }
        .padding(SQSpace.cardPadding)
        .sqCardBackground()
    }

    // MARK: - Réglages du test

    private var settingsSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: SQSpace.md) {
                    settingsKicker("Nombre de tests")
                    MapSegmented(
                        selection: $burstCount,
                        options: [(1, String(localized: "1 test")), (3, "3"), (5, "5"), (10, "10")],
                        identifier: "speedtest.settings.burst"
                    )
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Nombre de tests")
                    // L'option « Trajet » ouvrait le Drive Test, qui a ses propres
                    // réglages de distance et de plafond : elle faisait doublon.
                    settingsFootnote("Un seul test, ou plusieurs tests à la suite. Pour mesurer en roulant, utilise le Drive Test.")

                    settingsKicker("Serveur et durée")
                        .padding(.top, SQSpace.sm)
                    VStack(spacing: 0) {
                        NavigationLink {
                            serverPage
                        } label: {
                            HStack(spacing: SQSpace.md) {
                                SQIconPastille(systemImage: "server.rack", size: 34, font: .system(size: 14, weight: .semibold))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Serveur de test")
                                        .font(SQFont.body(15, .semibold))
                                        .foregroundStyle(SQColor.label)
                                    Text(verbatim: selectedServerName)
                                        .font(SQType.caption)
                                        .foregroundStyle(SQColor.labelSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(SQColor.labelTertiary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, SQSpace.cardPadding)
                            .padding(.vertical, SQSpace.sm2)
                            .frame(minHeight: 56)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("speedtest.settings.advanced")

                        Rectangle()
                            .fill(SQColor.separator)
                            .frame(height: 1)
                            .padding(.leading, SQSpace.cardPadding + 34 + SQSpace.md)

                        VStack(alignment: .leading, spacing: SQSpace.xs) {
                            HStack(spacing: SQSpace.md) {
                                SQIconPastille(systemImage: "timer", size: 34, font: .system(size: 14, weight: .semibold))
                                Text("Durée de chaque sens")
                                    .font(SQFont.body(15, .semibold))
                                    .foregroundStyle(SQColor.label)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(verbatim: "\(durationSeconds) s")
                                    .font(SQFont.body(14, .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(SQColor.label)
                            }
                            HStack(spacing: SQSpace.sm) {
                                Text(verbatim: "5 s").font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
                                    .accessibilityHidden(true)
                                SQSlider(
                                    value: Binding(
                                        get: { Double(durationSeconds) },
                                        set: { durationSeconds = Int($0.rounded()).clamped(to: 5...30) }
                                    ),
                                    in: 5...30,
                                    step: 1
                                )
                                .accessibilityLabel(Text("Durée de chaque sens"))
                                .accessibilityValue(String(localized: "\(durationSeconds) seconde"))
                                Text(verbatim: "30 s").font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.leading, 34 + SQSpace.md)
                        }
                        .padding(.horizontal, SQSpace.cardPadding)
                        .padding(.vertical, SQSpace.sm2)
                    }
                    .padding(.vertical, 2)
                    .sqCardBackground()

                    settingsKicker("Flux simultanés")
                        .padding(.top, SQSpace.sm)
                    VStack(spacing: 0) {
                        streamPicker("Réception", icon: "arrow.down", selection: $downloadStreams,
                                     accessibilityTitle: "Flux en réception", identifier: "speedtest.downloadStreams")
                        Rectangle()
                            .fill(SQColor.separator)
                            .frame(height: 1)
                            .padding(.leading, SQSpace.cardPadding + 34 + SQSpace.md)
                        streamPicker("Envoi", icon: "arrow.up", selection: $uploadStreams,
                                     accessibilityTitle: "Flux en envoi", identifier: "speedtest.uploadStreams")
                    }
                    .sqCardBackground()
                    VStack(alignment: .leading, spacing: SQSpace.xs) {
                        settingsFootnote("Sur iPerf3, Auto lance jusqu’à 16 flux et peut en réduire le nombre pour relancer un envoi. Un choix manuel reste fixe.")
                        settingsFootnote("L’app limite Cloudflare à 6 flux en réception et 4 en envoi, et LibreSpeed à 6 par sens.")
                    }

                    settingsFootnote("Tes speedtests en réseau mobile apparaissent sur la carte à l’endroit où tu les as faits, sauf dans tes zones privées.")
                }
                .padding(.horizontal, SQSpace.lg)
                .padding(.top, SQSpace.lg)
                .padding(.bottom, SQSpace.xl)
            }
            .accessibilityIdentifier("speedtest.settings.scroll")
            .signalQuestBackground()
            // En-tête fixe (masque aussi la barre système) ; la page du serveur gardera la sienne.
            .sqSheetBar("Réglages du test", closeIdentifier: "speedtest.settings.close",
                        onClose: { showSettings = false }, closeLabel: "Annuler")
        }
        .presentationDetents([.large, .medium])
        .presentationDragIndicator(.visible)
    }

    private func streamPicker(
        _ title: LocalizedStringKey, icon: String, selection: Binding<Int>,
        accessibilityTitle: LocalizedStringKey, identifier: String
    ) -> some View {
        HStack(spacing: SQSpace.md) {
            SQIconPastille(systemImage: icon, size: 34, font: .system(size: 14, weight: .semibold))
                .accessibilityHidden(true)
            Text(title)
                .font(SQFont.body(15, .semibold))
                .foregroundStyle(SQColor.label)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
            Picker(title, selection: selection) {
                Text("Auto").tag(0)
                ForEach([1, 2, 4, 8, 16], id: \.self) { count in
                    Text(verbatim: String(count)).tag(count)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(SQColor.accentInk)
            .frame(minWidth: 64, minHeight: 44, alignment: .trailing)
            .accessibilityLabel(Text(accessibilityTitle))
            .accessibilityValue(Text(verbatim: selection.wrappedValue == 0 ? String(localized: "Auto") : String(selection.wrappedValue)))
            .accessibilityIdentifier(identifier)
        }
        .padding(.horizontal, SQSpace.cardPadding)
        .frame(minHeight: 56)
    }

    private var serverPage: some View {
        SpeedtestServerPage(
            selection: Binding(
                get: { downloadTarget },
                set: { downloadTargetRaw = $0.rawValue }
            ),
            libreSpeedHost: $libreSpeedHost,
            iperfServerId: $iperfServerId,
            servers: iperfCatalogServers,
            // Dernière position CONNUE, jamais une demande : ouvrir
            // le sélecteur ne doit ni déclencher le prompt système
            // ni attendre un fix. `nil` = tri par distance masqué.
            userLocation: services.location.cachedLocation().map {
                Coordinates(
                    latitude: $0.coordinate.latitude,
                    longitude: $0.coordinate.longitude
                )
            }
        )
    }

    /// Serveur affiché sous « Serveur de test » : le POP du catalogue ou le
    /// serveur LibreSpeed choisi, sinon le nom du moteur.
    private var selectedServerName: String {
        switch downloadTarget {
        case .iperfCatalog:
            return iperfCatalogServers.first { $0.id == iperfServerId }?.name ?? downloadTarget.displayName
        case .libreSpeed:
            let host = libreSpeedServers.first { $0.hostname == libreSpeedHost }?.name
            return "\(downloadTarget.displayName) · \(host ?? String(localized: "Le plus proche"))"
        default:
            return downloadTarget.displayName
        }
    }

    private func settingsKicker(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(SQFont.body(12, .bold, relativeTo: .caption))
            .tracking(12 * 0.14)
            .textCase(.uppercase)
            .foregroundStyle(SQColor.labelSecondary)
            .padding(.horizontal, SQSpace.xs)
            .sqHeader()
    }

    private func settingsFootnote(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(SQType.caption)
            .foregroundStyle(SQColor.labelSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SQSpace.xs)
    }

    // MARK: - History

    /// Un renvoi hors ligne peut replacer une ancienne mesure en tête du cache.
    /// Comparer les dates de mesure, après dédoublonnage du compte et de l’appareil.
    private func historyAccess(showsLatest: Bool) -> some View {
        let latest = showsLatest ? SpeedtestAccountHistory.latest(local: history, account: accountHistory) : nil
        let hasLatest = latest != nil
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.xs))
            : AnyLayout(HStackLayout(spacing: SQSpace.sm))
        return VStack(spacing: SQSpace.xs) {
            layout {
                if hasLatest {
                    Text("Dernier test")
                        .font(SQFont.body(17, .bold, relativeTo: .headline))
                        .accessibilityAddTraits(.isHeader)
                    if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                }
                historyButton(hasLatest: hasLatest)
            }
            if case .account(let account) = latest {
                SpeedtestLastTestCard(account: account) { selectedAccountTest = account }
            } else if case .local(let local) = latest {
                SpeedtestLastTestCard(result: local, isPending: pendingHistoryIds.contains(local.id) || failedSaveID == local.id) {
                    detailResult = local
                }
            }
        }
        .padding(.top, SQSpace.sm)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("speedtest.history")
    }

    private func historyButton(hasLatest: Bool) -> some View {
        Button {
            Haptics.selection()
            showHistory = true
        } label: {
            HStack(spacing: SQSpace.xs) {
                if !hasLatest { Image(systemName: "clock.arrow.circlepath").accessibilityHidden(true) }
                Text(hasLatest ? "Tout voir" : "Historique")
                Image(systemName: "chevron.right").font(.caption.bold()).accessibilityHidden(true)
            }
            .font(SQFont.body(14, .bold, relativeTo: .subheadline))
            .foregroundStyle(SQColor.brandRed)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityHint("Historique")
        .accessibilityIdentifier("speedtest.openHistory")
    }

    /// Les fiches s’ouvrent depuis la feuille qui les présente. Fermer une fiche
    /// rend la même liste au même endroit, avec son filtre et ses pages chargées.
    private var historySheet: some View {
        ScrollView {
            VStack(spacing: SQSpace.md) {
                if accountHistoryUnavailable {
                    VStack(spacing: SQSpace.xs) {
                        historyKicker("Sur ton compte")
                        Text("Chargement impossible")
                        Button("Réessayer") { Task { await loadAccountHistory() } }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("speedtest.accountHistory.retry")
                    }
                    .frame(maxWidth: .infinity)
                }
                historySection
            }
            .padding(.horizontal, SQSpace.lg)
            .padding(.vertical, SQSpace.md)
            .sqReadableWidth()
        }
        .accessibilityIdentifier("speedtest.history.sheet")
        .signalQuestBackground()
        .sqSheetBar("Historique", closeIdentifier: "speedtest.history.close")
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .sqPresent(item: $historyLocalDetail) { localDetail($0) }
        .sqPresent(item: $historyAccountDetail) { accountDetail($0) }
    }

    private func showTestOnMap(_ coordinate: Coordinates) {
        showHistory = false
        router.pendingMapFocus = coordinate
        router.pendingMapLayer = .speedtest
        router.selectedTab = .map
    }

    private func localDetail(_ item: SpeedtestRunResult) -> some View {
        SpeedtestDetailSheet(
            result: item,
            onShowOnMap: item.coordinate == nil ? nil : { coordinate in showTestOnMap(coordinate) },
            visibilityService: services.speedtest,
            guestMode: guestMode
        )
        .id(item.id)
    }

    private func accountDetail(_ test: SocialShareableSpeedtest) -> some View {
        AccountSpeedtestDetailSheet(testId: test.id, onShowOnMap: { coordinate in showTestOnMap(coordinate) }) { [speedtest = services.speedtest] id in
            try await speedtest.details(id: id)
        }
    }

    private var accountOnlyHistory: [SocialShareableSpeedtest] {
        SpeedtestAccountHistory.accountOnly(accountHistory, local: history)
    }

    /// Speedtests et tests d'expérience : le sélecteur n'apparaît qu'avec un test d'expérience.
    /// Les tests du compte absents du téléphone sont comparés une seule fois par rendu,
    /// et non à chacune de leurs cinq lectures (audit perf, E4).
    private var historySection: some View {
        let accountOnly = accountOnlyHistory
        return UnifiedHistorySection(
            experience: services.experienceHistory,
            kind: $historyKind,
            local: history,
            pendingIds: pendingHistoryIds,
            account: accountHistory,
            accountOnly: accountOnly,
            accountHasMore: accountHasMore,
            loadingMoreAccount: loadingMoreAccountHistory,
            accountMoreFailed: accountMoreFailed,
            openLocal: { historyLocalDetail = $0 },
            openAccount: { historyAccountDetail = $0 },
            loadMoreAccount: { await loadMoreAccountHistory() },
            loadDetail: { [services] in try await services.experienceTests.entryDetail($0) }
        ) {
            speedtestHistory(accountOnly: accountOnly)
        }
    }

    private func speedtestHistory(accountOnly accountOnlyHistory: [SocialShareableSpeedtest]) -> some View {
        let previous = history.sorted { $0.createdAt > $1.createdAt }
        return VStack(alignment: .leading, spacing: SQSpace.md) {
            if !guestMode, !history.isEmpty, !mapPublicationNoticeSeen {
                mapPublicationNotice
            }
            if history.isEmpty && accountOnlyHistory.isEmpty && !accountHasMore {
                if loadingHistory || services.experienceHistory.loading {
                    ProgressView("Chargement des tests")
                        .frame(maxWidth: .infinity, minHeight: 80)
                } else if !accountHistoryUnavailable && !isRunning {
                    EmptyStateView(
                        title: "Aucun test",
                        message: "Lance ton premier speedtest.",
                        systemImage: "clock",
                        messageColor: SQColor.label
                    )
                }
            } else {
                if !previous.isEmpty {
                    VStack(alignment: .leading, spacing: SQSpace.sm) {
                        historyKicker("Tes tests")
                        VStack(spacing: 0) {
                            ForEach(Array(previous.enumerated()), id: \.element.id) { index, item in
                                if index > 0 { historyDivider }
                                Button {
                                    Haptics.selection()
                                    historyLocalDetail = item
                                } label: {
                                    SpeedtestRecordLabel(result: item, isPending: pendingHistoryIds.contains(item.id))
                                }
                                .buttonStyle(SQPressButtonStyle())
                                .accessibilityHint("Voir le détail du test")
                                .accessibilityIdentifier("speedtest.history.row.\(item.id)")
                            }
                        }
                        .padding(.vertical, 2)
                        // Fond de carte commun : liseré en « Noir intense » (TRX-09).
                        .sqCardBackground()
                        .sqFadeUp()
                    }
                }
                // Visible aussi quand la première page ne contient que des tests de
                // ce téléphone : les plus anciens restent à charger.
                if !accountOnlyHistory.isEmpty || accountHasMore {
                    accountHistorySection(accountOnly: accountOnlyHistory)
                }
            }
        }
    }

    /// Surtitre de section (« Tes tests », « Sur ton compte »), 12 pt : le
    /// kicker de 11 pt ne passe pas l'audit de contraste.
    private func historyKicker(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(SQFont.body(12, .bold, relativeTo: .caption))
            .tracking(12 * 0.14)
            .textCase(.uppercase)
            .foregroundStyle(SQColor.labelSecondary)
            .padding(.horizontal, SQSpace.xs)
            .sqHeader()
    }

    private var historyDivider: some View {
        Rectangle()
            .fill(SQColor.separator)
            .frame(height: 1)
            .padding(.leading, SQSpace.cardPadding)
    }

    /// Les tests du compte absents de ce téléphone : après une réinstallation
    /// ou sur un nouvel iPhone, l'onglet n'affiche plus « Aucun test » pour un
    /// compte qui en a des centaines (UI-12).
    private func accountHistorySection(accountOnly accountOnlyHistory: [SocialShareableSpeedtest]) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                historyKicker("Sur ton compte")
                Text("Tes tests faits sur un autre appareil ou avant une réinstallation.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, SQSpace.xs)
            }
            .padding(.top, history.isEmpty ? 0 : SQSpace.sm)
            if !accountOnlyHistory.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(accountOnlyHistory.enumerated()), id: \.element.id) { index, test in
                        if index > 0 { historyDivider }
                        Button {
                            Haptics.selection()
                            historyAccountDetail = test
                        } label: {
                            SpeedtestRecordLabel(account: test)
                        }
                        .buttonStyle(SQPressButtonStyle())
                        .accessibilityHint("Voir le détail du test")
                        .accessibilityIdentifier("speedtest.account.row.\(test.id)")
                    }
                }
                .padding(.vertical, 2)
                .sqCardBackground()
            }
            // Tout l'historique du compte, page par page : la première page
            // seule cachait les tests plus anciens (ticket du 26/10).
            if accountHasMore {
                Button {
                    Task { await loadMoreAccountHistory() }
                } label: {
                    HStack(spacing: SQSpace.sm) {
                        if loadingMoreAccountHistory { ProgressView() }
                        Text("Voir plus de tests")
                            .font(SQFont.body(15, .semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(SQPressButtonStyle())
                .foregroundStyle(SQColor.accentInk)
                .disabled(loadingMoreAccountHistory)
                .accessibilityIdentifier("speedtest.accountHistory.more")
                if accountMoreFailed {
                    HistoryMoreFailureNotice { await loadMoreAccountHistory() }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("speedtest.accountHistory")
    }

    /// Tests du compte (tous appareils). Silencieux : hors ligne ou en invité,
    /// l'historique local suffit.
    private func loadAccountHistory() async {
        loadingHistory = true
        defer { loadingHistory = false }
        accountHistoryUnavailable = false
        guard !guestMode else { return }
        if AppEnvironment.usesDemoData {
            accountHistory = Self.demoAccountHistory
            return
        }
        if let page = try? await services.feed.mySpeedtests(page: 1, limit: Self.accountPageSize) {
            accountHistory = page.tests
            accountPage = 1
            accountHasMore = page.hasMore
            accountMoreFailed = false
        } else if !Task.isCancelled {
            accountHistoryUnavailable = true
        }
    }

    private static let accountPageSize = 20

    private func loadMoreAccountHistory() async {
        guard !loadingMoreAccountHistory else { return }
        loadingMoreAccountHistory = true
        defer { loadingMoreAccountHistory = false }
        let next = accountPage + 1
        guard let page = try? await services.feed.mySpeedtests(page: next, limit: Self.accountPageSize) else {
            // Une tâche annulée (feuille fermée) n'est pas un échec réseau.
            if !Task.isCancelled { accountMoreFailed = true }
            return
        }
        accountMoreFailed = false
        let known = Set(accountHistory.map(\.id))
        accountHistory += page.tests.filter { !known.contains($0.id) }
        accountPage = next
        accountHasMore = page.hasMore
    }

    /// Démo (`--demo-data`, tours de captures) : trois tests d'un autre appareil.
    private static var demoAccountHistory: [SocialShareableSpeedtest] {
        SpeedtestDemoHistory.tests()
    }

    private var mapPublicationNotice: some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            HStack(spacing: SQSpace.sm2) {
                SQIconPastille(systemImage: "map", size: 32, tint: SQColor.ink2, fill: SQColor.chip,
                               font: .system(size: 14, weight: .semibold))
                Text("Tes speedtests sur la carte")
                    .font(SQFont.body(15, .bold))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Tes speedtests en réseau mobile, anciens compris, apparaissent sur la carte à l’endroit où tu les as faits. Ceux faits dans tes zones privées restent cachés. Pour en masquer un, ouvre-le dans ton historique.")
                .font(SQType.caption)
                .foregroundStyle(SQColor.labelSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Compris") {
                Haptics.selection()
                mapPublicationNoticeSeen = true
            }
            .font(SQFont.body(14, .bold))
            .foregroundStyle(SQColor.accentInk)
            .frame(minHeight: 44)
            .accessibilityIdentifier("speedtest.mapPublicationNotice.dismiss")
        }
        .padding(SQSpace.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqCardBackground()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("speedtest.mapPublicationNotice")
    }

    // MARK: - Derived state

    private var isRunning: Bool {
        runTask != nil
    }

    private var downloadTarget: SpeedtestDownloadTarget {
        (SpeedtestDownloadTarget(rawValue: downloadTargetRaw) ?? .hybridAuto).migrated
    }

    private var runSettings: SpeedtestRunSettings {
        SpeedtestRunSettings(
            downloadTarget: downloadTarget,
            durationSeconds: durationSeconds.clamped(to: 5...30),
            streams: downloadStreams.clamped(to: 0...16),
            uploadStreams: uploadStreams.clamped(to: 0...16),
            reliabilityMode: reliabilityMode,
            libreSpeedHost: libreSpeedHost.isEmpty ? nil : libreSpeedHost,
            iperfServerId: iperfServerId.isEmpty ? nil : iperfServerId
        )
    }

    /// Progression grossière (0→1) par phase, pour la Live Activity.
    private func liveActivityFraction(_ phase: SpeedtestPhase) -> Double {
        switch phase {
        case .ping: return 0.15
        case .download: return 0.5
        case .upload: return 0.85
        case .saving: return 0.95
        case .finished: return 1
        default: return 0.05
        }
    }

    // MARK: - Lifecycle

    /// Attendre la fermeture de l'historique avant de présenter la
    /// confirmation Siri ou une demande de localisation.
    private func performAfterHistory(_ action: AfterHistory) {
        if showHistory {
            afterHistory = action
            showHistory = false
            return
        }
        switch action {
        case .confirmStart: confirmExternalStart = true
        case .start: startFromShortcut()
        case .driveTest: page = .driveTest
        }
    }

    /// Un raccourci peut arriver alors que Tester affiche un autre mode.
    /// Respecter le choix en cas d’annulation et garder Arrêter accessible.
    private func startFromShortcut() {
        guard services.experienceSessionIfCreated?.running != true else { return }
        mode = .throughput
        start()
    }

    private func start() {
        guard !isRunning else { return }
        // Un Drive Test mesure déjà : deux tests simultanés se partageraient la
        // bande passante et se fausseraient l'un l'autre (MES-18).
        if services.driveTest.isRunning {
            // Ce n'est pas un échec de synchronisation (AF-MES-02).
            runErrorMessage = String(localized: "Un Drive Test est en cours : ouvre-le pour suivre ses mesures, ou arrête-le avant un test simple.")
            runErrorKind = .driveTestRunning
            return
        }
        // Un test lancé depuis la voiture mesure déjà (CAR-05).
        if services.speedtest.isRunning {
            runErrorMessage = SpeedtestBusyError.alreadyRunning.errorDescription
            runErrorKind = .failure
            return
        }
        // Un test d'expérience occupe déjà le réseau (SPD-3).
        if services.experienceSessionIfCreated?.running == true {
            runErrorMessage = ExperienceTestsModel.runningMessage
            runErrorKind = .failure
            return
        }
        // Priming des permissions : si la localisation n'a jamais été demandée, on
        // explique POURQUOI avant de déclencher le prompt système (cf. audit UX-01).
        if !AppEnvironment.runsSpeedtestQA, services.location.authorizationStatus == .notDetermined {
            primingDenied = false
            showLocationPriming = true
            return
        }
        // ONB-SEC-01 : localisation refusée + publication carte active → proposer un
        // retour vers les Réglages plutôt que de lancer sans position en silence.
        // Une fois par lancement : la feuille revenait à chaque test (MES-09).
        if !AppEnvironment.runsSpeedtestQA, !Self.deniedLocationSheetShown,
           services.location.authorizationStatus == .denied || services.location.authorizationStatus == .restricted {
            Self.deniedLocationSheetShown = true
            primingDenied = true
            showLocationPriming = true
            return
        }
        let requestLocation = !AppEnvironment.runsSpeedtestQA
        dispatchConfiguredRun(requestLocation: requestLocation)
    }

    private func prepareLatency() {
        singleResultID = nil
        resultReceipt = nil
        idlePingStart = nil
        idlePingEnd = nil
        phase = .ping
        liveProgress = SpeedtestLiveProgress(phase: .ping, stage: "preparation")
    }

    /// Lance le test dans le mode CONFIGURÉ (simple / rafale ×N / continu). Utilisé
    /// aussi par les callbacks du priming localisation, qui appelaient auparavant
    /// `performRun` en dur — ignorant la config rafale/continu au 1er test (UXP-07).
    private func dispatchConfiguredRun(requestLocation: Bool) {
        guard !isRunning else { return }
        // Préparer le premier rendu avant la création de la tâche : sinon la
        // jauge « Prêt » ou le résultat précédent clignote après GO.
        prepareLatency()
        if burstCount > 1 {
            performBurst(count: burstCount, requestLocation: requestLocation)
        } else {
            performRun(requestLocation: requestLocation)
        }
    }

    /// Exécute UNE mesure complète (ping→download→upload→save), pilote la jauge,
    /// la Live Activity (avec index de rafale) et l'historique. Renvoie le résultat.
    private func ensureActiveRunSession(_ sessionID: UUID) throws {
        try Task.checkCancellation()
        guard runSessionID == sessionID else { throw CancellationError() }
    }

    private func executeRun(
        requestLocation: Bool,
        runIndex: Int,
        runTotal: Int,
        sessionID: UUID
    ) async throws -> SpeedtestRunResult {
        // Une tâche de rafale annulée pendant la pause peut reprendre juste assez
        // longtemps pour entrer ici. La session est vérifiée AVANT toute mutation :
        // elle ne repeint donc jamais l'état remis à zéro par `stop()`.
        try ensureActiveRunSession(sessionID)
        // Une génération par mesure — pas par session : en rafale, cela empêche aussi
        // un tick tardif du test N de repeindre la jauge du test N+1.
        runGeneration &+= 1
        let generation = runGeneration
        if runIndex > 1 { prepareLatency() }
        result = nil
        lastRunBytes = nil
        resetShareState()
        // Relit l'opérateur/techno au moment du test, sans dépendre d'un statut
        // potentiellement mis en cache (carrier CoreTelephony lu à la demande).
        services.networkPath.refreshNow()
        let status = services.networkPath.status
        currentNetworkStatus = status
        isVPNActive = VPNDetector.isActive()
        runStartConnection = status.connection
        runStartNetworkDisplayName = status.displayName
        // Repli opérateur par IP quand l'API device est muette (carrier en
        // cellulaire, FAI en WiFi) : injecté dans le pathStatus pour remonter dans
        // le résultat + l'image de partage.
        await resolveDetectedOperator()
        try ensureActiveRunSession(sessionID)
        let runStatus = status.merging(operatorName: detectedOperator?.label)
        let settings = runSettings

        let location: Coordinates?
        if requestLocation {
            let requestedLocation = await services.location.currentLocation()
            location = requestedLocation.map {
                Coordinates(
                    latitude: $0.coordinate.latitude,
                    longitude: $0.coordinate.longitude,
                    accuracy: max(0, $0.horizontalAccuracy),
                    observedAt: $0.timestamp
                )
            }
        } else {
            location = nil
        }
        try ensureActiveRunSession(sessionID)
        let bytesBefore = SpeedtestDataMeter.shared.bytes
        let measured = try await services.speedtest.run(
            pathStatus: runStatus,
            location: location,
            settings: settings,
            progress: { update in
                // Garder l'ordre des événements, notamment l'invalidation avant
                // le premier échantillon du nouveau serveur.
                DispatchQueue.main.async {
                    guard generation == runGeneration, runSessionID == sessionID, result == nil else { return }
                    if update.phase == .ping {
                        // Cloudflare annonce le repli avant de chercher son site.
                        // iPerf annonce le changement au départ réel de ses sondes.
                        if update.isSelectingServer && update.pingSampleTarget == 0 {
                            idlePingStart = nil
                        } else if idlePingStart == nil || phase != .ping || update.stage == "serverChange" {
                            idlePingStart = ProcessInfo.processInfo.systemUptime
                        }
                        idlePingEnd = nil
                    } else if phase == .ping {
                        idlePingEnd = ProcessInfo.processInfo.systemUptime
                    }
                    if update.phase == .upload, phase == .download, scenePhase == .active,
                       runTotal == 1, !reduceMotion {
                        Haptics.selection()
                    }
                    phase = update.phase
                    let merged = liveProgress.merging(update)
                    liveProgress = merged
                    recordSparkPoint(update)
                    liveActivity.update(
                        phaseLabel: liveActivityPhaseLabel(merged, runIndex: runIndex, runTotal: runTotal),
                        downloadMbps: merged.downloadAverageMbps ?? merged.downloadLiveMbps ?? (update.phase == .download ? update.currentMbps : 0),
                        uploadMbps: merged.uploadAverageMbps ?? merged.uploadLiveMbps ?? (update.phase == .upload ? update.currentMbps : 0),
                        pingMs: merged.pingFinalMs ?? merged.pingLiveMs ?? 0,
                        progress: merged.isSelectingServer ? 0.05 : liveActivityFraction(update.phase),
                        runIndex: runIndex, runTotal: runTotal
                    )
                }
            }
        )
        try ensureActiveRunSession(sessionID)
        lastRunBytes = max(0, SpeedtestDataMeter.shared.bytes - bytesBefore)
        singleResultID = runTotal == 1 ? measured.id : nil
        result = measured
        sharePreviewResult = nil
        liveProgress = SpeedtestLiveProgress(
            phase: .saving,
            currentMbps: measured.downloadAverageMbps,
            downloadAverageMbps: measured.downloadAverageMbps,
            uploadAverageMbps: measured.uploadAverageMbps,
            pingFinalMs: measured.primaryPingMs,
            jitterMs: measured.jitterMs,
            pingProtocol: measured.pingProtocol,
            serverName: measured.serverName
        )
        phase = .saving
        do {
            // Sous VPN : jamais de publication carte (opérateur du tunnel non fiable).
            try await services.speedtest.save(
                measured,
                streams: measured.streamCount ?? settings.resolvedDownloadStreams,
                publishToMap: !isVPNActive,
                shareExactLocation: !isVPNActive
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try ensureActiveRunSession(sessionID)
            failedSaveID = measured.id
        }
        try ensureActiveRunSession(sessionID)
        history = await services.speedtest.history()
        await refreshPendingSaves()
        try ensureActiveRunSession(sessionID)
        // Test fait à l'étranger : le serveur vient de le dire, le résultat et son image aussi.
        if history.first(where: { $0.id == measured.id })?.roamsWithoutNetwork == true { result?.roamsWithoutNetwork = true }
        phase = .finished
        if failedSaveID != measured.id {
            receiveRanking(for: measured.id)
        }
        liveProgress = SpeedtestLiveProgress(
            phase: .finished,
            currentMbps: measured.downloadAverageMbps,
            fraction: 1,
            downloadAverageMbps: measured.downloadAverageMbps,
            uploadAverageMbps: measured.uploadAverageMbps,
            pingFinalMs: measured.primaryPingMs,
            jitterMs: measured.jitterMs,
            pingProtocol: measured.pingProtocol,
            serverName: measured.serverName
        )
        return measured
    }

    private func performRun(requestLocation: Bool) {
        Haptics.light()
        failedSaveID = nil
        runErrorMessage = nil
        networkAbortMessage = nil
        burstProgress = nil
        burstSummary = nil
        background.begin(name: "speedtest")
        liveActivity.start(serverName: "SignalQuest", network: services.networkPath.status.displayName)
        let sessionID = UUID()
        runSessionID = sessionID
        runTask = Task {
            do {
                let measured = try await executeRun(
                    requestLocation: requestLocation,
                    runIndex: 1,
                    runTotal: 1,
                    sessionID: sessionID
                )
                guard runSessionID == sessionID else { return }
                logQASpeedtestResult(measured)
                liveActivity.end(
                    downloadMbps: measured.downloadAverageMbps,
                    uploadMbps: measured.uploadAverageMbps ?? 0,
                    pingMs: measured.primaryPingMs ?? 0
                )
                Haptics.success()
            } catch is CancellationError {
                guard runSessionID == sessionID else { return }
                liveActivity.cancel()
                handleCancellation()
            } catch {
                guard runSessionID == sessionID else { return }
                liveActivity.cancel()
                runErrorMessage = error.userFacingMessage
                runErrorKind = .failure
                phase = .failed(error.userFacingMessage)
                liveProgress = SpeedtestLiveProgress(phase: .failed(error.userFacingMessage))
                Haptics.warning()
            }
            guard runSessionID == sessionID else { return }
            background.end()
            runTask = nil
            runSessionID = nil
            runStartConnection = nil
            runStartNetworkDisplayName = nil
            networkAbortMessage = nil
            exitAfterQASpeedtestIfNeeded()
        }
    }

    /// Rafale : enchaîne `count` tests, met à jour la Live Activity (« test i/N »)
    /// et continue en arrière-plan tant que le système l'autorise.
    private func performBurst(count: Int, requestLocation: Bool) {
        Haptics.light()
        failedSaveID = nil
        runErrorMessage = nil
        networkAbortMessage = nil
        burstSummary = nil
        let total = max(2, min(count, 20))
        burstProgress = (1, total)
        background.begin(name: "speedtest-burst")
        liveActivity.start(serverName: "SignalQuest", network: services.networkPath.status.displayName, runIndex: 1, runTotal: total)
        let sessionID = UUID()
        runSessionID = sessionID
        burstResults = []
        runTask = Task {
            var truncatedAt: Int?
            loop: for index in 1...total {
                guard !Task.isCancelled, runSessionID == sessionID else { return }
                burstProgress = (index, total)
                do {
                    // Géolocaliser CHAQUE test de la rafale (pas seulement le 1er) :
                    // sinon les tests 2..N étaient enregistrés/publiés sans position
                    // (TEL-06). currentLocation renvoie le fix récent en cache (peu coûteux).
                    let measured = try await executeRun(
                        requestLocation: requestLocation,
                        runIndex: index,
                        runTotal: total,
                        sessionID: sessionID
                    )
                    guard runSessionID == sessionID else { return }
                    burstResults.append(measured)
                } catch is CancellationError {
                    guard runSessionID == sessionID else { return }
                    truncatedAt = max(0, index - 1)
                    break loop
                } catch {
                    guard runSessionID == sessionID else { return }
                    // Un test raté n'interrompt pas la rafale : on note et on continue.
                    runErrorMessage = error.userFacingMessage
                    runErrorKind = .failure
                    Haptics.warning()
                }
                if index < total {
                    if shouldStopBurstForBackgroundLimit() {
                        truncatedAt = index
                        break loop
                    }

                    if scenePhase == .active {
                        do {
                            try await Task.sleep(nanoseconds: 700_000_000)
                        } catch is CancellationError {
                            return
                        } catch {
                            return
                        }
                    } else {
                        background.renew(name: "speedtest-burst")
                    }
                }
            }
            guard runSessionID == sessionID else { return }
            let summary = SpeedtestBurstSummary(results: burstResults, truncatedAt: truncatedAt)
            if Task.isCancelled {
                if !burstResults.isEmpty { burstSummary = summary }
                liveActivity.cancel()
                handleCancellation()
            } else if burstResults.isEmpty {
                // Aucune mesure valide : conserver l’erreur, sans publier un
                // bilan à zéro dans l’app ni dans la Live Activity.
                liveActivity.cancel()
                let message = runErrorMessage ?? String(localized: "Speedtest impossible")
                runErrorMessage = message
                phase = .failed(message)
                liveProgress = SpeedtestLiveProgress(phase: phase)
            } else {
                burstSummary = summary
                phase = .finished
                liveActivity.end(
                    downloadMbps: summary.avgDownload,
                    uploadMbps: summary.avgUpload,
                    pingMs: summary.minPing ?? 0,
                    runIndex: total, runTotal: total
                )
                Haptics.success()
            }
            background.end()
            burstProgress = nil
            runTask = nil
            runSessionID = nil
            runStartConnection = nil
            runStartNetworkDisplayName = nil
            networkAbortMessage = nil
            exitAfterQASpeedtestIfNeeded()
        }
    }

    private func shouldStopBurstForBackgroundLimit() -> Bool {
        guard scenePhase != .active else { return false }
        let remaining = background.remainingSeconds
        guard remaining.isFinite else { return false }
        return remaining < 6
    }

    private func handleCancellation() {
        if let networkAbortMessage {
            runErrorMessage = networkAbortMessage
            phase = .failed(networkAbortMessage)
        } else {
            phase = .idle
            liveProgress = SpeedtestLiveProgress(phase: .idle)
        }
    }

    private func liveActivityPhaseLabel(_ progress: SpeedtestLiveProgress, runIndex: Int, runTotal: Int) -> String {
        runTotal > 1 ? String(localized: "Test \(runIndex)/\(runTotal) · \(progress.displayTitle)") : progress.displayTitle
    }

    /// Bilan partiel d'une rafale interrompue (arrêt ou changement de réseau) :
    /// la tâche annulée ne peut plus le publier une fois la session remise à
    /// zéro, on le construit donc avant.
    private func keepPartialBurstSummary() {
        if let burstProgress, !burstResults.isEmpty {
            burstSummary = SpeedtestBurstSummary(
                results: burstResults,
                truncatedAt: max(0, burstProgress.index - 1)
            )
        }
    }

    private func stop() {
        // Arrêt par le membre : si le test en cours échoue de ce fait, il compte comme
        // `CANCELLED` (SPEEDTEST-FAIL-1). Un arrêt par l'app ne laisse aucune ligne.
        if isRunning { SpeedtestFailureReporter.noteMemberStop() }
        keepPartialBurstSummary()
        runSessionID = nil
        runTask?.cancel()
        runTask = nil
        // Invalide les ticks déjà en vol AVANT de repeindre l'état : sans cela, le
        // premier tick arrivé après ce point réécrivait tout ce qu'on remet à zéro
        // juste en dessous.
        runGeneration &+= 1
        runStartConnection = nil
        runStartNetworkDisplayName = nil
        networkAbortMessage = nil
        phase = .idle
        liveProgress = SpeedtestLiveProgress(phase: .idle)
        burstProgress = nil
        // `stop()` n'éteignait ni la Live Activity ni la tâche de fond : elles ne
        // s'arrêtaient qu'au `catch is CancellationError` du moteur, c'est-à-dire
        // après que tout le pipeline se soit déroulé. Entre les deux, l'Île
        // dynamique continuait d'afficher des valeurs qui montaient.
        liveActivity.cancel()
        background.end()
    }

    // Un envoi ultérieur peut aussi rejouer une mesure de la rafale. La disparition
    // de la file ne suffit pas : une mesure refusée peut en sortir sans accusé.
    static func pendingSaves(in service: SpeedtestService, failedID: UUID?) async
        -> (ids: Set<UUID>, confirmedID: UUID?) {
        let ids = await service.pendingClientIds()
        guard let failedID, !ids.contains(failedID),
              await service.serverId(forClientId: failedID) != nil else { return (ids, nil) }
        return (ids, failedID)
    }

    /// Consommer aussi les reçus de rafale ou d'une ancienne tentative.
    /// Seul le test simple encore à l'écran peut afficher son propre rang.
    static func takeRanking(for savedID: UUID, singleResultID: UUID?) -> SpeedtestLeaderboardReceipt? {
        guard let receipt = SpeedtestLeaderboardReceiptStore.take(forClientId: savedID.uuidString),
              savedID == singleResultID, receipt.isDisplayable else { return nil }
        return receipt
    }

    private func receiveRanking(for savedID: UUID) {
        if let receipt = Self.takeRanking(for: savedID, singleResultID: singleResultID) {
            resultReceipt = PresentedLeaderboardReceipt(receipt: receipt)
        }
    }

    private func refreshPendingSaves() async {
        let snapshot = await Self.pendingSaves(in: services.speedtest, failedID: failedSaveID)
        pendingHistoryIds = snapshot.ids
        if let confirmed = snapshot.confirmedID, confirmed == failedSaveID {
            receiveRanking(for: confirmed)
            failedSaveID = nil
        }
    }

    // Après la dernière mesure, laisser la sauvegarde se terminer. En rafale,
    // empêcher que la mesure suivante démarre sur une autre connexion.
    static func shouldAbortForNetworkChange(from initial: NetworkConnectionKind,
                                            to current: NetworkConnectionKind,
                                            phase: SpeedtestPhase, inBurst: Bool) -> Bool {
        guard inBurst || (phase != .saving && phase != .finished) else { return false }
        return initial.isWiFiCellularBoundaryChange(to: current)
    }

    private func handleNetworkStatusUpdate(_ newStatus: NetworkPathStatus) {
        let previousStatus = currentNetworkStatus
        currentNetworkStatus = newStatus
        guard isRunning,
              let runStartConnection,
              Self.shouldAbortForNetworkChange(from: runStartConnection, to: newStatus.connection,
                                               phase: phase, inBurst: burstProgress != nil) else {
            return
        }
        abortForNetworkChange(
            from: runStartNetworkDisplayName ?? previousStatus.displayName,
            to: newStatus.displayName
        )
    }

    private func abortForNetworkChange(from previousNetwork: String, to newNetwork: String) {
        let message = String(localized: "Speedtest arrêté : changement de réseau détecté (\(previousNetwork) -> \(newNetwork)). Relance le test pour mesurer une connexion stable.")
        networkAbortMessage = message
        runErrorMessage = message
        runErrorKind = .networkChanged(from: previousNetwork, to: newNetwork)
        keepPartialBurstSummary()
        runSessionID = nil
        runGeneration &+= 1
        runTask?.cancel()
        runTask = nil
        runStartConnection = nil
        runStartNetworkDisplayName = nil
        phase = .failed(message)
        liveProgress = SpeedtestLiveProgress(phase: .failed(message))
        burstProgress = nil
        liveActivity.cancel()
        background.end()
        Haptics.warning()
    }

    @MainActor
    private func runQASpeedtestIfNeeded() async {
        guard AppEnvironment.runsSpeedtestQA, !didRunQASpeedtest else { return }
        didRunQASpeedtest = true
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        currentNetworkStatus = services.networkPath.status
        speedtestQALogger.notice("SQ_QA_SPEEDTEST_START network=\(currentNetworkStatus.displayName, privacy: .public)")
        start()
    }

    /// Rejouer le bilan et l’ouverture volontaire du reçu sans appeler le serveur.
    @MainActor
    private func presentLeaderboardReceiptQAIfNeeded() {
        #if DEBUG
        let wifi = AppEnvironment.hasQAFlag("leaderboard-receipt-wifi")
        guard wifi || AppEnvironment.hasQAFlag("leaderboard-receipt") else { return }
        result = Self.receiptFixture(wifi: wifi)
        resultReceipt = PresentedLeaderboardReceipt(receipt: wifi ? .demoWiFi : SpeedtestLeaderboardReceipt(
            period: "week", exclusionReason: nil,
            download: .init(rankBefore: 7, rankAfter: 7, total: 9, rankedValue: 291, peakValue: 338, previousRecord: 317),
            upload: nil
        ))
        #endif
    }

    #if DEBUG
    /// Séries synthétiques à une seconde. Les deux secondes de chauffe
    /// contribuent au volume transféré, jamais à la moyenne utile.
    private static func receiptFixture(wifi: Bool) -> SpeedtestRunResult {
        func trace(_ phase: String, rates: [Int64], start: Int64, total: Int64) -> SpeedtestPhaseTrace {
            let source = phase == "download" ? "client-received" : "client-written"
            let samples = rates.enumerated().map { index, rate in
                let t = start + 2_000 + Int64(index) * 1_000
                return SpeedtestMeasurementInterval(startMs: t, endMs: t + 1_000, bytes: rate * 125_000)
            }
            return SpeedtestPhaseTrace(
                phase: phase, attemptId: phase, startOffsetMs: start, warmupEndOffsetMs: start + 2_000,
                measurementEndOffsetMs: start + 10_000, totalEndOffsetMs: start + 10_000,
                measuredBytes: samples.reduce(0) { $0 + $1.bytes }, totalTransferredBytes: total,
                byteSource: source, sampleByteSource: source, liveWindowMs: 1_000, peakWindowMs: 1_000,
                samples: samples
            )
        }
        let bytes = SpeedtestRunTransferredBytes(download: 357_000_000, upload: 111_800_000)
        let down = trace("download", rates: [320, 338, 330, 297, 253, 261, 263, 266], start: 3_000, total: bytes.download)
        let up = trace("upload", rates: [65, 71, 91, 99, 100, 98, 98, 98], start: 13_600, total: bytes.upload)
        var result = SpeedtestRunResult(
            label: "QA bilan", downloadMbps: 291, downloadAverageMbps: 291, downloadMaxMbps: 338,
            uploadMbps: 90, uploadAverageMbps: 90, uploadMaxMbps: 100,
            pingMs: 27, pingMinMs: 13, jitterMs: 9.6, pingDlMs: 63, pingUlMs: 45, pingProtocol: "TCP",
            durationSeconds: 23.6, connectionType: wifi ? .wifi : .cellular,
            cellularTechnology: wifi ? nil : .fiveGNSA, networkOperatorName: wifi ? nil : "Bouygues",
            serverName: "Lyon BBR", downloadServerName: "Lyon BBR",
            measurementTrace: SpeedtestMeasurementTrace(runId: "qa-result", phases: [down, up],
                                                       abandonedAttempts: [], runTransferredBytes: bytes),
            methodologyVersion: SpeedtestMethodology.current
        )
        // Comme un vrai test : en Wi-Fi, le nom vient de la box et reste sur l'iPhone.
        if wifi { result.accessProviderName = "Bouygues" }
        return result
    }
    #endif

    @MainActor
    private func presentSpeedtestSharePreviewQAIfNeeded() async -> Bool {
        #if DEBUG
        guard AppEnvironment.showsSpeedtestSharePreviewQA else { return false }
        // Variante au-delà du gigabit : « 1,722 Gb/s » ne doit déborder nulle part.
        let gigabit = AppEnvironment.hasQAFlag("speedtest-gigabit")
        let fixture = SpeedtestRunResult(
            label: "QA partage Speedtest",
            downloadMbps: gigabit ? 1_722.4 : 734.8,
            downloadAverageMbps: gigabit ? 1_722.4 : 734.8,
            downloadMaxMbps: gigabit ? 1_841.2 : 812.4,
            uploadMbps: gigabit ? 1_004.3 : 126.4,
            uploadAverageMbps: gigabit ? 1_004.3 : 126.4,
            uploadMaxMbps: gigabit ? 1_012.9 : 131.0,
            pingMs: 24,
            pingMedianMs: 18,
            pingMinMs: 14,
            pingMaxMs: 30,
            jitterMs: 1.4,
            pingDlMs: 42,
            jitterDlMs: 6.2,
            pingUlMs: 57,
            jitterUlMs: 9.4,
            pingProtocol: "ICMP",
            durationSeconds: 14,
            connectionType: .cellular,
            cellularTechnology: .fiveGNSA,
            networkOperatorName: "Bouygues Telecom",
            networkOperatorMcc: 208,
            networkOperatorMnc: 20,
            marketCode: "FR",
            operatorKey: "bouygues_telecom",
            city: "Lyon",
            serverName: "Paris BBR — serveur au nom volontairement long",
            downloadServerName: "Paris BBR — serveur au nom volontairement long",
            // Ping et débit sur la même machine : la note A–F sous charge s'affiche.
            downloadServerHost: "paris.qa.invalid",
            createdAt: Date(timeIntervalSince1970: 1_780_000_000),
            downloadSeriesMbps: [120, 280, 510, 720, 770, 748, 734],
            uploadSeriesMbps: [22, 54, 91, 122, 126, 124],
            downloadGraceWindowCount: 2,
            uploadGraceWindowCount: 1,
            uploadMeasurementSource: "iperf3",
            deviceModel: "iPhone 17 Pro",
            osVersion: "iOS 27",
            pingServerHost: "paris.qa.invalid"
        )
        result = fixture
        await Task.yield()
        sharePreviewResult = fixture
        return true
        #else
        return false
        #endif
    }

    private func logQASpeedtestResult(_ result: SpeedtestRunResult) {
        guard AppEnvironment.runsSpeedtestQA else { return }
        let uploadAverage = result.uploadAverageMbps ?? 0
        let uploadMax = result.uploadMaxMbps ?? 0
        let pingMin = result.pingMinMs ?? 0
        let pingAverage = result.pingMs ?? 0
        let jitter = result.jitterMs ?? 0
        let line = "SQ_QA_SPEEDTEST_RESULT dl_avg=\(result.downloadAverageMbps) dl_max=\(result.downloadMaxMbps) ul_avg=\(uploadAverage) ul_max=\(uploadMax) ping_min=\(pingMin) ping_avg=\(pingAverage) jitter=\(jitter) network=\(result.networkDisplayName)"
        speedtestQALogger.notice("\(line, privacy: .public)")
    }

    private func exitAfterQASpeedtestIfNeeded() {
        guard AppEnvironment.runsSpeedtestQA, AppEnvironment.exitsAfterSpeedtestQA else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            exit(0)
        }
    }

}

// MARK: - Burst summary model

// MARK: - Server bar (capsule sous le titre)

// MARK: - Cadran signature (arc 270° qualité DA danger → ambre → olive)

// MARK: - Cartes métriques (Ping / Réception / Envoi)

// MARK: - History row (compact)

// MARK: - Formatting helpers

private func speed(_ value: Double?) -> String {
    guard let value, value.isFinite, value > 0 else { return "—" }
    return SQUnits.throughput(mbps: value)
}

private func ms(_ value: Double?) -> String {
    guard let value, value.isFinite, value >= 0 else { return "—" }
    return SQUnits.milliseconds(value)
}

// MARK: - Phase extensions

// MARK: - Server picker (iPerf3 OVH + Bouygues)

// MARK: - Comparable helper

/// Fond de carte des alertes d'échec ; l'avertissement reste un aplat ambre.
private struct AlertCardSurface: ViewModifier {
    let isCard: Bool

    func body(content: Content) -> some View {
        if isCard {
            content.sqCardBackground()
        } else {
            content
        }
    }
}

/// Mode de l'onglet Speedtest.
enum SpeedtestMode: Hashable, CaseIterable {
    case throughput, experience, driveTest

    var titleKey: LocalizedStringKey {
        switch self {
        case .throughput: return "Débit"
        case .experience: return "Expérience"
        case .driveTest: return "Drive Test"
        }
    }

    var title: String {
        switch self {
        case .throughput: return String(localized: "Débit")
        case .experience: return String(localized: "Expérience")
        case .driveTest: return String(localized: "Drive Test")
        }
    }

    var systemImage: String {
        switch self {
        case .throughput: return "speedometer"
        case .experience: return "play.rectangle.on.rectangle"
        case .driveTest: return "location.north.line"
        }
    }

    /// Suffixe des identifiants de test (`speedtest.mode.driveTest`).
    var identifier: String {
        switch self {
        case .throughput: return "throughput"
        case .experience: return "experience"
        case .driveTest: return "driveTest"
        }
    }
}

/// « Débit ⌄ » sous le titre de Tester : il ouvre la feuille des trois modes (choix
/// d'Alexandre du 16/12, à la place des segments). Figé pendant une mesure : on ne change
/// pas de mode tant que la première tourne.
private struct SpeedtestModeButton: View {
    @Binding var mode: SpeedtestMode
    @ObservedObject var experience: ExperienceTestsModel
    let speedtestRunning: Bool
    @State private var showsModes = false

    var body: some View {
        if speedtestRunning || experience.running {
            SQTabModeLabel(text: mode.title, showsChevron: false)
                .accessibilityIdentifier("speedtest.mode")
        } else {
            Button {
                Haptics.selection()
                showsModes = true
            } label: {
                SQTabModeLabel(text: mode.title)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Mode"))
            .accessibilityValue(Text(verbatim: mode.title))
            .accessibilityIdentifier("speedtest.mode")
            .sqPresent(isPresented: $showsModes) {
                SQFittedSheet("Que veux-tu mesurer ?", closeIdentifier: "speedtest.mode.close") {
                    SQSheetCard {
                        ForEach(Array(SpeedtestMode.allCases.enumerated()), id: \.element) { index, option in
                            SQSheetChoiceRow(title: option.titleKey, systemImage: option.systemImage,
                                             isSelected: mode == option,
                                             identifier: "speedtest.mode.\(option.identifier)",
                                             showsSeparator: index > 0) {
                                mode = option
                                showsModes = false
                            }
                        }
                    }
                }
            }
        }
    }
}

/// Reçu présenté par `.sheet(item:)`, avec l'heure de l'accusé de réception.
private final class PresentedLeaderboardReceipt: Identifiable {
    let id = UUID()
    let receipt: SpeedtestLeaderboardReceipt
    let countedAt = Date()

    init(receipt: SpeedtestLeaderboardReceipt) { self.receipt = receipt }
}

/// Le mode Drive Test de Tester (refonte de la navigation, choix d'Alexandre du 16/12 « Panneau,
/// puis carte ») : ce qu'est le Drive Test, son état ou le dernier trajet. La capsule de l'onglet
/// ouvre l'écran plein avec sa carte, où se règlent la cadence et le plafond de données.
private struct SpeedtestDriveTestPanel: View {
    @ObservedObject var model: DriveTestViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            VStack(alignment: .leading, spacing: SQSpace.xs) {
                HStack(spacing: SQSpace.xs) {
                    Text("Drive Test")
                        .font(SQFont.body(17, .bold, relativeTo: .headline))
                        .foregroundStyle(SQColor.label)
                        .sqHeader()
                    SQInfoButton(term: .driveTest)
                    Spacer(minLength: 0)
                }
                // La définition du glossaire, déjà traduite : une seule explication pour l'app.
                Text(verbatim: SQTerm.driveTest.entry.definition)
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(SQSpace.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sqCardBackground()
            .accessibilityIdentifier("speedtest.driveTest.about")

            if model.isRunning {
                statusRow(
                    title: Text("Un Drive Test est en cours"),
                    detail: model.statusLabel,
                    systemImage: "point.topleft.down.to.point.bottomright.curvepath"
                )
                .accessibilityIdentifier("speedtest.driveTest.running")
            } else if let recap = model.lastSessionRecap ?? DriveTestViewModel.SessionRecap.load() {
                statusRow(
                    title: Text("Dernier trajet · \(recap.endedAt.formatted(.relative(presentation: .named)))"),
                    detail: recap.summaryLine,
                    systemImage: "flag.checkered"
                )
                .accessibilityIdentifier("speedtest.driveTest.lastTrip")
            }
        }
    }

    private func statusRow(title: Text, detail: String, systemImage: String) -> some View {
        HStack(spacing: SQSpace.sm2) {
            SQIconPastille(systemImage: systemImage, size: 36, tint: SQColor.ink2, fill: SQColor.chip)
            VStack(alignment: .leading, spacing: 2) {
                title
                    .font(SQFont.body(15, .semibold))
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: detail)
                    .font(SQFont.body(13))
                    .monospacedDigit()
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(SQSpace.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqCardBackground()
        .accessibilityElement(children: .combine)
    }
}

/// L’état du trajet est publié par le modèle, indépendamment du conteneur de services.
private struct SQDriveAction: ViewModifier {
    @ObservedObject var model: DriveTestViewModel
    let visible: Bool
    let open: () -> Void

    func body(content: Content) -> some View {
        content.sqTabAction(model.isRunning ? "Ouvrir le Drive Test" : "Démarrer le Drive Test",
                            systemImage: "location.north.line.fill", identifier: "speedtest.driveTest",
                            tab: .speed, isShown: visible, version: model.isRunning, action: open)
    }
}
