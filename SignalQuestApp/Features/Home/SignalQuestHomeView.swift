import SwiftUI
import CoreLocation

/// Relecture des amis en direct : un échec garde la dernière liste, signalée comme pas à jour.
enum HomeLiveFriendsRefresh {
    static func apply(fetched: [SocialFriendLive]?, current: [SocialFriendLive]?)
        -> (friends: [SocialFriendLive]?, failed: Bool) {
        (fetched ?? current, fetched == nil)
    }
}

/// Accueil Halo modulable : une suite de modules que chaque compte choisit, range et
/// dimensionne (« Modifier l’accueil »). La panne la plus proche, le dernier test en vedette et la
/// carte locale ouvrent la disposition par défaut. Une disposition personnalisée reste propre à chaque compte.
///
/// « Mon réseau » ne montre que ce qu'iOS sait vraiment : le type de connexion, la
/// génération et l'opérateur, signalé comme estimé. Aucune valeur radio ici ; l'avis de la
/// communauté tient en une ligne et s'explique dans « D'où vient ce verdict ».
struct SignalQuestHomeView: View {
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var router: AppRouter
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.sqDockEdge) private var dockEdge
    let user: AuthUser?

    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Environment(\.sqIsWideAndShort) private var isShort
    @State private var layout = HomeLayoutStore.layout()

    private var wideDashboard: Bool {
        horizontalSize == .regular && dynamicTypeSize < .xxLarge
    }
    @State private var showEditor = false
    @State private var contextModule: HomeModule?
    @State private var settingsModule: HomeModule?
    @State private var quickEdit: QuickEdit?
    @State private var visibleUndo: UUID?
    @State private var editFocus: HomeModule?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var friendsFailed = false
    @State private var communityFailed = false
    @State private var layoutOwner = LocalAccountScope.currentOwnerScopeId
    @State private var showAreaPicker = false
    @State private var selectedPlace: PlaceResult?
    @AppStorage(HomeAreaRadius.key) private var storedRadius = HomeAreaRadius.fallback
    @State private var deviceMarket: String?
    @State private var canadianNews: [HomeNetworkNews]?
    @State private var areaGeneration = UUID()
    @State private var areaLoaded = false
    @State private var measuresFailed = false
    @State private var rankingFailed = false

    @State private var testHistory: [SpeedtestRunResult] = []
    @State private var networkStatus: NetworkPathStatus = .unknown
    /// `nil` = pas encore chargées ; vide = rien d'assez récent dans le rayon choisi.
    @State private var nearbyMeasures: [AndroidSpeedtestMarker]?
    @State private var userLocation: CLLocation?
    /// Verdict de qualité réseau (opérateur identifié, données communautaires).
    /// `nil` = pas encore chargé ou zone sans mesures : la ligne du verdict se tait.
    @State private var networkQuality: NearbyNetworkQuality?
    @State private var showQualityDetail = false
    @State private var comparisonMetric: NearbyOperatorMetric = .download
    @State private var showOperatorComparison = false
    /// Horodatage du dernier rafraîchissement réel des données de zone (throttle des
    /// refetch à chaque retour au premier plan ou sur l'onglet — PERF-HOME-01).
    @State private var lastNearbyRefreshAt: Date = .distantPast
    /// Une relecture de routine est en cours (l'horodatage ci-dessus n'est posé qu'après la
    /// position) : au lancement, `.task` et le passage à « active » demandaient deux fois pannes
    /// et sites prévus à la même milliseconde (IOS-058, iPhone du 24/11).
    @State private var nearbyRefreshInFlight = false
    /// Pannes ouvertes dans le rayon choisi, la plus proche d'abord. `nil` = pas encore chargées.
    @State private var nearbyOutages: [HomeOutage]?
    @State private var showOutages = false
    @State private var showNearbyReports = false
    /// Échecs des modules de zone : sans eux, un fix de position manqué ou une requête en erreur
    /// laisserait le squelette affiché indéfiniment. Remis à faux à chaque nouvelle tentative.
    @State private var locationFixFailed = false
    @State private var outagesFailed = false
    @State private var evolutionsFailed = false
    /// Sites prévus ou en cours d'activation dans le rayon choisi. `nil` = pas encore chargés.
    @State private var evolutions: [PlannedSiteLive]?
    @State private var lastEvolutionsRefreshAt: Date = .distantPast
    @State private var lastSitesCenter: CLLocation?
    @State private var operatorStats: [OperatorMetricStat]?
    /// Rayon réel de `operatorStats` : 1 km quand la route des membres n'a pas répondu.
    @State private var operatorRadius: Int?
    @State private var marketEntry: MarketRegistryEntry?
    /// Dernier test du compte côté serveur : l'historique local est vide après une
    /// réinstallation ou sur un nouvel iPhone, et ne voit pas les tests faits sur
    /// Android (UI-06, UI-12).
    @State private var accountLatest: SocialShareableSpeedtest?
    /// Le dernier test du compte n'a pas pu être lu : sans test local, la tuile le dit
    /// au lieu d'inviter à un « premier test » (IOS-042).
    @State private var accountLatestFailed = false
    /// Le serveur a répondu (même « aucun test ») : avant, la carte du dernier test attend au lieu
    /// d'inviter à un premier test.
    @State private var accountLatestLoaded = false
    @State private var lastAccountRefreshAt: Date = .distantPast
    @State private var stories: [SocialStory] = []
    @State private var trending: [TrendingHashtag] = []
    /// Derniers posts des autres membres dans « Pour toi » (module Communauté).
    @State private var feedPreview: [UnifiedSocialFeedItem] = []
    @State private var week: WeekSummary?
    @State private var showLeaderboards = false
    @State private var showNotifications = false
    @State private var liveFriends: [SocialFriendLive]?
    @State private var lastSocialRefreshAt: Date = .distantPast
    /// Suit l'autorisation de localisation pour proposer de l'activer (TRX-19).
    /// `nil` tant que le service ne l'a pas encore publiée.
    @State private var locationStatus: CLAuthorizationStatus?
    @State private var showSignup = false
    /// Zone hors des marchés du registre : les modules de zone le disent au lieu d'un « rien à signaler ».
    @State private var marketUncovered = false

    /// La semaine du compte dans le classement de ses amis.
    struct WeekSummary: Equatable {
        let points: Int?
        let rank: Int?
        /// Membres actifs cette semaine dans le classement (le membre compris).
        let friendsCount: Int
        /// Le membre a des amis (liste lue). `nil` = inconnu : l'invitation ne s'affiche pas.
        var hasFriends: Bool? = nil

        /// Une semaine servie sans le membre = zéro point, pas un tiret : le serveur
        /// ne liste que les membres actifs sur la période.
        static func make(result: PointsLeaderboardResult, userId: String, friendCount: Int?) -> WeekSummary {
            let mine = result.entries.first { $0.userId == userId }
            return WeekSummary(points: mine?.periodPoints ?? mine?.points ?? 0,
                               rank: result.currentUserRank ?? mine?.rank,
                               friendsCount: result.entries.count,
                               hasFriends: friendCount.map { $0 > 0 })
        }
    }

    /// Rayon choisi avec la ville : tests, opérateurs, pannes et nouveautés.
    private var areaRadius: Int { HomeAreaRadius.valid(storedRadius) }
    private var areaRadiusMeters: Double { HomeAreaRadius.meters(areaRadius) }
    /// Repli des derniers tests par les tuiles de la carte : trop nombreuses au-delà du kilomètre.
    private static let tileRadiusMeters = 1000.0
    /// Posts demandés pour le module Communauté : les siens écartés, il en reste assez.
    private static let feedPreviewFetch = 6
    /// Demi-fenêtre englobant le cercle de 1 km (le filtrage distance affine ensuite).
    private static let nearbyHalfSpanLat = 0.011
    private static let nearbyHalfSpanLng = 0.016

    private struct QuickEdit {
        let id = UUID()
        let previous: HomeLayout
    }

    private var hidesDock: Bool { showEditor || contextModule != nil }

    @ViewBuilder private var dashboard: some View {
        if showEditor && user != nil {
            HomeLayoutEditor(initial: layout, focus: editFocus, onCancel: { endEditing() },
                             onSave: { edited in
                endEditing()
                if edited != layout { saveLayout(edited) }
            }) { entry, source in
                module(entry, source: source, preview: true)
            }
            .transition(.opacity)
        } else {
            reader
                .accessibilityHidden(contextModule != nil)
                .overlay(alignment: .bottom) {
                    if let quickEdit, visibleUndo == quickEdit.id, contextModule == nil {
                        Button {
                            withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) {
                                self.quickEdit = nil
                                saveLayout(quickEdit.previous)
                            }
                        } label: {
                            Label("Annuler la modification", systemImage: "arrow.uturn.backward")
                                .font(SQType.callout(.semibold))
                                .foregroundStyle(SQColor.onInk)
                                .padding(.horizontal, SQSpace.lg)
                                .frame(minHeight: 48)
                                .background(SQColor.label, in: Capsule())
                        }
                        .buttonStyle(SQPressButtonStyle())
                        .accessibilityIdentifier("home.context.undo")
                        .padding(.bottom, SQSpace.lg)
                        .transition(.identity)
                    }
                }
                .task(id: router.isDockHidden || settingsModule != nil ? nil : quickEdit?.id) {
                    guard let quickEdit, !router.isDockHidden, settingsModule == nil else { return }
                    // À la fermeture du menu, la barre rétablit la marge basse.
                    // Exposer la commande seulement à sa position tactile définitive.
                    do {
                        try await Task.sleep(for: .milliseconds(320))
                        try Task.checkCancellation()
                        visibleUndo = quickEdit.id
                        try await Task.sleep(for: .seconds(6))
                        try Task.checkCancellation()
                        self.quickEdit = nil
                    } catch { return }
                }
                .overlay { quickMenu }
                .transition(.opacity)
        }
    }

    @ViewBuilder private var quickMenu: some View {
        if let contextModule, let entry = layout.entries.first(where: { $0.module == contextModule }) {
            HomeWidgetMenu(entry: entry, editing: false, cancel: { self.contextModule = nil }, resize: { size in
                var edited = layout
                edited.setSize(size, for: contextModule)
                applyQuickEdit(edited)
            }, settings: {
                self.contextModule = nil
                settingsModule = contextModule
            }, organize: {
                self.contextModule = nil
                startEditing(contextModule)
            }, remove: {
                var edited = layout
                edited.remove(contextModule)
                applyQuickEdit(edited)
            }) { module(entry, source: layout, preview: true) }
        }
    }

    private func applyQuickEdit(_ edited: HomeLayout) {
        contextModule = nil
        guard edited != layout else { return }
        Haptics.selection()
        quickEdit = QuickEdit(previous: layout)
        withAnimation(SQMotion.resolve(SQMotion.snappy, reduceMotion)) { saveLayout(edited) }
    }

    var body: some View {
        dashboard
        .onChangeCompat(of: hidesDock) { _, hidden in
            if router.selectedTab == .home { router.isDockHidden = hidden }
        }
        .onDisappear {
            if hidesDock && router.selectedTab == .home { router.isDockHidden = false }
        }
        .onAppear {
            if hidesDock && router.selectedTab == .home { router.isDockHidden = true }
        }
        .toolbar(.hidden, for: .navigationBar)
        .signalQuestBackground()
        // Pas de pilule « Lancer un test » (choix d'Alexandre du 16/12) : le bouton « Tester » de
        // la carte réseau fait déjà la même chose, juste au-dessus.
        .task { await refresh() }
        .onChangeCompat(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
        // Revenir sur l'onglet Accueil (après un test, une visite carte…) rafraîchit
        // les données de zone sans attendre un pull manuel.
        .onChangeCompat(of: router.selectedTab) { _, tab in
            if tab == .home {
                Task { await refreshNearby(forceFresh: false) }
            } else if hidesDock || settingsModule != nil || quickEdit != nil {
                contextModule = nil
                settingsModule = nil
                quickEdit = nil
                showEditor = false
                router.isDockHidden = false
            }
        }
        .onChangeCompat(of: user?.id) { _, _ in
            // Inscription réussie depuis l'Accueil invité : la feuille n'a plus lieu d'être.
            if user != nil { showSignup = false }
            showEditor = false
            contextModule = nil
            settingsModule = nil
            quickEdit = nil
            showAreaPicker = false
            showNearbyReports = false
            showOperatorComparison = false
            showQualityDetail = false
            accountLatestFailed = false
            accountLatestLoaded = false
            friendsFailed = false
            communityFailed = false
            deviceMarket = nil
            selectedPlace = nil
            clearArea()
            layoutOwner = LocalAccountScope.currentOwnerScopeId
            layout = HomeLayoutStore.layout(ownerScopeId: layoutOwner)
            stories = []
            trending = []
            feedPreview = []
            accountLatest = nil
            week = nil
            liveFriends = nil
            testHistory = []
            Task { await refresh(forceFresh: true) }
        }
        .onChangeCompat(of: storedRadius) { _, _ in
            clearArea()
            Task { await refreshNearby(forceFresh: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: HomeLayoutStore.didChange)) { _ in
            guard layoutOwner == LocalAccountScope.currentOwnerScopeId else { return }
            let saved = HomeLayoutStore.layout(ownerScopeId: layoutOwner)
            if layout != saved {
                // Une autre fenêtre a validé sa disposition. Un ancien brouillon
                // ne doit plus pouvoir écraser cette modification.
                showEditor = false
                contextModule = nil
                settingsModule = nil
                quickEdit = nil
                layout = saved
                Task { await refresh(forceFresh: true) }
            }
        }
        .onReceive(services.networkPath.$status) { status in networkStatus = status }
        .onReceive(services.networkPath.$isOnline) { online in
            if online && !wasOnline { Task { await refresh(forceFresh: true) } }
            wasOnline = online
        }
        .onReceive(services.location.$authorizationStatus) { status in
            let previous = locationStatus
            locationStatus = status
            guard selectedPlace == nil else { return }
            if let previous, Self.isAuthorized(previous), !Self.isAuthorized(status) {
                clearArea()
            }
            // Autorisation tout juste accordée : les modules de zone se remplissent sans
            // attendre le prochain retour sur l'onglet. La première valeur reçue n'est pas
            // un changement : `.task` charge déjà l'écran.
            if let previous, !Self.isAuthorized(previous), Self.isAuthorized(status) {
                Task { await refreshNearby(forceFresh: true) }
            }
        }
        .sqPushes([
            .page("outages", isPresented: $showOutages) {
                CommunityOutagesListView(service: services.communityOutages, markets: services.markets,
                                         zones: services.privacy, alerts: .live(api: services.api, users: services.users), locate: { [location = services.location] in await location.currentLocation(maxAge: 600) })
            },
            .page("leaderboards", isPresented: $showLeaderboards) {
                if let user {
                    LeaderboardsView(service: services.leaderboards, gamification: services.gamification, user: user)
                }
            },
            .page("notifications", isPresented: $showNotifications) {
                NotificationsCenterView(service: services.notifications, badge: services)
            }
        ])
        .sqPresent(isPresented: $showNearbyReports) {
            ScrollView {
                LazyVStack(spacing: SQSpace.md) {
                    ForEach(nearbyOutages ?? []) { outage in outageRow(outage) }
                }.padding(SQSpace.lg)
            }
            .sqSheetBar("Pannes à proximité", closeIdentifier: "home.outages.close", background: SQColor.surface)
            .sqSheet()
        }
        .sqPresent(isPresented: $showAreaPicker) {
            HomeAreaPicker(choose: selectArea)
        }
        .sqPresent(isPresented: $showQualityDetail) {
            if let quality = networkQuality {
                NearbyNetworkQualityDetailSheet(quality: quality)
            }
        }
        .sqPresent(isPresented: $showOperatorComparison) {
            if let location = userLocation {
                NearbyOperatorComparisonSheet(
                    metric: comparisonMetric,
                    latitude: location.coordinate.latitude,
                    longitude: location.coordinate.longitude,
                    radiusMeters: Int(areaRadiusMeters),
                    // La carte de l'Accueil médiane tout l'historique : la feuille s'ouvre sur la même période.
                    period: .all,
                    isChosenPoint: selectedPlace != nil
                )
                .environmentObject(services)
            }
        }
        .sqPresent(item: $settingsModule) { target in
            HomeWidgetSettings(initial: layout, module: target, commit: applyQuickEdit) { entry, source in
                module(entry, source: source, preview: true)
            }
        }
        .sqPresent(isPresented: $showSignup) {
            NavigationStack { SignupView() }
        }
    }

    private var reader: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SQSpace.md) {
                header
                if user == nil {
                    guestContent
                } else {
                    modulesContent(layout)
                }
            }
            .padding(.horizontal, SQSpace.lg)
            .padding(.top, SQSpace.sm)
            .padding(.bottom, SQSpace.xxl)
            .sqReadableWidth(wideDashboard && user != nil ? 980 : 700)
            // Jamais plus large que l'écran : un texte renvoyé à la ligne peut déborder
            // d'une fraction de point à l'arrondi, et le défilement deviendrait horizontal.
            .frame(minWidth: 0, maxWidth: .infinity)
        }
        // Directement sur le ScrollView : signalQuestBackground() enveloppe
        // dans un ZStack, et onScrollGeometryChange n'observe que la vue à
        // laquelle il est appliqué.
        .sqDockAutoMinimize()
        .sqTabAction("Rechercher", systemImage: "magnifyingglass", identifier: "home.search", tab: .home,
                     isShown: dockEdge != nil && user != nil) { router.openSearch() }
        .sqRefreshable { await refresh(forceFresh: true) }
    }

    private func startEditing(_ module: HomeModule? = nil) {
        guard user != nil, !showEditor else { return }
        quickEdit = nil
        editFocus = module
        Haptics.light()
        withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) { showEditor = true }
    }

    private func endEditing() {
        withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) { showEditor = false }
    }

    private func editGesture(_ module: HomeModule) -> some Gesture {
        LongPressGesture(minimumDuration: 0.44, maximumDistance: 12)
            .onEnded { _ in
                guard user != nil, !showEditor, contextModule == nil, settingsModule == nil else { return }
                Haptics.light()
                contextModule = module
            }
    }

    private static func isAuthorized(_ status: CLAuthorizationStatus) -> Bool {
        status == .authorizedWhenInUse || status == .authorizedAlways
    }

    private var currentLocationStatus: CLAuthorizationStatus {
        locationStatus ?? services.location.authorizationStatus
    }

    /// Sans position et sans autorisation : les modules de zone le disent au lieu de rester vides.
    private var needsLocation: Bool {
        !AppEnvironment.usesDemoData && selectedPlace == nil && userLocation == nil && (currentLocationStatus == .notDetermined || currentLocationStatus == .denied
                                || locationRestricted)
    }

    /// Contrôle parental ou gestion de l'appareil : l'utilisateur ne peut pas l'accorder lui-même.
    private var locationRestricted: Bool { currentLocationStatus == .restricted }

    /// Message d'un module de zone sans position ; la restriction n'a pas de réglage à ouvrir.
    private func locationNeededMessage(_ text: LocalizedStringKey) -> some View {
        moduleMessage(locationRestricted ? "La localisation est restreinte sur cet appareil." : text)
    }

    // MARK: En-tête

    /// L'en-tête commun des onglets (refonte de la navigation du 16/12) : avatar, « Accueil »,
    /// cloche. Il remplace « Bonjour, prénom » et la date ; un invité y trouve « Se connecter ».
    private var header: some View {
        SQTabHeader(
            title: "Accueil",
            // Identifiant d'avant : les tests UI s'ancrent dessus pour savoir l'Accueil affiché.
            titleIdentifier: "home.greeting",
            searchLabel: "Rechercher",
            searchIdentifier: "home.search",
            // Barre sur le côté (iPhone Duo) : la recherche est dans la même bande (`SQSideAction`).
            onSearch: user == nil || dockEdge != nil ? nil : { router.openSearch() },
            onNotifications: user == nil ? nil : { showNotifications = true },
            onCustomize: user == nil ? nil : { startEditing() },
            mode: user == nil ? nil : AnyView(
                Button { showAreaPicker = true } label: { SQTabModeLabel(text: areaLabel) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: areaLabel))
                    .accessibilityHint("Choisir une ville et un rayon")
                    .accessibilityIdentifier("home.area")
            )
        )
    }

    // MARK: Modules

    private var areaTitle: String {
        if let selectedPlace {
            // « 69001 Lyon » : le code postal a servi à choisir, le titre garde la place du rayon.
            let words = selectedPlace.name.split(separator: " ")
            return words.count > 1 && words[0].allSatisfy(\.isNumber) ? words.dropFirst().joined(separator: " ") : selectedPlace.name
        }
        if AppEnvironment.usesDemoData { return "Lyon" }
        if needsLocation { return String(localized: "Choisir une ville") }
        return String(localized: "Autour de moi")
    }

    /// « Grenoble · 20 km » ; sans zone à montrer, le rayon ne dit rien.
    private var areaLabel: String {
        needsLocation ? areaTitle : "\(areaTitle) · \(SQUnits.radius(kilometers: areaRadius))"
    }

    private func selectArea(_ place: PlaceResult?) {
        selectedPlace = place
        clearArea()
        if place == nil && currentLocationStatus == .notDetermined {
            services.location.requestWhenInUse()
        } else {
            Task { await refreshNearby(forceFresh: true) }
        }
    }

    private func saveLayout(_ edited: HomeLayout) {
        guard user != nil, layoutOwner == LocalAccountScope.currentOwnerScopeId else { return }
        let previous = layout
        layout = edited.reconciled()
        HomeLayoutStore.save(layout, ownerScopeId: layoutOwner)
        // Le format et l’ordre ne changent aucune des données à charger.
        guard Set(previous.entries.map(\.module)) != Set(layout.entries.map(\.module))
                || previous.mapLayers != layout.mapLayers else { return }
        areaGeneration = UUID()
        nearbyRefreshInFlight = false
        Task { await refresh(forceFresh: true) }
    }

    private var areaUnavailable: String? {
        if !isOnline && !AppEnvironment.usesDemoData { return String(localized: "Hors connexion") }
        if marketUncovered { return String(localized: "SignalQuest ne couvre pas encore cette zone.") }
        if needsLocation { return String(localized: "Choisis une ville ou utilise ta position pour consulter les données locales.") }
        return nil
    }

    private func visibleMeasures(_ source: HomeLayout) -> Set<String> {
        guard let entry = source.entries.first(where: { $0.module == .nearbyMeasures }) else { return [] }
        let count = entry.size == .small ? 1 : entry.size == .medium ? 2 : 3
        return Set((nearbyMeasures ?? []).prefix(count).map(\.id))
    }

    private func news(_ source: HomeLayout) -> [HomeNetworkNews] {
        HomeNetworkNews.items(market: marketEntry?.code, location: userLocation, planned: evolutions,
                              canadian: canadianNews, measures: nearbyMeasures, registry: marketEntry,
                              excludingMeasureIDs: visibleMeasures(source), radiusMeters: areaRadiusMeters)
    }

    /// Nouveautés et fil d'une même mise à jour de la page : calculés au premier besoin, une seule
    /// fois, au lieu de l'être par chaque module qui les lit (FIN-3).
    @MainActor
    private final class DerivedContent {
        private let makeNews: @MainActor () -> [HomeNetworkNews]
        private let makePosts: @MainActor (DerivedContent) -> [UnifiedSocialFeedItem]
        init(news: @escaping @MainActor () -> [HomeNetworkNews],
             posts: @escaping @MainActor (DerivedContent) -> [UnifiedSocialFeedItem]) {
            makeNews = news
            makePosts = posts
        }
        private(set) lazy var news: [HomeNetworkNews] = makeNews()
        private(set) lazy var posts: [UnifiedSocialFeedItem] = makePosts(self)
    }

    private func derivedContent(_ source: HomeLayout) -> DerivedContent {
        DerivedContent(news: { news(source) }, posts: { communityPosts(source, derived: $0) })
    }

    private func communityPosts(_ source: HomeLayout, derived: DerivedContent) -> [UnifiedSocialFeedItem] {
        let measures = visibleMeasures(source)
        let updates = source.entries.contains { $0.module == .evolutions }
            ? Set(derived.news.filter(\.isMeasure).map(\.id)) : []
        return feedPreview.filter { item in
            guard item.cardKind == "speedtest", let id = item.sourceId else { return true }
            return !measures.contains(id) && !updates.contains("measure-" + id)
        }
    }

    /// Une absence confirmée peut être masquée. Les erreurs, les chargements et le
    /// bilan « aucune panne » restent explicites. Le brouillon contient tous les modules.
    private func empty(_ module: HomeModule, in source: HomeLayout, derived: DerivedContent) -> Bool {
        guard source.hideEmpty else { return false }
        if module.isAreaModule && (areaUnavailable != nil || locationFixFailed) { return false }
        switch module {
        case .liveFriends:
            return !friendsFailed && liveFriends?.contains(where: { $0.location != nil }) == false
        case .nearbyMeasures: return !measuresFailed && nearbyMeasures?.isEmpty == true
        case .operators: return !rankingFailed && operatorStats?.isEmpty == true
        case .evolutions: return areaLoaded && !evolutionsFailed && !measuresFailed && derived.news.isEmpty
        case .community:
            let profilesEmpty = !source.showsDetails(.community) || storyAuthors.isEmpty
            return !communityFailed && profilesEmpty && trending.isEmpty && derived.posts.isEmpty
        default: return false
        }
    }

    /// Une seule explication remplace les blocs locaux indisponibles. L’ordre mémorisé ne change pas.
    private func visibleLayout(_ source: HomeLayout, derived: DerivedContent) -> HomeLayout {
        var visible = source
        var explained = false
        visible.entries = source.entries.compactMap { entry in
            if empty(entry.module, in: source, derived: derived) {
                return nil
            }
            guard entry.module.isAreaModule, areaUnavailable != nil || locationFixFailed else { return entry }
            if explained { return nil }
            explained = true
            return HomeModuleEntry(module: entry.module, size: .medium)
        }
        return visible
    }

    @ViewBuilder
    private func modulesContent(_ source: HomeLayout, preview: Bool = false) -> some View {
        let derived = derivedContent(source)
        let visible = visibleLayout(source, derived: derived)
        let rows = visible.displayRows(pairingSmall: dynamicTypeSize < .xxLarge)
        if rows.isEmpty {
            moduleCard {
                Text(source.entries.isEmpty ? "Ton accueil est vide" : "Rien de nouveau pour le moment").font(SQType.stateTitle).foregroundStyle(SQColor.label)
                moduleMessage("Ajoute les modules qui t’intéressent : ton réseau, les pannes proches, la communauté…")
            }
        }
        let join = (!preview || (userLocation != nil && (nearbyOutages != nil || outagesFailed)))
            && rows.first?.first?.module == .localMap && rows.first?.first?.size == .large
            && rows.dropFirst().first?.first?.module == .outages && rows.dropFirst().first?.first?.size == .medium
        let full = join ? 2 : (wideDashboard && !isShort && rows.first?.first?.size == .large ? 1 : 0)
        if join {
            VStack(spacing: 0) {
                mapContent(size: .large, layers: source.mapLayers, news: source == layout ? derived.news : news(layout))
                    .simultaneousGesture(editGesture(.localMap))
                outageContent(size: .medium, showDetails: source.showsDetails(.outages))
                    .padding(.horizontal, SQSpace.cardPadding)
                    .padding(.vertical, nearbyOutages?.isEmpty == true ? SQSpace.sm : SQSpace.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .simultaneousGesture(editGesture(.outages))
                    .accessibilityIdentifier("home.module.outages")
            }
            .clipShape(RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
            .sqCardBackground()
        } else if full == 1, let first = rows.first {
            homeRow(first, source: source, preview: preview, derived: derived)
        }
        let rest = Array(rows.dropFirst(full))
        if wideDashboard {
            Grid(alignment: .topLeading, horizontalSpacing: SQSpace.md, verticalSpacing: SQSpace.md) {
                ForEach(HomeDashboardRow.columns(rest, isShort: isShort), id: \.id) { group in
                    GridRow(alignment: .top) {
                        homeRow(group.first, source: source, preview: preview, derived: derived,
                                fillsHeight: isShort && group.second != nil)
                            .gridCellColumns(group.spansBothColumns ? 2 : 1)
                        if let second = group.second {
                            homeRow(second, source: source, preview: preview, derived: derived, fillsHeight: true)
                        }
                    }
                }
            }
        } else {
            ForEach(rest, id: \.first?.id) { row in
                homeRow(row, source: source, preview: preview, derived: derived)
            }
        }
        if !preview { editButton }
    }

    @ViewBuilder
    private func homeRow(_ row: [HomeModuleEntry], source: HomeLayout, preview: Bool,
                         derived: DerivedContent, fillsHeight: Bool = false) -> some View {
        if row.count == 2 {
            // `fillsHeight` (iPad, deux demi-tuiles à côté d'une carte) : les tuiles prennent la hauteur
            // de la rangée de la grille au lieu de celle de leur contenu.
            HStack(alignment: .top, spacing: SQSpace.md) {
                ForEach(row) { entry in
                    module(entry, source: source, preview: preview, derived: derived)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .fixedSize(horizontal: false, vertical: !fillsHeight)
            .frame(maxHeight: fillsHeight ? .infinity : nil, alignment: .top)
        } else if let entry = row.first {
            module(entry, source: source, preview: preview, derived: derived)
                .environment(\.homeMapFillsRow, fillsHeight && isShort)
        }
    }

    @ViewBuilder
    private func module(_ entry: HomeModuleEntry, source: HomeLayout, preview: Bool,
                        derived: DerivedContent? = nil) -> some View {
        let details = source.showsDetails(entry.module)
        let content = derived ?? derivedContent(source)
        Group {
            if entry.module.isAreaModule && (areaUnavailable != nil || locationFixFailed) {
                areaNotice
            } else if preview && !has(entry.module) && entry.module != .shortcuts
                        && !(entry.module == .localMap && userLocation != nil) {
                moduleCard {
                    Label(entry.module.title, systemImage: entry.module.systemImage).font(SQType.heading)
                    moduleMessage("Les données seront chargées après validation.")
                }
            } else {
                switch entry.module {
                case .localMap:
                    mapContent(size: entry.size, layers: source.mapLayers,
                               news: source == layout ? content.news : news(layout))
                        .clipShape(RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
                        .sqCardBackground()
                case .network:
                    networkModule(size: entry.size, showDetails: details,
                                  hidesTestButton: source.showsInkTest)
                case .outages:
                    if nearbyOutages?.isEmpty == true && !outagesFailed && entry.size != .small {
                        quietOutages
                    } else if entry.size == .medium {
                        // La panne la plus proche tient en une ligne ; « +N » ouvre les autres.
                        outageContent(size: .medium, showDetails: details)
                            .padding(.horizontal, SQSpace.cardPadding)
                            .padding(.vertical, SQSpace.sm)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .sqCardBackground()
                            .accessibilityIdentifier("home.module.outages")
                    } else {
                        moduleCard { outageContent(size: entry.size, showDetails: details) }
                            .accessibilityIdentifier("home.module.outages")
                    }
                case .latestTest:
                    let latest = displayedMeasurement
                    HomeLatestTest(size: entry.size, showDetails: details, measurement: latest,
                                   failed: accountLatestFailed, isOnline: isOnline,
                                   onTest: { router.selectedTab = .speed },
                                   loading: latest == nil && !accountLatestLoaded && !accountLatestFailed,
                                   onRetry: { Task { await refreshAccountLatest(forceFresh: true) } })
                case .week:
                    HomeWeek(size: entry.size, showDetails: details, week: week, onOpen: { showLeaderboards = true })
                case .evolutions:
                    HomeNetworkNewsView(size: entry.size, showDetails: details, items: content.news, loading: !areaLoaded,
                                        failed: evolutionsFailed || measuresFailed, unavailable: areaUnavailable,
                                        retry: { Task { await refreshNearby(forceFresh: true) } })
                case .community: communityModule(size: entry.size, posts: content.posts, showDetails: details)
                case .followedSites:
                    HomeFollowedSitesModule(favorites: services.favoriteAntennas, registry: marketEntry,
                                            size: entry.size, preview: preview, hideEmpty: source.hideEmpty && !showEditor,
                                            showDetails: details)
                case .operators:
                    HomeOperators(size: entry.size, showDetails: details, stats: operatorStats, registry: marketEntry,
                                  radiusKilometers: operatorRadius ?? areaRadius,
                                  failed: rankingFailed, onRetry: { Task { await refreshNearby(forceFresh: true) } },
                                  onCompare: {
                                      comparisonMetric = .download
                                      showOperatorComparison = true
                                  })
                case .nearbyMeasures: nearbyMeasuresModule(size: entry.size, showDetails: details)
                case .liveFriends: liveFriendsModule(size: entry.size, showDetails: details)
                case .shortcuts: shortcutsModule(size: entry.size, showDetails: details)
                }
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(editGesture(entry.module), including: preview ? .none : .all)
        #if DEBUG && targetEnvironment(simulator)
        .modifier(HomeGridIdentifier(entry: entry))
        #endif
    }

    private var areaNotice: some View {
        moduleCard {
            if locationFixFailed && areaUnavailable == nil {
                moduleFailure()
            } else if let areaUnavailable {
                Label("Autour de moi", systemImage: "location")
                    .font(SQType.heading)
                Text(verbatim: areaUnavailable).font(SQType.callout).foregroundStyle(SQColor.ink2)
            }
            Button("Choisir une ville") { showAreaPicker = true }
                .font(SQType.callout(.bold)).foregroundStyle(SQColor.accentInk)
                .frame(minHeight: 44)
        }
    }

    @ViewBuilder
    private func mapContent(size: HomeModuleSize, layers: Set<HomeMapLayer>,
                            news: @autoclosure () -> [HomeNetworkNews]) -> some View {
        if let userLocation {
            HomeLocalMap(center: userLocation.coordinate, isManual: selectedPlace != nil,
                         size: size, layers: layers, outages: nearbyOutages ?? [],
                         news: news(), measures: nearbyMeasures ?? [], radiusMeters: areaRadiusMeters)
                .accessibilityIdentifier("home.module.localMap")
        } else {
            // Sans carte propre : le module (ou la carte commune avec la panne) la fournit déjà.
            HomeLocalMapPlaceholder(size: size)
        }
    }

    private var editButton: some View {
        Button {
            startEditing()
        } label: {
            Label("Modifier l’accueil", systemImage: "slider.horizontal.3")
                .font(SQType.callout(.bold))
                .foregroundStyle(SQColor.label)
                .padding(.horizontal, SQSpace.lg)
                .frame(minHeight: 44)
                .sqSurface(SQColor.chip, in: Capsule(style: .continuous))
        }
        .buttonStyle(SQPressButtonStyle(scale: 0.97))
        .frame(maxWidth: .infinity)
        .padding(.top, SQSpace.xs)
        .accessibilityIdentifier("home.editLayout")
    }

    /// Carte Halo d'un module : surface blanche, 16 pt de marge, contenu aligné à gauche.
    private func moduleCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.md) { content() }
            .padding(SQSpace.lg)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .sqCardBackground()
    }

    /// En-tête compact, en casse naturelle pour garder un seul niveau de lecture.
    private func moduleHeader<Trailing: View>(
        _ title: LocalizedStringKey,
        systemImage: String,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) -> some View {
        HStack(spacing: SQSpace.sm) {
            // Aux tailles d'accessibilité, la place va au titre.
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(SQColor.ink2)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(SQType.subhead(.semibold))
                .foregroundStyle(SQColor.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .sqHeader()
            Spacer(minLength: SQSpace.sm)
            trailing()
        }
    }

    private func distanceText(to latitude: Double?, _ longitude: Double?) -> String? {
        guard let latitude, let longitude, let userLocation else { return nil }
        return SQUnits.distance(meters: userLocation.distance(from: CLLocation(latitude: latitude, longitude: longitude)))
    }

    private func operatorLabel(_ key: String?) -> String? {
        guard let key, !key.isEmpty else { return nil }
        return MarketRegistryEntry.operatorLabel(key, in: marketEntry)
    }

    private func opBar(_ name: String?, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(SQBrand.operatorColor(name))
            .frame(width: 4, height: height)
            .accessibilityHidden(true)
    }

    private func chevron() -> some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(SQColor.labelTertiary)
            .accessibilityHidden(true)
    }

    /// Message d'un module sans donnée : une ligne, à l'encre secondaire.
    private func moduleMessage(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(SQType.callout)
            .foregroundStyle(SQColor.labelSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Module de zone dont le chargement a échoué : une ligne sobre et, tant qu'on peut
    /// relancer, un bouton pour réessayer (jamais un squelette qui ne finit pas).
    private func moduleFailure() -> some View {
        VStack(alignment: .leading, spacing: SQSpace.xs) {
            moduleMessage("Indisponible pour l’instant")
            Button {
                Haptics.selection()
                Task { await refreshNearby(forceFresh: true) }
            } label: {
                Text("Réessayer")
                    .font(SQType.callout(.bold))
                    .foregroundStyle(SQColor.accentInk)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
        }
    }

    private func loadingRows(_ count: Int = 2) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            ForEach(0..<count, id: \.self) { _ in
                HStack(spacing: SQSpace.md) {
                    Circle().fill(SQColor.skeleton).frame(width: 38, height: 38)
                    VStack(alignment: .leading, spacing: 6) {
                        SkeletonBlock(width: 180, height: 10, radius: 5)
                        SkeletonBlock(width: 120, height: 8, radius: 4)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Chargement…")
    }

    // MARK: Mon réseau

    @State private var wasOnline = true
    private var isOnline: Bool { wasOnline }

    /// L'opérateur n'a de sens qu'en cellulaire ; il reste « estimé » (IP/ASN ou SIM).
    private var cellularOperator: String? {
        guard networkStatus.connection == .cellular else { return nil }
        return networkQuality?.operatorLabel ?? networkStatus.operatorName.map(SQBrand.operatorDisplayLabel)
    }

    /// « 5G » suffit en un coup d'œil : la nuance NSA/SA reste aux écrans de mesure (TRX-28).
    /// « LTE » dans le pays de la position quand ses réseaux nomment ainsi leur 4G (décision du 04/12) :
    /// iOS ne dit pas le réseau servant, la SIM ne le prouve pas.
    private var generation: String? {
        networkStatus.cellularTechnology.map {
            $0 == .fiveGNSA || $0 == .fiveGSA ? "5G" : $0.displayName(in: NetworkVocabulary(marketCode: deviceMarket))
        }
    }

    private var networkTitle: String {
        guard isOnline else { return String(localized: "Hors connexion") }
        if networkStatus.isConstrained { return String(localized: "Réseau limité") }
        switch networkStatus.connection {
        case .cellular: return cellularOperator ?? String(localized: "Cellulaire")
        case .wifi: return "Wi-Fi"
        case .wired: return "Ethernet"
        case .other: return String(localized: "Connecté")
        }
    }

    private var networkSubtitle: String {
        guard isOnline else { return String(localized: "Vérifie ta connexion") }
        if networkStatus.isConstrained { return String(localized: "Mode données réduites activé") }
        switch networkStatus.connection {
        case .cellular:
            switch (generation, cellularOperator) {
            case let (tech?, _?): return String(localized: "Connecté en \(tech) · opérateur estimé")
            case let (tech?, nil): return String(localized: "Connecté en \(tech)")
            case (nil, _?): return String(localized: "Connecté · opérateur estimé")
            case (nil, nil): return String(localized: "Connecté")
            }
        case .wifi, .wired: return String(localized: "Connecté")
        case .other: return String(localized: "Connexion inconnue")
        }
    }

    @ViewBuilder
    private func networkModule(size: HomeModuleSize, showDetails: Bool = true, hidesTestButton: Bool = false) -> some View {
        if size == .small {
            moduleCard {
                HStack(spacing: SQSpace.sm) {
                    Image(systemName: !isOnline ? "wifi.slash" : networkStatus.connection == .cellular
                          ? "antenna.radiowaves.left.and.right" : "wifi")
                        .foregroundStyle(isOnline ? SQColor.ink2 : SQColor.dangerInk)
                        .accessibilityHidden(true)
                    Text(verbatim: networkTitle)
                        .font(SQType.callout(.bold)).foregroundStyle(SQColor.label)
                        .accessibilityIdentifier("home.network.title")
                }
                Text(verbatim: networkSubtitle).font(SQType.caption).foregroundStyle(SQColor.ink2)
                if showDetails && !hidesTestButton { testButton }
            }
        } else {
            regularNetwork(size: size, showDetails: showDetails && !hidesTestButton)
        }
    }

    private func regularNetwork(size: HomeModuleSize, showDetails: Bool) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            HStack(spacing: SQSpace.md) {
                networkSquare
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        if let cellularOperator, isOnline, !networkStatus.isConstrained {
                            opBar(cellularOperator, height: 16)
                        }
                        Text(verbatim: networkTitle)
                            .font(SQType.title)
                            .foregroundStyle(SQColor.label)
                            .lineLimit(2)
                    }
                    Text(verbatim: networkSubtitle)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("home.network.subtitle")
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("home.network.title")
                Spacer(minLength: 0)
                if showDetails && dynamicTypeSize < .xxLarge { testButton }
            }
            if showDetails && dynamicTypeSize >= .xxLarge { testButton }
            if !isOnline {
                Text("Disponible au retour du réseau. Le verdict et les mesures autour de toi reviendront d’eux-mêmes.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            } else if user == nil {
                Text("Le test fonctionne sans compte.")
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.ink2)
            } else if needsLocation && !layout.entries.contains(where: { $0.module.isAreaModule }) {
                locationTile
            } else if size == .large, let quality = networkQuality, quality.level != .unknown, !networkStatus.isConstrained {
                Divider().overlay(SQColor.separator)
                verdictRow(quality)
            }
        }
        .padding(.vertical, SQSpace.sm2)
        .padding(.horizontal, SQSpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
    }

    @ViewBuilder
    private var networkSquare: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Group {
            if !isOnline {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(SQColor.dangerInk)
                    .frame(width: 48, height: 48)
                    .background(SQColor.dangerSoft, in: shape)
            } else if networkStatus.isConstrained {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(OutageTint.degradedInk)
                    .frame(width: 48, height: 48)
                    .background(SQColor.warningSoft, in: shape)
            } else if networkStatus.connection == .cellular, let generation {
                Text(verbatim: generation)
                    .font(SQFont.display(15, .bold))
                    .foregroundStyle(SQColor.label)
                    // Le médaillon reste à 48 pt, mais « 5G » et « LTE » doivent y tenir
                    // en entier. Le sous-titre reprend la génération à pleine taille.
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .padding(.horizontal, SQSpace.xs)
                    .frame(width: 48, height: 48)
                    .sqSurface(SQColor.chip, in: shape)
            } else {
                Image(systemName: networkStatus.connection == .cellular ? "antenna.radiowaves.left.and.right"
                      : networkStatus.connection == .wired ? "cable.connector" : "wifi")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(SQColor.label)
                    .frame(width: 48, height: 48)
                    .sqSurface(SQColor.chip, in: shape)
            }
        }
        .accessibilityHidden(true)
    }

    /// « Tester », l'action principale de l'accueil : pilule d'encre, grisée hors connexion.
    private var testButton: some View {
        Button {
            Haptics.medium()
            router.selectedTab = .speed
        } label: {
            Label("Tester", systemImage: "speedometer")
                .font(SQType.button)
                .foregroundStyle(isOnline ? SQColor.onInk : GradientButton.inactiveInk)
                .padding(.horizontal, SQSpace.lg)
                .frame(minHeight: 44)
                .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil)
                // Hors connexion : le dessin inactif crème des boutons maison, sans atténuer par l'opacité.
                .sqGlassFill(isOnline ? SQColor.label : GradientButton.inactiveFill,
                             tint: isOnline ? SQColor.label : nil,
                             outline: isOnline ? nil : GradientButton.inactiveLine,
                             in: Capsule(style: .continuous), interactive: false, glassWhenEnabled: isOnline)
        }
        .buttonStyle(SQPressButtonStyle(scale: 0.97))
        .disabled(!isOnline)
        .accessibilityLabel("Tester mon débit")
        // Ancre STABLE des tests UI : le libellé change avec la langue, pas l'identifiant.
        .accessibilityIdentifier("home.action.speedtest")
    }

    private func verdictTitle(_ level: CoverageQualityBand) -> String {
        switch level {
        case .excellent: return String(localized: "Réseau au top ici")
        case .good: return String(localized: "Bon réseau ici")
        case .fair: return String(localized: "Réseau correct ici")
        case .weak: return String(localized: "Réseau faible ici")
        case .poor: return String(localized: "Réseau très faible ici")
        case .noService: return String(localized: "Sans réseau constaté ici")
        case .unknown: return String(localized: "Réseau")
        }
    }

    /// L'avis de la communauté, en une ligne, avec sa source. Le détail (signal, débit, règle)
    /// vit dans « D'où vient ce verdict ».
    private func verdictRow(_ quality: NearbyNetworkQuality) -> some View {
        // Hors cellulaire, l'opérateur n'est pas celui de la connexion : on le nomme.
        let count = String(localized: "selon \(quality.sampleCount) mesures de la communauté")
        let source = networkStatus.connection == .cellular
            ? count
            : String(localized: "pour \(quality.operatorLabel)") + ", " + count
        return Button {
            Haptics.selection()
            showQualityDetail = true
        } label: {
            HStack(spacing: SQSpace.sm) {
                Circle()
                    .fill(quality.level.swiftUIColor)
                    .frame(width: 9, height: 9)
                    .accessibilityHidden(true)
                (Text(verbatim: verdictTitle(quality.level)).font(SQType.callout(.bold)).foregroundColor(SQColor.label)
                 + Text(verbatim: " " + source).font(SQType.callout).foregroundColor(SQColor.ink2))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("home.network.verdict.text")
                Spacer(minLength: 0)
                chevron()
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(verdictTitle(quality.level)), \(source)"))
        .accessibilityHint("Comprendre d’où vient ce verdict")
        .accessibilityIdentifier("home.network.verdict")
    }

    /// Sans position, les modules de zone ne peuvent rien montrer : on le dit, avec le geste
    /// qui le règle. La demande système ne part que sur ce bouton, jamais d'elle-même (UXP-01) ;
    /// refusée, elle ne reviendrait plus : le bouton ouvre alors les Réglages.
    private var locationTile: some View {
        let denied = currentLocationStatus == .denied
        let restricted = locationRestricted
        return VStack(alignment: .leading, spacing: SQSpace.sm) {
            HStack(spacing: SQSpace.sm) {
                Image(systemName: denied || restricted ? "location.slash" : "location")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(SQColor.ink2)
                    .accessibilityHidden(true)
                Text("Le réseau autour de toi")
                    .font(SQType.heading)
                    .foregroundStyle(SQColor.label)
            }
            Text(restricted
                 ? "La localisation est restreinte sur cet appareil (contrôle parental ou gestion de l’appareil) : SignalQuest ne peut pas l’utiliser."
                 : denied
                 ? "La localisation est désactivée pour SignalQuest. Active-la dans les Réglages pour voir le verdict, les pannes et les mesures autour de toi."
                 : "Autorise la localisation pour voir le verdict, les pannes et l’opérateur le plus rapide autour de toi.")
                .font(SQType.caption)
                .foregroundStyle(SQColor.ink2)
                .fixedSize(horizontal: false, vertical: true)
            if !restricted {
                GradientButton(denied ? "Ouvrir les Réglages" : "Activer la localisation", style: .secondary) {
                    if denied {
                        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                        UIApplication.shared.open(url)
                    } else {
                        services.location.requestWhenInUse()
                    }
                }
                // Très grand texte : le libellé passe à la ligne. Gardé sur une ligne, il était
                // plus large que l'écran et décalait tout l'Accueil hors du cadre.
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
                .accessibilityIdentifier("home.location.enable")
            }
        }
        .padding(SQSpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sqSurface(SQColor.surfaceMuted, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
    }

    // MARK: Pannes près de toi

    private var quietOutages: some View {
        Label("Aucune panne signalée dans un rayon de \(SQUnits.radius(kilometers: areaRadius))", systemImage: "checkmark.circle.fill")
            .font(SQType.subhead(.semibold))
            .foregroundStyle(OutageTint.resolvedInk)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SQSpace.xs)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .accessibilityIdentifier("home.module.outages")
    }

    @ViewBuilder
    private func outageContent(size: HomeModuleSize, showDetails: Bool) -> some View {
        if size == .large && nearbyOutages?.isEmpty != true {
            moduleHeader("Pannes à proximité", systemImage: "exclamationmark.triangle") {
                Text(verbatim: SQUnits.radius(kilometers: areaRadius))
                    .font(SQType.caption).foregroundStyle(SQColor.ink2)
            }
        }
        if outagesFailed {
            moduleFailure()
        } else if let outages = nearbyOutages {
            if size == .small {
                Button {
                    if outages.isEmpty { router.selectedTab = .map }
                    else { showNearbyReports = true }
                } label: {
                    VStack(alignment: .leading, spacing: SQSpace.sm) {
                        Label("Pannes", systemImage: "exclamationmark.triangle").font(SQType.caption(.bold))
                        if let first = outages.first {
                            if let name = operatorName(of: first) { Text(verbatim: name).font(SQType.heading) }
                            Text(verbatim: first.what)
                                .font(SQType.caption(.semibold))
                                .foregroundStyle(OutageTint.inkOf(first.severity))
                            if showDetails, let distance = distanceText(to: first.coordinate?.latitude, first.coordinate?.longitude) {
                                Text(verbatim: distance).font(SQType.caption).foregroundStyle(SQColor.ink2)
                            }
                        } else {
                            Text("Aucune panne signalée dans un rayon de \(SQUnits.radius(kilometers: areaRadius))").font(SQType.callout)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }.buttonStyle(.plain)
            } else if outages.isEmpty {
                quietOutages
            } else {
                let limit = size == .large ? 3 : 1
                let compactCount = size == .medium && outages.count > 1 && !dynamicTypeSize.isAccessibilitySize
                VStack(alignment: .leading, spacing: SQSpace.sm) {
                    ForEach(outages.prefix(limit)) { outage in
                        HStack(spacing: SQSpace.xs) {
                            outageRow(outage, showChevron: !compactCount, showDetails: showDetails)
                            if compactCount {
                                Button { showNearbyReports = true } label: {
                                    Text(verbatim: "+" + (outages.count - 1).formatted())
                                        .font(SQType.subhead(.bold))
                                        .foregroundStyle(SQColor.accentInk)
                                        .padding(.horizontal, SQSpace.sm)
                                        .frame(minWidth: 36, minHeight: 30)
                                        .sqSurface(SQColor.accentSoft, in: Capsule())
                                        // La pastille reste fine ; la zone touchable fait 44 pt.
                                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Voir les \(outages.count) pannes")
                            }
                        }
                    }
                    if !compactCount && outages.count > limit {
                        Button { showNearbyReports = true } label: {
                            Text("Voir les \(outages.count) pannes")
                                .font(SQType.callout(.bold)).foregroundStyle(SQColor.accentInk)
                                .frame(minHeight: 44)
                        }.buttonStyle(.plain)
                    }
                }
            }
        } else {
            loadingRows(1)
        }
    }

    private func operatorName(of outage: HomeOutage) -> String? {
        outage.operatorKey.flatMap { operatorLabel($0) ?? $0 }
    }

    /// Plein si la panne est confirmée, évidé tant qu'elle n'est que signalée ; rouge sans
    /// service, ambre en service dégradé.
    private func outageRow(_ outage: HomeOutage, showChevron: Bool = true, showDetails: Bool = true) -> some View {
        let confirmed = outage.isConfirmed
        let tint = OutageTint.of(outage.severity)
        let title = [operatorName(of: outage), outage.what].compactMap { $0 }.joined(separator: " · ")
        let place = showDetails && showChevron ? outage.place : nil
        let distance = showDetails ? distanceText(to: outage.coordinate?.latitude, outage.coordinate?.longitude) : nil
        let subtitle = [place, distance, outage.status]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return Button {
            Haptics.selection()
            showNearbyReports = false
            outage.open(in: router)
        } label: {
            HStack(spacing: SQSpace.md) {
                ZStack {
                    if confirmed {
                        Circle().fill(tint)
                    } else {
                        Circle().strokeBorder(tint, lineWidth: 2.5)
                    }
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(confirmed ? SQColor.surface : OutageTint.inkOf(outage.severity))
                }
                .frame(width: 38, height: 38)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    // Une seule ligne quand elle tient : la panne reste une ligne au-dessus du test.
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: title).font(SQType.callout(.bold)).lineLimit(1)
                        Text(verbatim: title).font(SQType.subhead(.bold)).lineLimit(1)
                        Text(verbatim: title).font(SQType.callout(.bold))
                    }
                    .foregroundStyle(SQColor.label)
                    Text(verbatim: subtitle)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if showChevron { chevron() }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Ouvre la panne sur la carte")
    }

    // MARK: Ton test

    /// Ce que montre « Ton test », quelle que soit sa source.
    struct DisplayedMeasurement {
        let date: Date?
        let downloadMbps: Double
        let uploadMbps: Double?
        let latencyMs: Double?
        let technology: String?
        let operatorName: String?
    }

    /// Le test le plus récent entre l'historique local, le plus détaillé, et le
    /// compte, qui voit aussi les tests d'un autre appareil ou d'avant une
    /// réinstallation (UI-06, UI-12).
    private var displayedMeasurement: DisplayedMeasurement? {
        let local = testHistory.first.map {
            DisplayedMeasurement(date: $0.createdAt, downloadMbps: $0.downloadAverageMbps,
                                 uploadMbps: $0.uploadAverageMbps, latencyMs: $0.primaryPingMs, technology: measurementTech($0),
                                 operatorName: $0.displayOperatorName.map($0.withRoaming))
        }
        let account = accountLatest.flatMap { test -> DisplayedMeasurement? in
            guard let download = test.downloadAverageMbps else { return nil }
            // Heure de mesure (MEASURED-AT-1), comme le widget et la liste du compte.
            return DisplayedMeasurement(date: test.displayedDate, downloadMbps: download, uploadMbps: test.uploadSpeed, latencyMs: test.ping,
                                        technology: TechAccent.shortLabel(for: test.networkType).map { NetworkVocabulary(marketCode: test.marketCode).label($0) },
                                        operatorName: SpeedtestAccountHistory.operatorLabel(display: test.operatorDisplay, raw: test.mobileOperator))
        }
        guard let account else { return local }
        guard let local, let localDate = local.date else { return account }
        // Le même test, envoyé au serveur, revient avec quelques secondes d'écart :
        // le local, plus détaillé, garde la priorité à égalité.
        if let accountDate = account.date, accountDate > localDate.addingTimeInterval(60) { return account }
        return local
    }

    /// Capsule techno du dernier test : « 5G » / « 4G » / « Wi-Fi ».
    private func measurementTech(_ measurement: SpeedtestRunResult) -> String? {
        if let tech = measurement.cellularTechnology?.displayName(in: measurement.networkVocabulary) {
            return tech.hasPrefix("5G") ? "5G" : tech
        }
        switch measurement.connectionType {
        case .wifi: return "Wi-Fi"
        case .wired: return "Ethernet"
        default: return nil
        }
    }

    /// La génération la plus récente parmi des jetons comme « 4G », « 5G ».
    static func highestGeneration(_ technologies: [String]) -> String? {
        // « 5G 3500 » ou « 2G/3G » : seuls les chiffres collés à un « G » sont une génération.
        technologies
            .flatMap { token -> [Int] in
                var found: [Int] = []
                var rest = token.uppercased()[...]
                while let range = rest.range(of: #"\d{1,2}G"#, options: .regularExpression) {
                    if let generation = Int(rest[range].dropLast()) { found.append(generation) }
                    rest = rest[range.upperBound...]
                }
                return found
            }
            .max()
            .map { "\($0)G" }
    }

    // MARK: Communauté

    /// Une bulle par membre : sa story la plus récente, cerclée tant qu'il en reste à voir.
    private var storyAuthors: [(story: SocialStory, viewed: Bool)] {
        let hidden = HiddenStoryAuthorsStore.hiddenIds()
        var order: [String] = []
        var byAuthor: [String: (story: SocialStory, viewed: Bool)] = [:]
        for story in stories where story.isMine != true && !hidden.contains(story.author.id) {
            let viewed = story.viewedByMe == true
            if let existing = byAuthor[story.author.id] {
                byAuthor[story.author.id] = (existing.story, existing.viewed && viewed)
            } else {
                order.append(story.author.id)
                byAuthor[story.author.id] = (story, viewed)
            }
        }
        return order.compactMap { byAuthor[$0] }.sorted { !$0.viewed && $1.viewed }
    }

    private func communityModule(size: HomeModuleSize, posts: [UnifiedSocialFeedItem], showDetails: Bool) -> some View {
        let authors = storyAuthors
        let profiles = showDetails && !authors.isEmpty
        let empty = authors.isEmpty && posts.isEmpty && trending.isEmpty
        let openFeed = {
            Haptics.selection()
            router.selectedTab = .community
        }
        return VStack(alignment: .leading, spacing: SQSpace.xs) {
            if size == .small {
                Button(action: openFeed) {
                    VStack(alignment: .leading, spacing: SQSpace.sm) {
                        Label("Communauté", systemImage: "person.2")
                            .font(SQType.caption(.semibold))
                            .foregroundStyle(SQColor.ink2)
                        if let first = posts.first {
                            let preview = HomeFeedPreview(item: first)
                            Text(verbatim: preview.line ?? String(localized: "Publication"))
                                .font(SQType.callout(.bold))
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            if showDetails {
                                Text(verbatim: first.author.displayName)
                                    .font(SQType.caption)
                                    .foregroundStyle(SQColor.labelSecondary)
                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                            }
                        } else if empty {
                            Text(communityFailed ? "Indisponible pour l’instant" : "Aucune publication")
                                .font(SQType.subhead).foregroundStyle(SQColor.ink2)
                        } else {
                            Text("Le fil").font(SQType.heading)
                            if profiles, let first = authors.first {
                                Text(verbatim: first.story.author.displayName)
                                    .font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
                            }
                        }
                    }
                    .padding(SQSpace.cardPadding)
                    .frame(maxWidth: .infinity, minHeight: 116, maxHeight: .infinity, alignment: .topLeading)
                    .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(SQPressButtonStyle())
                .accessibilityElement(children: .combine)
                .accessibilityHint("Ouvre le fil")
            } else {
                let header = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                    : AnyLayout(HStackLayout(spacing: SQSpace.sm))
                header {
                    Text("Communauté")
                        .font(SQType.title)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .sqHeader()
                    Button(action: openFeed) {
                        HStack(spacing: SQSpace.xs) {
                            Text("Le fil")
                            Image(systemName: "chevron.right").font(SQType.caption(.semibold))
                        }
                        .font(SQType.subhead(.bold))
                        .foregroundStyle(SQColor.accentInk)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Ouvrir le fil")
                }
                .padding(.horizontal, SQSpace.xs)
                if empty {
                    moduleMessage(communityFailed ? "Indisponible pour l’instant" : "Aucune publication récente.")
                } else if profiles || !posts.isEmpty || !trending.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        if profiles {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(alignment: .top, spacing: SQSpace.sm) {
                                    ForEach(authors.prefix(10), id: \.story.id) { item in
                                        Button(action: openFeed) {
                                            StoryBubble(story: item.story, viewed: item.viewed)
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(SQElision.apply(String(localized: "Story de \(item.story.author.displayName)"), name: item.story.author.displayName))
                                        .accessibilityValue(item.viewed ? "Déjà vue" : "Pas encore vue")
                                        .accessibilityHint("Ouvre le fil")
                                    }
                                }
                            }
                            .padding(.vertical, SQSpace.sm)
                        }
                        if !trending.isEmpty && (posts.isEmpty || (size == .large && !profiles)) {
                            Button(action: openFeed) {
                                ViewThatFits(in: .horizontal) {
                                    trendingRow(3)
                                    trendingRow(2)
                                    trendingRow(1)
                                    Text("Tendances").font(SQType.callout(.bold))
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .combine)
                            .accessibilityHint("Ouvre le fil")
                        }
                        ForEach(posts.prefix(size == .large ? 2 : 1)) { item in
                            if item.id != posts.first?.id { Divider().overlay(SQColor.separator) }
                            feedPreviewRow(item, showDetails: showDetails)
                        }
                    }
                    .padding(.horizontal, SQSpace.cardPadding)
                    .padding(.vertical, SQSpace.xs)
                    .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
                }
            }
        }
        .foregroundStyle(SQColor.label)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("home.module.community")
    }

    private func feedPreviewRow(_ item: UnifiedSocialFeedItem, showDetails: Bool) -> some View {
        let preview = HomeFeedPreview(item: item)
        let when = item.createdAt.map { $0.formatted(.relative(presentation: .named)) }
        let title = preview.line ?? String(localized: "Publication")
        let subtitle = showDetails ? preview.header : when
        return Button {
            Haptics.selection()
            router.route(toPost: item.id)
        } label: {
            HStack(spacing: SQSpace.sm2) {
                if !dynamicTypeSize.isAccessibilitySize {
                    let isTest = item.cardKind == "speedtest"
                    Image(systemName: preview.symbol)
                        .font(SQType.body(.semibold))
                        .foregroundStyle(isTest ? SQColor.success : SQColor.ink2)
                        .frame(width: 36, height: 36)
                        .background(isTest ? SQColor.successSoft : SQColor.chip, in: Circle())
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: SQSpace.xxs) {
                    Text(verbatim: title)
                        .font(SQType.callout(.bold))
                        .foregroundStyle(SQColor.label)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                    if let subtitle, !subtitle.isEmpty {
                        Text(verbatim: subtitle)
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                chevron()
            }
            .frame(minHeight: 44)
            .padding(.vertical, SQSpace.sm)
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Ouvre la publication")
        .accessibilityIdentifier("home.community.post")
    }

    private func trendingRow(_ count: Int) -> some View {
        HStack(spacing: SQSpace.xs2) {
            Text("Tendances")
                .font(SQType.caption(.semibold))
                .foregroundStyle(SQColor.ink2)
                .fixedSize()
            ForEach(trending.prefix(count)) { tag in
                Text(verbatim: tag.tag.hasPrefix("#") ? tag.tag : "#\(tag.tag)")
                    .font(SQType.chip)
                    .foregroundStyle(SQColor.chipInk)
                    .fixedSize()
                    .padding(.horizontal, SQSpace.sm2)
                    .padding(.vertical, SQSpace.xs2)
                    .sqSurface(SQColor.chip, in: Capsule(style: .continuous))
            }
        }
    }

    // MARK: Mesures autour de toi

    private func nearbyMeasuresModule(size: HomeModuleSize, showDetails: Bool) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            HStack(spacing: SQSpace.xs) {
                if size == .small {
                    Image(systemName: "mappin.and.ellipse").foregroundStyle(SQColor.ink2)
                        .accessibilityHidden(true)
                }
                Text("Mesures locales").foregroundStyle(SQColor.label)
            }
            .font(size == .small ? SQType.caption(.semibold) : SQType.title)
            .sqHeader()
            if measuresFailed {
                moduleFailure()
            } else if let measures = nearbyMeasures {
                if measures.isEmpty {
                    moduleMessage("Aucune mesure récente à moins d’un kilomètre.")
                } else {
                    ForEach(measures.prefix(size == .small ? 1 : size == .medium ? 2 : 3)) { measure in
                        nearbyMeasureRow(measure, compact: size == .small, showDetails: showDetails)
                    }
                }
            } else if needsLocation {
                locationNeededMessage("Active la localisation pour voir les mesures autour de toi.")
            } else if locationFixFailed {
                moduleFailure()
            } else {
                loadingRows()
            }
        }
        .padding(.horizontal, size == .small ? SQSpace.cardPadding : SQSpace.xs)
        .padding(.vertical, size == .small ? SQSpace.cardPadding : 0)
        .frame(maxWidth: .infinity, maxHeight: size == .small ? .infinity : nil, alignment: .topLeading)
        .background(size == .small ? SQColor.surface : .clear, in: RoundedRectangle(cornerRadius: SQRadius.xl))
        .accessibilityIdentifier("home.module.nearbyMeasures")
    }

    /// Une mesure communautaire proche : techno, débit, contexte, distance.
    private func nearbyMeasureRow(_ measure: AndroidSpeedtestMarker, compact: Bool, showDetails: Bool) -> some View {
        Button {
            Haptics.selection()
            router.pendingMapFocus = Coordinates(latitude: measure.lat, longitude: measure.lng)
            router.pendingMapLayer = .speedtest
            router.selectedTab = .map
        } label: {
            HStack(spacing: SQSpace.md) {
                // Texte à l'encre sur une teinte douce, couleur de la techno portée par
                // l'anneau : en blanc sur la teinte pleine, « 4G » restait sous 4,5:1 (TRX-04).
                let tint = TechAccent.color(for: measure.tech)
                if !compact {
                    ZStack {
                        Circle().fill(tint.opacity(0.16))
                        Circle().strokeBorder(tint, lineWidth: 2)
                        if let label = TechAccent.shortLabel(for: measure.tech) {
                            Text(verbatim: NetworkVocabulary(marketCode: marketEntry?.code).label(label))
                                .font(SQFont.body(13, .bold))
                                .foregroundStyle(SQColor.label)
                        } else {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(SQColor.label)
                        }
                    }
                    .frame(width: 38, height: 38)
                }
                VStack(alignment: .leading, spacing: 2) {
                    if compact {
                        HomeFigure.rate(measure.downloadMbps)
                    } else {
                        Text(verbatim: SQUnits.throughput(mbps: measure.downloadMbps)
                             + (showDetails ? measure.pingMs.map { " · \(SQUnits.milliseconds($0))" } ?? "" : ""))
                            .font(SQType.callout(.bold)).foregroundStyle(SQColor.label)
                    }
                    if showDetails {
                        Text(verbatim: nearbyContext(for: measure))
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("home.nearby.context")
                    }
                }
                Spacer(minLength: 0)
                if !compact { chevron() }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Montre la mesure sur la carte")
    }

    /// « Orange · il y a 2 h · à 450 m » — ce qui est connu, dans cet ordre.
    private func nearbyContext(for measure: AndroidSpeedtestMarker) -> String {
        var parts: [String] = []
        if let op = measure.`operator`, !op.isEmpty { parts.append(SQBrand.operatorDisplayLabel(op)) }
        if let date = measure.timestamp {
            parts.append(measure.hourPrecision ? SignalFormatters.approximateDate(date) : date.formatted(.relative(presentation: .named)))
        }
        if let distance = distanceText(to: measure.lat, measure.lng) {
            parts.append(String(localized: "à \(distance)"))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Amis en direct

    private func liveFriendsModule(size: HomeModuleSize, showDetails: Bool) -> some View {
        let located = (liveFriends ?? []).filter { $0.location != nil }
        return VStack(alignment: .leading, spacing: SQSpace.sm) {
            HStack(spacing: SQSpace.sm) {
                Image(systemName: "person.2")
                    .font(SQType.body(.semibold))
                    .foregroundStyle(SQColor.ink2)
                    .accessibilityHidden(true)
                Text("Amis en direct")
                    .font(size == .small ? SQType.caption(.semibold) : SQType.heading)
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .sqHeader()
                if !located.isEmpty && size != .small {
                    Text(located.count, format: .number)
                        .font(SQType.caption(.bold))
                        .foregroundStyle(SQColor.ink2)
                        .padding(.horizontal, SQSpace.sm2).padding(.vertical, SQSpace.xs)
                        .background(SQColor.fill, in: Capsule())
                        .accessibilityLabel("Partages en cours")
                        .accessibilityValue(Text(located.count, format: .number))
                }
            }
            if friendsFailed && liveFriends != nil {
                Text("Pas à jour : l’actualisation a échoué.")
                    .font(SQType.caption).foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if friendsFailed && liveFriends == nil {
                moduleMessage("Indisponible pour l’instant")
            } else if liveFriends == nil {
                moduleMessage("Chargement…")
            } else if located.isEmpty {
                moduleMessage(size == .small ? "Aucun partage" : "Aucun ami ne partage sa position en ce moment.")
            } else {
                ForEach(located.prefix(size == .small ? 1 : size == .medium ? 2 : 3)) { friend in
                    if friend.id != located.first?.id { Divider().overlay(SQColor.separator) }
                    Button {
                        Haptics.selection()
                        if let location = friend.location {
                            router.pendingMapFocus = Coordinates(latitude: location.lat, longitude: location.lng)
                        }
                        router.selectedTab = .map
                    } label: {
                        HStack(spacing: SQSpace.sm2) {
                            if size != .small && !dynamicTypeSize.isAccessibilitySize {
                                SQAvatar(url: friend.avatarUrl, name: friend.name ?? "?", size: 36)
                                    .accessibilityHidden(true)
                            }
                            VStack(alignment: .leading, spacing: SQSpace.xxs) {
                                Text(verbatim: friend.name ?? String(localized: "Ami"))
                                    .font(SQType.callout(.bold))
                                    .foregroundStyle(SQColor.label)
                                    .fixedSize(horizontal: false, vertical: true)
                                if showDetails {
                                    let details = [
                                        distanceText(to: friend.location?.lat, friend.location?.lng).map { String(localized: "à \($0)") },
                                        friend.location?.updatedAt.map { $0.formatted(.relative(presentation: .named)) }
                                    ].compactMap { $0 }.joined(separator: " · ")
                                    if !details.isEmpty {
                                        Text(verbatim: details)
                                            .font(SQType.caption)
                                            .foregroundStyle(SQColor.labelSecondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            chevron()
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SQPressButtonStyle())
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Montre sa position sur la carte")
                }
            }
        }
        .padding(SQSpace.cardPadding)
        .frame(maxWidth: .infinity, minHeight: size == .small ? 116 : 44, maxHeight: .infinity, alignment: .topLeading)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
        .accessibilityIdentifier("home.module.liveFriends")
    }

    // MARK: Raccourcis

    private func shortcutsModule(size: HomeModuleSize, showDetails: Bool) -> some View {
        let count = size == .small ? 2 : size == .medium ? 4 : 3
        let columns = showDetails && dynamicTypeSize.isAccessibilitySize ? 1 :
            (showDetails && dynamicTypeSize >= .xxLarge ? min(count, 2) : count)
        return VStack(alignment: .leading, spacing: SQSpace.md) {
            Text("Raccourcis")
                .font(size == .small ? SQType.subhead(.bold) : SQType.heading)
                .foregroundStyle(SQColor.label)
                .sqHeader()
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 44), alignment: .top), count: columns),
                      spacing: SQSpace.md) {
                shortcut("driveTest", title: "Drive Test", systemImage: "location.north.line", showDetails: showDetails) {
                    router.selectedTab = .speed
                    router.pendingDriveTest = true
                }
                shortcut("outages", title: "Pannes", systemImage: "exclamationmark.triangle", showDetails: showDetails) {
                    showOutages = true
                }
                if size != .small {
                    shortcut("leaderboards", title: "Classements", systemImage: "trophy", showDetails: showDetails) {
                        showLeaderboards = true
                    }
                    shortcut("map", title: "Carte", systemImage: "map", showDetails: showDetails) { router.selectedTab = .map }
                }
                if size == .large {
                    shortcut("test", title: "Tester", systemImage: "speedometer", showDetails: showDetails) { router.selectedTab = .speed }
                    shortcut("community", title: "Communauté", systemImage: "person.2", showDetails: showDetails) { router.selectedTab = .community }
                }
            }
        }
        .padding(SQSpace.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
        .accessibilityIdentifier("home.module.shortcuts")
    }

    private func shortcut(
        _ identifier: String,
        title: LocalizedStringKey,
        systemImage: String,
        badge: Int = 0,
        showDetails: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let primary = identifier == "driveTest"
        return Button {
            Haptics.selection()
            action()
        } label: {
            VStack(spacing: SQSpace.xs2) {
                Image(systemName: systemImage)
                    .font(SQType.title)
                    .foregroundStyle(primary ? SQColor.onInk : SQColor.label)
                    .frame(width: 44, height: 44)
                    .sqSurface(primary ? SQColor.label : SQColor.fill, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 { SQCountBadge(count: badge).offset(x: 6, y: -4) }
                    }
                if showDetails {
                    Text(title)
                        .font(SQType.caption(.semibold))
                        .foregroundStyle(SQColor.label)
                        .multilineTextAlignment(.center)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.8)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityLabel(Text(title))
        .accessibilityValue(badge > 0 ? Text("\(badge) non lus") : Text(""))
        .accessibilityIdentifier("home.action.\(identifier)")
    }

    // MARK: Invité

    /// Pour un invité (« Aperçu utile », choix du 23/12) : son réseau avec Tester (le test marche sans
    /// compte, et son dernier test local s'affiche comme pour un membre), le plan des antennes autour
    /// de lui, puis ce que le compte apporte. Aucune donnée réservée aux membres.
    @ViewBuilder
    private var guestContent: some View {
        if let latest = displayedMeasurement {
            HomeLatestTest(size: .large, showDetails: true, measurement: latest, failed: false, isOnline: isOnline,
                           onTest: { router.selectedTab = .speed })
        } else {
            HomeGuestInkCard(
                header: HomeGuestNetwork.header(isOnline: isOnline, connection: networkStatus.connection,
                                                generation: generation, operatorLabel: cellularOperator),
                isOnline: isOnline, onTest: { router.selectedTab = .speed })
        }
        HomeGuestMap(location: services.location, isOnline: isOnline)
        HomeGuestAccountCard(onSignup: { showSignup = true }, onLogin: { router.openAccountSpace() })
    }

    // MARK: Chargement

    private func refresh(forceFresh: Bool = false) async {
        services.networkPath.refreshNow()
        networkStatus = services.networkPath.status
        let owner = layoutOwner
        let history = await services.speedtest.history().prefix(12)
        guard owner == layoutOwner, owner == LocalAccountScope.currentOwnerScopeId else { return }
        testHistory = Array(history)
        guard user != nil else { return }
        async let account: Void = refreshAccountLatest(forceFresh: forceFresh)
        async let social: Void = refreshSocial(forceFresh: forceFresh)
        await refreshNearby(forceFresh: forceFresh)
        await account
        await social
    }

    private func has(_ module: HomeModule) -> Bool {
        layout.entries.contains { $0.module == module }
    }

    /// Dernier test du compte. Silencieux : hors ligne ou en erreur, l'historique
    /// local suffit.
    private func refreshAccountLatest(forceFresh: Bool) async {
        guard user != nil, has(.latestTest) else { return }
        if AppEnvironment.usesDemoData {
            #if DEBUG && targetEnvironment(simulator)
            if HomeLayoutStore.gridSizeQA != nil {
                let now = Date()
                accountLatest = nil
                testHistory = SpeedtestDemoHistory.tests(now: now).compactMap { test in
                    guard let detail = SpeedtestDemoHistory.detail(id: test.id, now: now) else { return nil }
                    return SpeedtestAccountHistory.runResult(from: detail)
                }
                accountLatestLoaded = true
                return
            }
            #endif
            accountLatest = SocialShareableSpeedtest(
                id: "demo", downloadSpeed: 214.6, uploadSpeed: 48.2, ping: 18,
                networkType: "5G", mobileOperator: "Orange", timestamp: Date().addingTimeInterval(-3_600))
            accountLatestLoaded = true
            return
        }
        let owner = layoutOwner
        if !forceFresh, Date().timeIntervalSince(lastAccountRefreshAt) < 60 { return }
        lastAccountRefreshAt = Date()
        do {
            let result = try await services.feed.myLatestSpeedtest()
            guard owner == layoutOwner, owner == LocalAccountScope.currentOwnerScopeId else { return }
            if let latest = result {
                accountLatest = latest
                SpeedtestAccountHistory.refreshWidget(with: latest)
            }
            accountLatestFailed = false
            accountLatestLoaded = true
        } catch {
            guard owner == layoutOwner else { return }
            if error.isCancellation {
                // Interrompue : la prochaine ouverture relit au lieu de rester en attente.
                lastAccountRefreshAt = .distantPast
            } else {
                accountLatestFailed = true
            }
        }
    }

    /// « Ma semaine » entre amis. La liste d'amis n'est lue que si personne d'autre n'a joué : elle seule
    /// distingue « pas d'ami » de « des amis inactifs ». `nil` : classement illisible.
    private func loadWeek(userId: String) async -> WeekSummary? {
        guard let result = try? await services.leaderboards.pointsLeaderboard(period: "week", scope: "friends") else { return nil }
        let active = result.entries.filter { $0.userId != userId }.count
        let friendCount = active > 0 ? active : (try? await services.friends.list())?.count
        return WeekSummary.make(result: result, userId: userId, friendCount: friendCount)
    }

    /// Stories, tendances, semaine et amis en direct : seulement pour les modules affichés.
    private func refreshSocial(forceFresh: Bool) async {
        guard let user else { return }
        if AppEnvironment.usesDemoData {
            stories = HomeDemoData.stories
            trending = [TrendingHashtag(tag: "5G", postCount: 42), TrendingHashtag(tag: "Lyon", postCount: 17),
                        TrendingHashtag(tag: "panne", postCount: 9)]
            feedPreview = HomeFeedPreview.others(in: SocialFeedPage.demo.items)
            week = WeekSummary(points: 1_240, rank: 3, friendsCount: 8)
            liveFriends = []
            #if DEBUG && targetEnvironment(simulator)
            if HomeLayoutStore.gridSizeQA != nil {
                liveFriends = ["Camille", "Rayan", "Alex"].enumerated().map { index, name in
                    let point = SocialLiveLocation(lat: 45.765 + Double(index) * 0.002, lng: 4.834,
                                                   accuracy: nil, heading: nil, speed: nil, updatedAt: Date())
                    return SocialFriendLive(id: "qa-\(index)", name: name, avatarUrl: nil,
                                            presence: nil, location: point, radio: nil, privacy: nil)
                }
            }
            #endif
            return
        }
        if !forceFresh, Date().timeIntervalSince(lastSocialRefreshAt) < 60 { return }
        lastSocialRefreshAt = Date()
        let owner = layoutOwner
        let wantsCommunity = has(.community)
        let wantsWeek = has(.week)
        let wantsFriends = has(.liveFriends)
        async let storiesTask: [SocialStory]? = wantsCommunity ? try? await services.stories.list() : nil
        // Posts et tendances en une seule requête.
        async let previewTask: SocialFeedPage? = wantsCommunity
            ? try? await services.feed.homePreview(limit: Self.feedPreviewFetch) : nil
        async let weekTask: WeekSummary? = wantsWeek ? loadWeek(userId: user.id) : nil
        async let friendsTask: [SocialFriendLive]? = wantsFriends ? try? await services.map.friendsSnapshot() : nil
        let (value, page, freshWeek, friends) = await (storiesTask, previewTask, weekTask, friendsTask)
        guard owner == layoutOwner, owner == LocalAccountScope.currentOwnerScopeId else { return }
        if let value { stories = value }
        if let page {
            trending = page.trendingHashtags
            feedPreview = HomeFeedPreview.others(in: page.items)
        }
        if let freshWeek { week = freshWeek }
        if wantsFriends {
            // Un échec garde la dernière liste, signalée comme peut-être périmée.
            let refreshed = HomeLiveFriendsRefresh.apply(fetched: friends, current: liveFriends)
            friendsFailed = refreshed.failed
            liveFriends = refreshed.friends
        }
        if wantsCommunity { communityFailed = page == nil && value == nil }
    }

    private func clearArea() {
        areaGeneration = UUID()
        nearbyRefreshInFlight = false
        lastNearbyRefreshAt = .distantPast
        lastEvolutionsRefreshAt = .distantPast
        lastSitesCenter = nil
        areaLoaded = false
        userLocation = nil
        networkQuality = nil
        marketEntry = nil
        marketUncovered = false
        nearbyOutages = nil
        evolutions = nil
        canadianNews = nil
        nearbyMeasures = nil
        operatorStats = nil
        locationFixFailed = false
        outagesFailed = false
        evolutionsFailed = false
        measuresFailed = false
        rankingFailed = false
    }

    /// Une réponse tardive de Paris ne doit pas écraser Montréal. Un seul chargement
    /// mutualise les données des modules et des repères demandés.
    private func refreshNearby(forceFresh: Bool) async {
        guard user != nil, layoutOwner == LocalAccountScope.currentOwnerScopeId, layout.entries.contains(where: {
            $0.module.isAreaModule || $0.module == .network
        }) else { return }
        if AppEnvironment.usesDemoData && selectedPlace == nil {
            applyDemoNearby()
            marketEntry = await services.markets.marketForLocation(latitude: 45.764, longitude: 4.8357)
            areaLoaded = true
            return
        }
        guard isOnline else { return }
        if !forceFresh, nearbyRefreshInFlight || Date().timeIntervalSince(lastNearbyRefreshAt) < 20 { return }
        var startSession = LocalAccountScope.sessionSnapshot()
        let generation = UUID()
        areaGeneration = generation
        nearbyRefreshInFlight = true
        defer {
            if areaGeneration == generation { nearbyRefreshInFlight = false }
        }
        // Une ville ne requiert jamais le GPS. Sans sélection, ne pas déclencher de
        // demande de permission automatique, ni réutiliser un fix après révocation.
        let location: CLLocation
        if let place = selectedPlace {
            location = CLLocation(latitude: place.latitude, longitude: place.longitude)
        } else {
            guard Self.isAuthorized(services.location.authorizationStatus) else { return }
            let fix = await services.location.currentLocation(timeoutSeconds: 6)
            guard areaGeneration == generation, !Task.isCancelled else { return }
            // Première connexion : la session a changé pendant l'attente du GPS. Le chargement
            // reprend avec la nouvelle (même compte affiché) au lieu de s'arrêter sans rien dire.
            if startSession != LocalAccountScope.sessionSnapshot() {
                guard let current = LocalAccountScope.sessionSnapshot(),
                      layoutOwner == LocalAccountScope.currentOwnerScopeId else { return }
                startSession = current
            }
            guard let fix else { locationFixFailed = true; return }
            location = fix
        }
        let session = startSession
        let lat = location.coordinate.latitude
        let lng = location.coordinate.longitude
        let market = await services.markets.marketForLocation(latitude: lat, longitude: lng)
        guard areaGeneration == generation, session == LocalAccountScope.sessionSnapshot(), !Task.isCancelled else { return }
        let moved = userLocation.map { $0.distance(from: location) > 250 } ?? true
        if moved || market?.code != marketEntry?.code {
            nearbyOutages = nil
            nearbyMeasures = nil
            networkQuality = nil
            operatorStats = nil
            evolutions = nil
            canadianNews = nil
            lastEvolutionsRefreshAt = .distantPast
            areaLoaded = false
        }
        userLocation = location
        locationFixFailed = false
        marketEntry = market
        marketUncovered = market == nil
        if selectedPlace == nil { deviceMarket = market?.code }
        let needs = HomeAreaRequest(layout: layout, market: market?.code,
                                    plannedAvailable: market?.capabilities.previsionnel == true,
                                    manual: selectedPlace != nil)
        let reloadSites = forceFresh || Date().timeIntervalSince(lastEvolutionsRefreshAt) > 600
            || (lastSitesCenter?.distance(from: location) ?? .infinity) > 250
        let maxAge: TimeInterval = forceFresh ? 0 : 90
        let isCellular = services.networkPath.status.connection == .cellular
        let simPlmn = services.networkPath.simPLMN().plmn
        async let qualityTask: NearbyNetworkQuality? = needs.quality
            ? await services.nearbyQuality.verdict(latitude: lat, longitude: lng, isCellular: isCellular,
                                                   simPlmn: simPlmn, maxAge: maxAge) : nil
        async let recentTask: [AndroidSpeedtestMarker]? = needs.measures
            ? await recentNearbySpeedtests(latitude: lat, longitude: lng, market: market?.code,
                                          generation: generation, session: session) : nil
        async let rankingTask: (stats: [OperatorMetricStat], kilometers: Int)? = needs.ranking
            ? await operatorRanking(latitude: lat, longitude: lng, market: market?.code, maxAge: maxAge) : nil
        async let outagesTask: [HomeOutage]? = needs.outages
            ? await nearbyOutageList(around: location, market: market) : nil
        async let evolutionsTask: [PlannedSiteLive]? = needs.planned && reloadSites
            ? await nearbyEvolutions(around: location, market: market?.code) : nil
        async let canadianTask: [HomeNetworkNews]? = needs.canadian && reloadSites
            ? try? await HomeNetworkNews.canada(around: location, radiusMeters: areaRadiusMeters,
                                                      service: services.anfr, api: services.api) : nil

        let outages = await outagesTask
        guard areaGeneration == generation, session == LocalAccountScope.sessionSnapshot(), !Task.isCancelled else { return }
        nearbyOutages = outages
        outagesFailed = needs.outages && outages == nil
        let (recent, sites, canadian) = await (recentTask, evolutionsTask, canadianTask)
        guard areaGeneration == generation, session == LocalAccountScope.sessionSnapshot(), !Task.isCancelled else { return }
        nearbyMeasures = recent
        measuresFailed = needs.measures && recent == nil
        if reloadSites {
            evolutions = sites
            canadianNews = canadian
            evolutionsFailed = (needs.planned && sites == nil) || (needs.canadian && canadian == nil)
            if sites != nil || canadian != nil {
                lastEvolutionsRefreshAt = Date()
                lastSitesCenter = location
            } else {
                lastSitesCenter = nil
            }
        }
        areaLoaded = true
        let (quality, ranking) = await (qualityTask, rankingTask)
        guard areaGeneration == generation, session == LocalAccountScope.sessionSnapshot(), !Task.isCancelled else { return }
        networkQuality = quality
        operatorStats = ranking?.stats
        operatorRadius = ranking?.kilometers
        rankingFailed = needs.ranking && ranking == nil
        lastNearbyRefreshAt = Date()
    }


    /// Démo (`--demo-data`, tours de captures) : modules de zone remplis sans réseau, à Lyon.
    private func applyDemoNearby() {
        let now = Date()
        userLocation = CLLocation(latitude: 45.764, longitude: 4.8357)
        networkQuality = NearbyNetworkQuality(
            level: .good, signalBand: .good, speedBand: .excellent, medianRsrpDbm: -85, medianDownloadMbps: 120,
            operatorLabel: "Orange", operatorKey: "ORANGE", operatorSource: .ipAsn, sampleCount: 42, radiusMeters: 1000,
            signalSampleCount: 30, speedSampleCount: 12)
        nearbyOutages = HomeDemoData.outages.map(HomeOutage.reported)
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["SQ_HOME_LAYOUT_QA_ELEVEN"] == "1" { nearbyOutages = [] }
        #endif
        evolutions = HomeDemoData.evolutions
        operatorStats = [
            OperatorMetricStat(operatorName: "Orange", value: 214, sampleCount: 18, detail: nil),
            OperatorMetricStat(operatorName: "SFR", value: 132, sampleCount: 11, detail: nil),
            OperatorMetricStat(operatorName: "Free Mobile", value: 96, sampleCount: 9, detail: nil),
            OperatorMetricStat(operatorName: "Bouygues", value: 71, sampleCount: 7, detail: nil),
        ]
        nearbyMeasures = [
            AndroidSpeedtestMarker(id: "demo-1", lat: 45.7652, lng: 4.8371, downloadMbps: 312.4, uploadMbps: 54.1,
                                   pingMs: 17, tech: "5G", band: 78, frequency: nil,
                                   timestamp: now.addingTimeInterval(-1_200), operator: "Orange"),
            AndroidSpeedtestMarker(id: "demo-2", lat: 45.7629, lng: 4.8331, downloadMbps: 86.7, uploadMbps: 21.3,
                                   pingMs: 26, tech: "4G", band: 3, frequency: nil,
                                   timestamp: now.addingTimeInterval(-5_400), operator: "SFR"),
            AndroidSpeedtestMarker(id: "demo-3", lat: 45.7668, lng: 4.8322, downloadMbps: 8.4, uploadMbps: 2.2,
                                   pingMs: 61, tech: "4G", band: 20, frequency: nil,
                                   timestamp: now.addingTimeInterval(-14_400), operator: "Free"),
        ]
    }

    /// Fenêtre englobant le cercle de `radiusMeters` autour de la position.
    private static func bounds(around location: CLLocation, radiusMeters: Double) -> MapBounds {
        let latitude = location.coordinate.latitude
        let longitude = location.coordinate.longitude
        let halfSpanLat = radiusMeters / 111_000
        let halfSpanLng = halfSpanLat / max(cos(latitude * .pi / 180), 0.01)
        return MapBounds(north: latitude + halfSpanLat, south: latitude - halfSpanLat,
                         east: longitude + halfSpanLng, west: longitude - halfSpanLng)
    }

    /// Les pannes du rayon choisi, tous opérateurs confondus : signalées par les membres et déclarées
    /// par les opérateurs, comme sur la carte. `nil` en cas d’échec, pour ne pas lire une liste vide
    /// comme un bilan.
    private func nearbyOutageList(around location: CLLocation, market: MarketRegistryEntry?) async -> [HomeOutage]? {
        guard let market else { return [] }
        let radius = areaRadiusMeters
        async let reported = try? await services.communityOutages.outages(
            in: Self.bounds(around: location, radiusMeters: radius), marketCode: market.code, operatorKey: "ALL"
        )
        async let declared = declaredOutages(in: market)
        return HomeOutage.nearby(reported: await reported, declared: await declared, market: market.code,
                                 around: location, radiusMeters: radius)
    }

    /// Liste du marché entier, gardée en mémoire par le service et partagée avec la carte.
    private func declaredOutages(in market: MarketRegistryEntry) async -> MapFeedResult<OutageSiteLive>? {
        guard market.capabilities.incidents else { return MapFeedResult(sites: []) }
        return try? await services.map.outageSitesLayer(market: market.code, operatorName: "ALL", territory: nil, bands: [])
    }

    /// Sites prévus, déclarés ou en cours d'activation dans le rayon choisi, le plus proche d'abord.
    /// Les sites déjà actifs n'ont rien de neuf à annoncer.
    private func nearbyEvolutions(around location: CLLocation, market: String?) async -> [PlannedSiteLive]? {
        guard let market else { return [] }
        let radius = areaRadiusMeters
        guard let result = try? await services.map.plannedSitesLayer(
            market: market, operatorName: "ALL", near: Self.evolutionBounds(around: location.coordinate, radiusMeters: radius)
        ) else { return nil }
        let sites = result.sites
            .filter { $0.activation?.status != .active }
            .compactMap { site -> (PlannedSiteLive, Double)? in
                guard let lat = site.lat, let lon = site.lon else { return nil }
                return (site, location.distance(from: CLLocation(latitude: lat, longitude: lon)))
            }
            .filter { $0.1 <= radius }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
        return sites.isEmpty && !result.availability.isComplete ? nil : sites
    }

    /// Cadre demandé pour les évolutions : le cercle du rayon plus 1 km de marge, autour d'un centre
    /// arrondi au centième de degré (environ 1 km), pour que deux positions voisines demandent la
    /// même adresse et retrouvent le cache de 5 min (audit du 21/11, E3).
    static func evolutionBounds(around coordinate: CLLocationCoordinate2D, radiusMeters: Double) -> MapBounds {
        let lat = (coordinate.latitude * 100).rounded() / 100
        let lng = (coordinate.longitude * 100).rounded() / 100
        let halfSpan = radiusMeters + 1_000
        let dLat = halfSpan / 111_320
        let dLng = halfSpan / (111_320 * max(0.1, cos(lat * .pi / 180)))
        func fourDecimals(_ value: Double) -> Double { (value * 10_000).rounded() / 10_000 }
        return MapBounds(north: fourDecimals(min(85, lat + dLat)), south: fourDecimals(max(-85, lat - dLat)),
                         east: fourDecimals(min(180, lng + dLng)), west: fourDecimals(max(-180, lng - dLng)))
    }

    /// Même source et même période que la comparaison ouverte depuis ce module, donc mêmes médianes.
    /// Route réservée aux membres, ou en panne : l'ancien classement des tuiles, à 1 km, avec ce rayon.
    private func operatorRanking(latitude: Double, longitude: Double, market: String?,
                                 maxAge: TimeInterval) async -> (stats: [OperatorMetricStat], kilometers: Int)? {
        guard let market = ANFRZoneMarket.apiCode(forMarket: market) else { return ([], areaRadius) }
        do {
            return (try await services.anfr.zoneMetrics(
                latitude: latitude, longitude: longitude, radius: ANFRZoneRadius(kilometers: areaRadius),
                market: market, metric: .download, period: .all
            ).homeRanking, areaRadius)
        } catch {
            switch ZoneMetricsModel.failure(for: error) {
            case nil: return nil
            case .outOfMarket: return ([], areaRadius)
            case .routeMissing, .failed:
                guard let stats = try? await services.nearbyQuality.loadOperatorRanking(
                    metric: .download, latitude: latitude, longitude: longitude, maxAge: maxAge) else { return nil }
                return (stats, Int(Self.tileRadiusMeters / 1000))
            }
        }
    }

    /// Les 3 speedtests communautaires les PLUS RÉCENTS dans le rayon choisi, via l'endpoint dédié ;
    /// repli sur les plus proches des tuiles, à 1 km, si l'endpoint n'a rien renvoyé.
    private func recentNearbySpeedtests(latitude: Double, longitude: Double, market: String?,
                                       generation: UUID, session: LocalAccountSession?) async -> [AndroidSpeedtestMarker]? {
        guard let market, generation == areaGeneration, session == LocalAccountScope.sessionSnapshot(), !Task.isCancelled else { return nil }
        let recent = try? await services.feed.nearbyRecentSpeedtests(
            latitude: latitude, longitude: longitude, radiusMeters: Int(areaRadiusMeters), limit: 3
        )
        if let recent, !recent.isEmpty { return Array(recent.prefix(3)) }
        guard generation == areaGeneration, session == LocalAccountScope.sessionSnapshot(), !Task.isCancelled else { return nil }
        let bounds = MapBounds(
            north: latitude + Self.nearbyHalfSpanLat, south: latitude - Self.nearbyHalfSpanLat,
            east: longitude + Self.nearbyHalfSpanLng, west: longitude - Self.nearbyHalfSpanLng
        )
        guard let tiles = try? await services.map.speedtestTiles(
            bounds: bounds, zoom: 14, market: market, operatorName: "ALL", days: 30, bands: [], maxAge: 90
        ) else { return recent }
        let center = CLLocation(latitude: latitude, longitude: longitude)
        return tiles
            .flatMap(\.markers)
            // Tuiles publiques (#982) : heure toujours tronquée à l'heure.
            .map { var marker = $0; marker.hourPrecision = true; return marker }
            .map { ($0, center.distance(from: CLLocation(latitude: $0.lat, longitude: $0.lng))) }
            .filter { $0.1 <= Self.tileRadiusMeters }
            .sorted { $0.1 < $1.1 }
            .prefix(3)
            .map(\.0)
    }
}

/// « Antennes suivies » : observe le service des favoris, et lit l'état de chaque site
/// (panne ouverte ou non) dans les pannes de la communauté.
private struct HomeFollowedSitesModule: View {
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var router: AppRouter
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var favorites: FavoriteAntennasService
    let registry: MarketRegistryEntry?
    let size: HomeModuleSize
    let preview: Bool
    let hideEmpty: Bool
    let showDetails: Bool

    @State private var states: [String: FollowedSiteState] = [:]

    private var gridPreview: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return HomeLayoutStore.gridSizeQA != nil
        #else
        return false
        #endif
    }

    private var sites: [FavoriteAntenna] {
        #if DEBUG && targetEnvironment(simulator)
        if gridPreview {
            return [
                FavoriteAntenna(siteId: "demo-1", market: "FR", operator: "BOUYGUES", name: "Gare de la Part-Dieu"),
                FavoriteAntenna(siteId: "demo-2", market: "FR", operator: "SFR", name: "Croix-Rousse"),
                FavoriteAntenna(siteId: "demo-3", market: "FR", operator: "ORANGE",
                                name: "Parc de la Tête d’Or – Porte des Enfants du Rhône"),
            ]
        }
        #endif
        return favorites.favorites
    }

    /// Une absence confirmée seule peut cacher le module. La grille de recette
    /// n’utilise ni les suivis du compte, ni sa position, ni les services réseau.
    var body: some View {
        let items = sites
        let shown = Array(items.prefix(3))
        let needsStatuses = size == .large && showDetails && !preview && !gridPreview
        if !hideEmpty || !items.isEmpty || !favorites.hasLoaded || favorites.errorMessage != nil {
            Group {
                if items.isEmpty {
                    emptyCard
                } else if size == .large {
                    listCard(shown)
                } else {
                    listLink { summary(items) }
                }
            }
            .padding(SQSpace.lg)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .sqCardBackground()
            .accessibilityIdentifier("home.module.followedSites")
            .task {
                if !preview && !gridPreview && !favorites.hasLoaded { await favorites.load() }
            }
            .task(id: needsStatuses ? shown.map(\.followKey) : []) {
                if needsStatuses { await loadStatuses(shown) }
            }
        }
    }

    private var star: some View {
        Image(systemName: "star.fill")
            .font(.system(size: size == .medium ? 18 : 15, weight: .semibold))
            .foregroundStyle(OutageTint.degradedInk)
            .accessibilityHidden(true)
    }

    private var heading: some View {
        HStack(spacing: SQSpace.sm) {
            if !typeSize.isAccessibilitySize { star }
            Text("Antennes suivies")
                .font(size == .small ? SQType.caption(.semibold) : SQType.heading)
                .foregroundStyle(size == .small ? SQColor.ink2 : SQColor.label)
                .fixedSize(horizontal: false, vertical: true)
                .sqHeader()
        }
    }

    @ViewBuilder
    private func summary(_ items: [FavoriteAntenna]) -> some View {
        if size == .small {
            VStack(alignment: .leading, spacing: SQSpace.sm) {
                heading
                Text("\(items.count) antennes")
                    .font(SQType.metricSmall)
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                if showDetails, let first = items.first {
                    caption(first.displayName)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
            .contentShape(Rectangle())
        } else {
            HStack(spacing: SQSpace.md) {
                if !typeSize.isAccessibilitySize {
                    star.frame(width: 42, height: 42)
                        .sqSurface(SQColor.warningSoft, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
                }
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    Text("Antennes suivies")
                        .font(SQType.callout(.bold))
                        .foregroundStyle(SQColor.label)
                        .fixedSize(horizontal: false, vertical: true)
                    if showDetails {
                        caption(items.prefix(2).map(\.displayName).joined(separator: " · "))
                    } else {
                        Text("\(items.count) antennes")
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.labelSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                chevron
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(SQColor.ink2)
            .accessibilityHidden(true)
    }

    private func caption(_ title: String) -> some View {
        Text(verbatim: title)
            .font(SQType.caption)
            .foregroundStyle(SQColor.labelSecondary)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var emptyCard: some View {
        let text: LocalizedStringKey
        if favorites.isLoading {
            text = "Chargement des antennes suivies…"
        } else if favorites.hasLoaded && favorites.errorMessage == nil {
            text = "Touche l’étoile d’une fiche antenne pour la suivre et la retrouver ici."
        } else {
            text = "Antennes suivies indisponibles pour l’instant."
        }
        return VStack(alignment: .leading, spacing: SQSpace.sm) {
            heading
            Button { router.selectedTab = .map } label: {
                Text(text)
                    .font(SQType.callout)
                    .foregroundStyle(SQColor.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func listLink<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        if gridPreview || preview {
            label()
        } else {
            NavigationLink {
                FavoriteAntennasView(favorites: favorites) { router.route(toSite: $0.siteId, market: $0.market) }
            } label: {
                label()
            }
            .buttonStyle(.plain)
        }
    }

    private func listCard(_ shown: [FavoriteAntenna]) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: SQSpace.sm) {
                    heading
                    Spacer(minLength: 0)
                    viewAll.fixedSize()
                }
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    heading
                    viewAll
                }
            }
            ForEach(shown, id: \.followKey) { favorite in
                if favorite.followKey != shown.first?.followKey { Divider() }
                row(favorite)
            }
        }
    }

    private var viewAll: some View {
        listLink {
            HStack(spacing: SQSpace.xs) {
                Text("Voir tout").font(SQType.subhead(.bold)).foregroundStyle(SQColor.accentInk)
                chevron
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
    }

    private func state(for favorite: FavoriteAntenna) -> FollowedSiteState? {
        #if DEBUG && targetEnvironment(simulator)
        if gridPreview { return favorite.siteId == "demo-3" ? .inService : .outage }
        #endif
        return states[favorite.followKey]
    }

    private func row(_ favorite: FavoriteAntenna) -> some View {
        let operatorName = favorite.operator.flatMap { $0.isEmpty ? nil : $0 }
            .map { MarketRegistryEntry.operatorLabel($0, in: registry?.code == favorite.market ? registry : nil) }
        let distance: String? = {
            guard showDetails, !gridPreview, let latitude = favorite.latitude, let longitude = favorite.longitude,
                  let here = services.location.cachedLocation() else { return nil }
            return SQUnits.distance(meters: here.distance(from: CLLocation(latitude: latitude, longitude: longitude)))
        }()
        let info = [operatorName, distance].compactMap { $0 }.joined(separator: " · ")
        return Button {
            guard !gridPreview && !preview else { return }
            Haptics.selection()
            router.route(toSite: favorite.siteId, market: favorite.market)
        } label: {
            HStack(spacing: SQSpace.sm2) {
                if !typeSize.isAccessibilitySize {
                    star.frame(width: 38, height: 38)
                        .sqSurface(SQColor.warningSoft, in: RoundedRectangle(cornerRadius: SQRadius.iconTile, style: .continuous))
                }
                VStack(alignment: .leading, spacing: SQSpace.xs) {
                    Text(verbatim: favorite.displayName)
                        .font(SQType.callout(.bold))
                        .foregroundStyle(SQColor.label)
                        .fixedSize(horizontal: false, vertical: true)
                    if showDetails {
                        let layout = typeSize >= .xxLarge
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.xs))
                            : AnyLayout(HStackLayout(spacing: SQSpace.sm))
                        layout {
                            if !info.isEmpty { caption(info) }
                            if let state = state(for: favorite) { stateBadge(state) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                chevron
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Ouvre la fiche du site")
    }

    private func stateBadge(_ state: FollowedSiteState) -> some View {
        let (label, ink, fill): (Text, Color, Color) = {
            switch state {
            case .outage: return (Text("Panne"), SQColor.dangerInk, SQColor.dangerSoft)
            case .inService: return (Text("En service"), OutageTint.resolvedInk, SQColor.successSoft)
            case .published(let status, let pending):
                return (Text(verbatim: status), pending ? SQColor.label : SQColor.ink2,
                        pending ? SQColor.warningSoft : SQColor.surfaceMuted)
            }
        }()
        return label
            .font(SQType.chip)
            .foregroundStyle(ink)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SQSpace.sm2)
            .padding(.vertical, SQSpace.xs)
            .background(fill, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
    }

    /// Le badge dit l'état de la facette SUIVIE : pannes de son opérateur, puis statut que la
    /// fiche de cet opérateur publie. Avant, « En service » sortait dès qu'aucune panne
    /// n'était signalée, même pour un projet qui n'émet pas encore (12/11).
    private func loadStatuses(_ shown: [FavoriteAntenna]) async {
        for favorite in shown {
            guard !Task.isCancelled else { return }
            let token = FavoriteAntenna.operatorToken(favorite.operator)
            let outages = try? await services.communityOutages.outages(
                forSiteId: favorite.siteId, targetKind: "anfr", marketCode: favorite.market, operatorKey: "ALL"
            )
            let hasOutage = outages?.contains {
                $0.state.isVisible && (token.isEmpty || FavoriteAntenna.operatorToken($0.operatorKey) == token)
            }
            guard !Task.isCancelled else { return }
            var core: AntennaCoreDetails?
            if let operatorName = favorite.operator, !operatorName.isEmpty {
                core = try? await services.antennas.details(
                    id: favorite.siteId, market: favorite.market, operatorName: operatorName
                ).core
            }
            guard !Task.isCancelled else { return }
            states[favorite.followKey] = FollowedSiteState.resolve(hasOutage: hasOutage, core: core)
        }
    }
}

/// Ce que la liste des suivis affiche à droite d'une antenne.
enum FollowedSiteState: Equatable {
    case outage
    case inService
    /// Statut publié par le registre (« Projet approuvé ») quand le site n'est pas en service.
    case published(String, pending: Bool)

    /// `nil` quand on ne sait rien : mieux vaut aucun badge qu'un « En service » inventé.
    static func resolve(hasOutage: Bool?, core: AntennaCoreDetails?) -> FollowedSiteState? {
        if hasOutage == true { return .outage }
        guard let core, let status = core.displayStatus else { return nil }
        if core.isInService { return hasOutage == false ? .inService : nil }
        return .published(status, pending: core.isPendingStatus)
    }
}

/// Données de démonstration (`--demo-data`, tours de captures) : chaque module rempli, à Lyon.
private enum HomeDemoData {
    private static func decode<T: Decodable>(_ json: String) -> [T] {
        (try? JSONDecoder().decode([T].self, from: Data(json.utf8))) ?? []
    }

    static let outages: [CommunityOutage] = decode(#"""
    [{"id":"demo-o1","targetKind":"anfr","targetId":"demo-1","marketCode":"FR","operatorKey":"BOUYGUES",
      "latitude":45.7605,"longitude":4.8590,"address":"Gare de la Part-Dieu","state":"confirmed","severity":"down"},
     {"id":"demo-o2","targetKind":"anfr","targetId":"demo-2","marketCode":"FR","operatorKey":"SFR",
      "latitude":45.7790,"longitude":4.8270,"address":"Croix-Rousse","state":"reported","severity":"degraded"}]
    """#)

    static let evolutions: [PlannedSiteLive] = decode(#"""
    [{"operator":"ORANGE","lat":45.7670,"lon":4.8420,"commune":"Lyon 1er","plannedKey":"demo-p1",
      "technologies":["4G","5G"],"activation":{"status":"upgrade_pending","pendingTechnologies":["5G"]}},
     {"operator":"FREE","lat":45.7520,"lon":4.8300,"commune":"Lyon 2e","plannedKey":"demo-p2",
      "technologies":["4G","5G"],"activation":{"status":"declared","plannedTechnologies":["4G","5G"]}}]
    """#)

    static let stories: [SocialStory] = decode(#"""
    [{"id":"demo-s1","author":{"id":"demo-a1","name":"Camille"},"viewedByMe":false},
     {"id":"demo-s2","author":{"id":"demo-a2","name":"Marc"},"viewedByMe":false},
     {"id":"demo-s3","author":{"id":"demo-a3","name":"Léa"},"viewedByMe":false},
     {"id":"demo-s4","author":{"id":"demo-a4","name":"Julien"},"viewedByMe":true},
     {"id":"demo-s5","author":{"id":"demo-a5","name":"Inès"},"viewedByMe":true}]
    """#)
}

// MARK: - Aperçu du fil

/// Un post du fil résumé pour le module Communauté de l'Accueil : le symbole de
/// son type, « Auteur · type · il y a 2 heures », puis une ligne de texte. Les
/// titres sont ceux des cartes du fil, pour lire la même chose aux deux endroits.
struct HomeFeedPreview {
    /// Posts montrés sur l'Accueil.
    static let limit = 3

    let symbol: String
    let header: String
    let line: String?

    init(item: UnifiedSocialFeedItem) {
        var kind: String?
        let text: String
        if let activity = FeedActivity(item: item) {
            symbol = activity.symbol
            text = activity.title
        } else {
            switch item.cardKind {
            case "speedtest": symbol = "speedometer"; kind = String(localized: "Test de débit")
            case "experience": symbol = "play.rectangle"; kind = String(localized: "Test d’expérience")
            case "validation": symbol = "checkmark"; kind = String(localized: "Antenne identifiée")
            case "coverage", "session", "drive_test": symbol = "point.topleft.down.curvedto.point.bottomright.up"
            case "photo", "antenna_photo": symbol = "camera"; kind = String(localized: "Photo d’un support")
            case "outage": symbol = "exclamationmark.triangle"
            case "rating": symbol = "star.fill"; kind = String(localized: "A noté son réseau")
            default: symbol = "text.bubble"
            }
            text = item.displayText
        }
        let when = item.createdAt.map { $0.formatted(.relative(presentation: .named)) }
        header = [item.author.displayName, kind, when].compactMap { $0 }.joined(separator: " · ")
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        line = flat.isEmpty || flat == kind ? nil : flat
    }

    /// Les posts des autres membres seulement : le module montre la communauté.
    static func others(in items: [UnifiedSocialFeedItem]) -> [UnifiedSocialFeedItem] {
        Array(items.filter { $0.isMine != true }.prefix(limit))
    }
}

#if DEBUG && targetEnvironment(simulator)
private struct HomeGridIdentifier: ViewModifier {
    let entry: HomeModuleEntry
    func body(content: Content) -> some View {
        if HomeLayoutStore.gridSizeQA != nil {
            content.accessibilityElement(children: .contain)
                .accessibilityIdentifier("home.grid.\(entry.id).\(entry.size.rawValue)")
        } else {
            content
        }
    }
}
#endif
