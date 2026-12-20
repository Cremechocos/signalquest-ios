import SwiftUI
import CoreLocation

/// Accueil Halo modulable : une suite de modules que chaque compte choisit, range et
/// dimensionne (« Modifier l’accueil »). La carte, les pannes et les nouveautés ouvrent la
/// disposition par défaut. Une disposition personnalisée reste propre à chaque compte.
///
/// « Mon réseau » ne montre que ce qu'iOS sait vraiment : le type de connexion, la
/// génération et l'opérateur, signalé comme estimé. Aucune valeur radio ici ; l'avis de la
/// communauté tient en une ligne et s'explique dans « D'où vient ce verdict ».
struct SignalQuestHomeView: View {
    @EnvironmentObject private var services: AppServices
    @EnvironmentObject private var router: AppRouter
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let user: AuthUser?

    @Environment(\.horizontalSizeClass) private var horizontalSize
    @State private var layout = HomeLayoutStore.layout()

    private var wideDashboard: Bool {
        horizontalSize == .regular && dynamicTypeSize < .xxLarge
    }
    @State private var showEditor = false
    @State private var editFocus: HomeModule?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var friendsFailed = false
    @State private var communityFailed = false
    @State private var layoutOwner = LocalAccountScope.currentOwnerScopeId
    @State private var showAreaPicker = false
    @State private var selectedPlace: PlaceResult?
    @State private var deviceMarket: String?
    @State private var canadianNews: [HomeNetworkNews]?
    @State private var areaGeneration = UUID()
    @State private var areaLoaded = false
    @State private var measuresFailed = false
    @State private var rankingFailed = false

    @State private var latestMeasurement: SpeedtestRunResult?
    @State private var networkStatus: NetworkPathStatus = .unknown
    /// `nil` = pas encore chargées ; vide = rien d'assez récent à moins d'un kilomètre.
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
    /// Pannes ouvertes à moins de 5 km, la plus proche d'abord. `nil` = pas encore chargées.
    @State private var nearbyOutages: [CommunityOutage]?
    @State private var showOutages = false
    @State private var showNearbyReports = false
    /// Échecs des modules de zone : sans eux, un fix de position manqué ou une requête en erreur
    /// laisserait le squelette affiché indéfiniment. Remis à faux à chaque nouvelle tentative.
    @State private var locationFixFailed = false
    @State private var outagesFailed = false
    @State private var evolutionsFailed = false
    /// Sites prévus ou en cours d'activation à moins de 5 km. `nil` = pas encore chargés.
    @State private var evolutions: [PlannedSiteLive]?
    @State private var lastEvolutionsRefreshAt: Date = .distantPast
    @State private var lastSitesCenter: CLLocation?
    @State private var operatorStats: [OperatorMetricStat]?
    @State private var marketEntry: MarketRegistryEntry?
    /// Dernier test du compte côté serveur : l'historique local est vide après une
    /// réinstallation ou sur un nouvel iPhone, et ne voit pas les tests faits sur
    /// Android (UI-06, UI-12).
    @State private var accountLatest: SocialShareableSpeedtest?
    /// Le dernier test du compte n'a pas pu être lu : sans test local, la tuile le dit
    /// au lieu d'inviter à un « premier test » (IOS-042).
    @State private var accountLatestFailed = false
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
        let friendsCount: Int
    }

    /// Rayon des mesures, du verdict et de la comparaison (1 km).
    private static let nearbyRadiusMeters = 1000
    /// Posts demandés pour le module Communauté : les siens écartés, il en reste assez.
    private static let feedPreviewFetch = 6
    /// Demi-fenêtre englobant le cercle de 1 km (le filtrage distance affine ensuite).
    private static let nearbyHalfSpanLat = 0.011
    private static let nearbyHalfSpanLng = 0.016
    /// Rayon des pannes et des évolutions : une coupure porte sur une CELLULE, et on peut être
    /// servi par un pylône à plusieurs kilomètres.
    private static let wideRadiusMeters = 5000.0

    var body: some View {
        Group {
            if showEditor && user != nil {
                HomeLayoutEditor(initial: layout, focus: editFocus, onCancel: { endEditing() },
                                 onSave: { edited in
                    endEditing()
                    if edited != layout { saveLayout(edited) }
                }, content: { entry, source in
                    module(entry, source: source, preview: true)
                }, preview: { source in
                    VStack(alignment: .leading, spacing: SQSpace.md) {
                        modulesContent(source, preview: true)
                    }
                })
                .transition(.opacity)
            } else {
                reader.transition(.opacity)
            }
        }
        .onChangeCompat(of: showEditor) { _, isEditing in
            if router.selectedTab == .home { router.isDockHidden = isEditing }
        }
        .onDisappear {
            if showEditor && router.selectedTab == .home { router.isDockHidden = false }
        }
        .onAppear {
            if showEditor && router.selectedTab == .home { router.isDockHidden = true }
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
            } else if showEditor {
                showEditor = false
                router.isDockHidden = false
            }
        }
        .onChangeCompat(of: user?.id) { _, _ in
            // Inscription réussie depuis l'Accueil invité : la feuille n'a plus lieu d'être.
            if user != nil { showSignup = false }
            showEditor = false
            showAreaPicker = false
            showNearbyReports = false
            showOperatorComparison = false
            showQualityDetail = false
            accountLatestFailed = false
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
            latestMeasurement = nil
            Task { await refresh(forceFresh: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: HomeLayoutStore.didChange)) { _ in
            let saved = HomeLayoutStore.layout()
            if layout != saved {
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
        .navigationDestination(isPresented: $showOutages) {
            CommunityOutagesListView(service: services.communityOutages, markets: services.markets,
                                     zones: services.privacy, alerts: .live(api: services.api, users: services.users), locate: { [location = services.location] in await location.currentLocation(maxAge: 600) })
        }
        .navigationDestination(isPresented: $showLeaderboards) {
            if let user {
                LeaderboardsView(service: services.leaderboards, gamification: services.gamification, user: user)
            }
        }
        .navigationDestination(isPresented: $showNotifications) {
            NotificationsCenterView(service: services.notifications, badge: services)
        }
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
                    radiusMeters: Self.nearbyRadiusMeters,
                    isChosenPoint: selectedPlace != nil
                )
                .environmentObject(services)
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
            .sqReadableWidth(wideDashboard ? 980 : 700)
            // Jamais plus large que l'écran : un texte renvoyé à la ligne peut déborder
            // d'une fraction de point à l'arrondi, et le défilement deviendrait horizontal.
            .frame(minWidth: 0, maxWidth: .infinity)
        }
        // Directement sur le ScrollView : signalQuestBackground() enveloppe
        // dans un ZStack, et onScrollGeometryChange n'observe que la vue à
        // laquelle il est appliqué.
        .sqDockAutoMinimize()
        .sqRefreshable { await refresh(forceFresh: true) }
    }

    private func startEditing(_ module: HomeModule? = nil) {
        guard user != nil, !showEditor else { return }
        editFocus = module
        Haptics.light()
        withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) { showEditor = true }
    }

    private func endEditing() {
        withAnimation(SQMotion.resolve(SQMotion.standard, reduceMotion)) { showEditor = false }
    }

    private func editGesture(_ module: HomeModule) -> some Gesture {
        LongPressGesture(minimumDuration: 0.44, maximumDistance: 12)
            .onEnded { _ in startEditing(module) }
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
            onSearch: user == nil ? nil : { router.openSearch() },
            onNotifications: user == nil ? nil : { showNotifications = true },
            onCustomize: user == nil ? nil : { startEditing() },
            mode: user == nil ? nil : AnyView(
                Button { showAreaPicker = true } label: { SQTabModeLabel(text: areaTitle) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: areaTitle))
                    .accessibilityHint("Choisir une ville")
                    .accessibilityIdentifier("home.area")
            )
        )
    }

    // MARK: Modules

    private var areaTitle: String {
        if let selectedPlace { return selectedPlace.name }
        if AppEnvironment.usesDemoData { return "Lyon" }
        if needsLocation { return String(localized: "Choisir une ville") }
        return String(localized: "Autour de moi")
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
        areaGeneration = UUID()
        nearbyRefreshInFlight = false
        layout = edited.reconciled()
        HomeLayoutStore.save(layout, ownerScopeId: layoutOwner)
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
                              excludingMeasureIDs: visibleMeasures(source))
    }

    private func communityPosts(_ source: HomeLayout) -> [UnifiedSocialFeedItem] {
        let measures = visibleMeasures(source)
        let updates = source.entries.contains { $0.module == .evolutions }
            ? Set(news(source).filter(\.isMeasure).map(\.id)) : []
        return feedPreview.filter { item in
            guard item.cardKind == "speedtest", let id = item.sourceId else { return true }
            return !measures.contains(id) && !updates.contains("measure-" + id)
        }
    }

    /// Une absence confirmée peut être masquée. Les erreurs, les chargements et le
    /// bilan « aucune panne » restent explicites. Le brouillon contient tous les modules.
    private func empty(_ module: HomeModule, in source: HomeLayout) -> Bool {
        guard source.hideEmpty else { return false }
        if module.isAreaModule && (areaUnavailable != nil || locationFixFailed) { return false }
        switch module {
        case .liveFriends:
            return !friendsFailed && liveFriends?.contains(where: { $0.location != nil }) == false
        case .nearbyMeasures: return !measuresFailed && nearbyMeasures?.isEmpty == true
        case .operators: return !rankingFailed && operatorStats?.isEmpty == true
        case .evolutions: return areaLoaded && !evolutionsFailed && !measuresFailed && news(source).isEmpty
        case .community:
            return !communityFailed && storyAuthors.isEmpty && trending.isEmpty && communityPosts(source).isEmpty
        default: return false
        }
    }

    /// Une seule explication remplace les blocs locaux indisponibles. L’ordre mémorisé ne change pas.
    private func visibleLayout(_ source: HomeLayout) -> HomeLayout {
        var visible = source
        var explained = false
        visible.entries = source.entries.compactMap { entry in
            if empty(entry.module, in: source) {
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
        let visible = visibleLayout(source)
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
        let full = join ? 2 : (wideDashboard && rows.first?.first?.size == .large ? 1 : 0)
        if join {
            VStack(spacing: 0) {
                mapContent(size: .large, layers: source.mapLayers)
                    .simultaneousGesture(editGesture(.localMap))
                outageContent(size: .medium)
                    .padding(.horizontal, SQSpace.cardPadding)
                    .padding(.vertical, nearbyOutages?.isEmpty == true ? SQSpace.sm : SQSpace.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .simultaneousGesture(editGesture(.outages))
                    .accessibilityIdentifier("home.module.outages")
            }
            .clipShape(RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
            .sqCardBackground()
        } else if full == 1, let first = rows.first {
            homeRow(first, source: source, preview: preview)
        }
        let rest = Array(rows.dropFirst(full))
        if wideDashboard {
            Grid(alignment: .topLeading, horizontalSpacing: SQSpace.md, verticalSpacing: SQSpace.md) {
                ForEach(HomeDashboardRow.columns(rest), id: \.id) { group in
                    GridRow(alignment: .top) {
                        homeRow(group.first, source: source, preview: preview)
                            .gridCellColumns(group.fullWidth ? 2 : 1)
                        if let second = group.second {
                            homeRow(second, source: source, preview: preview)
                        } else if !group.fullWidth {
                            Color.clear.frame(height: 1)
                        }
                    }
                }
            }
        } else {
            ForEach(rest, id: \.first?.id) { row in
                homeRow(row, source: source, preview: preview)
            }
        }
        if !preview { editButton }
    }

    @ViewBuilder
    private func homeRow(_ row: [HomeModuleEntry], source: HomeLayout, preview: Bool) -> some View {
        if row.count == 2 {
            HStack(alignment: .top, spacing: SQSpace.md) {
                ForEach(row) { entry in
                    module(entry, source: source, preview: preview)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        } else if let entry = row.first {
            module(entry, source: source, preview: preview)
        }
    }

    @ViewBuilder
    private func module(_ entry: HomeModuleEntry, source: HomeLayout, preview: Bool) -> some View {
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
                    mapContent(size: entry.size, layers: source.mapLayers)
                        .clipShape(RoundedRectangle(cornerRadius: SQRadius.xl, style: .continuous))
                        .sqCardBackground()
                case .network: networkModule(size: entry.size)
                case .outages:
                    if nearbyOutages?.isEmpty == true && !outagesFailed {
                        quietOutages
                    } else {
                        moduleCard { outageContent(size: entry.size) }
                            .accessibilityIdentifier("home.module.outages")
                    }
                case .latestTest: latestTestModule(size: entry.size)
                case .week: weekModule(size: entry.size)
                case .evolutions:
                    HomeNetworkNewsView(size: entry.size, items: news(source), loading: !areaLoaded,
                                        failed: evolutionsFailed || measuresFailed, unavailable: areaUnavailable,
                                        retry: { Task { await refreshNearby(forceFresh: true) } })
                case .community: communityModule(size: entry.size, posts: communityPosts(source))
                case .followedSites:
                    HomeFollowedSitesModule(favorites: services.favoriteAntennas, registry: marketEntry,
                                            size: entry.size, preview: preview, hideEmpty: source.hideEmpty && !showEditor)
                case .operators: operatorsModule(size: entry.size)
                case .nearbyMeasures: nearbyMeasuresModule(size: entry.size)
                case .liveFriends: liveFriendsModule(size: entry.size)
                case .shortcuts: shortcutsModule(size: entry.size)
                }
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(editGesture(entry.module))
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
    private func mapContent(size: HomeModuleSize, layers: Set<HomeMapLayer>) -> some View {
        if let userLocation {
            HomeLocalMap(center: userLocation.coordinate, isManual: selectedPlace != nil,
                         size: size, layers: layers, outages: nearbyOutages ?? [],
                         news: news(layout), measures: nearbyMeasures ?? [])
                .accessibilityIdentifier("home.module.localMap")
        } else {
            moduleCard { loadingRows(size == .small ? 1 : 2) }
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
        return networkQuality?.operatorLabel ?? networkStatus.operatorName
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
    private func networkModule(size: HomeModuleSize) -> some View {
        if size == .small {
            moduleCard {
                Text(verbatim: networkTitle).font(SQType.heading).foregroundStyle(SQColor.label)
                Text(verbatim: networkSubtitle).font(SQType.caption).foregroundStyle(SQColor.ink2)
                testButton
            }
        } else {
            regularNetwork(size: size)
        }
    }

    private func regularNetwork(size: HomeModuleSize) -> some View {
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
                if !dynamicTypeSize.isAccessibilitySize { testButton }
            }
            if dynamicTypeSize.isAccessibilitySize { testButton }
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
                .foregroundStyle(SQColor.onInk)
                .padding(.horizontal, SQSpace.lg)
                .frame(minHeight: 44)
                .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil)
                .sqGlassFill(SQColor.label, tint: SQColor.label, in: Capsule(style: .continuous), interactive: false)
                .opacity(isOnline ? 1 : 0.46)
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
        Label("Aucune panne signalée dans un rayon de 5 km", systemImage: "checkmark.circle.fill")
            .font(SQType.subhead(.semibold))
            .foregroundStyle(OutageTint.resolvedInk)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SQSpace.xs)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .accessibilityIdentifier("home.module.outages")
    }

    @ViewBuilder
    private func outageContent(size: HomeModuleSize) -> some View {
        if size == .large && nearbyOutages?.isEmpty != true {
            moduleHeader("Pannes à proximité", systemImage: "exclamationmark.triangle") {
                Text(verbatim: SQUnits.distanceCompact(meters: Self.wideRadiusMeters))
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
                            Text(verbatim: operatorLabel(first.operatorKey) ?? first.operatorKey).font(SQType.heading)
                            Text(verbatim: distanceText(to: first.latitude, first.longitude) ?? "").font(SQType.caption)
                        } else {
                            Text("Aucune panne signalée dans un rayon de 5 km").font(SQType.callout)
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
                            outageRow(outage, showChevron: !compactCount)
                            if compactCount {
                                Button { showNearbyReports = true } label: {
                                    Text(verbatim: "+" + (outages.count - 1).formatted())
                                        .font(SQType.callout(.bold))
                                        .foregroundStyle(SQColor.accentInk)
                                        .frame(minWidth: 44, minHeight: 44)
                                        .sqSurface(SQColor.accentSoft, in: Capsule())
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

    /// Plein si la panne est confirmée, évidé tant qu'elle n'est que signalée ; rouge sans
    /// service, ambre en service dégradé.
    private func outageRow(_ outage: CommunityOutage, showChevron: Bool = true) -> some View {
        let confirmed = outage.state == .confirmed
        let tint = OutageTint.of(outage.severity)
        let what = outage.severity == .degraded
            ? String(localized: "service dégradé")
            : String(localized: "aucun service")
        let title = [operatorLabel(outage.operatorKey), what].compactMap { $0 }.joined(separator: " · ")
        let state = confirmed
            ? String(localized: "confirmée")
            : SignalFormatters.date(outage.startedAt, includingTime: true, relative: true)
                .map { String(localized: "signalée \($0)") } ?? String(localized: "signalée")
        let place = showChevron ? (outage.address ?? outage.siteName) : nil
        let subtitle = [place, distanceText(to: outage.latitude, outage.longitude), state]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return Button {
            Haptics.selection()
            showNearbyReports = false
            router.route(toCommunityOutage: outage)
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
                    Text(verbatim: title)
                        .font(SQType.callout(.bold))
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
    private struct DisplayedMeasurement {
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
        let local = latestMeasurement.map {
            DisplayedMeasurement(date: $0.createdAt, downloadMbps: $0.downloadAverageMbps,
                                 uploadMbps: $0.uploadAverageMbps, latencyMs: $0.primaryPingMs, technology: measurementTech($0),
                                 operatorName: $0.displayOperatorName)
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

    /// Grand chiffre Halo : valeur 26/800 et unité grise.
    private func bigValue(_ value: String, unit: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(verbatim: value)
                .font(SQFont.display(26, .bold, relativeTo: .title))
                .monospacedDigit()
                .foregroundStyle(SQColor.label)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let unit {
                Text(verbatim: unit)
                    .font(SQType.caption(.semibold))
                    .foregroundStyle(SQColor.ink2)
            }
        }
    }

    private func personalSummary<Content: View>(_ module: HomeModule, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            HStack(spacing: SQSpace.xs2) {
                Image(systemName: module.systemImage)
                    .font(SQType.body(.semibold))
                    .foregroundStyle(module == .week ? SQColor.accentInk : OutageTint.resolvedInk)
                    .accessibilityHidden(true)
                Text(verbatim: module.title)
                    .font(SQType.caption(.semibold))
                    .foregroundStyle(SQColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content()
        }
        .padding(SQSpace.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.lg, style: .continuous))
    }

    private func latestTestModule(size: HomeModuleSize) -> some View {
        Button {
            Haptics.selection()
            router.selectedTab = .speed
        } label: {
            personalSummary(.latestTest) {
                if let measurement = displayedMeasurement {
                    let line = [
                        [measurement.technology, measurement.operatorName].compactMap { $0 }.joined(separator: " "),
                        measurement.date.map { $0.formatted(.relative(presentation: .named)) },
                    ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                    HStack(alignment: .firstTextBaseline) {
                        // Un débit nul est un test sans mesure : « — », pas « 0,0 Mbit/s ».
                        if measurement.downloadMbps > 0 {
                            bigValue(SQUnits.throughputValue(mbps: measurement.downloadMbps),
                                     unit: SQUnits.throughputUnit(mbps: measurement.downloadMbps))
                        } else {
                            bigValue("—", unit: nil)
                        }
                        if size != .small, let latency = measurement.latencyMs {
                            Spacer(minLength: SQSpace.sm)
                            Text(verbatim: SQUnits.milliseconds(latency))
                                .font(SQType.caption(.semibold))
                                .foregroundStyle(SQColor.label)
                                .padding(.horizontal, SQSpace.sm2)
                                .padding(.vertical, SQSpace.xs)
                                .sqSurface(SQColor.chip, in: Capsule(style: .continuous))
                        }
                    }
                    if size == .large, let upload = measurement.uploadMbps, upload > 0 {
                        Label(SQUnits.throughput(mbps: upload), systemImage: "arrow.up")
                            .font(SQType.subhead).foregroundStyle(SQColor.ink2)
                    }
                    Text(verbatim: line)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    bigValue("—", unit: nil)
                    Group {
                        if accountLatestFailed {
                            Text("Indisponible pour l’instant")
                        } else {
                            Text("Lance un premier test pour créer ton repère.")
                        }
                    }
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Ouvre le Speedtest")
        .accessibilityIdentifier("home.latestMeasurement")
    }

    // MARK: Ta semaine

    private func weekModule(size: HomeModuleSize) -> some View {
        Button {
            Haptics.selection()
            showLeaderboards = true
        } label: {
            personalSummary(.week) {
                bigValue(week?.points.map { $0.formatted(.number) } ?? "—", unit: String(localized: "pts"))
                if size != .small, let count = week?.friendsCount, count > 0 {
                    Label(String(localized: "Classements") + " · " + count.formatted(), systemImage: "person.2")
                        .font(SQType.subhead)
                }
                if size == .large, let rank = week?.rank, let count = week?.friendsCount, rank > 0, count >= rank {
                    ProgressView(value: Double(count - rank + 1), total: Double(count))
                        .tint(SQColor.accent)
                        .accessibilityHidden(true)
                }
                Text(verbatim: weekLine)
                    .font(SQType.caption)
                    .foregroundStyle(SQColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Ouvre les classements")
        .accessibilityIdentifier("home.module.week")
    }

    private var weekLine: String {
        guard let week else { return String(localized: "Classement de tes amis") }
        if let rank = week.rank, week.friendsCount > 1 {
            return String(localized: "\(rank)e de tes amis")
        }
        return String(localized: "Invite des amis pour te comparer")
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

    private func communityModule(size: HomeModuleSize, posts: [UnifiedSocialFeedItem]) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            if size == .small {
                Button { router.selectedTab = .community } label: {
                    VStack(alignment: .leading, spacing: SQSpace.sm) {
                        Label("Communauté", systemImage: "person.2").font(SQType.caption(.bold))
                        if let item = posts.first {
                            Text(verbatim: HomeFeedPreview(item: item).line ?? item.author.displayName)
                                .font(SQType.callout).lineLimit(3)
                        } else { Text("Le fil").font(SQType.heading) }
                    }.frame(minHeight: 44)
                }.buttonStyle(.plain)
            } else {
                moduleHeader("Communauté", systemImage: "person.2") {
                    Button {
                        Haptics.selection()
                        router.selectedTab = .community
                    } label: {
                        HStack(spacing: SQSpace.xs) {
                            Text("Le fil").font(SQType.caption(.bold)).foregroundStyle(SQColor.ink2)
                            chevron()
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Ouvrir le fil")
                }
                .padding(.vertical, -SQSpace.sm)
                let authors = storyAuthors
                if authors.isEmpty && posts.isEmpty && trending.isEmpty {
                    if communityFailed { moduleMessage("Indisponible pour l’instant") }
                    else { moduleMessage("Aucune publication récente.") }
                }
                if !authors.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: SQSpace.sm) {
                            ForEach(authors.prefix(10), id: \.story.id) { item in
                                Button {
                                    Haptics.light()
                                    router.selectedTab = .community
                                } label: {
                                    StoryBubble(story: item.story, viewed: item.viewed)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(SQElision.apply(String(localized: "Story de \(item.story.author.displayName)"), name: item.story.author.displayName))
                                .accessibilityValue(item.viewed ? "Déjà vue" : "Pas encore vue")
                                .accessibilityHint("Ouvre le fil")
                            }
                        }
                    }
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                }
                if (posts.isEmpty || size == .large && authors.isEmpty) && !trending.isEmpty {
                    Button {
                        Haptics.selection()
                        router.selectedTab = .community
                    } label: {
                        // Autant de tendances que la largeur en tient, jamais une coupée.
                        ViewThatFits(in: .horizontal) {
                            trendingRow(3)
                            trendingRow(2)
                            trendingRow(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Ouvre le fil")
                }
                if !posts.isEmpty {
                    VStack(alignment: .leading, spacing: SQSpace.xs) {
                        ForEach(posts.prefix(size == .large ? 2 : 1)) { item in feedPreviewRow(item) }
                    }
                }
            }
        }
        .padding(.horizontal, SQSpace.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("home.module.community")
    }

    /// Un post en une ligne d'en-tête et une de texte ; le toucher l'ouvre dans le fil.
    private func feedPreviewRow(_ item: UnifiedSocialFeedItem) -> some View {
        let preview = HomeFeedPreview(item: item)
        return Button {
            Haptics.selection()
            router.route(toPost: item.id)
        } label: {
            HStack(alignment: .top, spacing: SQSpace.sm) {
                Image(systemName: preview.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SQColor.accentInk)
                    .frame(width: 28, height: 28)
                    .background(SQColor.accentSoft, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: preview.header)
                        .font(SQType.caption(.semibold))
                        .foregroundStyle(SQColor.label)
                        .lineLimit(2)
                    if let line = preview.line {
                        Text(verbatim: line)
                            .font(SQType.caption)
                            .foregroundStyle(SQColor.ink2)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Ouvre le fil")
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

    // MARK: Opérateurs ici

    private func operatorsModule(size: HomeModuleSize) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm2) {
            HStack(spacing: SQSpace.sm) {
                Text("Opérateurs ici")
                    .font(size == .small ? SQType.subhead(.semibold) : SQType.title)
                    .foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .sqHeader()
                Spacer(minLength: 0)
                if size != .small && !dynamicTypeSize.isAccessibilitySize {
                    Text(verbatim: SQUnits.distanceCompact(meters: Double(Self.nearbyRadiusMeters)))
                        .font(SQType.caption(.semibold)).foregroundStyle(SQColor.ink2)
                        .padding(.horizontal, SQSpace.sm2).padding(.vertical, SQSpace.xs)
                        .background(SQColor.chip, in: Capsule())
                }
            }
            if rankingFailed {
                moduleFailure()
            } else if let stats = operatorStats {
                if stats.isEmpty {
                    moduleMessage("Pas encore assez de mesures autour de toi pour comparer les opérateurs.")
                } else {
                    Button {
                        Haptics.selection()
                        comparisonMetric = .download
                        showOperatorComparison = true
                    } label: {
                        VStack(alignment: .leading, spacing: SQSpace.md) {
                            let best = max(1, stats.map(\.value).max() ?? 1)
                            ForEach(stats.prefix(size == .small ? 1 : size == .medium ? 4 : 6)) { stat in
                                operatorLine(stat, best: best, size: size)
                            }
                            HStack {
                                Text(size == .large ? "Nombre de mesures et débit médian" : "Débit médian · comparer en détail")
                                    .font(SQType.caption).foregroundStyle(SQColor.ink2)
                                Spacer(minLength: 0)
                                chevron()
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Compare les opérateurs autour de toi")
                }
            } else {
                loadingRows(2)
            }
        }
        .padding(.horizontal, SQSpace.xs)
        .padding(.vertical, SQSpace.sm)
        .accessibilityIdentifier("home.module.operators")
    }

    private func operatorLine(_ stat: OperatorMetricStat, best: Int, size: HomeModuleSize) -> some View {
        let color = marketEntry?.operatorColor(forKey: stat.operatorName) ?? SQBrand.operatorColor(stat.operatorName)
        let name = marketEntry?.operatorEntry(forKey: stat.operatorName)?.label ?? stat.operatorName
        let brand = SQBrand.operatorColors(name)
        let display = brand.name == SQBrand.defaultOperator.name ? name : brand.shortName
        let ratio = CGFloat(max(0, stat.value)) / CGFloat(best)
        let vertical = size == .small || dynamicTypeSize >= .xxLarge
        let axis = vertical ? AnyLayout(VStackLayout(alignment: .leading, spacing: SQSpace.xs))
                            : AnyLayout(HStackLayout(spacing: SQSpace.sm))
        return axis {
            HStack(spacing: SQSpace.xs) {
                Text(verbatim: display)
                    .font(SQType.subhead(.semibold)).foregroundStyle(SQColor.label)
                    .fixedSize(horizontal: false, vertical: true)
                if size == .large {
                    Text(verbatim: stat.sampleCount.formatted())
                        .font(SQType.caption(.semibold)).foregroundStyle(SQColor.labelSecondary)
                        .padding(.horizontal, SQSpace.xs2)
                        .padding(.vertical, SQSpace.xxs)
                        .background(SQColor.fill, in: Capsule())
                        .fixedSize()
                        .accessibilityLabel(Text(verbatim: stat.sampleCount.formatted() + " " + String(localized: "mesures")))
                }
            }
            .frame(width: vertical ? nil : (size == .large ? 124 : 96), alignment: .leading)
            GeometryReader { proxy in
                Capsule().fill(SQColor.fill)
                    .overlay(alignment: .leading) {
                        Capsule().fill(color)
                            .frame(width: max(0, proxy.size.width * ratio))
                            .sqAnimation(SQMotion.smooth, value: ratio)
                    }
            }
            .frame(height: 7)
            .accessibilityHidden(true)
            Text(verbatim: SQUnits.throughput(mbps: Double(stat.value)))
                .font(SQType.subhead(.bold)).foregroundStyle(SQColor.label)
                .monospacedDigit()
                .frame(minWidth: vertical ? 0 : 78, alignment: .trailing)
                .fixedSize(horizontal: !vertical, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }


    // MARK: Mesures autour de toi

    private func nearbyMeasuresModule(size: HomeModuleSize) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            Text("Mesures locales").font(size == .small ? SQType.subhead(.semibold) : SQType.title)
                .foregroundStyle(SQColor.label)
                .sqHeader()
            if measuresFailed {
                moduleFailure()
            } else if let measures = nearbyMeasures {
                if measures.isEmpty {
                    moduleMessage("Aucune mesure récente à moins d’un kilomètre.")
                } else {
                    ForEach(measures.prefix(size == .small ? 1 : size == .medium ? 2 : 3)) { measure in
                        nearbyMeasureRow(measure, compact: size == .small)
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
        .padding(.horizontal, SQSpace.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("home.module.nearbyMeasures")
    }

    /// Une mesure communautaire proche : techno, débit, contexte, distance.
    private func nearbyMeasureRow(_ measure: AndroidSpeedtestMarker, compact: Bool) -> some View {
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
                    Text(verbatim: SQUnits.throughput(mbps: measure.downloadMbps)
                         + (measure.pingMs.map { " · \(SQUnits.milliseconds($0))" } ?? ""))
                        .font(SQType.callout(.bold))
                        .foregroundStyle(SQColor.label)
                    Text(verbatim: nearbyContext(for: measure))
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("home.nearby.context")
                }
                Spacer(minLength: 0)
                chevron()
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
        if let op = measure.`operator`, !op.isEmpty { parts.append(op) }
        if let date = measure.timestamp {
            parts.append(measure.hourPrecision ? SignalFormatters.approximateDate(date) : date.formatted(.relative(presentation: .named)))
        }
        if let distance = distanceText(to: measure.lat, measure.lng) {
            parts.append(String(localized: "à \(distance)"))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Amis en direct

    private func liveFriendsModule(size: HomeModuleSize) -> some View {
        moduleCard {
            moduleHeader("Amis en direct", systemImage: "location.circle")
            if friendsFailed && liveFriends == nil {
                moduleMessage("Indisponible pour l’instant")
            } else if let friends = liveFriends {
                let located = friends.filter { $0.location != nil }
                if located.isEmpty {
                    moduleMessage("Aucun ami ne partage sa position en ce moment.")
                } else {
                    ForEach(located.prefix(size == .small ? 1 : size == .medium ? 2 : 3)) { friend in
                        Button {
                            Haptics.selection()
                            if let location = friend.location {
                                router.pendingMapFocus = Coordinates(latitude: location.lat, longitude: location.lng)
                            }
                            router.selectedTab = .map
                        } label: {
                            HStack(spacing: SQSpace.md) {
                                if size != .small {
                                    SQAvatar(url: friend.avatarUrl, name: friend.name ?? "?", size: 38)
                                        .accessibilityHidden(true)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: friend.name ?? String(localized: "Ami"))
                                        .font(SQType.callout(.bold))
                                        .foregroundStyle(SQColor.label)
                                    Text(verbatim: [
                                        distanceText(to: friend.location?.lat, friend.location?.lng).map { String(localized: "à \($0)") },
                                        friend.location?.updatedAt.map { $0.formatted(.relative(presentation: .named)) },
                                    ].compactMap { $0 }.joined(separator: " · "))
                                        .font(SQType.caption)
                                        .foregroundStyle(SQColor.ink2)
                                }
                                Spacer(minLength: 0)
                                chevron()
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityHint("Montre sa position sur la carte")
                    }
                }
            } else {
                loadingRows()
            }
        }
        .accessibilityIdentifier("home.module.liveFriends")
    }

    // MARK: Raccourcis

    private func shortcutsModule(size: HomeModuleSize) -> some View {
        VStack(alignment: .leading, spacing: SQSpace.sm) {
            moduleHeader("Raccourcis", systemImage: "square.grid.2x2")
            let columns = dynamicTypeSize.isAccessibilitySize || size == .small
                ? [GridItem(.flexible())]
                : [GridItem(.flexible(), spacing: SQSpace.sm), GridItem(.flexible(), spacing: SQSpace.sm)]
            LazyVGrid(columns: columns, spacing: SQSpace.sm) {
                shortcut("driveTest", title: "Drive Test", systemImage: "location.north.line") {
                    router.selectedTab = .speed
                    router.pendingDriveTest = true
                }
                shortcut("outages", title: "Pannes", systemImage: "exclamationmark.triangle") { showOutages = true }
                if size != .small {
                    shortcut("leaderboards", title: "Classements", systemImage: "trophy") { showLeaderboards = true }
                    shortcut("map", title: "Carte", systemImage: "map") { router.selectedTab = .map }
                }
                if size == .large {
                    shortcut("test", title: "Tester", systemImage: "speedometer") { router.selectedTab = .speed }
                    shortcut("community", title: "Communauté", systemImage: "person.2") { router.selectedTab = .community }
                }
            }
        }
    }

    private func shortcut(
        _ identifier: String,
        title: LocalizedStringKey,
        systemImage: String,
        badge: Int = 0,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            HStack(spacing: SQSpace.sm) {
                SQIconPastille(systemImage: systemImage, size: 34)
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 { SQCountBadge(count: badge).offset(x: 6, y: -4) }
                    }
                Text(title)
                    .font(SQType.callout(.bold))
                    .foregroundStyle(SQColor.label)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(SQSpace.sm2)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .sqSurface(SQColor.surface, in: RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: SQRadius.md, style: .continuous))
        }
        .buttonStyle(SQPressButtonStyle())
        .accessibilityValue(badge > 0 ? Text("\(badge) non lus") : Text(""))
        .accessibilityIdentifier("home.action.\(identifier)")
    }

    // MARK: Invité

    /// Pour un invité : son réseau avec Tester (le test marche sans compte), ce que la
    /// communauté apporte, et les modules des membres estompés, sans fausses données.
    @ViewBuilder
    private var guestContent: some View {
        networkModule(size: .large)
        moduleCard {
            moduleHeader("La communauté autour de toi", systemImage: "person.2")
            Text("Pannes proches, sites qui évoluent, le fil et les classements : crée un compte pour les voir ici.")
                .font(SQType.callout)
                .foregroundStyle(SQColor.ink2)
                .fixedSize(horizontal: false, vertical: true)
            // Aux tailles d'accessibilité, les boutons s'empilent : côte à côte, « compte » se couperait.
            let buttonsLayout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: SQSpace.sm)) : AnyLayout(HStackLayout(spacing: SQSpace.sm))
            buttonsLayout {
                GradientButton("Créer un compte") { showSignup = true }
                    .accessibilityIdentifier("home.guest.signup")
                GradientButton("Se connecter", style: .secondary) { router.openAccountSpace() }
                    .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
                    .accessibilityIdentifier("home.guest.login")
            }
        }
        moduleCard {
            moduleHeader("Pannes près de toi", systemImage: "exclamationmark.triangle") {
                Image(systemName: "lock")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(SQColor.labelSecondary)
            }
            loadingRows()
                .opacity(0.55)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pannes près de toi, réservé aux membres")
    }

    // MARK: Chargement

    private func refresh(forceFresh: Bool = false) async {
        services.networkPath.refreshNow()
        networkStatus = services.networkPath.status
        let owner = layoutOwner
        let latest = await services.speedtest.history().first
        guard owner == layoutOwner, owner == LocalAccountScope.currentOwnerScopeId else { return }
        latestMeasurement = latest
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
            accountLatest = SocialShareableSpeedtest(
                id: "demo", downloadSpeed: 214.6, uploadSpeed: 48.2, ping: 18,
                networkType: "5G", mobileOperator: "Orange", timestamp: Date().addingTimeInterval(-3_600))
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
        } catch {
            if owner == layoutOwner && !error.isCancellation { accountLatestFailed = true }
        }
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
        async let weekTask: PointsLeaderboardResult? = wantsWeek
            ? try? await services.leaderboards.pointsLeaderboard(period: "week", scope: "friends") : nil
        async let friendsTask: [SocialFriendLive]? = wantsFriends ? try? await services.map.friendsSnapshot() : nil
        let (value, page, result, friends) = await (storiesTask, previewTask, weekTask, friendsTask)
        guard owner == layoutOwner, owner == LocalAccountScope.currentOwnerScopeId else { return }
        if let value { stories = value }
        if let page {
            trending = page.trendingHashtags
            feedPreview = HomeFeedPreview.others(in: page.items)
        }
        if let result {
            let mine = result.entries.first { $0.userId == user.id }
            week = WeekSummary(points: mine?.periodPoints ?? mine?.points ?? (mine == nil ? nil : 0),
                               rank: result.currentUserRank ?? mine?.rank,
                               friendsCount: result.entries.count)
        }
        if wantsFriends {
            friendsFailed = friends == nil
            liveFriends = friends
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
        let session = LocalAccountScope.sessionSnapshot()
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
            guard areaGeneration == generation, session == LocalAccountScope.sessionSnapshot(), !Task.isCancelled else { return }
            guard let fix else { locationFixFailed = true; return }
            location = fix
        }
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
        async let rankingTask: [OperatorMetricStat]? = needs.ranking
            ? try? await services.nearbyQuality.loadOperatorRanking(metric: .download, latitude: lat, longitude: lng, maxAge: maxAge)
            : nil
        async let outagesTask: [CommunityOutage]? = needs.outages
            ? await nearbyOutageList(around: location, market: market?.code) : nil
        async let evolutionsTask: [PlannedSiteLive]? = needs.planned && reloadSites
            ? await nearbyEvolutions(around: location, market: market?.code) : nil
        async let canadianTask: [HomeNetworkNews]? = needs.canadian && reloadSites
            ? try? await HomeNetworkNews.canada(around: location, service: services.anfr, api: services.api) : nil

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
        operatorStats = ranking
        rankingFailed = needs.ranking && ranking == nil
        lastNearbyRefreshAt = Date()
    }


    /// Démo (`--demo-data`, tours de captures) : modules de zone remplis sans réseau, à Lyon.
    private func applyDemoNearby() {
        let now = Date()
        userLocation = CLLocation(latitude: 45.764, longitude: 4.8357)
        networkQuality = NearbyNetworkQuality(
            level: .good, signalBand: .good, speedBand: .excellent, medianRsrpDbm: -85, medianDownloadMbps: 120,
            operatorLabel: "Orange", operatorKey: "ORANGE", operatorSource: .ipAsn, sampleCount: 42, radiusMeters: 1000)
        nearbyOutages = HomeDemoData.outages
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

    /// Fenêtre englobant le cercle de `wideRadiusMeters` autour de la position.
    private static func wideBounds(around location: CLLocation) -> MapBounds {
        let latitude = location.coordinate.latitude
        let longitude = location.coordinate.longitude
        let halfSpanLat = wideRadiusMeters / 111_000
        let halfSpanLng = halfSpanLat / max(cos(latitude * .pi / 180), 0.01)
        return MapBounds(north: latitude + halfSpanLat, south: latitude - halfSpanLat,
                         east: longitude + halfSpanLng, west: longitude - halfSpanLng)
    }

    /// Les pannes ouvertes à moins de 5 km, tous opérateurs confondus, la plus proche d'abord.
    /// `nil` en cas d’échec, pour ne pas afficher un ancien résultat vide comme un bilan actuel.
    private func nearbyOutageList(around location: CLLocation, market: String?) async -> [CommunityOutage]? {
        guard let market else { return [] }
        guard let outages = try? await services.communityOutages.outages(
            in: Self.wideBounds(around: location), marketCode: market, operatorKey: "ALL"
        ) else { return nil }
        return outages
            .filter(\.state.isVisible)
            .map { ($0, location.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude))) }
            .filter { $0.1 <= Self.wideRadiusMeters }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    /// Sites prévus, déclarés ou en cours d'activation à moins de 5 km, le plus proche d'abord.
    /// Les sites déjà actifs n'ont rien de neuf à annoncer.
    private func nearbyEvolutions(around location: CLLocation, market: String?) async -> [PlannedSiteLive]? {
        guard let market else { return [] }
        guard let result = try? await services.map.plannedSitesLayer(
            market: market, operatorName: "ALL", near: Self.evolutionBounds(around: location.coordinate)
        ) else { return nil }
        let sites = result.sites
            .filter { $0.activation?.status != .active }
            .compactMap { site -> (PlannedSiteLive, Double)? in
                guard let lat = site.lat, let lon = site.lon else { return nil }
                return (site, location.distance(from: CLLocation(latitude: lat, longitude: lon)))
            }
            .filter { $0.1 <= Self.wideRadiusMeters }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
        return sites.isEmpty && !result.availability.isComplete ? nil : sites
    }

    /// Cadre demandé pour les évolutions : le cercle de 5 km plus 1 km de marge, autour d'un centre
    /// arrondi au centième de degré (environ 1 km), pour que deux positions voisines demandent la
    /// même adresse et retrouvent le cache de 5 min (audit du 21/11, E3).
    static func evolutionBounds(around coordinate: CLLocationCoordinate2D) -> MapBounds {
        let lat = (coordinate.latitude * 100).rounded() / 100
        let lng = (coordinate.longitude * 100).rounded() / 100
        let halfSpan = wideRadiusMeters + 1_000
        let dLat = halfSpan / 111_320
        let dLng = halfSpan / (111_320 * max(0.1, cos(lat * .pi / 180)))
        func fourDecimals(_ value: Double) -> Double { (value * 10_000).rounded() / 10_000 }
        return MapBounds(north: fourDecimals(min(85, lat + dLat)), south: fourDecimals(max(-85, lat - dLat)),
                         east: fourDecimals(min(180, lng + dLng)), west: fourDecimals(max(-180, lng - dLng)))
    }

    /// Les 3 speedtests communautaires les PLUS RÉCENTS à ≤ 1 km, via l'endpoint dédié ;
    /// repli sur les plus proches des tuiles si l'endpoint n'a rien renvoyé.
    private func recentNearbySpeedtests(latitude: Double, longitude: Double, market: String?,
                                       generation: UUID, session: LocalAccountSession?) async -> [AndroidSpeedtestMarker]? {
        guard let market, generation == areaGeneration, session == LocalAccountScope.sessionSnapshot(), !Task.isCancelled else { return nil }
        let recent = try? await services.feed.nearbyRecentSpeedtests(
            latitude: latitude, longitude: longitude, radiusMeters: Self.nearbyRadiusMeters, limit: 3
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
            .filter { $0.1 <= Double(Self.nearbyRadiusMeters) }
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
    @ObservedObject var favorites: FavoriteAntennasService
    let registry: MarketRegistryEntry?
    let size: HomeModuleSize
    let preview: Bool
    let hideEmpty: Bool
    /// État de chaque suivi (clé `followKey`) ; absent = inconnu, et on ne dit rien.
    @State private var states: [String: FollowedSiteState] = [:]

    private var shown: [FavoriteAntenna] { Array(favorites.favorites.prefix(size == .small ? 1 : size == .medium ? 2 : 3)) }

    var body: some View {
        if !hideEmpty || !favorites.hasLoaded || !favorites.favorites.isEmpty || favorites.errorMessage != nil {
            followedCard
        }
    }

    private var followedCard: some View {
        VStack(alignment: .leading, spacing: SQSpace.md) {
            HStack(spacing: SQSpace.sm) {
                Image(systemName: "star.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(SQColor.ink2)
                    .accessibilityHidden(true)
                Text("Antennes suivies").sqKicker()
                    .foregroundStyle(SQColor.ink2)
                    .sqHeader()
                Spacer(minLength: SQSpace.sm)
                if !favorites.favorites.isEmpty {
                    Text(favorites.favorites.count, format: .number)
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.ink2)
                }
            }
            if favorites.favorites.isEmpty {
                Button {
                    router.selectedTab = .map
                } label: {
                    Text(favorites.hasLoaded
                         ? "Touche l’étoile d’une fiche antenne pour la suivre et la retrouver ici."
                         : favorites.isLoading
                            ? "Chargement des antennes suivies…"
                            : "Antennes suivies indisponibles pour l’instant.")
                        .font(SQType.callout)
                        .foregroundStyle(SQColor.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            } else {
                ForEach(shown, id: \.followKey) { favorite in
                    row(favorite)
                }
                if favorites.favorites.count > shown.count {
                    NavigationLink {
                        FavoriteAntennasView(favorites: favorites) { router.route(toSite: $0.siteId, market: $0.market) }
                    } label: {
                        Text("Voir les \(favorites.favorites.count) antennes")
                            .font(SQType.callout(.bold))
                            .foregroundStyle(SQColor.accentInk)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(SQSpace.lg)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .sqCardBackground()
        .accessibilityIdentifier("home.module.followedSites")
        .task { if !preview && !favorites.hasLoaded { await favorites.load() } }
        .task(id: shown.map(\.followKey)) { if !preview && size != .small { await loadStatuses() } }
    }

    private func row(_ favorite: FavoriteAntenna) -> some View {
        let operatorName = favorite.operator.flatMap { $0.isEmpty ? nil : $0 }
            .map { MarketRegistryEntry.operatorLabel($0, in: registry) }
        let distance: String? = {
            guard let latitude = favorite.latitude, let longitude = favorite.longitude,
                  let here = services.location.cachedLocation() else { return nil }
            return SQUnits.distance(meters: here.distance(from: CLLocation(latitude: latitude, longitude: longitude)))
        }()
        return Button {
            Haptics.selection()
            router.route(toSite: favorite.siteId, market: favorite.market)
        } label: {
            HStack(spacing: SQSpace.sm2) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(SQBrand.operatorColor(operatorName))
                    .frame(width: 4, height: 30)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(favorite.displayName)
                        .font(SQType.callout(.bold))
                        .foregroundStyle(SQColor.label)
                        .lineLimit(1)
                    Text(verbatim: [operatorName, distance].compactMap { $0 }.joined(separator: " · "))
                        .font(SQType.caption)
                        .foregroundStyle(SQColor.ink2)
                }
                Spacer(minLength: 0)
                if size != .small, let state = states[favorite.followKey] {
                    stateBadge(state)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Ouvre la fiche du site")
    }

    @ViewBuilder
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
        label
            .font(SQType.chip)
            .foregroundStyle(ink)
            .padding(.horizontal, SQSpace.sm2)
            .padding(.vertical, SQSpace.xs)
            .background(fill, in: Capsule(style: .continuous))
            .fixedSize()
    }

    /// Le badge dit l'état de la facette SUIVIE : pannes de son opérateur, puis statut que la
    /// fiche de cet opérateur publie. Avant, « En service » sortait dès qu'aucune panne
    /// n'était signalée, même pour un projet qui n'émet pas encore (12/11).
    private func loadStatuses() async {
        for favorite in shown {
            let token = FavoriteAntenna.operatorToken(favorite.operator)
            let outages = try? await services.communityOutages.outages(
                forSiteId: favorite.siteId, targetKind: "anfr", marketCode: favorite.market, operatorKey: "ALL"
            )
            let hasOutage = outages?.contains {
                $0.state.isVisible && (token.isEmpty || FavoriteAntenna.operatorToken($0.operatorKey) == token)
            }
            var core: AntennaCoreDetails?
            if let operatorName = favorite.operator, !operatorName.isEmpty {
                core = try? await services.antennas.details(
                    id: favorite.siteId, market: favorite.market, operatorName: operatorName
                ).core
            }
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
